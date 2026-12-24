#!/usr/bin/env bash
# stop.sh — interrompe manualmente la campagna e ripristina il servizio
# originale (D00 produzione). Il finally dell'orchestratore esegue il restore
# completo (verifiche + bench breve); qui si ripristina solo se l'orchestratore
# è morto senza completarlo.
# Uso:  bash exp/stop.sh
set -u
EXP="$(cd "$(dirname "$0")" && pwd)"
PID="$(cat "$EXP/state/orchestrator.pid" 2>/dev/null || true)"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    echo "[$(ts)] stop.sh: SIGTERM all'orchestrator pid $PID"
    kill -TERM "$PID"
    for i in $(seq 1 90); do
        kill -0 "$PID" 2>/dev/null || break
        sleep 5
    done
    if kill -0 "$PID" 2>/dev/null; then
        echo "[$(ts)] stop.sh: TERM ignorato dopo 450s -> SIGKILL"
        kill -KILL "$PID" 2>/dev/null || true
        sleep 5
    fi
fi

status="$(python3 -I -c 'import json,sys
try:
    print(json.load(open(sys.argv[1])).get("status","?"))
except Exception:
    print("?")' "$EXP/state/state.json" 2>/dev/null || echo "?")"
echo "[$(ts)] stop.sh: stato campagna = $status"
if [ "$status" = "done" ] || [ "$status" = "restored-after-failure" ]; then
    echo "[$(ts)] stop.sh: orchestratore ha già ripristinato il servizio"
    exit 0
fi
exec bash "$EXP/restore.sh"