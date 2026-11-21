#!/usr/bin/env bash
# Build radiance with libhalo for gfx1100 (RX 7900 XTX), scan it with Trivy,
# and push it. Run from anywhere; paths are resolved relative to this script.
#
#   1. fetch radiance at RADIANCE_COMMIT and apply ../patches/*.patch
#   2. ../Dockerfile with the local buildx builder (Docker Desktop: amd64
#      under emulation, ~35 GB of Docker disk for the ROCm dev image), or
#      with --kube-context on a BuildKit pod in a cluster (buildx's kubernetes
#      driver, native amd64); exported as an OCI archive to the work dir
#   3. check libhalo.so in the archive carries a gfx1100 code object, and
#      scan the archive with Trivy
#   4. push: the same build again, all from the builder's cache, with a fixed
#      SOURCE_DATE_EPOCH, so the pushed manifest is the scanned one (the
#      digests are compared)
#
# With --kube-context no local Docker engine is used, only the docker CLI's
# buildx plugin and kubectl.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTEXT_DIR="$(dirname "$SCRIPT_DIR")"

IMAGE_REPO="aatind/radiance"
RADIANCE_URL="https://codeberg.org/StillDeadcode/radiance.git"
RADIANCE_VERSION="2.2.0"
RADIANCE_COMMIT="b6b8751cccb0e834a13ae9e5afca824ee9a487aa"   # tag v2.2.0
RADIANCE_EPOCH="1795119924"                                  # its commit time
BASE_IMAGE="stilldeadcode/radiance:${RADIANCE_VERSION}"
IMAGE_TAG="${RADIANCE_VERSION}-gfx1100"
PLATFORM="linux/amd64"
JOBS=4
BUILDER=""
KUBE_CONTEXT=""
BUILDER_NS="buildkit"
BUILDER_NAME="radiance-gfx1100"
KEEP_BUILDER=0
SEVERITY="HIGH,CRITICAL"
FAIL_ON_VULNS=0
DRY_RUN=0
SKIP_SCAN=0
WORK_DIR=""
# Trivy runs natively here against the OCI archive. Pinned release + the
# SHA-256 of each platform's tarball from trivy_<version>_checksums.txt.
# Old releases get removed from GitHub: if the download 404s, pin a newer one.
TRIVY_VERSION="0.76.0"
trivy_sha256() {
    case "$1" in
        Linux-64bit)  echo e24b1c51293c1b15e4ba8d45bbc7891ba053f90278ec2698f3562c993e145fe7 ;;
        Linux-ARM64)  echo aab21e677a7b7071fc79f1711480840754c18a1b9d9cefa7ccd06af63a0e8f4c ;;
        macOS-64bit)  echo 89563d4d495cf4ef06a0d1950f8710b124e9f7bd2615ec6c47b03673f4ad45a2 ;;
        macOS-ARM64)  echo e7ec0d21fe842553f59af99aba2efbcc822369fbaed27019c575408b6d135fce ;;
        *) return 1 ;;
    esac
}

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

  --repo REPO           Docker Hub repo to push to (default: ${IMAGE_REPO})
  --tag TAG             Image tag (default: ${IMAGE_TAG})
  --jobs N              Parallel compile jobs (default: ${JOBS}; each HIP unit
                        can take ~2 GB of memory)
  --builder NAME        Existing buildx builder to use (docker-container,
                        kubernetes or remote driver; the plain docker driver
                        can't export OCI archives). Default: a docker-container
                        builder in the local engine, created for this run
  --kube-context CTX    Build on a BuildKit pod in this cluster instead (e.g.
                        ryzen); it needs an amd64 node with ~50 GB free image
                        storage
  --keep-builder        Leave the builder this script created (and its cache,
                        ~35 GB) in place afterwards
  --work-dir DIR        Where to fetch radiance and write the archive
                        (default: a new temp dir)
  --severity LIST       Trivy severities to report (default: ${SEVERITY})
  --fail-on-vulns       Don't push if Trivy finds any (default: report only)
  --dry-run             Build, check and scan, but don't push
  --skip-scan           Skip the Trivy scan
  -h, --help            Show this help

Requires the docker CLI with buildx, git, curl, python3, and Docker Hub
credentials for the repo ('docker login'); with --kube-context also kubectl
with access to the cluster. The BuildKit pod is privileged; it runs in
namespace ${BUILDER_NS} and is removed at the end unless --keep-builder.

Trivy is report-only by default: the base is upstream's image, whose
findings this layer can't fix.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --repo) IMAGE_REPO="$2"; shift 2 ;;
        --tag) IMAGE_TAG="$2"; shift 2 ;;
        --jobs) JOBS="$2"; shift 2 ;;
        --builder) BUILDER="$2"; shift 2 ;;
        --kube-context) KUBE_CONTEXT="$2"; shift 2 ;;
        --keep-builder) KEEP_BUILDER=1; shift ;;
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --severity) SEVERITY="$2"; shift 2 ;;
        --fail-on-vulns) FAIL_ON_VULNS=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --skip-scan) SKIP_SCAN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

for tool in docker git curl python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool not found in PATH" >&2; exit 1; }
done
docker buildx version >/dev/null 2>&1 || { echo "error: docker buildx not available" >&2; exit 1; }

if [ -z "$WORK_DIR" ]; then
    WORK_DIR="$(mktemp -d)"
fi
mkdir -p "$WORK_DIR"
SRC_DIR="${WORK_DIR}/radiance-src"
ARCHIVE="${WORK_DIR}/image.oci.tar"
FULL_TAG="${IMAGE_REPO}:${IMAGE_TAG}"

# ---------------------------------------------------------------- builder
cleanup() {
    if [ "$KEEP_BUILDER" -eq 0 ]; then
        echo "==> Removing builder ${BUILDER_NAME} and its cache"
        docker buildx rm "$BUILDER_NAME" >/dev/null 2>&1 || true
    fi
}
if [ -n "$KUBE_CONTEXT" ]; then
    command -v kubectl >/dev/null 2>&1 || { echo "error: kubectl not found in PATH" >&2; exit 1; }
    BUILDER="$BUILDER_NAME"
    # A kubeconfig holding only the target context, so the builder can't
    # follow kubectl's current context to another cluster.
    MIN_KUBECONFIG="${WORK_DIR}/kubeconfig"
    ( umask 077; kubectl config view --minify --flatten --context "$KUBE_CONTEXT" > "$MIN_KUBECONFIG" )
    export KUBECONFIG="$MIN_KUBECONFIG"
    trap cleanup EXIT

    kubectl get namespace "$BUILDER_NS" >/dev/null 2>&1 || kubectl create namespace "$BUILDER_NS"
    if ! docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
        echo "==> Creating BuildKit builder ${BUILDER_NAME} in ${KUBE_CONTEXT}/${BUILDER_NS}"
        docker buildx create --name "$BUILDER_NAME" --driver kubernetes --platform "$PLATFORM" \
            --driver-opt "namespace=${BUILDER_NS},nodeselector=kubernetes.io/arch=amd64,requests.cpu=4,requests.memory=8Gi,limits.memory=64Gi,timeout=300s"
    fi
elif [ -z "$BUILDER" ]; then
    BUILDER="$BUILDER_NAME"
    trap cleanup EXIT
    if ! docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
        echo "==> Creating BuildKit builder ${BUILDER_NAME} in the local engine"
        docker buildx create --name "$BUILDER_NAME" --driver docker-container \
            --platform "$PLATFORM" "$(docker context show)"
    fi
fi
docker buildx inspect --bootstrap "$BUILDER" >/dev/null
echo "==> Using builder ${BUILDER}"

# ---------------------------------------------------------------- source
echo "==> Fetching ${RADIANCE_URL} @ ${RADIANCE_COMMIT} -> ${SRC_DIR}"
rm -rf "$SRC_DIR"
git init -q "$SRC_DIR"
git -C "$SRC_DIR" fetch -q --depth 1 "$RADIANCE_URL" "$RADIANCE_COMMIT"
git -C "$SRC_DIR" checkout -q FETCH_HEAD

for patch in "${CONTEXT_DIR}"/patches/*.patch; do
    echo "==> Applying $(basename "$patch")"
    git -C "$SRC_DIR" apply --whitespace=nowarn "$patch"
done

# ---------------------------------------------------------------- build
BUILD_ARGS=(--builder "$BUILDER" --platform "$PLATFORM"
    --provenance=false --sbom=false
    --build-arg "BASE_IMAGE=${BASE_IMAGE}"
    --build-arg "JOBS=${JOBS}"
    --build-arg "SOURCE_DATE_EPOCH=${RADIANCE_EPOCH}"
    --label "org.opencontainers.image.source=https://github.com/aatind/container-images"
    --label "org.opencontainers.image.revision=${RADIANCE_COMMIT}"
    --label "org.opencontainers.image.version=${IMAGE_TAG}"
    -f "${CONTEXT_DIR}/Dockerfile")

echo "==> Building ${FULL_TAG} (${PLATFORM}, ${JOBS} jobs) -> ${ARCHIVE}"
docker buildx build "${BUILD_ARGS[@]}" \
    --output "type=oci,dest=${ARCHIVE},name=${FULL_TAG}" \
    "$SRC_DIR"
SCANNED_DIGEST="$(python3 -c 'import json,sys,tarfile
t=tarfile.open(sys.argv[1]); print(json.load(t.extractfile("index.json"))["manifests"][0]["digest"])' "$ARCHIVE")"
echo "==> Built ${SCANNED_DIGEST}"

# ---------------------------------------------------------------- checks
echo "==> Checking libhalo.so in the image carries a gfx1100 code object"
python3 - "$ARCHIVE" <<'EOF'
import gzip, io, json, sys, tarfile
oci = tarfile.open(sys.argv[1])
def blob(d): return oci.extractfile("blobs/" + d.replace(":", "/")).read()
m = json.load(oci.extractfile("index.json"))["manifests"][0]
m = json.loads(blob(m["digest"]))
want = "opt/radiance/share/radiance/kernels/libhalo.so"
for layer in reversed(m["layers"]):
    data = blob(layer["digest"])
    if data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    lt = tarfile.open(fileobj=io.BytesIO(data))
    try:
        so = lt.extractfile(lt.getmember(want)).read()
    except KeyError:
        continue
    if b"amdgcn-amd-amdhsa--gfx1100" not in so:
        sys.exit("error: libhalo.so has no gfx1100 code object")
    print(f"    libhalo.so: {len(so) >> 20} MiB, gfx1100 code object present")
    break
else:
    sys.exit("error: libhalo.so not found in the image")
EOF

if [ "$SKIP_SCAN" -eq 1 ]; then
    echo "==> Skipping Trivy scan (--skip-scan)"
else
    case "$(uname -s)-$(uname -m)" in
        Darwin-arm64)  TRIVY_PLATFORM=macOS-ARM64 ;;
        Darwin-x86_64) TRIVY_PLATFORM=macOS-64bit ;;
        Linux-x86_64)  TRIVY_PLATFORM=Linux-64bit ;;
        Linux-aarch64) TRIVY_PLATFORM=Linux-ARM64 ;;
        *) echo "error: no pinned Trivy for $(uname -s)-$(uname -m)" >&2; exit 1 ;;
    esac
    TRIVY_DIR="${WORK_DIR}/trivy-${TRIVY_VERSION}-${TRIVY_PLATFORM}"
    if [ ! -x "${TRIVY_DIR}/trivy" ]; then
        echo "==> Fetching Trivy ${TRIVY_VERSION} (${TRIVY_PLATFORM})"
        mkdir -p "$TRIVY_DIR"
        tarball="${TRIVY_DIR}/trivy.tar.gz"
        curl -fsSL -o "$tarball" \
            "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_${TRIVY_PLATFORM}.tar.gz"
        actual="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tarball")"
        [ "$actual" = "$(trivy_sha256 "$TRIVY_PLATFORM")" ] || {
            echo "error: Trivy download doesn't match its pinned SHA-256" >&2; exit 1;
        }
        tar -xzf "$tarball" -C "$TRIVY_DIR" trivy
        rm "$tarball"
    fi

    echo "==> Scanning ${FULL_TAG} with Trivy (severity: ${SEVERITY})"
    # Trivy reads an OCI image as a layout directory, not as its tar
    LAYOUT_DIR="${WORK_DIR}/image.oci"
    rm -rf "$LAYOUT_DIR"; mkdir -p "$LAYOUT_DIR"
    tar -xf "$ARCHIVE" -C "$LAYOUT_DIR"
    TRIVY_ARGS=(image --input "$LAYOUT_DIR" --skip-version-check --cache-dir "${WORK_DIR}/trivy-cache"
        --scanners vuln --severity "${SEVERITY}" --ignore-unfixed --no-progress
        --timeout 60m --exit-code "$FAIL_ON_VULNS")
    if [ -f "${CONTEXT_DIR}/.trivyignore" ]; then
        TRIVY_ARGS+=(--ignorefile "${CONTEXT_DIR}/.trivyignore")
    fi
    if ! "${TRIVY_DIR}/trivy" "${TRIVY_ARGS[@]}"; then
        if [ "$FAIL_ON_VULNS" -eq 1 ]; then
            echo "==> Trivy found ${SEVERITY} vulnerabilities or failed to scan. Not pushing ${FULL_TAG}." >&2
        else
            echo "==> Trivy failed to scan (see above). Not pushing ${FULL_TAG}." >&2
        fi
        exit 1
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "==> --dry-run set, not pushing (archive: ${ARCHIVE})"
    exit 0
fi

# ---------------------------------------------------------------- push
echo "==> Pushing ${FULL_TAG}"
METADATA="${WORK_DIR}/push-metadata.json"
docker buildx build "${BUILD_ARGS[@]}" \
    --output "type=registry,name=${FULL_TAG}" \
    --metadata-file "$METADATA" \
    "$SRC_DIR"
PUSHED_DIGEST="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["containerimage.digest"])' "$METADATA")"
if [ "$PUSHED_DIGEST" != "$SCANNED_DIGEST" ]; then
    echo "error: pushed ${PUSHED_DIGEST}, but scanned ${SCANNED_DIGEST}; the build isn't reproducible" >&2
    exit 1
fi
echo "==> Pushed ${IMAGE_REPO}@${PUSHED_DIGEST}"
