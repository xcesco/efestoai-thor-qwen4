#!/usr/bin/env bash
# Stability / soak tests against the running service (Phase 3-5 residual).
# Usage: ./scripts/test-stability.sh [port] [requests]
# Optional env: STAB_MAX_TOKENS, STAB_CONCURRENCY, STAB_HEALTH_EVERY
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8000}"
REQS="${2:-150}"
BASE="http://127.0.0.1:$PORT"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/stability-test-$TS"
mkdir -p "$OUT"

echo ">>> Stability tests against $BASE (${REQS} requests)"
python3 -I "$ROOT/tests/stability/test_stability_suite.py" \
    --base-url "$BASE" \
    --requests "$REQS" \
    --max-tokens "${STAB_MAX_TOKENS:-256}" \
    --concurrency "${STAB_CONCURRENCY:-1}" \
    --health-every "${STAB_HEALTH_EVERY:-10}" \
    --output "$OUT/stability-tests.json" 2>&1 | tee "$OUT/stability-tests.log"