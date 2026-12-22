#!/usr/bin/env bash
# Engine validation WITHOUT model (Phase 2 gate).
# Runs: host unit tests (loader/antiloop/spec-tree) + sm_110a kernel self-tests.
# Usage: ./scripts/test-engine.sh [--docker]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
USE_DOCKER=0
[ "${1:-}" = "--docker" ] && USE_DOCKER=1

TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/engine-test-$TS"
mkdir -p "$OUT"
LOG="$OUT/kernel-tests.log"

run_host() {
    cd upstream/pico-thor-qwen4
    echo "=== host unit tests ===" | tee "$LOG"
    for t in test-loader test-antiloop test-spec-tree; do
        echo "--- make $t ---" | tee -a "$LOG"
        if make "$t" >> "$LOG" 2>&1; then
            echo "[OK] $t" | tee -a "$LOG"
        else
            echo "[FAIL] $t" | tee -a "$LOG"
            FAILED=1
        fi
    done
    echo "=== sm_110a kernel self-tests ===" | tee -a "$LOG"
    if ./build/pico-qwen4 --test-kernels >> "$LOG" 2>&1; then
        echo "[OK] --test-kernels" | tee -a "$LOG"
    else
        echo "[FAIL] --test-kernels" | tee -a "$LOG"
        FAILED=1
    fi
    cd "$ROOT"
}

FAILED=0
if [ "$USE_DOCKER" -eq 1 ]; then
    echo ">>> Running engine tests inside Docker (runtime image)"
    docker compose build >/dev/null 2>&1 || { echo "[FAIL] docker build"; exit 1; }
    docker run --rm --gpus all \
        -v "$ROOT/models:/models:ro" \
        -v "$OUT:/out" \
        --entrypoint /opt/pico/bin/pico-qwen4 \
        pico-qwen4-jetson-thor:runtime --test-kernels 2>&1 | tee "$LOG"
    grep -q "\[FAIL\]" "$LOG" && FAILED=1
else
    run_host
fi

PASS=$(grep -c "\[PASS\]" "$LOG" 2>/dev/null || true)
FAILC=$(grep -c "\[FAIL\]" "$LOG" 2>/dev/null || true)
echo
echo "=== test-engine summary: PASS=$PASS FAIL=$FAILC ==="
echo "Log: $LOG"
[ "$FAILED" -eq 0 ] && [ "$FAILC" = "0" ]