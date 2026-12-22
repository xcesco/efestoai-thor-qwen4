#!/usr/bin/env bash
# rerun_candidates.sh — rigenera le suite dei 3 candidati DOPO i fix del
# report (usage negli stream agentici OpenAI + lookup ref-greedy annidato).
# Replica la struttura del campaign: per candidato stop/rm -> compose up
# col drafter -> attesa "Engine ready" (stderr) -> bench_suite completa
# (replicates=3) -> stop/rm; poi restore.sh (produzione originale) e
# make_report.py. REF-NOSPEC NON viene rigenerato (il contenuto di
# ref-greedy.json è valido; rotta solo il lookup in section_quality).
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
LOG="$RES/rerun.log"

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

run_cand() {
    local cid=$1 drafter=$2 rc
    log "$cid: stop/rm container"
    docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
    docker rm pico-qwen4 >/dev/null 2>&1 || true
    log "$cid: compose up (drafter=$drafter)"
    PICO_DFLASH2_NAME="$drafter" docker compose --profile production up -d \
        >>"$RES/rerun-$cid.log" 2>&1 || { log "$cid: FATAL compose rc=$?"; return 1; }
    log "$cid: attesa Engine ready"
    if ! wait_ready; then
        log "$cid: FATAL boot timeout (900s)"
        return 1
    fi
    log "$cid: drafter -> $(docker logs pico-qwen4 2>&1 | grep 'dflash2=' | tail -1)"
    log "$cid: suite completa (replicates=3)"
    python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 \
        --candidate "$cid" --out "$RES/$cid" --run-id "$RUN_ID" --replicates 3 \
        >>"$RES/rerun-$cid.log" 2>&1
    rc=$?
    log "$cid: suite rc=$rc"
    docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
    docker rm pico-qwen4 >/dev/null 2>&1 || true
    return "$rc"
}

log "=== rerun candidati (post-fix report) ==="
run_cand D00 Qwen4-35B-A3B-DFlash2-Agent || log "D00: FAILED (si procede)"
run_cand D01 Qwen4-35B-A3B-DFlash2-Agent || log "D01: FAILED (si procede)"
run_cand D02 Qwen4-35B-A3B-DFlash2-v1 || log "D02: FAILED (si procede)"

log "restore.sh (produzione originale)"
bash exp/restore.sh >"$RES/rerun-restore.log" 2>&1
log "restore rc=$?"

log "make_report.py"
python3 -I exp/make_report.py --results-dir "$RES" --run-id "$RUN_ID" \
    >>"$RES/rerun-report.log" 2>&1
log "report rc=$?"
log "=== rerun completato ==="