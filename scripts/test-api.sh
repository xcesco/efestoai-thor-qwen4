#!/usr/bin/env bash
# API validation tests against the running service (Phase 4).
# Usage: ./scripts/test-api.sh [port]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8000}"
BASE="http://127.0.0.1:$PORT"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/api-test-$TS"
mkdir -p "$OUT"

echo ">>> API tests against $BASE"
python3 -I "$ROOT/tests/api/test_api_suite.py" --base-url "$BASE" --output "$OUT/api-tests.json" 2>&1 | tee "$OUT/api-tests.log"