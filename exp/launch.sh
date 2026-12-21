#!/usr/bin/env bash
# launch.sh — avvia orchestratore + watchdog in modo persistente
# (setsid + nohup: sopravvivono a disconnessione SSH, terminale e client
# Claude Code). Deterministico: nessuna chiamata a un LLM.
#
# Uso:  RUN_ID=df2-exp-20261222 LAUNCH_DELAY=120 bash exp/launch.sh [--quick]
#       (gli argomenti extra sono passed all'orchestrator, es. --quick)
set -euo pipefail
EXP="$(cd "$(dirname "$0")" && pwd)"
RUN_ID="${RUN_ID:-df2-exp-$(date +%Y%m%d)}"
DELAY="${LAUNCH_DELAY:-120}"

mkdir -p "$EXP/state" "$EXP/logs"

OLD="$(cat "$EXP/state/orchestrator.pid" 2>/dev/null || true)"
if [ -n "$OLD" ] && kill -0 "$OLD" 2>/dev/null; then
    echo "launch.sh: orchestratore già in esecuzione (pid $OLD)." >&2
    echo "  ferma con: bash $EXP/stop.sh" >&2
    exit 1
fi

echo ">>> Avvio orchestrator campagna $RUN_ID (launch_delay=${DELAY}s)..."
setsid nohup python3 -I "$EXP/orchestrator.py" --run-id "$RUN_ID" \
    --launch-delay "$DELAY" "$@" >> "$EXP/logs/orchestrator.log" 2>&1 &
echo $! > "$EXP/state/orchestrator.pid"

echo ">>> Avvio watchdog..."
setsid nohup bash "$EXP/watchdog.sh" >> "$EXP/logs/watchdog.log" 2>&1 &
echo $! > "$EXP/state/watchdog.pid"

sleep 2
echo
echo "Campagna $RUN_ID avviata:"
echo "  orchestrator pid : $(cat "$EXP/state/orchestrator.pid")"
echo "  watchdog pid     : $(cat "$EXP/state/watchdog.pid")"
echo "  log orchestratore: tail -f $EXP/logs/orchestrator.log"
echo "  log watchdog     : tail -f $EXP/logs/watchdog.log"
echo "  stato             : cat $EXP/state/state.json"
echo "  interrompere      : bash $EXP/stop.sh"
echo "  ripristino manuale: bash $EXP/restore.sh"