#!/usr/bin/env bash
# Build v0.12.0: immagine docker (runtime, CUDA 13.5.1) + build host (gate kernel).
# Lancio: bash benchmarks/results/v012-update-20261223/build.sh
set -uo pipefail
ROOT=/home/odino/git/pico-qwen4
R=$ROOT/benchmarks/results/v012-update-20261223
cd "$ROOT"

echo "=== DOCKER BUILD $(date -u +%FT%TZ) ==="
docker build --build-arg CUDA_VERSION=13.5.1 --target runtime \
    -t pico-qwen4-jetson-thor:runtime-cuda135-v12 . > "$R/build.log" 2>&1
rc=$?
echo "BUILD_RC=$rc" | tee -a "$R/build.log"

echo "=== HOST BUILD $(date -u +%FT%TZ) ==="
make -C upstream/pico-thor-qwen4 qwen4 -j14 > "$R/host-build.log" 2>&1
hrc=$?
echo "HOST_BUILD_RC=$hrc" | tee -a "$R/host-build.log"

echo "=== BUILDS DONE docker=$rc host=$hrc $(date -u +%FT%TZ) ==="