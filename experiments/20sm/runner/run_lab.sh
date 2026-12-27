#!/usr/bin/env bash
# ============================================================================
# run_lab.sh — runner autonomo del 20-SM Lab (Epic #30, T01).
#
# Uso:  ./runner/run_lab.sh <famiglia> [args-del-lab...]
#      famiglia: df2 | gdn | moe | qsa | lm
#
# Responsabilità (contratto #31):
#   1. lock GPU sperimentale UNICO (flock su .gpu-lock): serializza T02–T04;
#   2. verifica servizio live efestoai-qwen4 (health + metriche) prima/dopo;
#   3. gate fail-closed memoria unificata (MemAvailable, SwapFree) + CUDA free
#      (il lab binario ripete il gate con cudaMemGetInfo);
#   4. build del lab (make) con log;
#   5. sampler di attività: polling /metrics (requests in_flight/running/total)
#      + tegrastats (clock/temp/power) durante il run -> evidenza contaminazione;
#   6. esecuzione con CSV/manifest dentro results/<run-id>-<famiglia>/;
#   7. runner.env: run-id, timestamp, gate, delta richieste, esiti.
#
# Nessuna richiesta LLM viene inviata dal runner: osserva solo. Il servizio
# live non viene mai riavviato/modificato da qui.
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABDIR="$(cd "$HERE/.." && pwd)"
REPO="$(cd "$LABDIR/../.." && pwd)"

FAMILY="${1:-}"; [ -n "$FAMILY" ] || { echo "uso: run_lab.sh <df2|gdn|moe|qsa|lm> [args...]" >&2; exit 2; }
shift
BIN="$LABDIR/build/lab-$FAMILY"

RUN_ID="${RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)}"
RES="$LABDIR/results/$RUN_ID-$FAMILY"
# Collisione RUN_ID: due run consecutivi nello stesso secondo (risoluzione
# al secondo) condividono il direttorio e il secondo troncava CSV/manifest
# del primo (osservato nella campagna A/B qsa del 2026-12-27: 5 run, 4
# direttori — il run t1 B=1/511 perse i propri dati). Suffisso se esiste.
_rn=1
while [ -e "$RES" ]; do
    RES="$LABDIR/results/${RUN_ID}r$((++_rn))-$FAMILY"
done
mkdir -p "$RES"

SERVICE="${SERVICE:-efestoai-qwen4}"
PORT="${PORT:-8000}"
API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$REPO/.env" 2>/dev/null | head -1 || true)"

MIN_AVAIL_MB="${MIN_AVAIL_MB:-8192}"    # margine conservativo su MemAvailable
MIN_SWAPFREE_MB="${MIN_SWAPFREE_MB:-4096}"
SAMPLE_INTERVAL="${SAMPLE_INTERVAL:-2}" # secondi tra campane del sampler

log() { printf '[run_lab %s] %s\n' "$(date -u +%H:%M:%SZ)" "$*" | tee -a "$RES/runner.log"; }

fail_gate() { log "GATE FAIL: $*"; echo "$1" > "$RES/GATE"; exit 3; }

# ---- 1. lock GPU sperimentale unico ----------------------------------------
exec 9>"$LABDIR/.gpu-lock"
if ! flock -n 9; then
    log "GPU lock occupata da un altro esperimento — rinviare (exit 4)"
    exit 4
fi
log "lock GPU sperimentale acquisita (pid $$)"

# ---- 2. servizio live: health + metriche prima ------------------------------
health_before="$(curl -s -m 5 "http://127.0.0.1:$PORT/health" || echo UNREACHABLE)"
log "health before: $(echo "$health_before" | head -c 120)"
case "$health_before" in *'"status":"ok"'*) ;; *) log "ATTENZIONE: servizio non healthy";; esac

metrics() {
    curl -s -m 5 -H "Authorization: Bearer $API_KEY" "http://127.0.0.1:$PORT/metrics" 2>/dev/null || true
}
req_total() { # somma pico_qwen4_requests_total (contatore)
    metrics | awk '/^pico_qwen4_requests_total/ {s+=$NF} END {printf "%.0f", s+0}'
}
inflight_snapshot() {
    metrics | awk '/^pico_qwen4_requests_(in_flight|running|waiting|prefilling|decoding) / {printf "%s=%s ", $1, $NF}'
}
REQ_BEFORE="$(req_total)"
log "requests_total before: $REQ_BEFORE"

# ---- 3. gate memoria host ---------------------------------------------------
AVAIL_KB="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
SWAPFREE_KB="$(awk '/^SwapFree:/ {print $2}' /proc/meminfo)"
AVAIL_MB=$((AVAIL_KB / 1024)); SWAPFREE_MB=$((SWAPFREE_KB / 1024))
log "MemAvailable=${AVAIL_MB} MiB SwapFree=${SWAPFREE_MB} MiB (min ${MIN_AVAIL_MB}/${MIN_SWAPFREE_MB})"
[ "$AVAIL_MB" -ge "$MIN_AVAIL_MB" ] || fail_gate "MemAvailable $AVAIL_MB < $MIN_AVAIL_MB MiB"
[ "$SWAPFREE_MB" -ge "$MIN_SWAPFREE_MB" ] || fail_gate "SwapFree $SWAPFREE_MB < $MIN_SWAPFREE_MB MiB"

# ---- 4. build ----------------------------------------------------------------
log "build lab-$FAMILY..."
if ! make -C "$LABDIR" "lab-$FAMILY" >"$RES/build.log" 2>&1; then
    log "BUILD FAIL (vedi build.log)"; echo build > "$RES/GATE"; exit 5
fi
[ -x "$BIN" ] || { log "binario mancino: $BIN"; exit 5; }
git -C "$REPO" rev-parse HEAD > "$RES/git-sha" 2>/dev/null || echo unknown > "$RES/git-sha"
git -C "$REPO" rev-parse --abbrev-ref HEAD > "$RES/git-branch" 2>/dev/null || echo unknown > "$RES/git-branch"

# ---- 5. sampler attività (metrics + tegrastats) ------------------------------
SAMPLER_PID=""
start_sampler() {
    # 9>&-: il sampler (e i figli timeout/sleep) NON deve ereditare il fd del
    # lock GPU — altrimenti un orfano lo tiene aperto fino a SAMPLE_INTERVAL
    # dopo la fine del run e il run successivo fallisce flock -n (exit 4).
    (
        exec 9>&-
        while :; do
            printf '%s %s\n' "$(date -u +%H:%M:%S)" "$(inflight_snapshot)" >> "$RES/activity.log" 2>/dev/null || true
            timeout 2 tegrastats 2>/dev/null | tail -1 >> "$RES/tegrastats.log" 2>/dev/null || true
            sleep "$SAMPLE_INTERVAL"
        done
    ) &
    SAMPLER_PID=$!
}
stop_sampler() { [ -n "$SAMPLER_PID" ] && kill "$SAMPLER_PID" 2>/dev/null || true; wait "$SAMPLER_PID" 2>/dev/null || true; }

# ---- 6. esecuzione -----------------------------------------------------------
log "run: $BIN $* --csv $RES/$FAMILY.csv --manifest $RES/manifest.json"
start_sampler
set +e
"$BIN" "$@" \
    --csv "$RES/$FAMILY.csv" \
    --manifest "$RES/manifest.json" \
    --sha "$(cat "$RES/git-sha")" \
    --branch "$(cat "$RES/git-branch")" 2>&1 | tee "$RES/stdout.log"
LAB_RC=${PIPESTATUS[0]}
set -e
stop_sampler

# ---- 7. dopo: richieste, health, esito ---------------------------------------
REQ_AFTER="$(req_total)"
REQ_DELTA=$((REQ_AFTER - REQ_BEFORE))
health_after="$(curl -s -m 5 "http://127.0.0.1:$PORT/health" || echo UNREACHABLE)"
log "requests_total after: $REQ_AFTER (delta durante il run: $REQ_DELTA)"
log "health after: $(echo "$health_after" | head -c 120)"
log "lab rc=$LAB_RC"

{
    echo "run_id=$RUN_ID"
    echo "family=$FAMILY"
    echo "started_utc=$RUN_ID"
    echo "finished_utc=$(date -u +%Y%m%dT%H%M%SZ)"
    echo "mem_available_mb_before=$AVAIL_MB"
    echo "swapfree_mb_before=$SWAPFREE_MB"
    echo "requests_total_before=$REQ_BEFORE"
    echo "requests_total_after=$REQ_AFTER"
    echo "requests_delta_during_run=$REQ_DELTA"
    echo "health_before=$(echo "$health_before" | head -c 200)"
    echo "health_after=$(echo "$health_after" | head -c 200)"
    echo "lab_rc=$LAB_RC"
    echo "service=$SERVICE port=$PORT"
    echo "git_sha=$(cat "$RES/git-sha")"
    echo "git_branch=$(cat "$RES/git-branch")"
} > "$RES/runner.env"

if [ "$LAB_RC" -ne 0 ]; then
    log "run TERMINATO con rc=$LAB_RC (3=gate memoria, 4=lock, 5=build, 1=cmp fail, 2=arg)"
else
    log "run OK — risultati in $RES"
fi
exit "$LAB_RC"