#!/usr/bin/env bash
# Finestra ridotta C01/C02: parity + prefix-cache con modello, servizio fermato.
set -uo pipefail
cd /home/odino/git/pico-qwen4-exp-cuda
R=$PWD/benchmarks/results/cuda-pruning-20261223
log(){ echo "== $* $(date -u +%FT%TZ)" >> "$R/c01c02.log"; }
docker compose --profile production down >> "$R/c01c02.log" 2>&1
log "service down"
for t in c01 c02; do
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
echo C01C02-DONE
