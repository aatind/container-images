# nemochonk-nano-spark

vLLM for **Mistral 5 Nano / NemoChonk 95B-A7B Preview** on one NVIDIA DGX
Spark (GB10, sm_121), built from the
[tonyd2wild DGX Spark recipe](https://github.com/tonyd2wild/Mistral5-NemoChonk-Nano-DGX-Spark)
(Apache-2.0). Published on Docker Hub as
[`aatind/nemochonk-nano-spark`](https://hub.docker.com/r/aatind/nemochonk-nano-spark).
arm64 only.

The recipe is script-based (a long-lived container plus an install into a
bind-mounted venv); this directory bakes that install into a single image.
The serving path stays the recipe's measured one. The model itself is under
the [Mistral 5 Ecosystem Open-Weight License](MODEL_LICENSE.md in the image).

## What it is

1. **Base:** the recipe's pinned
   `vllm/vllm-omni:nightly-f6e00877...` (by digest): Python 3.12, torch
   `2.14.0+cu132`, flashinfer `0.7.6.post1` with the sm121a JIT cache,
   humming-kernels, nvidia-cutlass-dsl.
2. **Engine:** Mistral's
   [NemoChonk vLLM fork](https://github.com/mistral/Mistral5-NemoChonk-Preview)
   at its pinned commit + the recipe's `patches/all_patches.diff` (SM121
   dispatch + opt-in online-quantization switches), editable on the
   precompiled aarch64 cu132 wheels pinned by the model card — the fork
   checkout with patches applied is the build context, exactly like the
   recipe's `install.sh`.
3. **`entrypoint.sh`:** the recipe's `scripts/start.sh` variant switch and
   `scripts/serve.sh` invocation, exec'd directly. Defaults match the
   recipe: `VARIANT=E32`, MTP 3, 1,048,576-token context, port 8000.

The weights are **not** in the image (63.3 GB). Download
[`mistralai/NemoChonk-Nano-95B-A7B-Preview`](https://huggingface.co/mistralai/NemoChonk-Nano-95B-A7B-Preview)
on the host and mount it read-only at `/model`.

## Run (on a DGX Spark)

```sh
hf download mistralai/NemoChonk-Nano-95B-A7B-Preview --local-dir ~/models/NemoChonk-Nano-95B-A7B-Preview
docker run -d --gpus all --ipc=host -p 8000:8000 \
  -v ~/models/NemoChonk-Nano-95B-A7B-Preview:/model:ro \
  -v ~/nemochonk-cache:/cache \
  aatind/nemochonk-nano-spark:TAG
```

Model id on the OpenAI API: `nemochonk-nano`. One env var switches
variants, same table as the recipe:

| `VARIANT` | What | Recipe's measured decode, 1 user |
|---|---|---|
| `E32` (default) | INT4-g32 + selective MXFP8 retention | 71.5 tok/s |
| `E` | same, INT4 group size 16 (lower KL) | 68.1 tok/s |
| `B` | 8-bit MXFP8 GDP + latent + lm_head | 52.0 tok/s |
| `stock` | stock weights & kernels (rollback) | 29.3 tok/s |

(`C`, `C_MX8HEAD`, `D`, `D16`, `A`, `S2` also accepted.) The research note
behind this packaging recommends starting at `stock` or `B` if fidelity
matters: `E32` is an online-INT4 quality trade-off (~0.945 top-1 agreement
vs stock). Tunables: `PORT`, `MODEL_DIR`, `MAXLEN`, `MAXSEQS`, `MAXBATCHED`,
`GMU`, `MTP`, `MTP_TOKENS`, plus the `VLLM_ML5_*` knobs the variant sets.

## Build, scan, and publish

The base is a ~23 GB (compressed) CUDA image: build it **on a DGX Spark**
(the cebra-ai `gx10-*` nodes, via a privileged buildah pod — they run
containerd, not Docker) or any arm64 machine with ~60 GB free disk and
Docker. The build needs no GPU; the precompiled path never compiles CUDA.

```sh
# one-off build pod on a Spark node
kubectl -n default apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: nemochonk-build
spec:
  nodeSelector: {kubernetes.io/hostname: gx10-c666}
  tolerations:
    - {key: nvidia.com/gpu, operator: Exists, effect: NoSchedule}
  hostNetwork: true
  dnsPolicy: Default
  containers:
    - name: build
      image: quay.io/buildah/stable:latest
      command: ["sleep", "infinity"]
      securityContext: {privileged: true, seccompProfile: {type: Unconfined}}
      volumeMounts:
        - {name: store, mountPath: /var/lib/containers}
        - {name: work, mountPath: /work}
  volumes:
    - {name: store, emptyDir: {}}
    - {name: work, emptyDir: {}}
EOF

# put this directory into the pod, then build+scan+push inside it
kubectl -n default cp . nemochonk-build:/work/nemochonk-nano-spark
kubectl -n default exec nemochonk-build -- \
  bash -c 'dnf install -y trivy || (curl -sL https://github.com/aquasecurity/trivy/releases/latest/download/trivy_*_Linux-arm64.tar.gz | tar xz -C /usr/local/bin trivy)'
kubectl -n default exec nemochonk-build -- \
  env BUILD_TOOL=buildah DOCKERHUB_USERNAME=aatind DOCKERHUB_TOKEN=... \
  bash /work/nemochonk-nano-spark/scripts/build-and-push.sh
kubectl -n default delete pod nemochonk-build
```

Pass the Docker Hub PAT only as `DOCKERHUB_TOKEN` in the pod's
environment (never in the pod spec or a committed file). On a Docker
machine, just `docker login` and run `scripts/build-and-push.sh --dry-run`,
then `scripts/build-and-push.sh`. Like the other vLLM image here, Trivy
reports but does not block (`--fail-on-vulns` to block): the CUDA/PyTorch/
vLLM base's findings can't be fixed in this layer without changing what the
recipe measured. Not a CI image (multi-GB, like
`qwen3-8-flash-next-ultrafast`).

Tag format: `<fork-sha>-<recipe-sha>`. The image repo must stay public if
the Sparks pull without credentials.

## Bumping pins

`scripts/build-and-push.sh` holds everything: `RECIPE_COMMIT` (tonyd2wild
recipe — a new commit can change patches *and* launch flags), `FORK_COMMIT`
(Mistral fork the patches apply against), and `BASE_IMAGE` (the vllm-omni
nightly digest). Verify the patches still apply with
`--dry-run --skip-scan` first. Renovate is off for this directory.

## Provenance caveat

All tok/s and quality numbers are the recipe author's self-reports on their
own Spark, not reproduced here. See the
[research note](https://gist.github.com/stelterlab/5bd173548b57a60b5eee1ff1c4ae4b72)
for the engine landscape this packaging chose from (Dec 2026).
