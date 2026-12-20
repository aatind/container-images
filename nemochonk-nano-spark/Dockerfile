# NemoChonk Nano (Mistral 5 Nano, 95B-A7B Preview) on one DGX Spark (GB10,
# sm_121), packaged from the tonyd2wild community recipe.
#
# The recipe installs the engine at runtime (venv + editable fork inside a
# long-lived container); this image bakes that exact install in, so the
# serving path stays the recipe's measured one:
#   - base: the recipe's pinned vllm-omni nightly (torch 2.14.0+cu132,
#     flashinfer 0.7.6.post1 with the sm121a JIT cache, humming-kernels)
#   - Mistral's NemoChonk vLLM fork at the patched commit (SM121 dispatch +
#     opt-in online-quantization switches; see scripts/build-and-push.sh),
#     editable on the precompiled aarch64 cu132 kernels (no CUDA compile)
#   - entrypoint.sh: the recipe's scripts/start.sh variant switch + the
#     recipe's scripts/serve.sh vllm invocation, exec'd directly (no
#     docker-inside-docker)
#
# Build context: assembled by scripts/build-and-push.sh (patched fork
# checkout + recipe licenses + entrypoint.sh). Don't build this file alone.
# The weights are NOT in the image: mount the checkpoint at /model.
# Apache-2.0 (recipe); the model itself is under the Mistral 5 Ecosystem
# Open-Weight License. LICENSE/NOTICE/MODEL_LICENSE.md kept in /opt/nemochonk.
ARG BASE=docker.io/vllm/vllm-omni@sha256:83ed4af2c538c67cb594874f64ab6eec0dcdde577f084cc99193a55d3d2c8c71
FROM ${BASE}

# vllm's editable-install machinery (setuptools-scm metadata) wants a git repo
COPY src/ /opt/nemochonk/src/
COPY recipe/LICENSE recipe/NOTICE recipe/MODEL_LICENSE.md /opt/nemochonk/
COPY recipe/scripts/constraints.txt /opt/nemochonk/constraints.txt
COPY entrypoint.sh /opt/nemochonk/entrypoint.sh

# The recipe's install.sh steps 3+4, as one image layer: a venv that reuses
# the image's torch/flashinfer/humming/cutlass-dsl (constraints pin those
# versions so pip leaves them alone), plus the fork editable on the
# precompiled wheels pinned by the model card.
ARG PRECOMPILED_COMMIT=5443de9e975463966b139b7d0432f074b3f0cfc2
RUN git config --global --add safe.directory /opt/nemochonk/src \
 && if command -v uv >/dev/null; then \
      uv venv --seed --system-site-packages --python /usr/bin/python3 /opt/nemochonk/venv; \
    else \
      /usr/bin/python3 -m venv --system-site-packages /opt/nemochonk/venv; \
    fi \
 && /opt/nemochonk/venv/bin/pip install --no-cache-dir \
      "setuptools>=78.1.1,<81.0.0" "setuptools-rust>=1.9.0,<1.14" "setuptools-scm>=8" \
 && VLLM_USE_PRECOMPILED=1 \
    VLLM_PRECOMPILED_WHEEL_COMMIT="${PRECOMPILED_COMMIT}" \
    VLLM_MAIN_CUDA_VERSION=13.2 \
    /opt/nemochonk/venv/bin/pip install --no-cache-dir -e /opt/nemochonk/src \
      --no-build-isolation -c /opt/nemochonk/constraints.txt \
 && chmod +x /opt/nemochonk/entrypoint.sh \
 && rm -rf /root/.cache/pip

# The recipe's serve.sh env: the editable finder loses to the image's own
# vllm without PYTHONPATH, and the vllm-omni/lmcache plugins must stay off.
ENV PYTHONPATH=/opt/nemochonk/src \
    VLLM_PLUGINS="" \
    HF_HOME=/cache/hfcache \
    TRITON_CACHE_DIR=/cache/triton \
    VLLM_CACHE_ROOT=/cache/vllm \
    FLASHINFER_WORKSPACE_BASE=/cache/flashinfer \
    TORCHINDUCTOR_CACHE_DIR=/cache/inductor \
    CUDA_CACHE_PATH=/cache/nv

EXPOSE 8000
LABEL org.opencontainers.image.source=https://github.com/aatind/container-images

ENTRYPOINT ["/opt/nemochonk/entrypoint.sh"]
