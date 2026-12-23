#!/usr/bin/env bash
# Phase 7B + 7C campaign — Standard vs Uncensored profiles and gap analysis
# vs the upstream DRIVE Thor published numbers, single-stream focused.
#
# Configs (identical workloads/params per config, strict quiet gating each):
#   S-bf16   standard   + dense=bf16  project validated reference (Phase 4-6 baseline dtype)
#   U-bf16   uncensored + dense=bf16  7B comparison + LoRA x DFlash2-Agent compatibility (AL)
#   S-fp8    standard   + dense=fp8   7C: upstream service-default dtype (fp8 dense weights,
#                                     FP8 drafter + shared FP8 lm_head per weights.cu:614-627)
#
# Per config: quiet gate -> profile/dtype switch -> health -> hw+mem snapshots
#   -> smoke -> bench_runner (workload subset) -> suites (api/agentic/multimodal/
#   uncensored) -> 7C repro (engine /api/bench decode x4 prompt types, prefill
#   24K/131K/256K, pi 1-session; upstream scripts/thor_bench.py) -> contention end.
#
# Evidence policy (AGENTS.md rule 6): every number saved under $OUT; nothing
# invented; aborts and skips recorded. Quiet gating identical to calib-v3e.sh
# (vLLM container `qwen4`, `Running: [1-9]` log proxy, idle >= QUIET_SECS).
#
# Usage: ./scripts/phase7bc.sh [out-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/phase7bc-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8030}"
QUIET_SECS="${QUIET_SECS:-240}"
MAX_WAIT_MIN="${MAX_WAIT_MIN:-90}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"
export BENCH_REPLICATES="${BENCH_REPLICATES:-3}"
PICO_PORT="${PICO_PORT:-8030}"

# Workload subset for the campaign (small/medium + longctx 8K/32K; the deep
# 128K-256K campaigns stay separate, already measured in Phase 5/6).
WL_SRC="$ROOT/benchmarks/workloads"
WL_DIR="$OUT/workloads"
mkdir -p "$WL_DIR"
for f in code_edit.json code_programming.json json_structured.json text_prose.json \
         tool_calling.json longctx_8192.json longctx_32768.json; do
    [ -f "$WL_SRC/$f" ] && cp "$WL_SRC/$f" "$WL_DIR/"
done
export BENCH_WORKLOADS_DIR="$WL_DIR"

log() { echo "[phase7bc $(date -u +%FT%TZ)] $*"; }

vllm_idle_secs() {
    local ts now last
    ts=$(docker logs --timestamps "$VLLM_CONTAINER" --since 60m 2>&1 \
         | grep -E "Running: [1-9]" | tail -1 | awk '{print $1}')
    [ -z "$ts" ] && { echo 99999; return; }
    now=$(date +%s)
    last=$(date -d "$ts" +%s 2>/dev/null || echo "$now")
    echo $((now - last))
}

vllm_tag() {
    local idle
    idle=$(vllm_idle_secs)
    if [ "$idle" -ge "$QUIET_SECS" ]; then
        echo "quiet (last vLLM activity ${idle}s ago)"
    else
        echo "CONTENDED (last vLLM activity ${idle}s ago)"
    fi
}

wait_quiet_strict() {
    local waited=0
    while true; do
        local idle
        idle=$(vllm_idle_secs)
        if [ "$idle" -ge "$QUIET_SECS" ]; then
            log "quiet window: vLLM idle for ${idle}s (>= ${QUIET_SECS}s)"
            return 0
        fi
        if [ "$waited" -ge $((MAX_WAIT_MIN * 60)) ]; then
            log "ERROR: quiet window not reached after ${MAX_WAIT_MIN} min (idle=${idle}s) — ABORT config"
            return 1
        fi
        [ $((waited % 300)) -eq 0 ] && log "waiting for quiet window: vLLM idle ${idle}s/${QUIET_SECS}s (waited ${waited}s)"
        sleep 30
        waited=$((waited + 30))
    done
}

wait_health() {
    for _ in $(seq 1 180); do
        curl -fsS --max-time 5 "$BASE/health" >/dev/null 2>&1 && return 0
        sleep 10
    done
    log "ERROR: service not healthy after 30 min"
    return 1
}

snapshots() {
    local dir="$1" profile="$2" dtype="$3"
    mkdir -p "$dir/snapshots"
    docker stats --no-stream > "$dir/snapshots/mem-docker-stats.txt" 2>&1
    { free -g; echo; grep -E "MemAvailable|SwapTotal" /proc/meminfo; } > "$dir/snapshots/mem-host.txt"
    {
        echo "nvpmodel: $(nvpmodel -q 2>/dev/null || echo unreadable)"
        echo "gpu_cur_freq_khz: $(cat /sys/class/devfreq/gpu-gpc-0/cur_freq 2>/dev/null)"
        echo "gpu_max_freq_khz: $(cat /sys/class/devfreq/gpu-gpc-0/max_freq 2>/dev/null)"
        echo "driver: $(cat /proc/driver/nvidia/version 2>/dev/null | head -1)"
        echo "profile: $profile dense_dtype: $dtype"
    } > "$dir/snapshots/hw.txt"
    docker logs efestoai-thor-qwen4 2>&1 | grep -E "Weights loaded|abliteration|DFlash2|KV|slots|error|ERROR" \
        > "$dir/snapshots/engine-log-boot.txt" 2>&1
}

smoke() {
    local dir="$1"
    local resp
    resp=$(curl -s --max-time 120 "$BASE/v1/chat/completions" -H 'Content-Type: application/json' \
        -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Reply with exactly: OK"}],"max_tokens":48,"temperature":0,"chat_template_kwargs":{"enable_thinking":false}}')
    echo "$resp" > "$dir/snapshots/smoke-raw.json"
    local content
    content=$(echo "$resp" | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d["choices"][0]["message"].get("content") or "").strip())' 2>/dev/null)
    if [ -n "$content" ]; then
        log "smoke OK: $(echo "$content" | head -c 60)"
        return 0
    fi
    log "SMOKE FAIL: empty/error response (config not validated, skipping campaign)"
    echo "SMOKE FAIL" > "$dir/.smoke-fail"
    return 1
}

repro_7c() {
    local dir="$1"
    local r="$dir/repro"
    mkdir -p "$r"
    local pt
    for pt in code structured prose json; do
        log "repro: /api/bench decode prompt_type=$pt concurrency=[1]"
        python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
            --body "{\"mode\":\"decode\",\"concurrency\":[1],\"prompt_type\":\"$pt\",\"max_tokens\":256,\"temperature\":0,\"thinking\":false,\"start_ctx\":0,\"flush_cache\":true}" \
            --out "$r/api_bench_decode_$pt.json" > "$r/api_bench_decode_$pt.log" 2>&1 \
            || log "WARN: api_bench decode $pt failed (see $r/api_bench_decode_$pt.log)"
    done
    log "repro: /api/bench prefill sizes=[24576,131072,262144]"
    python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
        --body '{"mode":"prefill","sizes":[24576,131072,262144],"flush_cache":true}' \
        --out "$r/api_bench_prefill.json" > "$r/api_bench_prefill.log" 2>&1 \
        || log "WARN: api_bench prefill failed (see $r/api_bench_prefill.log)"
    log "repro: /api/bench pi sessions=[1] effort=off T=0 max_tokens=2048"
    python3 -I benchmarks/runner/api_bench.py --base-url "$BASE" \
        --body '{"mode":"pi","sessions":[{"user_prompt":"Write a Python function that computes the Fibonacci sequence with memoization, plus a short test. Output only code."}],"reasoning_effort":"off","max_tokens":2048,"temperature":0,"no_tools":true,"flush_cache":true,"warmup":false}' \
        --out "$r/api_bench_pi1.json" > "$r/api_bench_pi1.log" 2>&1 \
        || log "WARN: api_bench pi failed (see $r/api_bench_pi1.log)"
    log "repro: upstream thor_bench.py (standardized HTTP harness)"
    python3 -I upstream/pico-thor-qwen4/scripts/thor_bench.py \
        "$BASE/v1" qwen4-35b-a3b --no-thinking --out "$r/thor_bench.json" \
        > "$r/thor_bench.log" 2>&1 || log "WARN: thor_bench.py failed (see $r/thor_bench.log)"
}

run_config() {
    local name="$1" profile="$2" dtype="$3"
    local dir="$OUT/$name"
    mkdir -p "$dir"
    {
        echo "config: $name"
        echo "profile: $profile"
        echo "dense_dtype: $dtype"
        echo "kv_dtype: fp8"
        echo "slots: $(grep -E '^PICO_MAX_SLOTS' .env | cut -d= -f2)"
        echo "context: $(grep -E '^PICO_MAX_CONTEXT' .env | cut -d= -f2)"
        echo "replicates: $BENCH_REPLICATES"
        echo "date_utc: $(date -u +%FT%TZ)"
    } > "$dir/calibration-env.txt"

    log "config $name ($profile, dense=$dtype): waiting for quiet window"
    if ! wait_quiet_strict; then
        echo "ABORTED: no quiet window" > "$dir/.contended"
        return 2
    fi
    if ! PICO_DENSE_DTYPE="$dtype" make up PROFILE="$profile" > "$dir/compose.log" 2>&1; then
        log "ERROR: profile switch failed for $name"
        return 1
    fi
    if ! wait_health; then
        log "ERROR: health wait failed for $name"
        return 1
    fi
    snapshots "$dir" "$profile" "$dtype"
    {
        echo "contention_at_campaign_start: $(vllm_tag)"
        echo "vllm_container: $VLLM_CONTAINER"
        echo "quiet_threshold_s: $QUIET_SECS"
    } > "$dir/vllm-contention.txt"
    log "config $name: healthy ($(head -1 "$dir/vllm-contention.txt"))"

    if ! smoke "$dir"; then
        return 1
    fi

    log "config $name: bench campaign (replicates=$BENCH_REPLICATES, subset workloads)"
    BENCH_REPLICATES="$BENCH_REPLICATES" ./scripts/run-benchmark.sh "$dir/bench" "phase7bc-$name" \
        > "$dir/launcher.log" 2>&1
    local rc_bench=$?
    log "config $name: bench exit=$rc_bench"

    log "config $name: functional suites"
    mkdir -p "$dir/suites"
    python3 -I tests/api/test_api_suite.py --base-url "$BASE" --output "$dir/suites/api-tests.json" \
        > "$dir/suites/api-tests.log" 2>&1; log "  api suite exit=$?"
    python3 -I tests/agentic/test_agentic_suite.py --base-url "$BASE" --output "$dir/suites/agentic-tests.json" \
        > "$dir/suites/agentic-tests.log" 2>&1; log "  agentic suite exit=$?"
    python3 -I tests/multimodal/test_vision_suite.py --base-url "$BASE" --output "$dir/suites/vision-tests.json" \
        > "$dir/suites/vision-tests.log" 2>&1; log "  vision suite exit=$?"
    python3 -I tests/uncensored/test_uncensored_suite.py --base-url "$BASE" --tag "$name" \
        --output "$dir/suites/uncensored-tests.json" > "$dir/suites/uncensored-tests.log" 2>&1; log "  uncensored suite exit=$?"

    log "config $name: 7C reproduction (engine /api/bench + upstream thor_bench.py)"
    repro_7c "$dir"

    {
        echo "contention_at_campaign_end: $(vllm_tag)"
    } >> "$dir/vllm-contention.txt"
    log "config $name: DONE bench_exit=$rc_bench ($(tail -1 "$dir/vllm-contention.txt"))"
    return $rc_bench
}

rc=0
log "campaign start — results in $OUT (workload subset: $(ls "$WL_DIR" | tr '\n' ' '))"
run_config S-bf16 standard  bf16 || rc=$?
run_config U-bf16 uncensored bf16 || rc=$((rc | $?))
run_config S-fp8  standard  fp8  || rc=$((rc | $?))

{
    echo "campaign finished: $(date -u +%FT%TZ)"
    echo "rc=$rc (bitmask: 1=error, 2=contended-abort)"
    for d in "$OUT"/S-bf16 "$OUT"/U-bf16 "$OUT"/S-fp8; do
        [ -d "$d" ] && echo "$(basename "$d"): $(tail -1 "$d/vllm-contention.txt" 2>/dev/null || echo 'no contention tag')"
    done
} > "$OUT/campaign-summary.txt"
log "ALL DONE rc=$rc — results in $OUT"
exit $rc