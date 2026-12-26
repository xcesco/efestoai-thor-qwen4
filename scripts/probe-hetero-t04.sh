#!/usr/bin/env bash
# probe-hetero-t04.sh — prova 4 sessioni disomogenee sul candidato (Epic #21/T04):
# 1×256K + 1×128K + 1×32K + 1×8K in concorrenza su 4 slot, criterio di
# accettazione #25 ("sessioni disomogenee (256K + 3x64/128K)").
#
# Procedura distaccata come ab-campaign-t04.sh: stop baseline -> docker run
# candidato su :8011 (4 slot, subspace AUTO, key-file) -> wait /health ->
# probe Python (4 richieste concorrenti, greedy seed=7) -> rm candidato ->
# restore baseline (trap EXIT, anche su errore).
#
# Uso: ./scripts/probe-hetero-t04.sh [run-id]
# Env: IMAGE, PORT (8011), WATCHDOG_S (900), RESULTS_ROOT, AB_KEY,
#      BASELINE_CONTAINER.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

RUN_ID="${1:-20261226-t04-hetero}"
IMAGE="${IMAGE:-efestoai-thor-qwen4:1.1.0-rc1}"
PORT="${PORT:-8011}"
WATCHDOG_S="${WATCHDOG_S:-900}"
RESULTS_ROOT="${RESULTS_ROOT:-$ROOT/benchmarks/results}"
BASELINE_CONTAINER="${BASELINE_CONTAINER:-efestoai-thor-qwen4}"
KEYFILE_DIR="${KEYFILE_DIR:-$ROOT/.ab-keyfile}"
AB_KEY="${AB_KEY:-ab-t01-smoke-key}"
CAND_CONTAINER="efestoai-ab-cand"

OUT="$RESULTS_ROOT/$RUN_ID"
LOG="$OUT/probe.log"
mkdir -p "$OUT" "$KEYFILE_DIR"
: > "$LOG"
log() { printf '%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "$LOG"; }

RESTORED=0
cleanup() {
    local rc=$?
    if [ "$RESTORED" != "1" ]; then
        log "TRAP: restore baseline (rc=$rc)"
        docker rm -f "$CAND_CONTAINER" >> "$LOG" 2>&1 || true
        docker start "$BASELINE_CONTAINER" >> "$LOG" 2>&1 || true
        local end=$((SECONDS + 120))
        while [ $SECONDS -lt $end ]; do
            curl -fsS -m 3 "http://127.0.0.1:8000/health" >/dev/null 2>&1 \
                && { RESTORED=1; log "RESTORE: baseline healthy su :8000"; return; }
            sleep 5
        done
        log "RESTORE: TIMEOUT 120s sulla health baseline"
    fi
}
trap cleanup EXIT

log "AVVIO probe eterogeneo $RUN_ID (image=$IMAGE)"
docker stop "$BASELINE_CONTAINER" >> "$LOG" 2>&1 \
    && log "baseline fermata (finestra GPU libera)" \
    || log "ATTENZIONE: stop baseline fallito"

docker rm -f "$CAND_CONTAINER" >> "$LOG" 2>&1 || true
# shellcheck disable=SC2086
docker run -d --name "$CAND_CONTAINER" --gpus all \
    -p "127.0.0.1:$PORT:8000" \
    -v "$ROOT/models:/models:ro" \
    -v "$KEYFILE_DIR:/run/secrets:ro" \
    -e PICO_MODEL_DIR=/models/Qwen4-35B-A3B-NVFP4 \
    -e PICO_DFLASH2_DIR=/models/Qwen4-35B-A3B-DFlash2-Agent \
    -e PICO_MAX_SLOTS=4 \
    -e PICO_MAX_CONTEXT=262144 \
    -e PICO_ALIAS=qwen4 \
    -e PICO_API_KEY_FILE=/run/secrets/api-key \
    -e PICO_PLE_CACHE_MB=512 \
    "$IMAGE" >> "$LOG" 2>&1 \
    || { log "ERRORE: docker run candidato"; exit 1; }

end=$((SECONDS + WATCHDOG_S))
while [ $SECONDS -lt $end ]; do
    curl -fsS -m 3 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && break
    sleep 10
done
if [ $SECONDS -ge $end ]; then
    log "WATCHDOG: candidato NON healthy dopo ${WATCHDOG_S}s"
    docker logs --tail 5 "$CAND_CONTAINER" >> "$LOG" 2>&1
    exit 1
fi
log "candidato healthy su :$PORT (slots=4) in $((end - SECONDS))s residui"
docker logs "$CAND_CONTAINER" 2>&1 | grep -E 'Engine ready|subspace' | tail -2 >> "$LOG"

PICO_PORT="$PORT" PICO_API_KEY="$AB_KEY" \
PICO_WORKLOAD_DIR="$ROOT/benchmarks/workloads" \
PROBE_JSON="$OUT/probe.json" \
python3 - <<'PYEOF' 2>&1 | tee -a "$LOG"
import json, os, time, urllib.request, urllib.error, concurrent.futures as cf

port = os.environ["PICO_PORT"]
key = os.environ["PICO_API_KEY"]
wdir = os.environ["PICO_WORKLOAD_DIR"]
BASE = f"http://127.0.0.1:{port}"

def wl(name):
    d = json.load(open(f"{wdir}/{name}.json"))
    return d

SESSIONS = [
    ("hetero-256k", "longctx_262144_seed7_p25"),
    ("hetero-128k", "longctx_131072"),
    ("hetero-32k",  "longctx_32768"),
    ("hetero-8k",   "longctx_8192"),
]

def run_session(tag, wname):
    w = wl(wname)
    body = {
        "model": "qwen4",
        "messages": [{"role": "user", "content": w["prompt"]}],
        "max_tokens": 36,
        "temperature": 0,
        "seed": 7,
        "stream": True,
    }
    req = urllib.request.Request(
        f"{BASE}/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json",
                 "Authorization": f"Bearer {key}"},
    )
    t0 = time.monotonic()
    ttft = None
    ntok = 0
    with urllib.request.urlopen(req, timeout=600) as r:
        if r.status != 200:
            return {"tag": tag, "status": r.status}
        for raw in r:
            line = raw.decode().strip()
            if not line.startswith("data:"):
                continue
            payload = line[5:].strip()
            if payload == "[DONE]":
                break
            try:
                chunk = json.loads(payload)
            except json.JSONDecodeError:
                continue
            for ch in chunk.get("choices", []):
                delta = ch.get("delta", {})
                if delta.get("content") and ttft is None:
                    ttft = time.monotonic() - t0
                if delta.get("content"):
                    ntok += 1
    wall = time.monotonic() - t0
    return {"tag": tag, "workload": wname, "status": 200,
            "wall_s": round(wall, 3),
            "ttft_s": round(ttft, 3) if ttft else None,
            "delta_tokens": ntok,
            "decode_tps": round(ntok / max(wall - (ttft or 0), 1e-6), 2)}

results = []
with cf.ThreadPoolExecutor(max_workers=4) as ex:
    futs = {ex.submit(run_session, tag, w): tag for tag, w in SESSIONS}
    for f in cf.as_completed(futs):
        results.append(f.result())
results.sort(key=lambda r: r["tag"])
out = {"run_id": "hetero-probe", "sessions": results,
       "n_ok": sum(1 for r in results if r.get("status") == 200)}
print(json.dumps(out, indent=1))
with open(os.environ.get("PROBE_JSON", "probe.json"), "w") as f:
    json.dump(out, f, indent=1)
PYEOF

log "probe completato -> $OUT"