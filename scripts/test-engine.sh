#!/usr/bin/env bash
# Engine validation WITHOUT model (Phase 2 gate).
# Runs: host unit tests (loader/antiloop/spec-tree) + sm_110a kernel self-tests.
# Usage: ./scripts/test-engine.sh [--docker]
#
# Env (docker mode):
#   PICO_TEST_IMAGE         image under test (default efestoai-thor-qwen4:runtime)
#   PICO_TEST_ENTRYPOINT    entrypoint inside the image
#                           (default /opt/pico/bin/pico-qwen4)
#   PICO_TEST_FORCE_BUILD=1 rebuild the image even if it already exists
#                           (otherwise an existing image is reused as-is)
#
# Exit codes (T04):
#   0    every test passed: no [FAIL] marker in the log, at least one [PASS],
#        and (docker mode) `docker run` exited 0
#   1    at least one test failed OR `docker run` exited non-zero OR the
#        image build failed
# Before T04 the docker path only grepped the log for [FAIL] markers: a
# `docker run` that died before printing any marker (daemon error, bad volume
# path, OOM-kill, crash) still exited 0 — see the 20261222 engine-test logs.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
USE_DOCKER=0
[ "${1:-}" = "--docker" ] && USE_DOCKER=1

TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/engine-test-$TS"
mkdir -p "$OUT"
LOG="$OUT/kernel-tests.log"
FAILED=0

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

if [ "$USE_DOCKER" -eq 1 ]; then
    TEST_IMAGE="${PICO_TEST_IMAGE:-efestoai-thor-qwen4:runtime}"
    TEST_ENTRYPOINT="${PICO_TEST_ENTRYPOINT:-/opt/pico/bin/pico-qwen4}"
    echo ">>> Running engine tests inside Docker (image $TEST_IMAGE)"
    if [ "${PICO_TEST_FORCE_BUILD:-0}" = "1" ] || ! docker image inspect "$TEST_IMAGE" >/dev/null 2>&1; then
        echo ">>> Building $TEST_IMAGE (target runtime) ..."
        docker build --target runtime -t "$TEST_IMAGE" . >/dev/null 2>&1 \
            || { echo "[FAIL] docker build"; exit 1; }
    else
        echo ">>> Reusing existing image $TEST_IMAGE (PICO_TEST_FORCE_BUILD=1 to rebuild)"
    fi
    # Absolute paths for -v mounts: docker rejects relative host paths with
    # slashes ("invalid characters for a local volume name", 20261222 incident).
    docker run --rm --gpus all \
        -v "$ROOT/models:/models:ro" \
        -v "$OUT:/out" \
        --entrypoint "$TEST_ENTRYPOINT" \
        "$TEST_IMAGE" --test-kernels 2>&1 | tee "$LOG"
    docker_rc=${PIPESTATUS[0]}
    # T04: a non-zero docker run exit is a failure EVEN WITHOUT a [FAIL]
    # marker in the log (the marker only appears when the test binary itself
    # runs and reports; daemon/entrypoint failures never print it).
    if [ "$docker_rc" -ne 0 ]; then
        echo "[FAIL] docker run exited $docker_rc (no [FAIL] marker required)" | tee -a "$LOG"
        FAILED=1
    fi
    grep -q "\[FAIL\]" "$LOG" && FAILED=1
else
    run_host
fi

PASS=$(grep -c "\[PASS\]" "$LOG" 2>/dev/null || true)
FAILC=$(grep -c "\[FAIL\]" "$LOG" 2>/dev/null || true)
echo
echo "=== test-engine summary: PASS=${PASS:-0} FAIL=${FAILC:-0} ==="
echo "Log: $LOG"
# T04: explicit exit codes — 0 only when nothing failed, the log carries at
# least one [PASS] marker (an entrypoint that prints nothing is a failure),
# and the docker path additionally required docker_rc=0 (captured above).
if [ "$FAILED" -eq 0 ] && [ "${FAILC:-1}" = "0" ] && [ "${PASS:-0}" -gt 0 ]; then
    exit 0
fi
exit 1