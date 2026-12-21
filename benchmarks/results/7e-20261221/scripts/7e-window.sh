#!/usr/bin/env bash
# 7E window — CUDA 13.5.1 runtime image validation (mode 9 + HC4 fusion).
#
# Gates (R-04/R-06/R-15):
#   1. --test-kernels  (sm_110a self-tests, no model)      on runtime-cuda135
#   2. --test-parity   (greedy DFlash2 ON vs OFF, model)   on runtime-cuda135
#   3. R-15 repro     (api_bench prefill 24K/131K/256K)    standard profile (S-fp8) on runtime-cuda135
# A/B (paired, same window, same harness):
#   4. production profile (U-fp8, 8x256K) on runtime-cuda135: needle 256K/128K,
#      api_bench prefill+decode
#   5. same measurements on the default :runtime image (CUDA 13.2, mode 5)
# Teardown: pico down, qwen4 restored (make vllm-restore), post-state snapshot.
#
# Evidence -> benchmarks/results/7e-20261221/  (AGENTS.md rule 6)
set -uo pipefail
cd /home/odino/git/pico-qwen4
OUT=benchmarks/results/7e-20261221
mkdir -p "$OUT"
IMG=pico-qwen4-jetson-thor:runtime-cuda135
BASE=http://127.0.0.1:8030
BIN=/opt/pico/bin/pico-qwen4
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

wait_health() { # $1=url  $2=cycles(5s each)
    local i
    for i in $(seq 1 "${2:-84}"); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$1" 2>/dev/null || true)
        [ "$code" = "200" ] && return 0
        sleep 5
    done
    return 1
}

restore_and_exit() { # $0 = exit code; always leave qwen4 running (viceversa)
    echo "[$(ts)] RESTORE: make vllm-restore"
    make vllm-restore >> "$OUT/99-restore.log" 2>&1
    wait_health http://127.0.0.1:8000/health 60
    echo "qwen4 health rc=$? $(ts)" >> "$OUT/99-restore.log"
    {
        echo "== post-state $(ts)"
        docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true
        echo
        grep -E 'MemTotal|MemAvailable' /proc/meminfo
    } > "$OUT/98-post.txt" 2>&1
    exit "${1:-1}"
}

echo "[$(ts)] STEP 0: pre-state"
{
    echo "== 7E pre-state $(ts)"
    docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true
    echo
    ./scripts/gpu-mutex.sh status 2>&1 | head -8
    echo
    docker images --format '{{.Repository}}:{{.Tag}}\t{{.ID}}\t{{.Size}}' | grep pico || true
    echo
    echo "== cuBLASLt inside runtime-cuda135 (verified 2026-12-21 via docker cp + ctypes):"
    echo "cublasLtGetVersion() = 131100 -> lt_nvfp4_grouped_supported()=true -> MoE prefill mode 9 auto (dense.cu:5688-5691, moe_nvfp4.cu:6830)"
    echo
    grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/00-pre.txt" 2>&1

echo "[$(ts)] STEP 1: mutex ensure-pico-exclusive (stop qwen4)"
./scripts/gpu-mutex.sh ensure-pico-exclusive > "$OUT/01-mutex-stop.log" 2>&1
echo "rc=$? $(ts)" >> "$OUT/01-mutex-stop.log"

echo "[$(ts)] STEP 2: gate --test-kernels (no model)"
timeout 1200 docker run --rm --gpus all --entrypoint "$BIN" "$IMG" --test-kernels \
    > "$OUT/02-test-kernels.log" 2>&1
K_RC=$?
echo "test-kernels rc=$K_RC $(ts)" >> "$OUT/02-test-kernels.log"

echo "[$(ts)] STEP 3: gate --test-parity (model, production config 8x256K fp8 + LoRA)"
timeout 1800 docker run --rm --gpus all -v "$PWD/models:/models:ro" --entrypoint "$BIN" "$IMG" \
    --model /models/Qwen4-35B-A3B-NVFP4 \
    --dflash2 /models/Qwen4-35B-A3B-DFlash2-Agent \
    --lora /models/Qwen4-35B-A3B-Uncensored-LoRA \
    --dense-dtype fp8 --kv-dtype fp8 --max-slots 8 --max-context 262144 \
    --test-parity > "$OUT/03-test-parity.log" 2>&1
P_RC=$?
echo "test-parity rc=$P_RC $(ts)" >> "$OUT/03-test-parity.log"

if [ "$K_RC" != "0" ] || [ "$P_RC" != "0" ]; then
    echo "[$(ts)] GATE FAILED (kernels=$K_RC parity=$P_RC) — abort, restore qwen4"
    {
        echo
        echo "== GATE FAILED $(ts): kernels=$K_RC parity=$P_RC"
        docker ps -a --format '{{.Names}}\t{{.Status}}' | grep pico || true
    } >> "$OUT/00-pre.txt"
    restore_and_exit 1
fi
echo "[$(ts)] gates PASS (kernels=$K_RC parity=$P_RC)"

echo "[$(ts)] STEP 4: R-15 repro — standard profile (S-fp8, no LoRA) on $IMG"
PICO_IMAGE=$IMG make up PROFILE=standard > "$OUT/04-standard-up.log" 2>&1
echo "make up rc=$? $(ts)" >> "$OUT/04-standard-up.log"
if ! wait_health "$BASE/health" 84; then
    echo "[$(ts)] standard profile FAILED to become healthy — logs:"
    docker logs pico-qwen4 2>&1 | tail -30 > "$OUT/04-standard-boot-FAILED.txt"
    make down >> "$OUT/04-standard-up.log" 2>&1
    restore_and_exit 1
fi
{
    echo "== docker logs pico-qwen4 (head 25) $(ts)"
    docker logs pico-qwen4 2>&1 | head -25
    echo
    echo "== container state"
    docker inspect pico-qwen4 --format 'status={{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}}'
    echo
    grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/04-standard-boot.txt" 2>&1

# R-15 crash trigger: synthetic-filler prefill 24K/131K/256K (mode 5 crashed
# deterministically at 24K — 3 occurrences r1/r2/r3 + 7D A/B matrix).
echo "[$(ts)] STEP 4b: api_bench prefill [24576,131072,262144]"
timeout 1200 python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
    --body '{"mode":"prefill","sizes":[24576,131072,262144],"flush_cache":true}' \
    --out "$OUT/05-repro-prefill.json" > "$OUT/05-repro-prefill.log" 2>&1
echo "repro prefill rc=$? $(ts)" >> "$OUT/05-repro-prefill.log"
echo "[$(ts)] STEP 4c: engine alive after prefill?"
{
    curl -s -o /dev/null -w 'health_http=%{http_code}\n' --max-time 5 "$BASE/health" || true
    docker inspect pico-qwen4 --format 'status={{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}}'
} > "$OUT/05-repro-liveness.txt" 2>&1
echo "[$(ts)] STEP 4d: api_bench decode code (concurrency=1)"
timeout 600 python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
    --body '{"mode":"decode","concurrency":[1],"prompt_type":"code","max_tokens":256,"temperature":0,"thinking":false,"start_ctx":0,"flush_cache":true}' \
    --out "$OUT/05-repro-decode-code.json" > "$OUT/05-repro-decode-code.log" 2>&1
echo "repro decode rc=$? $(ts)" >> "$OUT/05-repro-decode-code.log"
make down > "$OUT/06-standard-down.log" 2>&1

needle_run() { # $1 = tag prefix (output files), needle workload 255K + 128K
    local tag="$1" lc
    for lc in longctx_255000_seed7_p25 longctx_131072; do
        echo "--- $lc $(ts)" >> "$OUT/$tag-needle.txt"
        python3 -I - "$lc" > "$OUT/$tag-req.json" <<'PYEOF'
import json, sys
name = sys.argv[1]
w = json.load(open(f"benchmarks/workloads/{name}.json"))
req = {"model": "qwen4-35b-a3b",
       "messages": [{"role": "user", "content": w["prompt"]}],
       "max_tokens": w.get("params", {}).get("max_tokens", 64),
       "temperature": w.get("params", {}).get("temperature", 0.0)}
if "seed" in w.get("params", {}):
    req["seed"] = w["params"]["seed"]
json.dump(req, sys.stdout)
PYEOF
        curl -s --max-time 300 -w '\n__HTTP__%{http_code}__t__%{time_total}' \
            -H 'Content-Type: application/json' \
            --data-binary "@$OUT/$tag-req.json" \
            "$BASE/v1/chat/completions" >> "$OUT/$tag-needle.txt" 2>&1
        echo >> "$OUT/$tag-needle.txt"
    done
}

echo "[$(ts)] STEP 5: production A/B on $IMG (CUDA 13.5.1, mode 9)"
PICO_IMAGE=$IMG make up PROFILE=production > "$OUT/07-prod-up.log" 2>&1
echo "make up rc=$? $(ts)" >> "$OUT/07-prod-up.log"
if ! wait_health "$BASE/health" 84; then
    echo "[$(ts)] production FAILED to become healthy — logs:"
    docker logs pico-qwen4 2>&1 | tail -30 > "$OUT/07-prod-boot-FAILED.txt"
    make down >> "$OUT/07-prod-up.log" 2>&1
    restore_and_exit 1
fi
{
    echo "== docker logs pico-qwen4 (head 30) $(ts)"
    docker logs pico-qwen4 2>&1 | head -30
    echo
    echo "== container state"
    docker inspect pico-qwen4 --format 'status={{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} started={{.State.StartedAt}}'
    echo
    echo "== docker stats (no-stream)"
    docker stats --no-stream pico-qwen4 2>/dev/null || true
    echo
    grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/07-prod-boot.txt" 2>&1
{
    echo "== /health $(ts)"
    curl -s --max-time 10 "$BASE/health"; echo
    echo; echo "== /v1/models $(ts)"
    curl -s --max-time 10 "$BASE/v1/models"; echo
    echo; echo "== /metrics context/KV $(ts)"
    curl -s --max-time 15 "$BASE/metrics" | grep -E 'max_context|kv_cache_size_tokens|max_slots' | head -8
} > "$OUT/08-prod-health.txt" 2>&1

needle_run 09-prod135
echo "[$(ts)] STEP 5b: api_bench prefill+decode on production/$IMG"
timeout 1200 python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
    --body '{"mode":"prefill","sizes":[24576,131072,262144],"flush_cache":true}' \
    --out "$OUT/10-prod135-prefill.json" > "$OUT/10-prod135-prefill.log" 2>&1
echo "prefill rc=$? $(ts)" >> "$OUT/10-prod135-prefill.log"
timeout 600 python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
    --body '{"mode":"decode","concurrency":[1],"prompt_type":"code","max_tokens":256,"temperature":0,"thinking":false,"start_ctx":0,"flush_cache":true}' \
    --out "$OUT/10-prod135-decode.json" > "$OUT/10-prod135-decode.log" 2>&1
echo "decode rc=$? $(ts)" >> "$OUT/10-prod135-decode.log"
make down > "$OUT/11-prod135-down.log" 2>&1

echo "[$(ts)] STEP 6: paired baseline on default :runtime (CUDA 13.2, mode 5)"
make up PROFILE=production > "$OUT/12-base-up.log" 2>&1
echo "make up rc=$? $(ts)" >> "$OUT/12-base-up.log"
if ! wait_health "$BASE/health" 84; then
    echo "[$(ts)] baseline production FAILED to become healthy — logs:"
    docker logs pico-qwen4 2>&1 | tail -30 > "$OUT/12-base-boot-FAILED.txt"
    make down >> "$OUT/12-base-up.log" 2>&1
    restore_and_exit 1
fi
{
    echo "== docker logs pico-qwen4 (head 15) $(ts)"
    docker logs pico-qwen4 2>&1 | head -15
} > "$OUT/12-base-boot.txt" 2>&1
needle_run 13-base
timeout 1200 python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
    --body '{"mode":"prefill","sizes":[24576,131072,262144],"flush_cache":true}' \
    --out "$OUT/14-base-prefill.json" > "$OUT/14-base-prefill.log" 2>&1
echo "prefill rc=$? $(ts)" >> "$OUT/14-base-prefill.log"
timeout 600 python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
    --body '{"mode":"decode","concurrency":[1],"prompt_type":"code","max_tokens":256,"temperature":0,"thinking":false,"start_ctx":0,"flush_cache":true}' \
    --out "$OUT/14-base-decode.json" > "$OUT/14-base-decode.log" 2>&1
echo "decode rc=$? $(ts)" >> "$OUT/14-base-decode.log"
make down > "$OUT/15-base-down.log" 2>&1

echo "[$(ts)] STEP 7: window complete — restore qwen4"
restore_and_exit 0