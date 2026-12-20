#!/usr/bin/env bash
# Build the NemoChonk Nano DGX Spark image, scan it with Trivy, and push
# it. Run from anywhere; paths are resolved relative to this script. Needs
# an arm64 machine (e.g. an Apple Silicon Mac) with Docker and ~60 GB free
# disk. The build itself needs no GPU.
#
#   1. fetch the tonyd2wild DGX Spark recipe at RECIPE_COMMIT
#   2. fetch Mistral's NemoChonk vLLM fork at FORK_COMMIT, apply the
#      recipe's all_patches.diff (SM121 dispatch + online-quant switches)
#   3. Dockerfile on the pinned vllm-omni nightly: venv + editable fork on
#      the precompiled aarch64 cu132 wheels (the recipe's install.sh, baked)
#   4. Trivy scan, then push
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTEXT_DIR="$(dirname "$SCRIPT_DIR")"

IMAGE_REPO="aatind/nemochonk-nano-spark"
RECIPE_URL="https://github.com/tonyd2wild/Mistral5-NemoChonk-Nano-DGX-Spark.git"
RECIPE_COMMIT="340d87d68cd44bc9f7c4ee44d89de993028b1b9a"
FORK_URL="https://github.com/mistral/Mistral5-NemoChonk-Preview.git"
FORK_COMMIT="16916ca8d880553d3fa46e40715654c1b6d2f2c3"
# The recipe's container image (vllm-omni nightly, torch 2.14.0+cu132,
# flashinfer 0.7.6.post1 w/ sm121a JIT cache), pinned by manifest digest.
BASE_IMAGE="docker.io/vllm/vllm-omni@sha256:83ed4af2c538c67cb594874f64ab6eec0dcdde577f084cc99193a55d3d2c8c71"
# Precompiled-wheel commit, same pin as the model card (the Dockerfile's ARG default).
PRECOMPILED_COMMIT="5443de9e975463966b139b7d0432f074b3f0cfc2"
# fork short SHA + recipe short SHA
IMAGE_TAG="${FORK_COMMIT:0:7}-${RECIPE_COMMIT:0:7}"
SEVERITY="HIGH,CRITICAL"
FAIL_ON_VULNS=0
DRY_RUN=0
SKIP_SCAN=0
WORK_DIR=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

  --repo REPO           Docker Hub repo to push to (default: ${IMAGE_REPO})
  --tag TAG             Image tag (default: ${IMAGE_TAG})
  --work-dir DIR        Where to fetch the recipe and fork (default: temp)
  --severity LIST       Trivy severities to report (default: ${SEVERITY})
  --fail-on-vulns       Don't push if Trivy finds any (default: report only)
  --dry-run             Build and scan, but don't push
  --skip-scan           Skip the Trivy scan
  -h, --help            Show this help

arm64 only: the image is for the DGX Sparks (GB10), and the recipe's
patches target sm_121. Builds with docker by default, or buildah when
BUILD_TOOL=buildah (how it is built on a Spark: a privileged buildah pod,
pushing with DOCKERHUB_USERNAME/DOCKERHUB_TOKEN in the environment).
Requires git, trivy (unless --skip-scan) and network at build time (the
editable install fetches the precompiled vLLM wheels). Trivy is report-only
by default, like the other vLLM image here: the base is a CUDA + PyTorch +
vLLM image with findings this layer can't fix without changing what the
recipe measured.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --repo) IMAGE_REPO="$2"; shift 2 ;;
        --tag) IMAGE_TAG="$2"; shift 2 ;;
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --severity) SEVERITY="$2"; shift 2 ;;
        --fail-on-vulns) FAIL_ON_VULNS=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --skip-scan) SKIP_SCAN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

for tool in git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool not found in PATH" >&2; exit 1; }
done

# Build with docker by default; BUILD_TOOL=buildah (or a docker-less machine,
# e.g. the buildah pod on a Spark node) uses buildah instead.
BUILD_TOOL="${BUILD_TOOL:-}"
if [ -z "$BUILD_TOOL" ]; then
    if command -v docker >/dev/null 2>&1; then BUILD_TOOL=docker
    elif command -v buildah >/dev/null 2>&1; then BUILD_TOOL=buildah
    else echo "error: neither docker nor buildah found in PATH" >&2; exit 1
    fi
fi

if [ "$SKIP_SCAN" -eq 0 ]; then
    command -v trivy >/dev/null 2>&1 || {
        echo "error: trivy not found in PATH. Install it with: brew install trivy" >&2
        exit 1
    }
fi
case "$BUILD_TOOL" in
    docker)
        server_arch="$(docker version --format '{{.Server.Arch}}')"
        [ "$server_arch" = arm64 ] || { echo "error: docker builds for $server_arch, need arm64" >&2; exit 1; } ;;
    buildah)
        [ "$(uname -m)" = aarch64 ] || { echo "error: buildah runs on $(uname -m), need aarch64" >&2; exit 1; } ;;
    *) echo "error: BUILD_TOOL must be docker or buildah" >&2; exit 1 ;;
esac

if [ -z "$WORK_DIR" ]; then
    WORK_DIR="$(mktemp -d)"
fi
STAGE="${WORK_DIR}/context"
RECIPE_DIR="${STAGE}/recipe"
FULL_TAG="${IMAGE_REPO}:${IMAGE_TAG}"

echo "==> Fetching ${RECIPE_URL} @ ${RECIPE_COMMIT}"
rm -rf "$RECIPE_DIR"
git init -q "$RECIPE_DIR"
git -C "$RECIPE_DIR" fetch -q --depth 1 "$RECIPE_URL" "$RECIPE_COMMIT"
git -C "$RECIPE_DIR" checkout -q FETCH_HEAD

# Same fetch flow as the recipe's install.sh: a full clone (cheap: the fork
# has a 61 MB history, no tags), then check out the pinned commit. .git
# stays in the build context: setuptools-scm reads it during the install.
echo "==> Fetching ${FORK_URL} @ ${FORK_COMMIT} -> ${STAGE}/src"
rm -rf "${STAGE}/src"
git clone -q "$FORK_URL" "${STAGE}/src"
git -C "${STAGE}/src" fetch -q origin "$FORK_COMMIT" 2>/dev/null || true
git -C "${STAGE}/src" checkout -q "$FORK_COMMIT"
CHECKED_OUT="$(git -C "${STAGE}/src" rev-parse HEAD)"
[ "$CHECKED_OUT" = "$FORK_COMMIT" ] || {
    echo "error: fork checkout is $CHECKED_OUT, want $FORK_COMMIT" >&2; exit 1; }

echo "==> Applying the recipe's SM121 patches"
git -C "${STAGE}/src" apply "${RECIPE_DIR}/patches/all_patches.diff"
# the Dockerfile's COPY paths are context-relative; stage this dir's entrypoint
cp "${CONTEXT_DIR}/entrypoint.sh" "${STAGE}/entrypoint.sh"

echo "==> Building ${FULL_TAG} (${BUILD_TOOL})"
BUILD_ARGS=(
    --build-arg "BASE=${BASE_IMAGE}" \
    --build-arg "PRECOMPILED_COMMIT=${PRECOMPILED_COMMIT}" \
    --label "org.opencontainers.image.source=https://github.com/aatind/container-images" \
    --label "org.opencontainers.image.revision=${RECIPE_COMMIT}" \
    -f "${CONTEXT_DIR}/Dockerfile" \
    -t "$FULL_TAG" \
    "$STAGE")
if [ "$BUILD_TOOL" = docker ]; then
    docker build "${BUILD_ARGS[@]}"
else
    # buildah inside the buildah pod; --format docker keeps Hub compat
    buildah bud --format docker "${BUILD_ARGS[@]}"
fi

if [ "$SKIP_SCAN" -eq 1 ]; then
    echo "==> Skipping Trivy scan (--skip-scan)"
else
    echo "==> Scanning ${FULL_TAG} with Trivy (severity: ${SEVERITY})"
    TRIVY_ARGS=(image --scanners vuln --severity "${SEVERITY}" --ignore-unfixed --no-progress
        --exit-code "$FAIL_ON_VULNS")
    if [ -f "${CONTEXT_DIR}/.trivyignore" ]; then
        TRIVY_ARGS+=(--ignorefile "${CONTEXT_DIR}/.trivyignore")
    fi
    if [ "$BUILD_TOOL" = buildah ]; then
        # Trivy can't read containers-storage directly and the podman API
        # socket drops on a ~50 GB copy; scan an exported docker-archive.
        ARCHIVE="${WORK_DIR}/scan.tar"
        trap 'rm -f "$ARCHIVE"' EXIT
        buildah push "$FULL_TAG" "docker-archive:${ARCHIVE}" >/dev/null
        if ! trivy "${TRIVY_ARGS[@]}" --input "$ARCHIVE"; then
            echo "==> Trivy found ${SEVERITY} vulnerabilities. Not pushing ${FULL_TAG}." >&2
            exit 1
        fi
        rm -f "$ARCHIVE"; trap - EXIT
    elif ! trivy "${TRIVY_ARGS[@]}" "$FULL_TAG"; then
        echo "==> Trivy found ${SEVERITY} vulnerabilities. Not pushing ${FULL_TAG}." >&2
        exit 1
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "==> --dry-run set, not pushing"
    exit 0
fi

echo "==> Pushing ${FULL_TAG}"
if [ "$BUILD_TOOL" = docker ]; then
    docker push "$FULL_TAG"
    docker image inspect "$FULL_TAG" --format '==> Pushed {{index .RepoDigests 0}}'
else
    # Prefer DOCKERHUB_USERNAME/DOCKERHUB_TOKEN env (a scoped PAT) over any
    # 'buildah login' state; never put the token in the pod spec.
    if [ -n "${DOCKERHUB_TOKEN:-}" ]; then
        buildah push --creds "${DOCKERHUB_USERNAME:-aatind}:${DOCKERHUB_TOKEN}" \
            "$FULL_TAG" "docker://${FULL_TAG}"
    else
        buildah push "$FULL_TAG" "docker://${FULL_TAG}"
    fi
    echo "==> Pushed ${FULL_TAG}"
fi
