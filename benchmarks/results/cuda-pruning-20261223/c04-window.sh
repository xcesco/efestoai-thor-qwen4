#!/usr/bin/env bash
set -uo pipefail
cd /home/odino/git/pico-qwen4-exp-cuda
R=$PWD/benchmarks/results/cuda-pruning-20261223
run(){ name="$1"; shift; echo "== $name START $(date -u +%FT%TZ)" >> "$R/c04-suite.log"; "$@" >> "$R/c04-suite.log" 2>&1; rc=$?; echo "== $name rc=$rc END $(date -u +%FT%TZ)" >> "$R/c04-suite.log"; }
run test-api        ./scripts/test-api.sh 8000
run test-security   ./scripts/test-security.sh 8000
run test-multimodal ./scripts/test-multimodal.sh 8000
run t09-campaign    env RUN_REPO="$PWD" ./scripts/t09-campaign.sh "$R/c04-campaign"
echo "WINDOW-C04-DONE"
