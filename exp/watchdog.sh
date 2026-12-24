#!/usr/bin/env bash
# watchdog.sh — indipendente dall'orchestratore (processo separato, setsid).
# Rileva: (a) arresto anomalo dell'orchestratore (pid morto) -> restore D00;
#         (b) hang (state.json fermo oltre HANG_LIMIT con status=running)
#             -> SIGTERM, poi restore se il finally non ha ripristinato.
# One-shot: esce dopo aver agito (o se l'orchestratore è sano/terminato bene).
set -u
EXP="$(cd "$(dirname "$0")" && pwd)"
STATE="$EXP/state/state.json"
PIDF="$EXP/state/orchestrator.pid"
INTERVAL="${WATCHDOG_INTERVAL:-30}"
HANG_LIMIT="${WATCHDOG_HANG_LIMIT:-7200}"
REST_LOG="$EXP/logs/restore-watchdog.log"
WLOG="$EXP/logs/watchdog.log"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[$(ts)] $*" | tee -a "$WLOG" >&2; }

state_field() {
    python3 -I -c 'import json,sys
try:
    d = json.load(open(sys.argv[1]))
    print(d.get(sys.argv[2], "?"))
except Exception:
    print("?")' "$STATE" "$1" 2>/dev/null || echo "?"
}

do_restore() {
    log "restore D00 dal watchdog..."
    if bash "$EXP/restore.sh" >>"$REST_LOG" 2>&1; then
        log "restore OK"
    else
        log "restore FALLITO (vedi $REST_LOG)"
    fi
}

mark_state() {
    python3 -I -c 'import json,sys,datetime
p = sys.argv[1]
try:
    d = json.load(open(p))
    d["status"] = sys.argv[2]
    d["updated_utc"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    json.dump(d, open(p, "w"), indent=1, ensure_ascii=False)
except Exception:
    pass' "$STATE" "$1" 2>/dev/null || true
}

log "watchdog avviato (interval=${INTERVAL}s hang_limit=${HANG_LIMIT}s)"
while true; do
    sleep "$INTERVAL"
    pid="$(cat "$PIDF" 2>/dev/null || true)"
    status="$(state_field status)"
    if [ -z "$pid" ]; then
        log "orchestrator.pid vuoto: esco"
        exit 0
    fi
    if kill -0 "$pid" 2>/dev/null; then
        # orchestratore vivo: cerca hang
        upd="$(state_field updated_utc)"
        if [ "$upd" != "?" ] && [ -n "$upd" ]; then
            now=$(date +%s)
            upd_s=$(date -d "$upd" +%s 2>/dev/null || echo "$now")
            age=$(( now - upd_s ))
            if [ "$age" -gt "$HANG_LIMIT" ] && [ "$status" = "running" ]; then
                log "HANG: orchestrator pid $pid fermo da ${age}s -> SIGTERM"
                kill -TERM "$pid" 2>/dev/null || true
                sleep 90
                if kill -0 "$pid" 2>/dev/null; then
                    log "TERM ignorato -> SIGKILL"
                    kill -KILL "$pid" 2>/dev/null || true
                    sleep 10
                fi
                status="$(state_field status)"
                if [ "$status" != "done" ] && [ "$status" != "restored-after-failure" ]; then
                    do_restore
                    mark_state "restored-by-watchdog"
                fi
                exit 0
            fi
        fi
        continue
    fi
    # orchestratore morto
    if [ "$status" = "done" ] || [ "$status" = "restored-after-failure" ]; then
        log "orchestrator morto ma status=$status: nessun restore necessario"
        exit 0
    fi
    log "ARRESTO ANOMALO: orchestrator pid $pid morto, status=$status -> restore D00"
    do_restore
    mark_state "restored-by-watchdog"
    exit 0
done