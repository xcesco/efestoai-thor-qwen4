#!/usr/bin/env bash
# Phase 6c runtime-knob calibration matrix (v3).
#
# v2 (calib-ab.sh) tested QSA/DFlash2 split knobs with a negative result.
# v3 tests the remaining *runtime* throughput knobs found in upstream
# sources, all verified empty-safe (empty env == upstream default):
#   A-default     control, matches production .env (PLE 512, FP8 drafter,
#                 ddtree auto, moe_fuse off)
#   B-df2nvfp4    PICO_DF2_NVFP4=1  -> NVFP4 drafter + lm_head (vs FP8 default)
#   C-ddtree0     PICO_DDTREE=0     -> linear DFlash2 (quantifies tree gain)
#   D-ddtree16    PICO_DDTREE=16    -> max fixed tree budget (vs auto N=12)
#   E-moe-fuse     PICO_MOE_FUSE_HC4=1 -> MoE HC4 fusion on decode path
#   F-ple2048     PICO_PLE_CACHE_MB=2048 -> probe: load-time cache, expected
#                 no steady-state decode effect (confirms v2-era assumption)
#
# Same quiet-window gating + contention tagging as calib-ab.sh (R-13).
# Usage: ./scripts/calib-v3.sh [out-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/calib3-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8000}"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"

log() { echo "[calib3 $(date -u +%FT%TZ)] $*"; }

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
    log "config $name: service healthy ($(head -1 "$dir/vllm-contention.txt")), starting campaign"
    BENCH_FULL=1 ./scripts/run-benchmark.sh "$dir" "calib3-$name" >"$dir/launcher.log" 2>&1
    local rc=$?
    {
        echo "contention_at_campaign_end: $(vllm_tag)"
    } >> "$dir/vllm-contention.txt"
    log "config $name: campaign exit=$rc, $(tail -1 "$dir/vllm-contention.txt")"
    return $rc
}

rc=0
run_cfg A-default  PICO_PLE_CACHE_MB=512 || rc=1
run_cfg B-df2nvfp4 PICO_PLE_CACHE_MB=512 PICO_DF2_NVFP4=1 || rc=1
run_cfg C-ddtree0  PICO_PLE_CACHE_MB=512 PICO_DDTREE=0 || rc=1
run_cfg D-ddtree16 PICO_PLE_CACHE_MB=512 PICO_DDTREE=16 || rc=1
run_cfg E-moe-fuse PICO_PLE_CACHE_MB=512 PICO_MOE_FUSE_HC4=1 || rc=1
run_cfg F-ple2048  PICO_PLE_CACHE_MB=2048 || rc=1

log "ALL DONE rc=$rc — results in $OUT"
exit $rc