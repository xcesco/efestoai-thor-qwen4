#!/usr/bin/env bash
# rerun_agentic_n11.sh — suite agentica deterministica (5 turni scripted)
# con n=11 repliche per cella (2 API × C1/C2/C4) sui 3 candidati.
# Obiettivo: e2e per sessione (il task finisce prima?), token generati,
# completamento (tools_ok del turno rerun, json_ok, testo terminale).
# Out separato (df2-agentic-n11) per non toccare il dataset principale.
# Struttura di boot/restore copia di rerun_pass3.sh.
set -u
cd /home/odino/git/pico-qwen4-exp || exit 2
# .env del worktree: PICO_API_KEY serve al client bench_suite (401 senza).
set -a
. ./.env
set +a
export PICO_BENCH_HOST=127.0.0.1
RES=benchmarks/results/df2-agentic-n11
REPS=11
LOG="$RES/rerun-n11.log"
mkdir -p "$RES"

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

boot() {   # $1 = PICO_DFLASH2_NAME
    local drafter=$1
    log "stop/rm container"
    docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
    docker rm pico-qwen4 >/dev/null 2>&1 || true
    log "compose up (drafter=$drafter)"
    PICO_DFLASH2_NAME="$drafter" docker compose --profile production up -d \
        >>"$RES/compose.log" 2>&1 || { log "FATAL compose rc=$?"; return 1; }
    log "attesa Engine ready"
    wait_ready || { log "FATAL boot timeout (900s)"; return 1; }
    log "drafter -> $(docker logs pico-qwen4 2>&1 | grep 'dflash2=' | tail -1)"
}

stop_rm() {
    docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
    docker rm pico-qwen4 >/dev/null 2>&1 || true
}

run_cand() {
    local cid=$1 drafter=$2 rc
    if boot "$drafter"; then
        log "$cid: bench_suite --sections agentic --agentic-reps $REPS"
        python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 \
            --candidate "$cid" --out "$RES/$cid" --run-id agentic-n11 \
            --sections agentic --agentic-reps "$REPS" \
            >>"$RES/n11-$cid.log" 2>&1
        rc=$?
        log "$cid: rc=$rc"
        stop_rm
    else
        log "$cid: FATAL boot (si procede)"
        stop_rm
    fi
}

log "=== rerun agentico n=$REPS ==="
run_cand D00 Qwen4-35B-A3B-DFlash2-Agent
run_cand D01 Qwen4-35B-A3B-DFlash2-Agent
run_cand D02 Qwen4-35B-A3B-DFlash2-v1

log "restore.sh (produzione originale)"
bash exp/restore.sh >"$RES/restore.log" 2>&1
log "restore rc=$?"
log "=== n11 completato ==="