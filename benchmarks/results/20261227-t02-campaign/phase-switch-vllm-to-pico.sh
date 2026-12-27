#!/usr/bin/env bash
# T02 phase switch: cold-cache C4 stress on vLLM (after container restart),
# final metrics snapshot, then switchback to production EfestoAI Pico.
# Detached; appends to phase-switch.log; timestamps to inventory/.
set -u
D=/home/odino/git/wt-epic26/t02/benchmarks/results/20261227-t02-campaign
TS="$D/inventory/switchover-timestamps.txt"
LOG="$D/phase-switch.log"
KEY="$(sed -n 's/^PICO_API_KEY=//p' /home/odino/git/wt-epic26/t02/.env | head -1)"
log() { echo "[$(date -u +%FT%TZ)] $*" | tee -a "$LOG"; }

log "PHASE SWITCH START"

# 1. restart the vLLM lab container to clear the prefix cache (the build
#    exposes no /reset_prefix_cache: HTTP 404, verified 02:5x UTC)
log "restarting qwen4 (fresh prefix cache for cold C4 stress)"
docker restart qwen4 >>"$LOG" 2>&1
echo "$(date -u +%FT%TZ) qwen4 docker restart (cold-cache stress prep)" >>"$TS"

# 2. wait for the server to become healthy (host port 8000)
code=000
for i in $(seq 1 120); do
  code=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8000/health || true)
  [ "$code" = "200" ] && break
  sleep 10
done
log "qwen4 health=$code after ~$((i * 10))s"
if [ "$code" != "200" ]; then log "FATAL: qwen4 not healthy"; exit 1; fi

# 3. COLD C4 stress (4 concurrent sessions, 32K + 128K workloads)
log "cold C4 stress start"
PICO_API_KEY="$KEY" timeout 1700 python3 -I \
  "$D/adapters/longctx_c4_stress.py" http://127.0.0.1:8000 vllm-recipe \
  --sizes 32768,131072 --sessions 4 \
  --out "$D/stress/vllm-longctx-c4-cold.json" >>"$LOG" 2>&1
log "cold C4 stress exit=$?"

# 4. final vLLM metrics snapshot (delta vs vllm-metrics-baseline.txt)
curl -s http://127.0.0.1:8000/metrics -H "Authorization: Bearer $KEY" \
  > "$D/vllm-metrics-final.txt"
log "metrics snapshot saved ($(wc -l < "$D/vllm-metrics-final.txt") lines)"

# 5. switchback: stop the vLLM lab container, start production Pico
log "stopping qwen4 (vLLM measured phase end)"
docker stop qwen4 >>"$LOG" 2>&1
echo "$(date -u +%FT%TZ) qwen4 docker stop (vLLM phase end)" >>"$TS"
log "starting efestoai-qwen4 (production restore begin)"
docker start efestoai-qwen4 >>"$LOG" 2>&1
echo "$(date -u +%FT%TZ) efestoai-qwen4 docker start (restore begin)" >>"$TS"

# 6. wait for Pico health (up to ~25 min; cold model load can be minutes)
st=unknown
for i in $(seq 1 150); do
  st=$(docker inspect efestoai-qwen4 \
        --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
        2>/dev/null || echo unknown)
  [ "$st" = "healthy" ] && break
  sleep 10
done
log "efestoai-qwen4 health=$st after ~$((i * 10))s"

# 7. tegrastats: stop vLLM-phase capture, start Pico-phase capture
kill "$(cat /home/odino/git/wt-epic26/t02/.tegrastats-vllm2.pid 2>/dev/null)" \
  2>/dev/null || true
nohup tegrastats > "$D/tegrastats-pico-phase.log" 2>&1 &
echo $! > /home/odino/git/wt-epic26/t02/.tegrastats-pico.pid
log "tegrastats swapped to pico phase (pid $!)"

if [ "$st" != "healthy" ]; then log "FATAL: Pico not healthy"; exit 1; fi
log "PHASE SWITCH COMPLETE (vLLM -> Pico production)"