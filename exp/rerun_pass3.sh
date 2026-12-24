#!/usr/bin/env bash
# rerun_pass3.sh — terzo passaggio della rigenerazione: REF-NOSPEC con
# pavimento budget 2048 (section_ref: altrimenti il thinking consuma
# max_tokens e ref/candidati restano parzialmente vuoti) + suite complete
# dei 3 candidati + restore + report. Stessa struttura di
# rerun_candidates.sh, più lo step REF-NOSPEC (--ref-mode) iniziale.
set -u
cd /home/odino/git/pico-qwen4-exp || exit 2
# .env del worktree: PICO_API_KEY serve al client bench_suite (401 senza),
# PICO_PORT ecc. vengono ereditati da docker compose. Come l'orchestrator.
set -a
. ./.env
set +a
export PICO_BENCH_HOST=127.0.0.1
RES=benchmarks/results/df2-exp-20261222
RUN_ID=df2-exp-20261222
LOG="$RES/rerun3.log"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[$(ts)] $*" | tee -a "$LOG"; }

wait_ready() {   # max 900s: marker "Engine ready" scritto su stderr
    local i=0
    while [ "$i" -lt 90 ]; do
        if docker logs pico-qwen4 2>&1 | grep -q "Engine ready"; then
            return 0
        fi
        sleep 10; i=$((i + 1))
    done
    return 1
}

boot() {   # $1 = PICO_DFLASH2_NAME ("spec-off" -> --no-dflash)
    local drafter=$1
    log "stop/rm container"
    docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
    docker rm pico-qwen4 >/dev/null 2>&1 || true
    if [ "$drafter" = "spec-off" ]; then
        log "compose up (spec-off: --no-dflash)"
        PICO_EXTRA_ARGS="--no-dflash" docker compose --profile production up -d \
            >>"$RES/rerun3-ref.log" 2>&1 || { log "FATAL compose rc=$?"; return 1; }
    else
        log "compose up (drafter=$drafter)"
        PICO_DFLASH2_NAME="$drafter" docker compose --profile production up -d \
            >>"$RES/rerun3-ref.log" 2>&1 || { log "FATAL compose rc=$?"; return 1; }
    fi
    log "attesa Engine ready"
    wait_ready || { log "FATAL boot timeout (900s)"; return 1; }
    log "drafter -> $(docker logs pico-qwen4 2>&1 | grep 'dflash2=' | tail -1)"
}

stop_rm() {
    docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
    docker rm pico-qwen4 >/dev/null 2>&1 || true
}

run_suite() {   # $1 = candidate id, $2 = log tag, $3... = flag extra
    local cid=$1 tag=$2 rc
    shift 2
    log "$cid: bench_suite $*"
    python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 \
        --candidate "$cid" --out "$RES/$cid" --run-id "$RUN_ID" --replicates 3 \
        "$@" >>"$RES/rerun3-$tag.log" 2>&1
    rc=$?
    log "$cid: rc=$rc"
    stop_rm
    return "$rc"
}

log "=== rerun pass 3 (ref budget 2048 + candidati) ==="
if boot spec-off; then
    run_suite REF-NOSPEC ref --ref-mode || log "REF-NOSPEC: FAILED (si procede)"
else
    log "REF-NOSPEC: FATAL boot (si procede)"
    stop_rm
fi

run_cand() {
    local cid=$1 drafter=$2
    if boot "$drafter"; then
        run_suite "$cid" "$cid" || log "$cid: FAILED (si procede)"
    else
        log "$cid: FATAL boot (si procede)"
        stop_rm
    fi
}

run_cand D00 Qwen4-35B-A3B-DFlash2-Agent
run_cand D01 Qwen4-35B-A3B-DFlash2-Agent
run_cand D02 Qwen4-35B-A3B-DFlash2-v1

log "restore.sh (produzione originale)"
bash exp/restore.sh >"$RES/rerun3-restore.log" 2>&1
log "restore rc=$?"

log "make_report.py"
python3 -I exp/make_report.py --results-dir "$RES" --run-id "$RUN_ID" \
    >>"$RES/rerun3-report.log" 2>&1
log "report rc=$?"
log "=== pass 3 completato ==="