#!/usr/bin/env bash
# rerun-v011-chain.sh — catena rerun drafter su motore v0.11.0 (2026-12-22).
# L'immagine :runtime è stata retaggata su v0.11.0 (93057cac067e): il compose
# del worktree (${PICO_IMAGE:-...:runtime}) usa quindi automaticamente il nuovo
# motore. La catena replica la metodologia della campagna originale:
#   1) archivio dataset agentico n11 v0.10.0 -> df2-agentic-n11-v010
#      (il driver n11 riscrive df2-agentic-n11)
#   2) campagna completa via orchestratore distaccato: preflight -> D00 ->
#      D01 -> D02 -> REF-NOSPEC -> restore -> restore-verify -> report
#      (RUN_ID=df2-v011-20261222, replicates=3)
#   3) rerun agentico n=11 (2 API x C1/C2/C4, 5 turni scripted) + aggregate
set -u
cd /home/odino/git/pico-qwen4-exp || exit 2
RES=benchmarks/results
LOG=exp/logs/chain-v011.log
mkdir -p exp/logs
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[$(ts)] $*" | tee -a "$LOG"; }

# 1. archivio dataset n11 v0.10.0 (prima di essere sovrascritto)
if [ -d "$RES/df2-agentic-n11" ] && [ ! -d "$RES/df2-agentic-n11-v010" ]; then
    log "archivio $RES/df2-agentic-n11 -> df2-agentic-n11-v010"
    cp -a "$RES/df2-agentic-n11" "$RES/df2-agentic-n11-v010"
fi

# 2. campagna completa (orchestratore + watchdog distaccati)
log "launch campagna RUN_ID=df2-v011-20261222"
RUN_ID=df2-v011-20261222 LAUNCH_DELAY=120 bash exp/launch.sh >>"$LOG" 2>&1
OPID=$(cat exp/state/orchestrator.pid)
log "orchestrator pid=$OPID — attendo completamento (max 3h)"
i=0
while kill -0 "$OPID" 2>/dev/null; do
    sleep 30; i=$((i + 1))
    if [ "$i" -ge 360 ]; then log "TIMEOUT 3h orchestratore (si procede)"; break; fi
done
log "orchestratore terminato; report: $(ls "$RES/df2-v011-20261222/report.md" 2>&1)"

# 3. rerun agentico n=11 + aggregate
log "rerun agentico n=11 su v0.11.0"
bash exp/rerun_agentic_n11.sh >>"$LOG" 2>&1
log "n11 rc=$?"
python3 -I exp/aggregate_n11.py "$RES/df2-agentic-n11" >>"$LOG" 2>&1
log "aggregate rc=$?"
log "=== CHAIN_V011_DRAFTERS_DONE ==="