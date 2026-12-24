#!/usr/bin/env bash
# restore.sh — ripristino della configurazione di produzione ORIGINALE (D00).
# Idempotente: ferma il container sperimentale/attuale e riporta Pico in
# produzione (profile production, drafter di default, repo principale).
# Utilizzabile manualmente in qualsiasi momento:  bash exp/restore.sh
set -u
MAIN="/home/odino/git/pico-qwen4"
PORT="${PICO_PORT:-8000}"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

echo "[$(ts)] restore: stop/rm container corrente (pico-qwen4)"
docker stop -t 30 pico-qwen4 >/dev/null 2>&1 || true
docker rm pico-qwen4 >/dev/null 2>&1 || true

echo "[$(ts)] restore: make up PROFILE=production PORT=$PORT (repo principale)"
cd "$MAIN" || { echo "[$(ts)] restore: FATAL repo principale assente" >&2; exit 2; }
make up PROFILE=production PORT="$PORT" HOST=0.0.0.0 || {
    echo "[$(ts)] restore: FATAL make up rc=$?" >&2
    exit 1
}

echo "[$(ts)] restore: attesa health (max 15 min)"
for i in $(seq 1 90); do
    if curl -fsS -m 5 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
        echo "[$(ts)] restore: healthy"
        exit 0
    fi
    sleep 10
done
echo "[$(ts)] restore: WARN health non raggiunto entro 15 min" >&2
exit 1