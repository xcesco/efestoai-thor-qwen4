#!/usr/bin/env bash
# Model validation (Phase 3): loads Qwen4-35B-A3B-NVFP4 + DFlash2-Agent and runs
# the engine's built-in model-dependent self-tests (parity, prefix cache, batch).
#
# WARNING (risk R-03): requires a dedicated memory window. Check available RAM
# before running; refuse to start if the service cannot fit alongside other workloads.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PORT="${PICO_PORT:-8000}"
MODEL_DIR="${PICO_MODEL_DIR:-models/Qwen4-35B-A3B-NVFP4}"
DFLASH2_DIR="${PICO_DFLASH2_DIR:-models/Qwen4-35B-A3B-DFlash2-Agent}"
MAX_SLOTS="${PICO_MAX_SLOTS:-1}"
MAX_CONTEXT="${PICO_MAX_CONTEXT:-32768}"   # start with limited context (Phase 3 procedure)

AVAIL_GB=$(free -g | awk '/Mem:/{print $7}')
echo ">>> Available memory: ${AVAIL_GB} GiB"
# Threshold is configurable: the default (60 GiB) assumes a dedicated window.
# Running alongside existing services (e.g. vLLM on :8000) requires EXPLICIT
# user authorization and a reduced context (risk R-03); lower the threshold
# only with that authorization recorded, e.g.:
#   PICO_MIN_AVAIL_GIB=50 PICO_MAX_CONTEXT=8192 ./scripts/test-model.sh
MIN_AVAIL="${PICO_MIN_AVAIL_GIB:-60}"
if [ "$AVAIL_GB" -lt "$MIN_AVAIL" ]; then
    echo ">>> ERROR: insufficient free memory (<${MIN_AVAIL} GiB). Existing services (e.g. vLLM on :8000)"
    echo ">>> are using the unified memory pool. A dedicated test window is required (risk R-03)."
    echo ">>> Refusing to start; no existing service will be touched."
    exit 2
fi

if [ ! -d "$MODEL_DIR" ]; then
    echo ">>> ERROR: model dir missing: $MODEL_DIR (run 'make models')"
    exit 1
fi

TS=$(date +%Y%m%d-%H%M%S)
OUT="benchmarks/results/model-test-$TS"
mkdir -p "$OUT"

BIN="upstream/pico-thor-qwen4/build/pico-qwen4"
[ -x "$BIN" ] || { echo ">>> ERROR: binary missing, run make build"; exit 1; }

echo ">>> Model validation (slots=$MAX_SLOTS ctx=$MAX_CONTEXT)"
{
    echo "--- --test-parity ---"
    timeout 3600 "$BIN" --model "$MODEL_DIR" --dflash2 "$DFLASH2_DIR" \
        --max-slots "$MAX_SLOTS" --max-context "$MAX_CONTEXT" --test-parity 2>&1
    echo "PARITY_EXIT: $?"
    echo "--- --test-prefix-cache ---"
    timeout 3600 "$BIN" --model "$MODEL_DIR" --dflash2 "$DFLASH2_DIR" \
        --max-slots "$MAX_SLOTS" --max-context "$MAX_CONTEXT" --test-prefix-cache 2>&1
    echo "PREFIX_EXIT: $?"
} 2>&1 | tee "$OUT/inference-tests.log"