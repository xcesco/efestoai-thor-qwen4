#!/usr/bin/env bash
# Multimodal validation tests against the running service (Phase 4).
# Usage: ./scripts/test-multimodal.sh [port]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8000}"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/vision-test-$TS"
mkdir -p "$OUT"

echo ">>> Multimodal tests against http://127.0.0.1:$PORT"
python3 -I "$ROOT/tests/multimodal/test_vision_suite.py" \
    --base-url "http://127.0.0.1:$PORT" \
    --output "$OUT/vision-tests.json" 2>&1 | tee "$OUT/vision-tests.log"