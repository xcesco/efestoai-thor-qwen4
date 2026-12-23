#!/usr/bin/env bash
# Container entrypoint for the efestoai-thor-qwen4 runtime image.
# Builds the engine command line from environment variables.
set -euo pipefail

BIN=/opt/pico/bin/pico-qwen4
MODEL_DIR="${PICO_MODEL_DIR:-/models/Qwen4-35B-A3B-NVFP4}"
DFLASH2_DIR="${PICO_DFLASH2_DIR:-}"
MAX_SLOTS="${PICO_MAX_SLOTS:-4}"
MAX_CONTEXT="${PICO_MAX_CONTEXT:-262144}"
DENSE_DTYPE="${PICO_DENSE_DTYPE:-fp8}"
KV_DTYPE="${PICO_KV_DTYPE:-fp8}"
HOST="${PICO_HOST:-0.0.0.0}"
PORT="${PICO_PORT:-8000}"
ALIAS="${PICO_ALIAS:-qwen4-35b-a3b}"
WEB_DIR="${PICO_WEB_DIR:-/opt/pico/web}"
API_KEY="${PICO_API_KEY:-}"
KV_RAM_CACHE_GB="${PICO_KV_RAM_CACHE_GB:-0}"
EXTRA_ARGS="${PICO_EXTRA_ARGS:-}"
# Optional abliteration LoRA adapter dir (upstream --lora). Empty = standard profile.
LORA_DIR="${PICO_LORA_DIR:-}"

if [ ! -d "$MODEL_DIR" ]; then
    echo "[pico-entrypoint] ERROR: model directory not found: $MODEL_DIR" >&2
    exit 1
fi

OPT_ARGS=()
if [ -n "$DFLASH2_DIR" ] && [ -d "$DFLASH2_DIR" ]; then
    OPT_ARGS+=(--dflash2 "$DFLASH2_DIR")
fi
if [ -n "$API_KEY" ]; then
    OPT_ARGS+=(--api-key "$API_KEY")
fi
if [ -n "$LORA_DIR" ]; then
    if [ ! -d "$LORA_DIR" ]; then
        echo "[pico-entrypoint] ERROR: PICO_LORA_DIR not found: $LORA_DIR" >&2
        exit 1
    fi
    OPT_ARGS+=(--lora "$LORA_DIR")
fi
if [ "$KV_RAM_CACHE_GB" != "0" ] && [ "$KV_RAM_CACHE_GB" != "0.0" ]; then
    OPT_ARGS+=(--kv-ram-cache-gb "$KV_RAM_CACHE_GB")
fi

echo "[pico-entrypoint] starting pico-qwen4: model=$MODEL_DIR dflash2=${DFLASH2_DIR:-none} lora=${LORA_DIR:-none} slots=$MAX_SLOTS ctx=$MAX_CONTEXT port=$PORT"

exec "$BIN" \
    --model "$MODEL_DIR" \
    ${OPT_ARGS[@]+"${OPT_ARGS[@]}"} \
    --dense-dtype "$DENSE_DTYPE" \
    --kv-dtype "$KV_DTYPE" \
    --max-slots "$MAX_SLOTS" \
    --max-context "$MAX_CONTEXT" \
    --serve-http \
    --host "$HOST" \
    --port "$PORT" \
    --alias "$ALIAS" \
    --web-dir "$WEB_DIR" \
    $EXTRA_ARGS