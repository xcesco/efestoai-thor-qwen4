#!/usr/bin/env bash
# 7G window — regression suite on the ADOPTED production default.
#
# Context: since 2026-12-21 the tag pico-qwen4-jetson-thor:runtime points to the
# 7E-validated CUDA 13.5.1 image (d88477b065d1, MoE prefill mode 9). This window
# re-runs the full functional regression on the production profile (U-fp8 + LoRA,
# 8x256K) with that adopted default: API, agentic, multimodal (vision), uncensored
# refusal suite. Performance gates (kernels/parity/needle/bench) were already
# validated in 7E (benchmarks/results/7e-20261221/) and are NOT repeated.
#
# Teardown (always): pico down, qwen4 restored (make vllm-restore), post-state.
# Evidence -> benchmarks/results/7g-20261221/  (AGENTS.md rule 6)
set -uo pipefail
cd /home/odino/git/pico-qwen4
OUT=benchmarks/results/7g-20261221
mkdir -p "$OUT"
BASE=http://127.0.0.1:8030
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

run_suite() { # $1=log-name  $2=script  rest=args; echoes only the rc
    local name="$1" script="$2"; shift 2
    echo "[$(ts)] SUITE $name: $script $*" >&2
    timeout 2400 "./$script" "$@" > "$OUT/$name.log" 2>&1
    local rc=$?
    echo "suite rc=$rc $(ts)" >> "$OUT/$name.log"
    echo "$rc"
}

echo "[$(ts)] STEP 0: pre-state"
{
    echo "== 7G pre-state $(ts)"
    docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true
    echo
    ./scripts/gpu-mutex.sh status 2>&1 | head -8
    echo
    echo "== images (adopted default must be d88477b065d1)"
    docker images --format '{{.Repository}}:{{.Tag}}\t{{.ID}}\t{{.Size}}' | grep pico || true
    echo
    grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/00-pre.txt" 2>&1

echo "[$(ts)] STEP 1: mutex ensure-pico-exclusive (stop qwen4)"
./scripts/gpu-mutex.sh ensure-pico-exclusive > "$OUT/01-mutex-stop.log" 2>&1
echo "rc=$? $(ts)" >> "$OUT/01-mutex-stop.log"

echo "[$(ts)] STEP 2: bring up production profile on ADOPTED default image"
make up PROFILE=production > "$OUT/02-prod-up.log" 2>&1
echo "make up rc=$? $(ts)" >> "$OUT/02-prod-up.log"
if ! wait_health "$BASE/health" 84; then
    echo "[$(ts)] production FAILED to become healthy — logs:"
    docker logs pico-qwen4 2>&1 | tail -30 > "$OUT/02-prod-boot-FAILED.txt"
    make down >> "$OUT/02-prod-up.log" 2>&1
    restore_and_exit 1
fi
{
    echo "== docker logs pico-qwen4 (head 25) $(ts)"
    docker logs pico-qwen4 2>&1 | head -25
    echo
    echo "== container state + running image ID (must be d88477b065d1)"
    docker inspect pico-qwen4 --format 'status={{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} started={{.State.StartedAt}} image={{.Image}}'
    echo
    grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/02-prod-boot.txt" 2>&1
{
    echo "== /health $(ts)"
    curl -s --max-time 10 "$BASE/health"; echo
    echo; echo "== /v1/models $(ts)"
    curl -s --max-time 10 "$BASE/v1/models"; echo
    echo; echo "== /metrics context/KV $(ts)"
    curl -s --max-time 15 "$BASE/metrics" | grep -E 'max_context|kv_cache_size_tokens|max_slots' | head -8
} > "$OUT/03-health.txt" 2>&1

echo "[$(ts)] STEP 3: functional regression suites"
RC_API=$(run_suite 04-api scripts/test-api.sh 8030)
RC_AGT=$(run_suite 05-agentic scripts/test-agentic.sh 8030)
RC_VIS=$(run_suite 06-multimodal scripts/test-multimodal.sh 8030)
RC_UNC=$(run_suite 07-uncensored scripts/test-uncensored.sh 8030 production)

echo "[$(ts)] STEP 4: suite summary (output dirs auto-created by each script)"
{
    echo "== 7G regression summary $(ts)"
    echo "api-test dirs:       $(ls -dt benchmarks/results/api-test-* 2>/dev/null | head -2 | tr '\n' ' ')"
    echo "agentic-test dirs:   $(ls -dt benchmarks/results/agentic-test-* 2>/dev/null | head -2 | tr '\n' ' ')"
    echo "vision-test dirs:    $(ls -dt benchmarks/results/vision-test-* 2>/dev/null | head -2 | tr '\n' ' ')"
    echo "uncensored dirs:     $(ls -dt benchmarks/results/uncensored-test-* 2>/dev/null | head -2 | tr '\n' ' ')"
    echo
    echo "rc: api=$RC_API agentic=$RC_AGT multimodal=$RC_VIS uncensored=$RC_UNC"
    echo
    for name in 04-api 05-agentic 06-multimodal 07-uncensored; do
        echo "-- $name tail:"
        tail -6 "$OUT/$name.log" 2>/dev/null
        echo
    done
} > "$OUT/08-suite-summary.txt" 2>&1

echo "[$(ts)] STEP 5: teardown"
make down > "$OUT/09-down.log" 2>&1

echo "[$(ts)] STEP 6: window complete — restore qwen4"
restore_and_exit 0