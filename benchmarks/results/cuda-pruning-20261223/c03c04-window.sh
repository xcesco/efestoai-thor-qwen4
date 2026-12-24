#!/usr/bin/env bash
set -uo pipefail
cd /home/odino/git/pico-qwen4-exp-cuda
R=$PWD/benchmarks/results/cuda-pruning-20261223
log(){ echo "== $* $(date -u +%FT%TZ)" >> "$R/c03c04.log"; }
docker compose --profile production down >> "$R/c03c04.log" 2>&1
log "service down"
for t in c03 c04; do
  for test in test-parity test-prefix-cache; do
    log "$t $test START"
    timeout 3600 docker run --rm --gpus all -v "$PWD/models:/models:ro" \
      --entrypoint /opt/pico/bin/pico-qwen4 "efestoai-thor-qwen4:exp-$t" \
      --model /models/Qwen4-35B-A3B-NVFP4 \
      --dflash2 /models/Qwen4-35B-A3B-DFlash2-Agent \
      --max-slots 1 --max-context 32768 --"$test" \
      > "$R/reduced-$t-$test.log" 2>&1
    log "$t $test rc=$?"
  done
done
# --- finestra finale: rollback su runtime + health + smoke + crash/restart ---
log "rollback START"
PICO_IMAGE=efestoai-thor-qwen4:runtime docker compose --profile production up -d >> "$R/c03c04.log" 2>&1
log "rollback up issued"
for i in $(seq 1 120); do
  s=$(docker inspect -f '{{.State.Health.Status}}' efestoai-thor-qwen4 2>/dev/null || echo none)
  [ "$s" = healthy ] && { log "healthy ~$((i*10))s"; break; }
  sleep 10
done
KEY="$(sed -n 's/^PICO_API_KEY=//p' .env | head -1)"
curl -sf -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Rispondi solo: PONG"}],"max_tokens":8}' \
  > "$R/rollback-smoke.json" 2>&1
log "smoke rc=$?"
# crash/restart: kill del processo engine → restart policy → healthy di nuovo
log "crash-test START"
docker exec efestoai-thor-qwen4 sh -c 'kill -9 1' >> "$R/c03c04.log" 2>&1 || true
for i in $(seq 1 120); do
  s=$(docker inspect -f '{{.State.Health.Status}}' efestoai-thor-qwen4 2>/dev/null || echo none)
  [ "$s" = healthy ] && [ $i -gt 3 ] && { log "post-crash healthy ~$((i*5))s"; break; }
  sleep 5
done
docker inspect efestoai-thor-qwen4 --format 'restarts={{.RestartCount}} started={{.State.StartedAt}}' >> "$R/c03c04.log"
curl -sf -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Rispondi solo: PONG"}],"max_tokens":8}' \
  > "$R/rollback-smoke-postcrash.json" 2>&1
log "smoke-postcrash rc=$?"
echo C03C04-ROLLBACK-DONE
