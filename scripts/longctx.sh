#!/usr/bin/env bash
# Long-context campaign (32K/128K/256K) with strict quiet-window gating.
# Measures prefill (TTFT) and decode at depth for the deterministic
# long-context workloads (temperature=0, seed=7, 64 generated tokens).
# Requires the service to be running with PICO_MAX_CONTEXT >= 262144.
#
# Usage: ./scripts/longctx.sh [results-dir] [run-id]
# Env:   QUIET_SECS (default 240), MAX_WAIT_MIN (default 90),
#        BENCH_REPLICATES (default 3)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TS="$(date +%Y%m%d-%H%M%S)"
RESULTS="${1:-$ROOT/benchmarks/results/longctx-$TS}"
RUN_ID="${2:-$(basename "$RESULTS")}"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
BENCH_REPLICATES="${BENCH_REPLICATES:-3}"
VLLM_CONTAINER="qwen4"
PORT="${PICO_PORT:-8030}"
BASE="http://127.0.0.1:$PORT"

log() { echo "[$(date -u +%FT%TZ)] $*"; }

# --- quiet-window gating (same methodology as calib-v3b/v3c) ---
vllm_idle_secs() {
    local ts now last
    ts=$(docker logs --timestamps "$VLLM_CONTAINER" --since 60m 2>&1 \
         | grep -E "Running: [1-9]" | tail -1 | awk '{print $1}')
    [ -z "$ts" ] && { echo 99999; return; }
    now=$(date +%s)
    last=$(date -d "$ts" +%s 2>/dev/null || echo "$now")
    echo $((now - last))
}

vllm_tag() {
    local idle
    idle=$(vllm_idle_secs)
    if [ "$idle" -ge "$QUIET_SECS" ]; then
        echo "quiet (last vLLM activity ${idle}s ago)"
    else
        echo "CONTENDED (last vLLM activity ${idle}s ago)"
    fi
}

wait_quiet_strict() {
    local waited=0
    while true; do
        local idle
        idle=$(vllm_idle_secs)
        if [ "$idle" -ge "$QUIET_SECS" ]; then
            log "quiet window: vLLM idle for ${idle}s (>= ${QUIET_SECS}s)"
            return 0
        fi
        if [ "$waited" -ge $((MAX_WAIT_MIN * 60)) ]; then
            log "ERROR: quiet window not reached after ${MAX_WAIT_MIN} min (idle=${idle}s) — ABORT"
            return 1
        fi
        [ $((waited % 300)) -eq 0 ] && log "waiting for quiet window: vLLM idle ${idle}s/${QUIET_SECS}s (waited ${waited}s)"
        sleep 30
        waited=$((waited + 30))
    done
}

wait_health() {
    local i
    for i in $(seq 1 60); do
        curl -fsS --max-time 5 "$BASE/health" >/dev/null 2>&1 && return 0
        sleep 10
    done
    return 1
}

mkdir -p "$RESULTS"
WLDIR="$RESULTS/workloads"
mkdir -p "$WLDIR"
# Workload selection: space-separated basenames (without .json)
read -r -a WORKLOADS <<< "${LONGCTX_WORKLOADS:-longctx_32768 longctx_131072 longctx_262144_seed7_p25}"
for f in "${WORKLOADS[@]}"; do
    cp "$ROOT/benchmarks/workloads/$f.json" "$WLDIR/" || { log "ERROR: workload $f.json missing"; exit 1; }
done
log "workloads: ${WORKLOADS[*]}"

log "longctx campaign start: run_id=$RUN_ID replicates=$BENCH_REPLICATES"
log "start tag: $(vllm_tag)"
log "service: $(curl -fsS --max-time 5 "$BASE/health" 2>/dev/null || echo 'NOT RESPONDING')"

if ! wait_quiet_strict; then
    echo "ABORTED: no quiet window after ${MAX_WAIT_MIN} min" > "$RESULTS/.contended"
    log "ABORT: no quiet window — no numbers collected"
    log "CAMPAIGN DONE rc=2"
    exit 2
fi

cd "$ROOT"
python3 -I benchmarks/runner/bench_runner.py \
    --base-url "$BASE" \
    --results-dir "$RESULTS" \
    --run-id "$RUN_ID" \
    --workloads-dir "$WLDIR" \
    --replicates "$BENCH_REPLICATES" \
    --warmup 1 \
    2>&1 | tee "$RESULTS/bench.log"
rc=${PIPESTATUS[0]}

# vLLM activity during the campaign window (evidence of contention if any)
docker logs --timestamps "$VLLM_CONTAINER" --since "$QUIET_SECS s" 2>&1 \
    | grep -E "Running: [1-9]" > "$RESULTS/vllm-activity.txt" 2>/dev/null || true

log "end tag: $(vllm_tag)"
log "CAMPAIGN DONE rc=$rc"
exit "$rc"