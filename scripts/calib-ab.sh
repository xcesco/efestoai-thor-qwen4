#!/usr/bin/env bash
# Phase 6a A/B calibration runner.
# Restarts the pico service with PICO_*_SPLITS knob overrides (shell-env
# precedence over .env; docker-compose interpolates them) and runs the full
# benchmark campaign per config into <out>/<config>/.
#
# Usage: ./scripts/calib-ab.sh [out-dir]
# Never touches other containers (vLLM etc.); only the project's pico service.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/calib-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8030}"

log() { echo "[calib $(date -u +%FT%TZ)] $*"; }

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
    if ! env "$@" docker compose up -d --force-recreate pico >"$dir/compose.log" 2>&1; then
        log "ERROR: compose recreate failed for $name (see $dir/compose.log)"
        return 1
    fi
    if ! wait_health; then
        log "ERROR: health wait failed for $name"
        return 1
    fi
    log "config $name: service healthy, starting campaign"
    BENCH_FULL=1 ./scripts/run-benchmark.sh "$dir" "calib-$name" >"$dir/launcher.log" 2>&1
    local rc=$?
    log "config $name: campaign exit=$rc"
    return $rc
}

rc=0
run_cfg A-default || rc=1
run_cfg B-df14    PICO_DF_SPLITS=14 || rc=1
run_cfg C-ver14   PICO_QSA_VER_SPLITS=14 || rc=1
run_cfg D-df14-ver14 PICO_DF_SPLITS=14 PICO_QSA_VER_SPLITS=14 || rc=1

log "ALL DONE rc=$rc — results in $OUT"
exit $rc