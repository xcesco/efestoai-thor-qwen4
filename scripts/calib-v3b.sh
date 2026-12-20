#!/usr/bin/env bash
# Phase 6c confirmation pass (v3b): repeat the promising/uncertain configs
# from calib3-20261220 in quiet windows only.
#
# v3 first pass findings (calib3-20261220):
#   - A-default vs F-ple2048 differ only by a load-time cache yet show up to
#     +12% AL / +-5% decode -> run-to-run QSA noise band ~5-10% (Phase 3).
#   - D-ddtree16: AL +8..29% on all profiles, json +16.6%, cpp +7.6%
#     (above noise); text -5.8% (within noise). Needs quiet confirmation.
#   - B-df2nvfp4: +5..9.5% on 4/5 profiles BUT ran CONTENDED (unreliable).
#   - E-moe-fuse: within noise, contended -> dropped.
#
# Confirmation matrix (all quiet-gated, hard-fail if no quiet window):
#   A2-default    control repeat
#   B2-df2nvfp4   PICO_DF2_NVFP4=1
#   D2-ddtree16   PICO_DDTREE=16
#   G2-nvfp4-ddt16 PICO_DF2_NVFP4=1 PICO_DDTREE=16 (combo, if both confirm)
#
# Usage: ./scripts/calib-v3b.sh [out-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/calib3-confirm-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8030}"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"

log() { echo "[calib3b $(date -u +%FT%TZ)] $*"; }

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
            log "ERROR: quiet window not reached after ${MAX_WAIT_MIN} min (idle=${idle}s) — ABORT (confirmation pass requires quiet)"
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
    BENCH_FULL=1 ./scripts/run-benchmark.sh "$dir" "calib3b-$name" >"$dir/launcher.log" 2>&1
    local rc=$?
    {
        echo "contention_at_campaign_end: $(vllm_tag)"
    } >> "$dir/vllm-contention.txt"
    log "config $name: campaign exit=$rc, $(tail -1 "$dir/vllm-contention.txt")"
    return $rc
}

rc=0
run_cfg A2-default     PICO_PLE_CACHE_MB=512 || rc=$?
run_cfg B2-df2nvfp4    PICO_PLE_CACHE_MB=512 PICO_DF2_NVFP4=1 || rc=$?
run_cfg D2-ddtree16    PICO_PLE_CACHE_MB=512 PICO_DDTREE=16 || rc=$?
run_cfg G2-nvfp4-ddt16 PICO_PLE_CACHE_MB=512 PICO_DF2_NVFP4=1 PICO_DDTREE=16 || rc=$?

log "ALL DONE rc=$rc — results in $OUT"
exit $rc