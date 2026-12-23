#!/usr/bin/env bash
# Model validation (Phase 3): loads Qwen4-35B-A3B-NVFP4 + DFlash2-Agent and runs
# the engine's built-in model-dependent self-tests (parity, prefix cache, batch).
#
# WARNING (risk R-03): requires a dedicated memory window. Check available RAM
# before running; refuse to start if the service cannot fit alongside other workloads.
#
# Usage: ./scripts/test-model.sh
#
# Env overrides:
#   PICO_MODEL_DIR / PICO_DFLASH2_DIR   checkpoint directories
#   PICO_MAX_SLOTS / PICO_MAX_CONTEXT   engine geometry for the self-tests
#   PICO_MIN_AVAIL_GIB                  memory gate threshold (default 60)
#   PICO_BIN                            engine binary (default
#                                       upstream/pico-thor-qwen4/build/pico-qwen4)
#
# Exit codes (T04):
#   0    parity AND prefix-cache checks passed (PARITY_EXIT=0, PREFIX_EXIT=0)
#   1    prerequisite missing (model dir / engine binary)
#   2    insufficient free memory (R-03 gate)
#   3    --test-parity failed (PARITY_EXIT != 0, incl. timeout 124)
#   4    --test-prefix-cache failed while parity passed (PREFIX_EXIT != 0)
# Before T04 the PARITY_EXIT/PREFIX_EXIT markers were written to the log but
# the script always exited 0 (the exit codes stopped at the `tee` pipeline).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PORT="${PICO_PORT:-8000}"
MODEL_DIR="${PICO_MODEL_DIR:-models/Qwen4-35B-A3B-NVFP4}"
DFLASH2_DIR="${PICO_DFLASH2_DIR:-models/Qwen4-35B-A3B-DFlash2-Agent}"
MAX_SLOTS="${PICO_MAX_SLOTS:-1}"
MAX_CONTEXT="${PICO_MAX_CONTEXT:-32768}"   # start with limited context (Phase 3 procedure)
BIN="${PICO_BIN:-upstream/pico-thor-qwen4/build/pico-qwen4}"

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
LOG="$OUT/inference-tests.log"

[ -x "$BIN" ] || { echo ">>> ERROR: binary missing, run make build"; exit 1; }

echo ">>> Model validation (slots=$MAX_SLOTS ctx=$MAX_CONTEXT)"

# --- parity check (DFlash2 ON vs OFF, greedy bit-exact) ---
echo "--- --test-parity ---" | tee "$LOG"
timeout 3600 "$BIN" --model "$MODEL_DIR" --dflash2 "$DFLASH2_DIR" \
    --max-slots "$MAX_SLOTS" --max-context "$MAX_CONTEXT" --test-parity >>"$LOG" 2>&1
PARITY_EXIT=$?
echo "PARITY_EXIT: $PARITY_EXIT" | tee -a "$LOG"

# --- prefix-cache check (Aligned Tip + Anchor + Cancel-Resume) ---
echo "--- --test-prefix-cache ---" | tee -a "$LOG"
timeout 3600 "$BIN" --model "$MODEL_DIR" --dflash2 "$DFLASH2_DIR" \
    --max-slots "$MAX_SLOTS" --max-context "$MAX_CONTEXT" --test-prefix-cache >>"$LOG" 2>&1
PREFIX_EXIT=$?
echo "PREFIX_EXIT: $PREFIX_EXIT" | tee -a "$LOG"

# --- summary + dedicated exit codes ---
echo
echo "=== test-model summary: PARITY_EXIT=$PARITY_EXIT PREFIX_EXIT=$PREFIX_EXIT ==="
echo "Log: $OUT/inference-tests.log"

if [ "$PARITY_EXIT" -ne 0 ]; then
    # Parity is the primary gate: a parity failure wins the exit code even
    # if the prefix check also failed (both markers stay in the log).
    echo ">>> ERROR: --test-parity failed (PARITY_EXIT=$PARITY_EXIT)"
    exit 3
fi
if [ "$PREFIX_EXIT" -ne 0 ]; then
    echo ">>> ERROR: --test-prefix-cache failed (PREFIX_EXIT=$PREFIX_EXIT)"
    exit 4
fi
exit 0