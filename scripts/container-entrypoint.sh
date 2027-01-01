#!/usr/bin/env bash
# Container entrypoint for the efestoai-agx-thor-qwen4 runtime image.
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
# v0.13/v0.14 abliteration: LoRA-free rank-2 orthogonal subspace file
# (upstream --subspace). Precedence mirrors upstream serve-qwen4.sh:
#   1. PICO_QWEN4_SUBSPACE / PICO_SUBSPACE: explicit path, or "off"/"none"
#      to force-disable (wins over auto-detection);
#   2. auto-detect $MODEL_DIR/abliteration_edit.safetensors (the 421 KiB
#      release asset, installed by the T02 installer).
# Legacy PICO_LORA_DIR (v0.12 --lora) is RETIRED by the v0.14 engine: kept
# for rollback ergonomics — warned and ignored (the subspace supersedes it).
SUBSPACE="${PICO_QWEN4_SUBSPACE:-${PICO_SUBSPACE:-}}"
SUBSPACE_ALPHA="${PICO_QWEN4_SUBSPACE_ALPHA:-${PICO_SUBSPACE_ALPHA:-}}"
LORA_DIR="${PICO_LORA_DIR:-}"
# v0.14 gateway: API key file (0600, 250 ms mtime hot-reload, atomic rename)
# and explicit CORS origin. The engine reads both env vars natively too, but
# mapping them here keeps the contract in the entrypoint (compose does not
# need to declare them).
API_KEY_FILE="${PICO_API_KEY_FILE:-}"
CORS_ORIGIN="${PICO_CORS_ORIGIN:-}"

if [ ! -d "$MODEL_DIR" ]; then
    echo "[pico-entrypoint] ERROR: model directory not found: $MODEL_DIR" >&2
    exit 1
fi

OPT_ARGS=()
if [ -n "$DFLASH2_DIR" ] && [ -d "$DFLASH2_DIR" ]; then
    OPT_ARGS+=(--dflash2 "$DFLASH2_DIR")
fi
# T07: the API key is NOT passed as --api-key on purpose. The engine falls
# back to the PICO_API_KEY environment variable when --api-key is absent
# (upstream src/main.cu: getenv("PICO_API_KEY")), and compose already puts
# it in the container env — this keeps the secret out of PID1's argv
# (ps / docker top / /proc/1/cmdline). Empty key = auth disabled (engine
# check_auth allows every request); warn when the service is exposed on a
# non-loopback bind without a key.
if [ -z "$API_KEY" ] && [ -z "$API_KEY_FILE" ] && [ "$HOST" != "127.0.0.1" ]; then
    echo "[pico-entrypoint] WARNING: no PICO_API_KEY set and host bind is $HOST — API exposed WITHOUT auth (default posture: localhost-only bind or explicit PICO_API_KEY in .env)" >&2
fi
# v0.14 API key file: preferred over the env key (upstream src/main.cu —
# invalid file = FATAL; hot-reloaded without restart and without KV-cache
# loss). Passed as a flag to keep the whole contract in this entrypoint.
if [ -n "$API_KEY_FILE" ]; then
    OPT_ARGS+=(--api-key-file "$API_KEY_FILE")
fi
if [ -n "$CORS_ORIGIN" ]; then
    OPT_ARGS+=(--cors-origin "$CORS_ORIGIN")
fi
if [ -n "$LORA_DIR" ]; then
    echo "[pico-entrypoint] WARNING: PICO_LORA_DIR=$LORA_DIR retired by the v0.14 engine (--lora removed); abliteration now runs through the rank-2 subspace (PICO_QWEN4_SUBSPACE or auto-detected $MODEL_DIR/abliteration_edit.safetensors) — ignoring the LoRA dir" >&2
fi
# Subspace: explicit setting, or auto-detection of the 421 KiB asset in the
# model directory (the models mount is read-only for the service container).
if [ -z "$SUBSPACE" ] && [ -f "$MODEL_DIR/abliteration_edit.safetensors" ]; then
    SUBSPACE="$MODEL_DIR/abliteration_edit.safetensors"
fi
if [ -n "$SUBSPACE" ] && [ "$SUBSPACE" != "off" ] && [ "$SUBSPACE" != "none" ]; then
    if [ ! -f "$SUBSPACE" ]; then
        echo "[pico-entrypoint] ERROR: subspace file not found: $SUBSPACE" >&2
        exit 1
    fi
    OPT_ARGS+=(--subspace "$SUBSPACE")
    if [ -n "$SUBSPACE_ALPHA" ]; then
        OPT_ARGS+=(--subspace-alpha "$SUBSPACE_ALPHA")
    fi
fi
if [ "$KV_RAM_CACHE_GB" != "0" ] && [ "$KV_RAM_CACHE_GB" != "0.0" ]; then
    OPT_ARGS+=(--kv-ram-cache-gb "$KV_RAM_CACHE_GB")
fi

echo "[pico-entrypoint] starting pico-qwen4: model=$MODEL_DIR dflash2=${DFLASH2_DIR:-none} subspace=${SUBSPACE:-none} alpha=${SUBSPACE_ALPHA:-1.0} keyfile=$([ -n "$API_KEY_FILE" ] && echo yes || echo no) slots=$MAX_SLOTS ctx=$MAX_CONTEXT port=$PORT"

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