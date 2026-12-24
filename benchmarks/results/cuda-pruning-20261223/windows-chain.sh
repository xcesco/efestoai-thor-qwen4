#!/usr/bin/env bash
# Catena finestre 2-3 issue #14: suite C04 di follow-up (con PICO_API_KEY),
# B00 paired re-run (campagna), C03 full (suite + campagna).
set -uo pipefail
cd /home/odino/git/pico-qwen4-exp-cuda
R=$PWD/benchmarks/results/cuda-pruning-20261223
export PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' .env | head -1)"
log(){ echo "== $* $(date -u +%FT%TZ)" >> "$R/chain.log"; }
wait_healthy(){ # max 20 min
  for i in $(seq 1 120); do
    s=$(docker inspect -f '{{.State.Health.Status}}' efestoai-thor-qwen4 2>/dev/null || echo none)
    [ "$s" = healthy ] && { log "healthy after ~$((i*10))s"; return 0; }
    sleep 10
  done
  log "TIMEOUT health last=$s"; return 1
}
# --- 1) suite C04 follow-up (servizio C04 ancora su) ---
log "C04 suite-followup START"
./scripts/test-api.sh 8000 >> "$R/c04-suite2.log" 2>&1; log "test-api rc=$?"
./scripts/test-multimodal.sh 8000 >> "$R/c04-suite2.log" 2>&1; log "test-multimodal rc=$?"
# --- 2) finestra B00 (paired reference) ---
log "B00 recreate START"
PICO_IMAGE=efestoai-thor-qwen4:runtime docker compose --profile production up -d >> "$R/chain.log" 2>&1
wait_healthy || exit 1
RUN_REPO="$PWD" ./scripts/t09-campaign.sh "$R/b00-campaign" >> "$R/b00-campaign-driver.log" 2>&1
log "B00 campaign rc=$?"
# --- 3) finestra C03 full ---
log "C03 recreate START"
PICO_IMAGE=efestoai-thor-qwen4:exp-c03 docker compose --profile production up -d >> "$R/chain.log" 2>&1
wait_healthy || exit 1
./scripts/test-api.sh 8000 >> "$R/c03-suite.log" 2>&1; log "c03 test-api rc=$?"
./scripts/test-security.sh 8000 >> "$R/c03-suite.log" 2>&1; log "c03 test-security rc=$?"
./scripts/test-multimodal.sh 8000 >> "$R/c03-suite.log" 2>&1; log "c03 test-multimodal rc=$?"
RUN_REPO="$PWD" ./scripts/t09-campaign.sh "$R/c03-campaign" >> "$R/c03-campaign-driver.log" 2>&1
log "C03 campaign rc=$?"
echo "CHAIN-DONE $(date -u +%FT%TZ)"
