#!/usr/bin/env bash
# Generate the self-contained HTML report for a benchmark run directory.
# Usage: ./scripts/make-report.sh [results-dir]
#
# Exit codes (T04):
#   0  report.html generated and non-empty
#   1  no results dir given/found, or report.html missing/empty after the run
#   n  make_report.py exit code propagated through `tail` (malformed inputs,
#      unwritable results dir, ...). Before T04 the pipeline exit code was
#      lost: the trailing `echo` made the script exit 0 even when the
#      generator crashed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS="${1:-$(ls -dt "$ROOT"/benchmarks/results/*/ 2>/dev/null | head -1)}"
[ -n "$RESULTS" ] && [ -d "$RESULTS" ] || { echo "ERROR: no results dir"; exit 1; }

echo ">>> Generating report from $RESULTS"
python3 -I "$ROOT/benchmarks/runner/make_report.py" --results-dir "$RESULTS" 2>&1 | tail -5
report_rc=${PIPESTATUS[0]}

# T04: propagate the generator exit code through the tail pipeline.
if [ "$report_rc" -ne 0 ]; then
    echo ">>> ERROR: make_report.py exited with code $report_rc"
    exit "$report_rc"
fi

if [ ! -s "$RESULTS/report.html" ]; then
    echo ">>> ERROR: $RESULTS/report.html missing or empty"
    exit 1
fi

echo ">>> Report: $RESULTS/report.html"