#!/usr/bin/env bash
# Phase 7D one-shot profiling run — engine `--profile` (component-level CUDA
# event breakdown: prefill / T=1 / T=8 / DFlash2, engine.cu run_profile(2048)).
# The run EXITS after profiling (main.cu:660-663: return 0, no HTTP server),
# so it needs a quiet window for clean timings (R-13) but leaves no service
# behind. Complements scripts/calib-7d.sh (crash A/B matrix).
#
# Evidence policy (AGENTS.md rule 6): full stderr/stdout saved under $OUT.
#
# Usage: ./scripts/calib-7d-prof.sh [out-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/7d-prof-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"

# NB: the pattern must NOT match this script's own name — pgrep -f would
# self-match "calib-7d-prof.sh" via "calib-7" and always abort (hit in the
# 2026-12-21 dedicated window). List the sibling campaigns explicitly.
if [ "${FORCE:-0}" != "1" ] && pgrep -f "phase7bc.sh|calib-7d\.sh|calib-7f\.sh" > /dev/null 2>&1; then
    echo "ERROR: another campaign/calibration script is running." >&2
    exit 3
fi

log() { echo "[calib-7d-prof $(date -u +%FT%TZ)] $*"; }

vllm_idle_secs() {
    local ts now last
    ts=$(docker logs --timestamps "$VLLM_CONTAINER" --since 60m 2>&1 \
         | grep -E "Running: [1-9]" | tail -1 | awk '{print $1}')
    [ -z "$ts" ] && { echo 99999; return; }
    now=$(date +%s)
    last=$(date -d "$ts" +%s 2>/dev/null || echo "$now")
    echo $((now - last))
}

log "waiting for quiet window (vLLM idle >= ${QUIET_SECS}s)"
waited=0
while true; do
    idle=$(vllm_idle_secs)
    if [ "$idle" -ge "$QUIET_SECS" ]; then
        log "quiet window: vLLM idle for ${idle}s"
        break
    fi
    if [ "$waited" -ge $((MAX_WAIT_MIN * 60)) ]; then
        log "ERROR: quiet window not reached after ${MAX_WAIT_MIN} min — ABORT"
        exit 2
    fi
    [ $((waited % 300)) -eq 0 ] && log "waiting: vLLM idle ${idle}s/${QUIET_SECS}s (waited ${waited}s)"
    sleep 30
    waited=$((waited + 30))
done

{
    echo "date_utc: $(date -u +%FT%TZ)"
    echo "mode: one-shot engine --profile (run_profile(2048), exits after)"
    echo "vllm_idle_secs_at_start: $(vllm_idle_secs)"
} > "$OUT/env.txt"

# Stop the running service FIRST: a one-shot profile run loads a second engine
# copy; two engines in unified memory would risk OOM. Restore at the end.
PREV_PROFILE="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.service" }}' efestoai-thor-qwen4 2>/dev/null || true)"
case "$PREV_PROFILE" in
    pico-*) PREV_PROFILE="${PREV_PROFILE#pico-}" ;;
    *)       PREV_PROFILE="" ;;
esac
log "stopping pico service (profile was: ${PREV_PROFILE:-none}) — second engine would OOM"
docker compose --profile standard --profile uncensored --profile production down > /dev/null 2>&1

log "running one-shot profile (model load included; up to 30 min)"
timeout 1800 docker compose --profile standard run --rm \
    -e PICO_EXTRA_ARGS="--profile" pico-standard \
    > "$OUT/profile-run.log" 2>&1
rc=$?
log "profile run exit=$rc"
{
    echo "exit_code: $rc"
    echo "vllm_idle_secs_at_end: $(vllm_idle_secs)"
} >> "$OUT/env.txt"

grep -E "^\[profile\]|^\[PHASE0|=== |ms$|Ms\b" "$OUT/profile-run.log" | head -60 > "$OUT/profile-summary.txt" 2>/dev/null

RESTORE_PROFILE="${PREV_PROFILE:-standard}"
log "restoring baseline service (profile=$RESTORE_PROFILE)"
if PICO_PORT="${PICO_PORT:-8030}" make up PROFILE="$RESTORE_PROFILE" > "$OUT/restore.log" 2>&1; then
    log "baseline restored"
else
    log "WARN: baseline restore failed — see $OUT/restore.log"
fi

log "DONE — results in $OUT"
exit 0