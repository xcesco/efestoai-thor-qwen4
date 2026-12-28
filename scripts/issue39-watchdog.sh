#!/usr/bin/env bash
# issue39-watchdog.sh — watchdog esterno dell'orchestratore #39.
#
# Uso: nohup ./scripts/issue39-watchdog.sh <orchestrator-pid> <results-dir> &
#
# Finché l'orchestratore vive: annota l'età dell'heartbeat in watchdog.log
# (informativo; i timeout interni restano nell'orchestratore). Quando
# l'orchestratore MUORE (per qualsiasi causa, anche SIGKILL): garantisce il
# restore della produzione — down del candidato, docker start del container
# di produzione (config + slot originali intatti), health, smoke — e
# termina. Il restore dell'orchestratore stesso è idempotente.
set -u
PID="${1:?usage: issue39-watchdog.sh <pid> <results-dir>}"
RES="${2:?usage: issue39-watchdog.sh <pid> <results-dir>}"
BASE="${BASE:-http://127.0.0.1:8000}"
PROD_NAME=efestoai-qwen4
CAND_NAME=issue39-candidate
WL="$RES/watchdog.log"

wlog() { echo "[watchdog $(date -u +%FT%TZ)] $*" >>"$WL"; }

wlog "armed (orchestrator pid=$PID results=$RES)"
while kill -0 "$PID" 2>/dev/null; do
    age=$(( $(date +%s) - $(stat -c %Y "$RES/status.json" 2>/dev/null || echo 0) ))
    wlog "alive; heartbeat age ${age}s"
    sleep 120
done

wlog "orchestrator GONE — ensuring production restore"
# candidate down (compose project efestoai-issue39; docker rm -f per robustezza)
docker rm -f "$CAND_NAME" >>"$WL" 2>&1 || true
docker start "$PROD_NAME" >>"$WL" 2>&1 || true
i=0
while [ "$i" -lt 1200 ]; do
    curl -fsS -m 5 "$BASE/health" >/dev/null 2>&1 && break
    sleep 15; i=$((i + 15))
done
if curl -fsS -m 5 "$BASE/health" >/dev/null 2>&1; then
    wlog "production healthy after watchdog restore"
else
    wlog "WARN production NOT healthy after 1200s"
fi
{
    echo "=== watchdog restore $(date -u +%FT%TZ) ==="
    curl -fsS -m 10 "$BASE/health"; echo
    docker inspect "$PROD_NAME" --format 'status={{.State.Status}} started={{.State.StartedAt}} restarts={{.RestartCount}}'
} >>"$RES/inventory/post-restore.txt" 2>&1
wlog "done"