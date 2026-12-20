#!/usr/bin/env bash
# Phase 6d GDN/L2 knob matrix (v3d), high-N (9 replicates), strict quiet gate.
#
# Knobs verified in sources (empty-vs-unset safe via compose defaults):
#   PICO_L2_PIN_GDN    unset=off; positive MiB pins GDN state into persisting
#                      L2 (device max on T5000 = 24 MiB, probe 2026-12-20:
#                      "Persistent L2 pinned 18.0 MiB ... max=24.0"); upstream
#                      Wave-6 sweet spot = 18 MiB.
#   PICO_GDN_L2_OUTFP8 default ON; affects T>=1536 chunks (longctx-8k mainly).
#   PICO_GDN_DEFER_M   default 4 ("M=4 optimal for both B=1 & B=4"); test 8.
#
#   A4-default          control
#   B4-l2pin18          PICO_L2_PIN_GDN=18 (upstream value)
#   C4-l2pin24          PICO_L2_PIN_GDN=24 (device max)
#   D4-gdnoutfp8-off    PICO_GDN_L2_OUTFP8=0 (default-on knob control)
#   E4-defer-m8         PICO_GDN_DEFER_M=8
#
# Usage: ./scripts/calib-v3d.sh [out-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/calib3d-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8030}"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"
export BENCH_REPLICATES="${BENCH_REPLICATES:-9}"

log() { echo "[calib3d $(date -u +%FT%TZ)] $*"; }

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
        echo "replicates: $BENCH_REPLICATES"
        echo "date_utc: $(date -u +%FT%TZ)"
    } > "$dir/calibration-env.txt"
    log "config $name: overrides=[$*] replicates=$BENCH_REPLICATES -> $dir"
    if ! wait_quiet_strict; then
        echo "ABORTED: no quiet window" > "$dir/.contended"
        return 2
    fi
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
    log "config $name: service healthy ($(head -1 "$dir/vllm-contention.txt")), starting campaign"
    BENCH_FULL=1 ./scripts/run-benchmark.sh "$dir" "calib3d-$name" >"$dir/launcher.log" 2>&1
    local rc=$?
    {
        echo "contention_at_campaign_end: $(vllm_tag)"
    } >> "$dir/vllm-contention.txt"
    log "config $name: campaign exit=$rc, $(tail -1 "$dir/vllm-contention.txt")"
    return $rc
}

rc=0
run_cfg A4-default       PICO_PLE_CACHE_MB=512 || rc=$?
run_cfg B4-l2pin18      PICO_PLE_CACHE_MB=512 PICO_L2_PIN_GDN=18 || rc=$?
run_cfg C4-l2pin24      PICO_PLE_CACHE_MB=512 PICO_L2_PIN_GDN=24 || rc=$?
run_cfg D4-gdnoutfp8-off PICO_PLE_CACHE_MB=512 PICO_GDN_L2_OUTFP8=0 || rc=$?
run_cfg E4-defer-m8     PICO_PLE_CACHE_MB=512 PICO_GDN_DEFER_M=8 || rc=$?

log "ALL DONE rc=$rc — results in $OUT"
exit $rc