#!/usr/bin/env bash
# Phase 6a A/B calibration runner (v2: quiet-window gating + contention tagging).
#
# The host also runs vLLM on :8000 (untouchable, risk R-01/R-03). While vLLM
# serves requests it contends for GPU memory bandwidth and skews efestoai-thor-qwen4
# benchmarks by ~2x (measured 2026-12-19/20: calib-20261220 A vs B/C/D).
# This script therefore:
#   1. waits for a quiet window (no vLLM "Running: N>=1" for >= QUIET_SECS),
#   2. runs the campaign,
#   3. tags results with the contention state at start/end (vllm-contention.txt).
#
# Usage: ./scripts/calib-ab.sh [out-dir]
# Env:   QUIET_SECS (default 240), MAX_WAIT_MIN (default 90)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/calib-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8030}"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"

log() { echo "[calib $(date -u +%FT%TZ)] $*"; }

# Seconds since the last vLLM request-completion log line (contention marker).
# Returns 99999 when no activity in the last hour.
vllm_idle_secs() {
    local ts now last
    ts=$(docker logs --timestamps "$VLLM_CONTAINER" --since 60m 2>&1 \
         | grep -E "Running: [1-9]" | tail -1 | awk '{print $1}')
    [ -z "$ts" ] && { echo 99999; return; }
    now=$(date +%s)
    last=$(date -d "$ts" +%s 2>/dev/null || echo "$now")
    echo $((now - last))
}

vllm_tag() {  # -> human-readable contention state
    local idle
    idle=$(vllm_idle_secs)
    if [ "$idle" -ge "$QUIET_SECS" ]; then
        echo "quiet (last vLLM activity ${idle}s ago)"
    else
        echo "CONTENDED (last vLLM activity ${idle}s ago)"
    fi
}

wait_quiet() {
    local waited=0
    while true; do
        local idle
        idle=$(vllm_idle_secs)
        if [ "$idle" -ge "$QUIET_SECS" ]; then
            log "quiet window: vLLM idle for ${idle}s (>= ${QUIET_SECS}s)"
            return 0
        fi
        if [ "$waited" -ge $((MAX_WAIT_MIN * 60)) ]; then
            log "WARN: quiet window not reached after ${MAX_WAIT_MIN} min (idle=${idle}s); proceeding tagged CONTENDED"
            return 1
        fi
        [ $((waited % 300)) -eq 0 ] && log "waiting for quiet window: vLLM idle ${idle}s/${QUIET_SECS}s (waited ${waited}s)"
        sleep 30
        waited=$((waited + 30))
    done
}

wait_health() {
    for _ in $(seq 1 180); do
        curl -fsS --max-time 5 "$BASE/health" >/dev/null 2>&1 && return 0
        sleep 10
    done
    log "ERROR: service not healthy after 30 min"
    return 1
}

run_cfg() {
    local name="$1"; shift
    local dir="$OUT/$name"
    mkdir -p "$dir"
    {
        echo "config: $name"
        echo "overrides: $*"
        echo "date_utc: $(date -u +%FT%TZ)"
    } > "$dir/calibration-env.txt"
    log "config $name: overrides=[$*] -> $dir"
    wait_quiet || echo "CONTENDED" > "$dir/.contended"
    if ! env "$@" docker compose up -d --force-recreate pico >"$dir/compose.log" 2>&1; then
        log "ERROR: compose recreate failed for $name (see $dir/compose.log)"
        return 1
    fi
    if ! wait_health; then
        log "ERROR: health wait failed for $name"
        return 1
    fi
    {
        echo "contention_at_campaign_start: $(vllm_tag)"
        echo "vllm_container: $VLLM_CONTAINER"
        echo "quiet_threshold_s: $QUIET_SECS"
    } > "$dir/vllm-contention.txt"
    log "config $name: service healthy ($(cat "$dir/vllm-contention.txt" | head -1)), starting campaign"
    BENCH_FULL=1 ./scripts/run-benchmark.sh "$dir" "calib-$name" >"$dir/launcher.log" 2>&1
    local rc=$?
    {
        echo "contention_at_campaign_end: $(vllm_tag)"
    } >> "$dir/vllm-contention.txt"
    log "config $name: campaign exit=$rc, $(tail -1 "$dir/vllm-contention.txt")"
    return $rc
}

rc=0
run_cfg A-default || rc=1
run_cfg B-df14    PICO_DF_SPLITS=14 || rc=1
run_cfg C-ver14   PICO_QSA_VER_SPLITS=14 || rc=1
run_cfg D-df14-ver14 PICO_DF_SPLITS=14 PICO_QSA_VER_SPLITS=14 || rc=1

log "ALL DONE rc=$rc — results in $OUT"
exit $rc