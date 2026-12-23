#!/usr/bin/env bash
# Controllo A/B same-day (stage 7b): la regressione single-stream V012 vs V011
# (07-bench-single) mostra uno shift per-workload reale (-24%…+73%, AL piatto).
# I diff kernel visibili sono in gran parte peak-gated (inerti su single-Thor),
# ma engine.cu cambia il layout del pool KV QSA anche su single-Thor.
# Qui: STESSO bench, STESSO giorno, STESSA finestra di traffico, sull'immagine
# v0.11 (93057cac067e, ancora taggata :runtime-cuda135-v11) -> attribuzione
# decisiva v0.12-vs-ambiente. Poi restore v0.12 su :runtime.
set -uo pipefail
ROOT=/home/odino/git/pico-qwen4
R=$ROOT/benchmarks/results/v012-update-20261223
cd "$ROOT"
set -a; . "$ROOT/.env"; set +a

wait_health() { # $1 = label
    local ok=0 i
    for i in $(seq 1 180); do
        curl -sf http://127.0.0.1:8000/health >/dev/null 2>&1 && { ok=1; break; }
        sleep 10
    done
    echo "$1 health_ok=$ok dopo $((i*10))s"
}

echo "=== A/B CONTROL same-day: swap -> v0.11 $(date -u +%FT%TZ) ==="
docker tag pico-qwen4-jetson-thor:runtime-cuda135-v11 pico-qwen4-jetson-thor:runtime
docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' | grep pico-qwen4 | head -4
make down
make up PROFILE=production PORT=8000 HOST=0.0.0.0
wait_health "V011CTL"
docker logs pico-qwen4 2>&1 | grep -iE "Engine ready|version|Weights loaded" | tail -3

echo "=== BENCH V011CTL $(date -u +%FT%TZ) ==="
cd /home/odino/git/pico-qwen4-exp
python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 --candidate V011CTL \
    --out "$R/07b-bench-single" --sections single --replicates 3 > "$R/07b-bench.log" 2>&1
echo "BENCH_RC=$?" | tee "$R/07b-bench-rc.txt"

echo "=== RESTORE v0.12 $(date -u +%FT%TZ) ==="
docker tag pico-qwen4-jetson-thor:runtime-cuda135-v12 pico-qwen4-jetson-thor:runtime
cd "$ROOT"
make down
make up PROFILE=production PORT=8000 HOST=0.0.0.0
wait_health "V012"
docker logs pico-qwen4 2>&1 | grep -iE "Engine ready|Weights loaded" | tail -2
echo "=== A/B DONE $(date -u +%FT%TZ) ==="