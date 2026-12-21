#!/usr/bin/env bash
# Full validation campaign: engine tests -> service up -> API tests -> agentic tests.
# Usage: ./scripts/validate.sh [port]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PORT="${1:-8000}"

echo "=== 1/4 engine tests (no model) ==="
./scripts/test-engine.sh || { echo "VALIDATION FAILED at engine tests"; exit 1; }

echo "=== 2/4 service ==="
make up PORT="$PORT" HOST=127.0.0.1
echo "Waiting for model load..."
for i in $(seq 1 180); do
    curl -fsS --max-time 5 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && break
    sleep 10
done

echo "=== 3/4 API tests ==="
./scripts/test-api.sh "$PORT" || { echo "VALIDATION FAILED at API tests"; exit 1; }

echo "=== 4/4 agentic tests ==="
./scripts/test-agentic.sh "$PORT" || { echo "VALIDATION FAILED at agentic tests"; exit 1; }

echo "=== VALIDATION COMPLETE ==="