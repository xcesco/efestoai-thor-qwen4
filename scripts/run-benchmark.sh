#!/usr/bin/env bash
# Benchmark campaign runner (detached, resumable).
# Usage: ./scripts/run-benchmark.sh <results-dir> <run-id>
# Env:   BENCH_FULL=1 for the full matrix (contexts 8K..256K x concurrency 1..4)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS="${1:-$ROOT/benchmarks/results/$(date +%Y%m%d-%H%M%S)}"
RUN_ID="${2:-$(basename "$RESULTS")}"
PORT="${PICO_PORT:-8000}"
HOST="${PICO_BENCH_HOST:-127.0.0.1}"
BASE="http://$HOST:$PORT"

mkdir -p "$RESULTS"
cd "$ROOT"

# --- manifest + environment snapshot (reproducibility) ---
{
    echo "{"
    echo "  \"run_id\": \"$RUN_ID\","
    echo "  \"started_utc\": \"$(date -u +%FT%TZ)\","
    echo "  \"base_url\": \"$BASE\","
    echo "  \"full_matrix\": ${BENCH_FULL:-0},"
    echo "  \"git_commit\": \"$(git rev-parse HEAD 2>/dev/null || echo unknown)\","
    echo "  \"upstream_ref\": \"$(git -C upstream/pico-thor-qwen4 rev-parse HEAD 2>/dev/null || echo unknown)\""
    echo "}"
} > "$RESULTS/manifest.json"

{
    echo "{"
    echo "  \"hostname\": \"$(hostname)\","
    echo "  \"kernel\": \"$(uname -r)\","
    echo "  \"l4t\": \"$(head -1 /etc/nv_tegra_release 2>/dev/null | tr -d '#')\","
    echo "  \"driver\": \"$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null)\","
    echo "  \"cuda\": \"$(nvcc --version 2>/dev/null | tail -1 | grep -oE 'release [0-9.]+')\","
    echo "  \"gpu\": \"$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null)\","
    echo "  \"memory_total_gb\": \"$(free -g | awk '/Mem:/{print $2}')\""
    echo "}"
} > "$RESULTS/environment.json"

cat models/MANIFEST.json > "$RESULTS/checkpoints.json" 2>/dev/null || echo '{"note":"model manifest missing"}' > "$RESULTS/checkpoints.json"

# --- wait for service readiness (up to 30 min: model load can be slow) ---
echo ">>> Waiting for service at $BASE/health ..."
for i in $(seq 1 180); do
    if curl -fsS --max-time 5 "$BASE/health" >/dev/null 2>&1; then
        echo ">>> Service ready."
        break
    fi
    [ "$i" -eq 180 ] && { echo ">>> ERROR: service not ready after 30 min"; exit 1; }
    sleep 10
done

# --- benchmark execution ---
# Token counts come from API usage fields (model-reported), never from SSE event counts.
# BENCH_WORKLOADS_DIR: optional directory with a workload subset (Phase 7B+).
python3 -I benchmarks/runner/bench_runner.py \
    --base-url "$BASE" \
    --results-dir "$RESULTS" \
    --run-id "$RUN_ID" \
    ${BENCH_FULL:+--full} \
    ${BENCH_REPLICATES:+--replicates "$BENCH_REPLICATES"} \
    ${BENCH_WORKLOADS_DIR:+--workloads-dir "$BENCH_WORKLOADS_DIR"} \
    2>&1 | tee "$RESULTS/runner.log"

echo ">>> Benchmark campaign finished. Results in $RESULTS"