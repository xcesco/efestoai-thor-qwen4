#!/usr/bin/env bash
# Unified Jetson AI Lab benchmark launcher (Epic #26 / issue #27, T01).
#
# Wraps benchmarks/runner/jetson_bench.py (one client for EfestoAI Pico and
# upstream vLLM): endpoint defaults, private key loading (repo .env fallback,
# never printed), results dir, runner log, exit-code propagation.
#
# Usage:
#   ./scripts/run-jetson-bench.sh <output-dir> [jetson_bench.py args...]
#
# Env:
#   PICO_BENCH_HOST / PICO_PORT   endpoint (default 127.0.0.1:8000)
#   PICO_API_KEY                  Bearer key; auto-loaded from <repo>/.env
#                                 when not set (never logged)
#   JB_MODEL                      served model alias (default qwen4)
#   JB_RUNTIME                    label only: pico|vllm (default pico)
#
# Examples:
#   # full protocol on the live Pico service (C1+C8, 3 replicates)
#   ./scripts/run-jetson-bench.sh benchmarks/results/20270101-t02-full
#   # C4 extension + vLLM official server on another port
#   ./scripts/run-jetson-bench.sh out/c4 --concurrency 4
#   PICO_PORT=8080 JB_RUNTIME=vllm JB_MODEL=Qwen/Qwen4-35B-A3B \
#     ./scripts/run-jetson-bench.sh out/vllm --concurrency 1,8
#
# Exit codes: 0 clean run; 1 request errors (client policy) or client error;
# other codes propagate from the client.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS="${1:?usage: run-jetson-bench.sh <output-dir> [client args...]}"
shift
HOST="${PICO_BENCH_HOST:-127.0.0.1}"
PORT="${PICO_PORT:-8000}"
BASE="http://$HOST:$PORT"
MODEL="${JB_MODEL:-qwen4}"
RUNTIME="${JB_RUNTIME:-pico}"

# --- private API key (env first, then repo .env; never echoed) ---
if [ -z "${PICO_API_KEY:-}" ] && [ -f "$ROOT/.env" ]; then
    PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$ROOT/.env" | head -1)"
fi
export PICO_API_KEY="${PICO_API_KEY:-}"

mkdir -p "$RESULTS"
cd "$ROOT"

python3 -I benchmarks/runner/jetson_bench.py \
    --base-url "$BASE" --model "$MODEL" --runtime "$RUNTIME" \
    --output-dir "$RESULTS" "$@" \
    2>&1 | tee "$RESULTS/runner.log"
rc=${PIPESTATUS[0]}

if [ "$rc" -ne 0 ]; then
    echo ">>> ERROR: jetson_bench exited with code $rc (log: $RESULTS/runner.log)" >&2
    exit "$rc"
fi
echo ">>> Bench finished. Results in $RESULTS (summary.json / summary.csv)"