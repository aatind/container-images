# radiance-gfx1100

[radiance](https://codeberg.org/StillDeadcode/radiance) 2.2.0 with its libhalo
kernel library rebuilt for the AMD Radeon RX 7900 XTX (gfx1100). Used by
`llms/qwen3_8` (Qwen3.8-27B IQ4R-L-V4) in
[k8s-local-ai](https://github.com/aatind/k8s-local-ai) on the ryzen node.

Published on Docker Hub as
[`aatind/radiance:2.2.0-gfx1100`](https://hub.docker.com/r/aatind/radiance).
linux/amd64 only.

## Why

The stock `stilldeadcode/radiance:2.2.0` loads its RDNA3 library, libr3d, on a
7900 XTX, and libr3d can't serve Qwen3.x-27B. It has no `i8a8h` GEMMs (the
IQR-V4 trunk), no head_dim-256 paged attention and no i8 KV cache. Startup
stops with:

```
E qwen35_w8a8: rad_arch_declare returned invalid argument
E   gemm_nt_q N=16384 K=5120 group=128 dtype=i8a8h ... no kernel in the loaded libraries
```

libhalo, radiance's Strix Halo (gfx1151) library, has all three. gfx1151 and
gfx1100 share the wave32 ISA and the WMMA fragment layout, and libhalo already
avoids the instructions gfx1151 lacks (fp8 conversion, bf16 pack,
`global_load_tr`), which gfx1100 lacks too. Upstream still builds libhalo for
gfx1151 only, and the library declines any other card.

## What it is

1. **radiance at a pinned commit** (`RADIANCE_COMMIT` in
   `scripts/build-and-push.sh`, tag v2.2.0) with
   [`patches/0001-libhalo-build-and-load-on-gfx1100.patch`](patches/0001-libhalo-build-and-load-on-gfx1100.patch):
   - libhalo's CMake target filter admits `gfx1100` as well as `gfx1151`
   - its KFD check (`rad_plugin_open`) accepts `gfx_target_version` 110000
   - `halo_hc_bf16.hip` decodes E4M3 through the guarded
     `halo_fp8::e4m3_pk` instead of calling `__builtin_amdgcn_cvt_pk_f32_fp8`
     unguarded
2. **This directory's `Dockerfile`**: compiles only the `libhalo` target, for
   gfx1100, in `rocm/dev-ubuntu-24.04:10.1.0-full` (upstream's v2.2.0
   toolchain), and copies `libhalo.so` over the one in
   `stilldeadcode/radiance:2.2.0`. Nothing else in the image changes.

On a gfx1100 the loader takes libhalo ahead of libr3d (file-name order), so
libhalo's rows serve and libr3d fills the rest.

**Caveat:** libhalo's priorities, tile sizes and tunables were measured on a
40-CU APU with LPDDR5X, not on a 96-CU discrete card. It should be correct,
but it isn't tuned for this card.

## Build, scan, and publish

The usual way is on the ryzen cluster: a BuildKit pod on its amd64 node
(buildx's kubernetes driver, privileged, in namespace `buildkit`) builds
natively next to the ~25 GB ROCm dev image. Only the finished image comes back,
as a ~0.5 GB OCI archive in the work dir. No local Docker engine is needed.

```sh
docker login    # one-time, needs push access to aatind/radiance
scripts/build-and-push.sh --kube-context ryzen --jobs 16 --dry-run --keep-builder
scripts/build-and-push.sh --kube-context ryzen --jobs 16   # reuses the cache, removes the pod
```

Each run builds into an OCI archive, checks that its `libhalo.so` carries a
gfx1100 code object, and scans it. A push run then rebuilds from the
builder's cache with a fixed `SOURCE_DATE_EPOCH` and fails if the pushed
digest isn't the one it scanned. The script uses a kubeconfig holding only
`--kube-context`, whatever kubectl's current context is.

Without `--kube-context` it builds in the local Docker engine instead, on a
docker-container builder it creates and removes. On an Apple Silicon Mac
that's amd64 under emulation and needs ~40 GB of free Docker disk, so the
cluster is the better place.

Trivy reports but doesn't block (`--fail-on-vulns` to block), as for
`qwen3-8-flash-next-ultrafast`: the base is upstream's image. In practice it
finds nothing it can scan ("Supported files for scanner(s) not found"):
upstream's runtime image is `FROM scratch` with no package database, and its
binaries are C++. The Docker Hub
repo must stay public, because the cluster pulls it without credentials.

## Bumping radiance

1. Set `RADIANCE_VERSION` and `RADIANCE_COMMIT` (the tag's commit) in
   `scripts/build-and-push.sh`. Check that `ROCM_VERSION` in the `Dockerfile`
   matches upstream's `Dockerfile` at that tag.
2. Rebase the patch (`git apply --3way`, then `git diff > patches/...`). Drop
   it if upstream libhalo or libr3d now serves gfx1100 by itself.
3. Build and push, then update the image tag in k8s-local-ai's
   `llms/qwen3_8/deployment.yaml`.

Renovate is turned off for this directory: everything is pinned by the
radiance commit.
