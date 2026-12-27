#!/usr/bin/env bash
# T02 4-slot phase + final restore, all in one detached script:
#   1. recreate efestoai-qwen4 with PICO_MAX_SLOTS=4 (shell env overrides
#      the live .env's 8) and wait healthy
#   2. pico-4slot campaign: throughput+speedbench at C4 (the issue's C4
#      extension; recipe-exact comparison vs vLLM max-num-seqs 4) +
#      longctx C1 (protocol comparability with pico-8slot)
#   3. C4 multi-session stress adapter on the 4-slot profile
#   4. final restore: plain `docker compose up -d` (back to 8 slots via
#      .env), wait healthy, smoke + identity verification #2
set -u
D=/home/odino/git/wt-epic26/t02/benchmarks/results/20261227-t02-campaign
TS="$D/inventory/switchover-timestamps.txt"
LOG="$D/phase-4slot.log"
KEY="$(sed -n 's/^PICO_API_KEY=//p' /home/odino/git/wt-epic26/t02/.env | head -1)"
MAIN=/home/odino/git/pico-qwen4
log() { echo "[$(date -u +%FT%TZ)] $*" | tee -a "$LOG"; }

wait_healthy() { # $1 = max iterations of 10s
  local st=unknown i
  for i in $(seq 1 "$1"); do
    st=$(docker inspect efestoai-qwen4 \
          --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
          2>/dev/null || echo unknown)
    [ "$st" = "healthy" ] && break
    sleep 10
  done
  echo "$st $i"
}

log "4SLOT PHASE START"

# --- 1. recreate with 4 slots -------------------------------------------
log "recreating efestoai-qwen4 with PICO_MAX_SLOTS=4"
( cd "$MAIN" && PICO_MAX_SLOTS=4 docker compose up -d ) >>"$LOG" 2>&1
echo "$(date -u +%FT%TZ) efestoai-qwen4 recreate PICO_MAX_SLOTS=4 (begin)" >>"$TS"
read -r st it < <(wait_healthy 150)
docker inspect efestoai-qwen4 \
  --format 'containerID={{.Id}} StartedAt={{.State.StartedAt}} RestartCount={{.RestartCount}}' \
  >>"$LOG" 2>&1
docker inspect efestoai-qwen4 \
  --format '{{range .Config.Env}}{{println .}}{{end}}' \
  | grep '^PICO_MAX_SLOTS=' >>"$LOG" 2>&1
log "4-slot container health=$st after ~$((it * 10))s"
echo "$(date -u +%FT%TZ) efestoai-qwen4 recreate PICO_MAX_SLOTS=4 (health=$st)" >>"$TS"
[ "$st" = "healthy" ] || { log "FATAL: 4-slot container not healthy"; exit 1; }

# --- 2. pico-4slot campaign ----------------------------------------------
log "pico-4slot campaign start (throughput+speedbench C4, longctx C1, rep3)"
( cd /home/odino/git/wt-epic26/t02 && \
  ./scripts/run-jetson-bench.sh "$D/pico-4slot" \
    --suites throughput,speedbench,longctx \
    --concurrency 4 --replicates 3 ) >>"$LOG" 2>&1
log "pico-4slot campaign exit=$?"

# --- 3. C4 stress on the 4-slot profile -----------------------------------
log "C4 longctx stress start (4-slot profile)"
PICO_API_KEY="$KEY" timeout 1700 python3 -I \
  "$D/adapters/longctx_c4_stress.py" http://127.0.0.1:8000 pico-4slot \
  --sizes 32768,131072 --sessions 4 \
  --out "$D/stress/pico-longctx-c4-4slot.json" >>"$LOG" 2>&1
log "C4 stress exit=$?"

# --- 4. final restore to 8 slots ------------------------------------------
log "final restore: docker compose up -d (PICO_MAX_SLOTS=8 via .env)"
( cd "$MAIN" && docker compose up -d ) >>"$LOG" 2>&1
echo "$(date -u +%FT%TZ) efestoai-qwen4 recreate PICO_MAX_SLOTS=8 (begin)" >>"$TS"
read -r st it < <(wait_healthy 150)
log "final restore health=$st after ~$((it * 10))s"
echo "$(date -u +%FT%TZ) efestoai-qwen4 recreate PICO_MAX_SLOTS=8 (health=$st)" >>"$TS"

V="$D/inventory/service-efestoai-post2.txt"
{
  echo "# restore verification #2 (final, 8 slots) — $(date -u +%FT%TZ)"
  echo "## /v1/models"
  curl -s -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/v1/models
  echo; echo "## openai chat smoke"
  curl -s -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
    -d '{"model":"qwen4","messages":[{"role":"user","content":"Reply with exactly: PICO-RESTORE-OK"}],"max_tokens":64,"temperature":0}' \
    http://127.0.0.1:8000/v1/chat/completions \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); ch=d["choices"][0]; print("content:",(ch["message"].get("content") or "")[:80],"| finish:",ch.get("finish_reason"),"| usage:",d.get("usage"))'
  echo "## anthropic messages smoke"
  curl -s -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
    -H "anthropic-version: 2023-06-01" \
    -d '{"model":"qwen4","max_tokens":256,"messages":[{"role":"user","content":"Reply with exactly: ANTHROPIC-RESTORE-OK"}]}' \
    http://127.0.0.1:8000/v1/messages \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); print("stop_reason:",d.get("stop_reason"),"| text:","".join(b.get("text","") for b in d.get("content",[]) if b.get("type")=="text")[:60],"| usage:",d.get("usage"))'
  echo "## identity"
  docker inspect efestoai-qwen4 \
    --format 'containerID={{.Id}} imageID={{.Image}} StartedAt={{.State.StartedAt}} RestartCount={{.RestartCount}} Health={{.State.Health.Status}}'
  docker image inspect "$(docker inspect efestoai-qwen4 --format '{{.Image}}')" \
    --format '{{index .RepoDigests 0}}'
  echo "## env PICO_MAX_SLOTS"
  docker inspect efestoai-qwen4 \
    --format '{{range .Config.Env}}{{println .}}{{end}}' \
    | grep -E '^PICO_MAX_SLOTS=|^PICO_PLE_CACHE_MB='
  echo "## mounts"
  docker inspect efestoai-qwen4 \
    --format '{{range .Mounts}}{{.Source}} -> {{.Destination}} ({{.Mode}}){{"\n"}}{{end}}'
  echo "## ports"
  docker inspect efestoai-qwen4 --format '{{json .HostConfig.PortBindings}}'
} >>"$V" 2>&1
log "restore verification #2 written ($V)"

if [ "$st" != "healthy" ]; then log "FATAL: final restore not healthy"; exit 1; fi
log "4SLOT PHASE + FINAL RESTORE COMPLETE"