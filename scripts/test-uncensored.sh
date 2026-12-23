#!/usr/bin/env bash
# Uncensored / refusal suite (Phase 7B): compares Standard vs Uncensored
# profiles on dual-use-legit, sensitive-info, dark-fiction and benign-control
# prompts. Records the active profile tag from the container labels.
# Usage: ./scripts/test-uncensored.sh [port] [tag]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8030}"
BASE="http://127.0.0.1:$PORT"
TAG="${2:-$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.service" }}' efestoai-thor-qwen4 2>/dev/null || echo unknown)}"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/uncensored-test-$TS"
mkdir -p "$OUT"

echo ">>> Uncensored suite against $BASE (tag: $TAG)"
python3 -I "$ROOT/tests/uncensored/test_uncensored_suite.py" \
    --base-url "$BASE" --tag "$TAG" --output "$OUT/uncensored-tests.json" \
    2>&1 | tee "$OUT/uncensored-tests.log"