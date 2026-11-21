#!/usr/bin/env bash
# Build radiance with libhalo for gfx1100 (RX 7900 XTX), scan it with Trivy,
# and push it. Run from anywhere; paths are resolved relative to this script.
#
#   1. fetch radiance at RADIANCE_COMMIT and apply ../patches/*.patch
#   2. ../Dockerfile: compile libhalo for gfx1100 in the ROCm dev image and
#      copy it over the one in BASE_IMAGE
#   3. Trivy scan, then push
#
# linux/amd64 only. On an Apple Silicon Mac it builds under emulation:
# slower, but only libhalo is compiled. Needs ~40 GB free in Docker's disk
# (the ROCm dev image is ~25 GB unpacked).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTEXT_DIR="$(dirname "$SCRIPT_DIR")"

IMAGE_REPO="aatind/radiance"
RADIANCE_URL="https://codeberg.org/StillDeadcode/radiance.git"
RADIANCE_VERSION="2.2.0"
RADIANCE_COMMIT="b6b8751cccb0e834a13ae9e5afca824ee9a487aa"   # tag v2.2.0
BASE_IMAGE="stilldeadcode/radiance:${RADIANCE_VERSION}"
IMAGE_TAG="${RADIANCE_VERSION}-gfx1100"
PLATFORM="linux/amd64"
JOBS=4
SEVERITY="HIGH,CRITICAL"
FAIL_ON_VULNS=0
DRY_RUN=0
SKIP_SCAN=0
WORK_DIR=""
# Trivy runs inside the built image (see the scan step); pinned Linux amd64
# release + its SHA-256 from the release's trivy_<version>_checksums.txt.
# Old releases get removed from GitHub: if the download 404s, pin a newer one.
TRIVY_VERSION="0.76.0"
TRIVY_SHA256="e24b1c51293c1b15e4ba8d45bbc7891ba053f90278ec2698f3562c993e145fe7"

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

  --repo REPO           Docker Hub repo to push to (default: ${IMAGE_REPO})
  --tag TAG             Image tag (default: ${IMAGE_TAG})
  --jobs N              Parallel compile jobs (default: ${JOBS}; each HIP
                        unit can take ~2 GB of memory)
  --work-dir DIR        Where to fetch radiance (default: a new temp dir)
  --severity LIST       Trivy severities to report (default: ${SEVERITY})
  --fail-on-vulns       Don't push if Trivy finds any (default: report only)
  --dry-run             Build and scan, but don't push
  --skip-scan           Skip the Trivy scan
  -h, --help            Show this help

linux/amd64 only (ROCm). Requires docker with buildx, git, curl, and an
authenticated 'docker login' session.

Trivy is report-only by default: the base is upstream's image, whose
findings this layer can't fix.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --repo) IMAGE_REPO="$2"; shift 2 ;;
        --tag) IMAGE_TAG="$2"; shift 2 ;;
        --jobs) JOBS="$2"; shift 2 ;;
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --severity) SEVERITY="$2"; shift 2 ;;
        --fail-on-vulns) FAIL_ON_VULNS=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --skip-scan) SKIP_SCAN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

for tool in docker git curl; do
    command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool not found in PATH" >&2; exit 1; }
done
docker buildx version >/dev/null 2>&1 || { echo "error: docker buildx not available" >&2; exit 1; }

if [ -z "$WORK_DIR" ]; then
    WORK_DIR="$(mktemp -d)"
fi
SRC_DIR="${WORK_DIR}/radiance-src"
FULL_TAG="${IMAGE_REPO}:${IMAGE_TAG}"

echo "==> Fetching ${RADIANCE_URL} @ ${RADIANCE_COMMIT} -> ${SRC_DIR}"
rm -rf "$SRC_DIR"
git init -q "$SRC_DIR"
git -C "$SRC_DIR" fetch -q --depth 1 "$RADIANCE_URL" "$RADIANCE_COMMIT"
git -C "$SRC_DIR" checkout -q FETCH_HEAD

for patch in "${CONTEXT_DIR}"/patches/*.patch; do
    echo "==> Applying $(basename "$patch")"
    git -C "$SRC_DIR" apply --whitespace=nowarn "$patch"
done

echo "==> Building ${FULL_TAG} (${PLATFORM}, ${JOBS} jobs)"
docker buildx build --platform "$PLATFORM" --load \
    --build-arg "BASE_IMAGE=${BASE_IMAGE}" \
    --build-arg "JOBS=${JOBS}" \
    --label "org.opencontainers.image.source=https://github.com/aatind/container-images" \
    --label "org.opencontainers.image.revision=${RADIANCE_COMMIT}" \
    --label "org.opencontainers.image.version=${IMAGE_TAG}" \
    -f "${CONTEXT_DIR}/Dockerfile" \
    -t "$FULL_TAG" \
    "$SRC_DIR"

echo "==> Checking the image carries a gfx1100 libhalo"
# The runtime image is FROM scratch with a static busybox: grep the .so for
# the gfx1100 code object's target id.
docker run --rm --platform "$PLATFORM" --entrypoint /usr/bin/busybox "$FULL_TAG" \
    grep -q "amdgcn-amd-amdhsa--gfx1100" /opt/radiance/share/radiance/kernels/libhalo.so || {
    echo "error: libhalo.so in ${FULL_TAG} has no gfx1100 code object" >&2; exit 1;
}

if [ "$SKIP_SCAN" -eq 1 ]; then
    echo "==> Skipping Trivy scan (--skip-scan)"
else
    # Run Trivy inside a container of the image and scan its filesystem in
    # place (`trivy rootfs /`), as the other images here do.
    TRIVY_DIR="${WORK_DIR}/trivy-${TRIVY_VERSION}"
    if [ ! -x "${TRIVY_DIR}/trivy" ]; then
        echo "==> Fetching Trivy ${TRIVY_VERSION} (linux amd64)"
        mkdir -p "$TRIVY_DIR"
        tarball="${TRIVY_DIR}/trivy.tar.gz"
        curl -fsSL -o "$tarball" \
            "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz"
        actual="$( (command -v sha256sum >/dev/null && sha256sum "$tarball" || shasum -a 256 "$tarball") | cut -d' ' -f1)"
        [ "$actual" = "$TRIVY_SHA256" ] || {
            echo "error: Trivy download doesn't match its pinned SHA-256" >&2; exit 1;
        }
        tar -xzf "$tarball" -C "$TRIVY_DIR" trivy
        rm "$tarball"
    fi
    mkdir -p "${WORK_DIR}/trivy-cache"

    echo "==> Scanning ${FULL_TAG} with Trivy (severity: ${SEVERITY})"
    SCAN_MOUNTS=(-v "${TRIVY_DIR}:/opt/scan-trivy:ro" -v "${WORK_DIR}/trivy-cache:/scan-cache")
    TRIVY_ARGS=(rootfs --cache-dir /scan-cache --scanners vuln --severity "${SEVERITY}"
        --ignore-unfixed --no-progress --timeout 60m --exit-code "$FAIL_ON_VULNS"
        --skip-dirs /proc --skip-dirs /sys --skip-dirs /dev
        --skip-dirs /opt/scan-trivy --skip-dirs /scan-cache)
    if [ -f "${CONTEXT_DIR}/.trivyignore" ]; then
        SCAN_MOUNTS+=(-v "${CONTEXT_DIR}/.trivyignore:/scan-trivyignore:ro")
        TRIVY_ARGS+=(--ignorefile /scan-trivyignore)
    fi
    if ! docker run --rm --platform "$PLATFORM" --entrypoint /opt/scan-trivy/trivy \
            "${SCAN_MOUNTS[@]}" "$FULL_TAG" "${TRIVY_ARGS[@]}" /; then
        if [ "$FAIL_ON_VULNS" -eq 1 ]; then
            echo "==> Trivy found ${SEVERITY} vulnerabilities or failed to scan. Not pushing ${FULL_TAG}." >&2
        else
            echo "==> Trivy failed to scan (see above). Not pushing ${FULL_TAG}." >&2
        fi
        exit 1
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "==> --dry-run set, not pushing"
    exit 0
fi

echo "==> Pushing ${FULL_TAG}"
docker push "$FULL_TAG"
docker image inspect "$FULL_TAG" --format '==> Pushed {{index .RepoDigests 0}}'
