#!/usr/bin/env bash
# Agentic multi-turn tests (Phase 4): multi-turn tool-calling conversations,
# session isolation, prefix-cache behaviour.
# Usage: ./scripts/test-agentic.sh [port]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8000}"
BASE="http://127.0.0.1:$PORT"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/agentic-test-$TS"
mkdir -p "$OUT"

echo ">>> Agentic tests against $BASE"
python3 -I "$ROOT/tests/agentic/test_agentic_suite.py" --base-url "$BASE" --output "$OUT/agentic-tests.json" 2>&1 | tee "$OUT/agentic-tests.log"