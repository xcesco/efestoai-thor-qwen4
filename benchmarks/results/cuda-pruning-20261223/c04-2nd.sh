#!/usr/bin/env bash
set -uo pipefail
cd /home/odino/git/pico-qwen4-exp-cuda
R=$PWD/benchmarks/results/cuda-pruning-20261223
log(){ echo "== $* $(date -u +%FT%TZ)" >> "$R/c04-2nd.log"; }
PICO_IMAGE=efestoai-thor-qwen4:exp-c04 docker compose --profile production up -d >> "$R/c04-2nd.log" 2>&1
log "recreate done"
for i in $(seq 1 120); do
  s=$(docker inspect -f '{{.State.Health.Status}}' efestoai-thor-qwen4 2>/dev/null || echo none)
  [ "$s" = healthy ] && { log "healthy ~$((i*10))s"; break; }
  sleep 10
done
docker logs efestoai-thor-qwen4 2>&1 | grep -E 'Engine ready|Weights loaded' >> "$R/c04-2nd.log"
RUN_REPO="$PWD" ./scripts/t09-campaign.sh "$R/c04-2nd-campaign" >> "$R/c04-2nd-driver.log" 2>&1
log "campaign rc=$?"
echo C04-2ND-DONE
