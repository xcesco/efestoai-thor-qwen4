#!/usr/bin/env bash
# Phase 7F — multi-agent / concurrent-session scalability campaign
# (user spec: 1/2/3/4/6/8 concurrent sessions; bench_runner --full gives the
# full 1..max_slots matrix, a superset of the requested levels).
#
# DEDICATED WINDOW REQUIRED (risk R-03/R-16): pico and the vLLM `qwen4`
# container must never be up at the same time (unified memory: vLLM reserves
# ~86 GiB at startup and crash-loops if pico holds memory — 696-restart
# incident 2026-12-20/21). Since the user directive of 2026-12-21 ("quando
# lancio Pico, il modello qwen4 sia spento e viceversa") the GPU mutex
# (scripts/gpu-mutex.sh ensure-pico-exclusive) stops qwen4 automatically
# before bring-up; restore it afterwards with `make vllm-restore`.
#
# Config: compose profile ${F7_PROFILE:-standard} (standard|uncensored),
# dense=${F7_DENSE_DTYPE:-bf16} (bf16 = validated reference), kv=fp8,
# PICO_MAX_SLOTS=${F7_SLOTS:-8}, PICO_MAX_CONTEXT=${F7_CTX:-65536}
# (KV ~0.76 GiB/slot @64K fp8 -> ~6 GiB for 8 slots; measured 3.13 GiB/slot
# @262144, so scale linearly). .env is NEVER modified: a clone is passed via
# --env-file; the baseline profile is restored at the end with plain compose.
#
# Run: sequential subset (same 7 workloads as phase7bc: longctx capped at 32K)
#      + concurrency matrix 1..8 on the first text-category workload
#      + api/agentic suites under the 8-slot config (regression check).
#
# Usage: DEDICATED_WINDOW=1 [F7_PROFILE=uncensored] [F7_DENSE_DTYPE=fp8]
#        [F7_NO_PICO_RESTORE=1] ./scripts/calib-7f.sh [out-dir]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$ROOT/benchmarks/results/phase7f-$(date +%Y%m%d)}"
mkdir -p "$OUT"
BASE="http://127.0.0.1:${PICO_PORT:-8000}"
VLLM_CONTAINER="${PICO_CALIB_VLLM_CONTAINER:-qwen4}"
PICO_PORT="${PICO_PORT:-8000}"
SLOTS="${F7_SLOTS:-8}"
CTX="${F7_CTX:-65536}"
MIN_AVAIL_GIB="${PICO_MIN_AVAIL_GIB:-16}"
REPLICATES="${F7_REPLICATES:-3}"
PROFILE="${F7_PROFILE:-standard}"
DENSE="${F7_DENSE_DTYPE:-bf16}"

log() { echo "[calib-7f $(date -u +%FT%TZ)] $*"; }
fail() { log "ERROR: $1"; exit "${2:-1}"; }

# --- gate 1: explicit dedicated-window acknowledgement ------------------------
if [ "${DEDICATED_WINDOW:-0}" != "1" ]; then
    fail "set DEDICATED_WINDOW=1 to acknowledge the dedicated window (R-03/R-16): the vLLM '$VLLM_CONTAINER' container will be stopped automatically by the GPU mutex before bring-up." 2
fi

# --- gate 2: vLLM must be down — the GPU mutex stops it (user directive 2026-12-21)
log "GPU mutex: ensuring vLLM '$VLLM_CONTAINER' is down before pico bring-up"
if ! GPU_MUTEX_VLLM_CONTAINER="$VLLM_CONTAINER" ./scripts/gpu-mutex.sh ensure-pico-exclusive; then
    fail "GPU mutex could not stop vLLM '$VLLM_CONTAINER' — aborting (pico and vLLM must never run together, cf. R-16)" 2
fi

# --- gate 3: memory headroom ---------------------------------------------------
AVAIL_GIB=$(free -g | awk '/Mem:/{print $7}')
if [ "$AVAIL_GIB" -lt "$MIN_AVAIL_GIB" ]; then
    fail "MemAvailable ${AVAIL_GIB} GiB < required ${MIN_AVAIL_GIB} GiB (slots=$SLOTS ctx=$CTX)" 2
fi
log "gates OK: vLLM stopped, MemAvailable=${AVAIL_GIB} GiB (>= ${MIN_AVAIL_GIB})"

# --- env: clone .env (never modified), force 7F config -------------------------
CASE_ENV="$OUT/case.env"
cp "$ROOT/.env" "$CASE_ENV"
sed -i "s/^PICO_MAX_SLOTS=.*/PICO_MAX_SLOTS=$SLOTS/; s/^PICO_MAX_CONTEXT=.*/PICO_MAX_CONTEXT=$CTX/; s/^PICO_DENSE_DTYPE=.*/PICO_DENSE_DTYPE=$DENSE/; s/^PICO_KV_DTYPE=.*/PICO_KV_DTYPE=fp8/" "$CASE_ENV"
grep -q '^PICO_MAX_SLOTS=' "$CASE_ENV" || echo "PICO_MAX_SLOTS=$SLOTS" >> "$CASE_ENV"
grep -q '^PICO_MAX_CONTEXT=' "$CASE_ENV" || echo "PICO_MAX_CONTEXT=$CTX" >> "$CASE_ENV"
grep -q '^PICO_DENSE_DTYPE=' "$CASE_ENV" || echo "PICO_DENSE_DTYPE=$DENSE" >> "$CASE_ENV"
grep -q '^PICO_KV_DTYPE=' "$CASE_ENV" || echo "PICO_KV_DTYPE=fp8" >> "$CASE_ENV"
log "case env: slots=$SLOTS ctx=$CTX dense=$DENSE kv=fp8 profile=$PROFILE (from .env clone; .env untouched)"

# --- workload subset (same as phase7bc: longctx capped at 32K) ------------------
WL_DIR="$OUT/workloads"
mkdir -p "$WL_DIR"
for f in code_edit.json code_programming.json json_structured.json text_prose.json \
         tool_calling.json longctx_8192.json longctx_32768.json; do
    [ -f "benchmarks/workloads/$f" ] && cp "benchmarks/workloads/$f" "$WL_DIR/"
done

service_profile() {
    docker inspect -f '{{ index .Config.Labels "com.docker.compose.service" }}' efestoai-thor-qwen4 2>/dev/null || true
}
PREV_PROFILE="$(service_profile)"
case "$PREV_PROFILE" in
    pico-*) PREV_PROFILE="${PREV_PROFILE#pico-}" ;;
    *)       PREV_PROFILE="" ;;
esac
log "previous profile: ${PREV_PROFILE:-none}"

wait_health() {
    for _ in $(seq 1 180); do
        curl -fsS --max-time 5 "$BASE/health" >/dev/null 2>&1 && return 0
        sleep 10
    done
    return 1
}

smoke() {
    local resp content
    resp=$(curl -s --max-time 120 "$BASE/v1/chat/completions" -H 'Content-Type: application/json' \
        -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Reply with exactly: OK"}],"max_tokens":48,"temperature":0,"chat_template_kwargs":{"enable_thinking":false}}')
    echo "$resp" > "$OUT/snapshots/smoke-raw.json"
    content=$(echo "$resp" | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d["choices"][0]["message"].get("content") or "").strip())' 2>/dev/null)
    [ -n "$content" ] && { log "smoke OK: $(echo "$content" | head -c 60)"; return 0; }
    log "SMOKE FAIL"
    return 1
}

# --- bring up -------------------------------------------------------------------
mkdir -p "$OUT/snapshots"
docker compose --profile standard --profile uncensored --profile production down > /dev/null 2>&1
if ! docker compose --env-file "$CASE_ENV" -f docker-compose.yml --profile "$PROFILE" up -d > "$OUT/compose.log" 2>&1; then
    fail "compose up failed (see $OUT/compose.log)"
fi
if ! wait_health; then
    fail "service not healthy after 30 min — see $OUT/compose.log"
fi
{
    echo "date_utc: $(date -u +%FT%TZ)"
    echo "slots: $SLOTS ctx: $CTX replicates: $REPLICATES"
    curl -s --max-time 5 "$BASE/metrics" | grep -E "^pico_qwen4_info|^pico_qwen4_max_slots|^pico_qwen4_requests" > "$OUT/snapshots/engine-info.txt"
    free -g > "$OUT/snapshots/mem-before.txt"
    docker stats --no-stream > "$OUT/snapshots/docker-stats-before.txt" 2>&1
    docker logs efestoai-thor-qwen4 2>&1 | grep -E "Weights loaded|abliteration|DFlash2|KV|slots|error|ERROR" > "$OUT/snapshots/engine-log-boot.txt" 2>&1
}
smoke || fail "smoke failed — campaign aborted"

# --- campaign: sequential subset + concurrency matrix 1..SLOTS ------------------
log "bench campaign start (BENCH_FULL=1, replicates=$REPLICATES)"
BENCH_FULL=1 BENCH_REPLICATES="$REPLICATES" BENCH_WORKLOADS_DIR="$WL_DIR" \
    ./scripts/run-benchmark.sh "$OUT/bench" "phase7f" > "$OUT/launcher.log" 2>&1
log "bench exit=$?"

log "functional suites under $SLOTS-slot config"
mkdir -p "$OUT/suites"
python3 -I tests/api/test_api_suite.py --base-url "$BASE" --output "$OUT/suites/api-tests.json" \
    > "$OUT/suites/api-tests.log" 2>&1; log "  api suite exit=$?"
python3 -I tests/agentic/test_agentic_suite.py --base-url "$BASE" --output "$OUT/suites/agentic-tests.json" \
    > "$OUT/suites/agentic-tests.log" 2>&1; log "  agentic suite exit=$?"

{
    free -g > "$OUT/snapshots/mem-after.txt"
    docker stats --no-stream > "$OUT/snapshots/docker-stats-after.txt" 2>&1
    docker logs efestoai-thor-qwen4 > "$OUT/snapshots/engine-log-full.txt" 2>&1
}

# --- teardown + restore ----------------------------------------------------------
docker compose --profile standard --profile uncensored --profile production down > /dev/null 2>&1
if [ "${F7_NO_PICO_RESTORE:-0}" = "1" ]; then
    log "F7_NO_PICO_RESTORE=1 — leaving pico stopped; restoring vLLM via GPU mutex (viceversa rule)"
    if GPU_MUTEX_VLLM_CONTAINER="$VLLM_CONTAINER" ./scripts/gpu-mutex.sh restore-qwen4 > "$OUT/restore.log" 2>&1; then
        log "vLLM restored"
    else
        log "WARN: vLLM restore failed — see $OUT/restore.log"
    fi
else
    RESTORE_PROFILE="${PREV_PROFILE:-standard}"
    log "restoring baseline service (profile=$RESTORE_PROFILE, plain compose, current .env)"
    if PICO_PORT="$PICO_PORT" make up PROFILE="$RESTORE_PROFILE" > "$OUT/restore.log" 2>&1; then
        log "baseline restored"
    else
        log "WARN: baseline restore failed — see $OUT/restore.log"
    fi
fi

log "7F DONE — results in $OUT (concurrency matrix in bench/metrics.csv, phase=concurrency=N)"
exit 0