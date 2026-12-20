#!/bin/bash
# Serve NemoChonk Nano on one DGX Spark: OpenAI API on :$PORT (model id
# nemochonk-nano). This is the tonyd2wild recipe's scripts/start.sh variant
# switch plus its scripts/serve.sh invocation, merged and exec'd directly.
#
# Mount the checkpoint at $MODEL_DIR (read-only):
#   hf download mistralai/NemoChonk-Nano-95B-A7B-Preview --local-dir ...
#
# Default: VARIANT=E32 (INT4-g32 + selective MXFP8; fastest; quality
# trade-off vs stock — see README). Variants (identical to the recipe):
#   VARIANT=E32 (default) : INT4-g32 + selective MXFP8 retention
#   VARIANT=E             : INT4-g16 + selective MXFP8 retention (lower KL)
#   VARIANT=B             : 8-bit MXFP8 GDP + latent + lm_head on b12x
#   VARIANT=A             : 8-bit MXFP8 GDP + latent on b12x, lm_head BF16
#   VARIANT=S2            : stock weights, MXFP8 trunk moved to b12x
#   VARIANT=stock         : stock weights & stock kernels (rollback)
#   VARIANT=C|C_MX8HEAD|D|D16 : optional NVFP4 / full INT4 ablations
# Env overrides: PORT=8000 MODEL_DIR=/model MAXLEN=1048576 MAXSEQS=16
#                MAXBATCHED=8192 GMU=0.75 MTP=1 MTP_TOKENS=3
# Extra args go to `vllm serve`.
set -euo pipefail

VARIANT=${VARIANT:-E32}
BASE_DISABLED="FlashInferCutedslMxfp8LinearKernel,FlashInferCutlassMxfp8LinearKernel,MarlinMxfp8LinearKernel,B12xNvFp4W4A16LinearKernel,FlashInferCuteDslNvFp4W4A16LinearKernel,MarlinNvFp4LinearKernel,MarlinLinearKernel,ConchLinearKernel,CutlassW4A8LinearKernel,MacheteLinearKernel"

case "$VARIANT" in
  E32)
    export VLLM_ML5_ONLINE_INT4=1 VLLM_ML5_INT4_LM_HEAD=1 VLLM_ML5_INT4_GROUP_SIZE=32
    export VLLM_ML5_KEEP_ATTN=1 VLLM_ML5_KEEP_LATENT=1
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED,B12xMxfp8LinearKernel,EmulationMxfp8LinearKernel"
    ;;
  E)
    export VLLM_ML5_ONLINE_INT4=1 VLLM_ML5_INT4_LM_HEAD=1 VLLM_ML5_INT4_GROUP_SIZE=16
    export VLLM_ML5_KEEP_ATTN=1 VLLM_ML5_KEEP_LATENT=1
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED,B12xMxfp8LinearKernel,EmulationMxfp8LinearKernel"
    ;;
  D)
    export VLLM_ML5_ONLINE_INT4=1 VLLM_ML5_INT4_LM_HEAD=1 VLLM_ML5_INT4_GROUP_SIZE=32
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  D16)
    export VLLM_ML5_ONLINE_INT4=1 VLLM_ML5_INT4_LM_HEAD=1 VLLM_ML5_INT4_GROUP_SIZE=16
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  C)
    export VLLM_ML5_ONLINE_NVFP4=1 VLLM_ML5_NVFP4_LM_HEAD=1
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  C_MX8HEAD)
    export VLLM_ML5_ONLINE_NVFP4=1 VLLM_ML5_MXFP8_LM_HEAD=1
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  B)
    export VLLM_ML5_ONLINE_MXFP8=1 VLLM_ML5_MXFP8_LM_HEAD=1
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  A)
    export VLLM_ML5_ONLINE_MXFP8=1
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  S2)
    export VLLM_DISABLED_KERNELS="$BASE_DISABLED"
    ;;
  stock)
    unset VLLM_ML5_ONLINE_MXFP8 VLLM_ML5_MXFP8_LM_HEAD VLLM_ML5_ONLINE_NVFP4 VLLM_ML5_NVFP4_LM_HEAD \
          VLLM_ML5_ONLINE_INT4 VLLM_ML5_INT4_LM_HEAD VLLM_ML5_INT4_GROUP_SIZE VLLM_ML5_INT4_MSE_CLIP \
          VLLM_ML5_NVFP4_KEEP_ATTN VLLM_ML5_NVFP4_KEEP_LATENT VLLM_ML5_KEEP_ATTN VLLM_ML5_KEEP_LATENT \
          VLLM_ML5_FAST_MOE_ACT VLLM_DISABLED_KERNELS
    ;;
  *)
    echo "Unknown VARIANT=$VARIANT (expected E32, E, B, A, S2, stock, C, C_MX8HEAD, D, D16)"; exit 1
    ;;
esac
echo "variant $VARIANT"

SPEC_ARGS=()
if [ "${MTP:-1}" = "1" ]; then
  SPEC_ARGS=(--speculative-config "{\"method\": \"mtp\", \"num_speculative_tokens\": ${MTP_TOKENS:-3}}")
fi

mkdir -p /cache
exec /opt/nemochonk/venv/bin/vllm serve "${MODEL_DIR:-/model}" \
  --served-model-name nemochonk-nano \
  --host 0.0.0.0 --port "${PORT:-8000}" \
  --tokenizer-mode mistral --config-format mistral --load-format mistral \
  --reasoning-parser mistral --tool-call-parser mistral --enable-auto-tool-choice \
  --mm-encoder-attn-backend TORCH_SDPA \
  --max-model-len "${MAXLEN:-1048576}" \
  --max-num-seqs "${MAXSEQS:-16}" \
  --max-num-batched-tokens "${MAXBATCHED:-8192}" \
  --gpu-memory-utilization "${GMU:-0.75}" \
  "${SPEC_ARGS[@]}" \
  "$@"
