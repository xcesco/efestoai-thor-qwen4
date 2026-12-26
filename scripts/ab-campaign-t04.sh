#!/usr/bin/env bash
# ab-campaign-t04.sh — Campagna A/B di T04 (Epic #21): finestre candidate
# vs baseline congelata, procedura DISTACCATA con watchdog e rollback
# automatico (indipendente dalla sessione Claude Code).
#
# Uso:  ./scripts/ab-campaign-t04.sh <run-id> [fasi...]
#   fasi (default: b1-4slot b1-8slot-parity b2-off-4slot):
#     b1-4slot         candidato 4 slot, subspace AUTO (on), key-file
#     b1-8slot-parity  candidato 8 slot (parità stretta con la baseline A)
#     b2-off-4slot     candidato 4 slot, PICO_QWEN4_SUBSPACE=off (standard)
#
# Per ogni fase: stop baseline (docker stop efestoai-thor-qwen4) ->
# docker run candidato su :8011 -> wait /health (WATCHDOG_S) ->
# BENCH_FULL=1 run-benchmark.sh -> stop candidato.
# alla fine (anche su errore, via trap): docker start baseline + wait /health
# + log RESTORED/FAILED. Exit 0 solo se tutte le fasi e il restore ok.
#
# Env: IMAGE (default efestoai-thor-qwen4:1.1.0-rc1),
#      BENCH_REPLICATES (default 3), WARMUP (default 1),
#      WATCHDOG_S (default 1500 per fase: cold load ~7 min + warmup + bench),
#      PORT (default 8011), RESULTS_ROOT (default $PWD/benchmarks/results).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

RUN_ID="${1:?uso: ab-campaign-t04.sh <run-id> [fasi...]}"
shift || true
PHASES=("${@:-b1-4slot b1-8slot-parity b2-off-4slot}")
[ "${PHASES[0]}" = "b1-4slot b1-8slot-parity b2-off-4slot" ] && \
    PHASES=(b1-4slot b1-8slot-parity b2-off-4slot)

IMAGE="${IMAGE:-efestoai-thor-qwen4:1.1.0-rc1}"
REPLICATES="${BENCH_REPLICATES:-3}"
WARMUP="${WARMUP:-1}"
WATCHDOG_S="${WATCHDOG_S:-1500}"
PORT="${PORT:-8011}"
RESULTS_ROOT="${RESULTS_ROOT:-$ROOT/benchmarks/results}"
BASELINE_CONTAINER="${BASELINE_CONTAINER:-efestoai-thor-qwen4}"
KEYFILE_DIR="${KEYFILE_DIR:-$ROOT/.ab-keyfile}"
OUT="$RESULTS_ROOT/$RUN_ID"
LOG="$OUT/ab-campaign.log"
mkdir -p "$OUT" "$KEYFILE_DIR"
: > "$LOG"

log() { printf '%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "$LOG"; }

# Key file 0600 (stessa chiave del .env live: il candidato serve lo stesso
# alias 'qwen4'; la chiave qui è solo per smoke interno della finestra).
AB_KEY="${AB_KEY:-ab-t01-smoke-key}"
printf '%s' "$AB_KEY" > "$KEYFILE_DIR/api-key"
chmod 600 "$KEYFILE_DIR/api-key"

CAND_CONTAINER="efestoai-ab-cand"
RESTORED=0
FAILED=0

restore_baseline() {
    if [ "$RESTORED" = "1" ]; then return; fi
    log "RESTORE: docker start $BASELINE_CONTAINER"
    docker start "$BASELINE_CONTAINER" >> "$LOG" 2>&1
    local end=$((SECONDS + 120))
    while [ $SECONDS -lt $end ]; do
        if curl -fsS -m 3 "http://127.0.0.1:8000/health" >/dev/null 2>&1; then
            RESTORED=1; log "RESTORE: baseline healthy su :8000"; return
        fi
        sleep 5
    done
    log "RESTORE: TIMEOUT 120s sulla health baseline"
}

cleanup() {
    local rc=$?
    docker rm -f "$CAND_CONTAINER" >> "$LOG" 2>&1 || true
    if [ "$FAILED" != "0" ] || [ "$rc" != "0" ]; then
        log "TRAP: fase fallita (rc=$rc) — restore baseline"
        restore_baseline
        log "CAMIGNA: FAILED (rc=$rc)"
        exit 1
    fi
    restore_baseline
    log "CAMIGNA: OK — tutte le fasi completate, baseline ripristinata"
}
trap cleanup EXIT

stop_baseline() {
    docker stop "$BASELINE_CONTAINER" >> "$LOG" 2>&1 \
        && log "baseline fermata (finestraGPU libera)" \
        || log "ATTENZIONE: stop baseline fallito"
}

start_candidate() {
    local slots="$1" subspace_env="$2"
    docker rm -f "$CAND_CONTAINER" >> "$LOG" 2>&1 || true
    # shellcheck disable=SC2086
    docker run -d --name "$CAND_CONTAINER" --gpus all \
        -p "127.0.0.1:$PORT:8000" \
        -v "$ROOT/models:/models:ro" \
        -v "$KEYFILE_DIR:/run/secrets:ro" \
        -e PICO_MODEL_DIR=/models/Qwen4-35B-A3B-NVFP4 \
        -e PICO_DFLASH2_DIR=/models/Qwen4-35B-A3B-DFlash2-Agent \
        -e PICO_MAX_SLOTS="$slots" \
        -e PICO_MAX_CONTEXT=262144 \
        -e PICO_ALIAS=qwen4 \
        -e PICO_API_KEY_FILE=/run/secrets/api-key \
        -e PICO_PLE_CACHE_MB=512 \
        $subspace_env \
        "$IMAGE" >> "$LOG" 2>&1 \
        || { log "ERRORE: docker run candidato"; return 1; }
    local end=$((SECONDS + WATCHDOG_S))
    while [ $SECONDS -lt $end ]; do
        if curl -fsS -m 3 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
            log "candidato healthy su :$PORT (slots=$slots) in $((WATCHDOG_S - end + SECONDS))s"
            docker logs "$CAND_CONTAINER" 2>>"$LOG" | grep -E 'Engine ready|subspace' | tail -2 >> "$LOG"
            return 0
        fi
        sleep 10
    done
    log "WATCHDOG: candidato NON healthy dopo ${WATCHDOG_S}s"
    docker logs --tail 5 "$CAND_CONTAINER" >> "$LOG" 2>&1
    return 1
}

run_phase() {
    local phase="$1" slots="$2" subspace_env="$3"
    log "=== FASE $phase (slots=$slots) ==="
    stop_baseline
    if ! start_candidate "$slots" "$subspace_env"; then
        FAILED=1; return 1
    fi
    local rdir="$OUT/$phase"
    if BENCH_FULL=1 BENCH_REPLICATES="$REPLICATES" BENCH_WARMUP="$WARMUP" \
       PICO_PORT="$PORT" PICO_API_KEY="$AB_KEY" \
       ./scripts/run-benchmark.sh "$rdir" "$RUN_ID-$phase" >> "$LOG" 2>&1; then
        log "FASE $phase: benchmark OK -> $rdir"
    else
        log "FASE $phase: benchmark FAILED"
        FAILED=1; return 1
    fi
    docker rm -f "$CAND_CONTAINER" >> "$LOG" 2>&1 || true
}

log "AVVIO campagna A/B $RUN_ID (image=$IMAGE, replicate=$REPLICATES, watchdog=${WATCHDOG_S}s/fase)"
for p in "${PHASES[@]}"; do
    case "$p" in
        b1-4slot)        run_phase "$p" 4 "" ;;
        b1-8slot-parity) run_phase "$p" 8 "" ;;
        b2-off-4slot)    run_phase "$p" 4 "-e PICO_QWEN4_SUBSPACE=off" ;;
        *) log "FASE sconosciuta: $p (skip)";;
    esac
done
exit 0