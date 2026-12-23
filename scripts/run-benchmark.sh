#!/usr/bin/env bash
# Benchmark campaign runner (detached, resumable).
# Usage: ./scripts/run-benchmark.sh <results-dir> <run-id>
#
# Env:
#   BENCH_FULL=1            full matrix (contexts 8K..256K x concurrency 1..4)
#   BENCH_FULL=0 (default)  fast mode: sequential workloads only, no --full
#   BENCH_REPLICATES=<n>    replicates per configuration (runner default: 3)
#   BENCH_WORKLOADS_DIR=<d> directory with a workload subset (*.json)
#   PICO_PORT / PICO_BENCH_HOST   service endpoint (default 127.0.0.1:8000)
#   PICO_API_KEY             sent as Bearer token; auto-loaded from <repo>/.env
#                            when not set in the environment
#   PICO_READY_TRIES=<n>     readiness-wait attempts, 10 s each (default 180)
#
# Exit codes (T04):
#   0    campaign completed and bench_runner reported no failures
#   1    service not ready within PICO_READY_TRIES x 10 s
#   n    bench_runner.py exit code propagated through `tee` (e.g. 1 = at
#        least one workload failed). Before T04 the pipeline exit code was
#        lost: the trailing `echo` made the script exit 0 even on runner
#        failure, and BENCH_FULL=0 still enabled --full ("0" is non-empty
#        for ${VAR:+...}).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS="${1:-$ROOT/benchmarks/results/$(date +%Y%m%d-%H%M%S)}"
RUN_ID="${2:-$(basename "$RESULTS")}"
PORT="${PICO_PORT:-8000}"
HOST="${PICO_BENCH_HOST:-127.0.0.1}"
BASE="http://$HOST:$PORT"
READY_TRIES="${PICO_READY_TRIES:-180}"

# --- BENCH_FULL: truthy values only (1/true/yes); 0 and empty = fast mode ---
case "${BENCH_FULL:-0}" in
    1|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]) BENCH_FULL_ON=1 ;;
    *)                               BENCH_FULL_ON=0 ;;
esac

# --- API key for the service (repo .env fallback; never printed) ---
if [ -z "${PICO_API_KEY:-}" ] && [ -f "$ROOT/.env" ]; then
    PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$ROOT/.env" | head -1)"
fi
export PICO_API_KEY="${PICO_API_KEY:-}"

mkdir -p "$RESULTS"
cd "$ROOT"

# --- manifest + environment snapshot (reproducibility) ---
{
    echo "{"
    echo "  \"run_id\": \"$RUN_ID\","
    echo "  \"started_utc\": \"$(date -u +%FT%TZ)\","
    echo "  \"base_url\": \"$BASE\","
    echo "  \"full_matrix\": $BENCH_FULL_ON,"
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

# --- wait for service readiness (default up to 30 min: model load can be slow) ---
echo ">>> Waiting for service at $BASE/health (${READY_TRIES} tries x 10 s) ..."
for i in $(seq 1 "$READY_TRIES"); do
    if curl -fsS --max-time 5 "$BASE/health" >/dev/null 2>&1; then
        echo ">>> Service ready."
        break
    fi
    [ "$i" -eq "$READY_TRIES" ] && { echo ">>> ERROR: service not ready after $READY_TRIES tries"; exit 1; }
    sleep 10
done

# --- benchmark execution ---
# Token counts come from API usage fields (model-reported), never from SSE event counts.
# BENCH_WORKLOADS_DIR: optional directory with a workload subset (Phase 7B+).
runner_args=()
[ "$BENCH_FULL_ON" -eq 1 ] && runner_args+=(--full)
[ -n "${BENCH_REPLICATES:-}" ] && runner_args+=(--replicates "$BENCH_REPLICATES")
[ -n "${BENCH_WORKLOADS_DIR:-}" ] && runner_args+=(--workloads-dir "$BENCH_WORKLOADS_DIR")

python3 -I benchmarks/runner/bench_runner.py \
    --base-url "$BASE" \
    --results-dir "$RESULTS" \
    --run-id "$RUN_ID" \
    ${runner_args[@]+"${runner_args[@]}"} \
    2>&1 | tee "$RESULTS/runner.log"
runner_rc=${PIPESTATUS[0]}

# T04: propagate the runner exit code through the tee pipeline (pipefail
# alone was not enough: without `set -e` the trailing echo reset it to 0).
if [ "$runner_rc" -ne 0 ]; then
    echo ">>> ERROR: bench_runner exited with code $runner_rc (log: $RESULTS/runner.log)"
    exit "$runner_rc"
fi

echo ">>> Benchmark campaign finished (full_matrix=$BENCH_FULL_ON). Results in $RESULTS"