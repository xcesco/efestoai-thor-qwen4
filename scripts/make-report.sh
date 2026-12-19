#!/usr/bin/env bash
# Generate the self-contained HTML report for a benchmark run directory.
# Usage: ./scripts/make-report.sh [results-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS="${1:-$(ls -dt "$ROOT"/benchmarks/results/*/ 2>/dev/null | head -1)}"
[ -n "$RESULTS" ] && [ -d "$RESULTS" ] || { echo "ERROR: no results dir"; exit 1; }

echo ">>> Generating report from $RESULTS"
python3 -I "$ROOT/benchmarks/runner/make_report.py" --results-dir "$RESULTS" 2>&1 | tail -5
echo ">>> Report: $RESULTS/report.html"