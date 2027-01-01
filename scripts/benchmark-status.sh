#!/usr/bin/env bash
# Show status of the running/latest benchmark campaign.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "=== Benchmark campaigns ==="
ls -dt benchmarks/results/*/ 2>/dev/null | head -5 || echo "(none)"

LATEST=$(ls -dt benchmarks/results/*/ 2>/dev/null | head -1)
if [ -n "$LATEST" ]; then
    echo
    echo "=== Latest: $LATEST ==="
    [ -f "$LATEST/manifest.json" ] && cat "$LATEST/manifest.json"
    echo
    if pgrep -f "bench_runner.py" >/dev/null; then
        echo "STATUS: RUNNING"
        pgrep -af "bench_runner.py" | head -3
    else
        echo "STATUS: not running"
    fi
    if [ -f "$LATEST/runner.log" ]; then
        echo "--- last 10 log lines ---"
        tail -10 "$LATEST/runner.log"
    fi
    if [ -f "$LATEST/metrics.csv" ]; then
        echo "--- metrics.csv ($(wc -l < "$LATEST/metrics.csv") lines) ---"
        head -3 "$LATEST/metrics.csv"
    fi
fi

echo
echo "=== Service ==="
. "$ROOT/scripts/project-container.sh"
CONTAINER="$(efestoai_resolve_container "$ROOT")" || exit 1
LIVE=$(docker ps --filter "name=^/${CONTAINER}$" --format '{{.Names}} {{.Status}} {{.Ports}}' 2>/dev/null)
printf '%s\n' "${LIVE:-(container not running)}"
