#!/usr/bin/env bash
# t08-slot-cycle.sh — T08 phase 2 (issue #9): one slot configuration per run.
#
# Recreates the inference container with PICO_MAX_SLOTS=<N> via the compose
# project of RUN_REPO (the worktree has no .env/models), waits for health with
# a watchdog, then collects the per-slot evidence:
#   - boot lines (Weights loaded / Engine ready: N slots x 262144 ctx, slots
#     KV GiB), container env, /metrics (max_slots, kv_cache_size_tokens)
#   - memory snapshot (meminfo+swap, docker stats, tegrastats)
#   - concurrency probe at level N (all N complete) and N+1 (the extra
#     request must WAIT: requests_waiting >= 1 sampled)
#   - a 128K needle run under the reduced slot count (quality + no truncation)
#   - downtime measured from the stop to the verified /health
#
# Detached pattern (the service is shared — T07 and the user session):
#   nohup ./scripts/t08-slot-cycle.sh 4 <OUT_DIR> >/dev/null 2>&1 &
#   tail -f <OUT_DIR>/slot-cycle.log
#
# Usage:  ./scripts/t08-slot-cycle.sh <SLOTS: 1|2|4|8> <OUT_DIR> [PROFILE]
#         PROFILE default: uncensored for 1/2/4 (production pins 8),
#         production for 8 (restore of the canonical service).
# Env:    RUN_REPO (default /home/odino/git/pico-qwen4),
#         COMPOSE_FILE (default <script repo>/docker-compose.yml),
#         HEALTH_TIMEOUT (default 900; cold load ~6 min + margin),
#         PICO_PORT (default from RUN_REPO/.env, else 8000),
#         EXPECT_VERSION / EXPECT_MODEL (/health match, default 0.12.0-cpp/qwen4)
set -uo pipefail

SLOTS="${1:?usage: t08-slot-cycle.sh <SLOTS> <OUT_DIR> [PROFILE]}"
OUT="${2:?usage: t08-slot-cycle.sh <SLOTS> <OUT_DIR> [PROFILE]}"
SCRIPT_REPO="$(cd "$(dirname "$0")/.." && pwd)"
RUN_REPO="${RUN_REPO:-/home/odino/git/pico-qwen4}"
COMPOSE_FILE="${COMPOSE_FILE:-$SCRIPT_REPO/docker-compose.yml}"
PROFILE="${3:-$([ "$SLOTS" = "8" ] && echo production || echo uncensored)}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-900}"
PORT="${PICO_PORT:-$(sed -n 's/^PICO_PORT=//p' "$RUN_REPO/.env" 2>/dev/null | head -1)}"
PORT="${PORT:-8000}"
BASE="http://127.0.0.1:$PORT"
CONTAINER=efestoai-thor-qwen4
EXPECT_VERSION="${EXPECT_VERSION:-0.12.0-cpp}"
EXPECT_MODEL="${EXPECT_MODEL:-qwen4}"

mkdir -p "$OUT"
LOG="$OUT/slot-cycle.log"
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[t08-slot $(ts)] $*" | tee -a "$LOG"; }

cstate() {
    local st
    st=$(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null) || st=missing
    echo "${st:-missing}"
}

health_ok() {
    local j
    j=$(curl -fsS --max-time 5 "$BASE/health" 2>/dev/null) || return 1
    case "$j" in
        *"\"status\":\"ok\""*) ;;
        *) return 1 ;;
    esac
    case "$j" in
        *"\"version\":\"$EXPECT_VERSION\""*) ;;
        *) return 1 ;;
    esac
    case "$j" in
        *"\"model\":\"$EXPECT_MODEL\""*) ;;
        *) return 1 ;;
    esac
    return 0
}

probe() { # probe <name> <args...>
    local name="$1"; shift
    log "probe: $name"
    python3 -I "$SCRIPT_REPO/benchmarks/runner/t08_probe.py" "$@" \
        >>"$OUT/probes.log" 2>&1
    local rc=$?
    log "probe: $name rc=$rc"
    return $rc
}

compose() { # compose <args...> — run compose against RUN_REPO (.env + models)
    (cd "$RUN_REPO" && docker compose -f "$COMPOSE_FILE" --project-directory "$RUN_REPO" "$@")
}

# --- preflight ------------------------------------------------------------------
log "=== T08 slot cycle start: slots=$SLOTS profile=$PROFILE ==="
log "run_repo=$RUN_REPO compose_file=$COMPOSE_FILE port=$PORT timeout=${HEALTH_TIMEOUT}s out=$OUT"
command -v docker >/dev/null 2>&1 || { log "FATAL: docker not found"; exit 1; }
[ -f "$RUN_REPO/.env" ] || { log "FATAL: no .env in $RUN_REPO"; exit 1; }
[ -d "$RUN_REPO/models" ] || { log "FATAL: no models/ in $RUN_REPO"; exit 1; }
[ -f "$COMPOSE_FILE" ] || { log "FATAL: compose file $COMPOSE_FILE missing"; exit 1; }
if [ -n "${PICO_API_KEY:-}" ] || [ -f "$RUN_REPO/.env" ]; then
    PICO_API_KEY="${PICO_API_KEY:-$(sed -n 's/^PICO_API_KEY=//p' "$RUN_REPO/.env" | head -1)}"
fi
export PICO_API_KEY="${PICO_API_KEY:-}"
compose config >>"$OUT/preflight-compose-config.txt" 2>&1 \
    || { log "FATAL: compose config failed (see preflight-compose-config.txt)"; exit 1; }
grep -q "container_name: $CONTAINER" "$OUT/preflight-compose-config.txt" \
    || { log "FATAL: compose config does not resolve container_name: $CONTAINER"; exit 1; }
log "preflight: OK (compose config resolves $CONTAINER, profile $PROFILE)"

# --- 1. stop the current container (the ONLY planned stop) ------------------------
T0=$(date +%s)
log "downtime clock starts: state=$(cstate) — compose down (all profiles)"
compose --profile standard --profile uncensored --profile production down >>"$LOG" 2>&1 \
    || log "WARNING: compose down returned non-zero (continuing with docker stop/rm fallback)"
if [ "$(cstate)" != "missing" ]; then
    docker stop -t 30 "$CONTAINER" >>"$LOG" 2>&1 || true
    docker rm "$CONTAINER" >>"$LOG" 2>&1 || true
fi
[ "$(cstate)" = "missing" ] || { log "FATAL: container still present after down (state=$(cstate))"; exit 1; }
log "container removed"

# --- 2. bring up with N slots ------------------------------------------------------
log "up: PICO_MAX_SLOTS=$SLOTS docker compose --profile $PROFILE up -d"
if ! PICO_MAX_SLOTS="$SLOTS" compose --profile "$PROFILE" up -d >>"$LOG" 2>&1; then
    log "FATAL: compose up failed (see $LOG)"
    exit 1
fi
[ "$(cstate)" != "missing" ] || { log "FATAL: container did not appear after up"; exit 1; }
log "container created (state=$(cstate)) — waiting for healthy"

# --- 3. watchdog --------------------------------------------------------------------
WAITED=0
while [ "$WAITED" -lt "$HEALTH_TIMEOUT" ]; do
    st="$(cstate)"
    if [ "$st" = "exited" ] || [ "$st" = "dead" ]; then
        log "container $st during wait — aborting (manual restore: re-run with PROFILE=production)"
        docker logs --tail 30 "$CONTAINER" >>"$LOG" 2>&1 || true
        exit 1
    fi
    if [ "$st" = "running" ] && health_ok; then
        log "'$CONTAINER': running + /health verified after ${WAITED}s"
        break
    fi
    if [ $((WAITED % 60)) -eq 0 ]; then
        hst=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$CONTAINER" 2>/dev/null || echo n/a)
        log "watchdog: state=$st health=$hst waited=${WAITED}s/${HEALTH_TIMEOUT}s"
    fi
    sleep 10
    WAITED=$((WAITED + 10))
done
if [ "$WAITED" -ge "$HEALTH_TIMEOUT" ] && ! health_ok; then
    log "TIMEOUT: not healthy after ${HEALTH_TIMEOUT}s"
    docker logs --tail 30 "$CONTAINER" >>"$LOG" 2>&1 || true
    exit 1
fi
T1=$(date +%s)
DOWNTIME=$((T1 - T0))
log "VERIFIED: /health = $(curl -fsS --max-time 5 "$BASE/health")"
log "downtime (stop -> verified /health): ${DOWNTIME}s"

# --- 4. boot + config evidence --------------------------------------------------------
{
    echo "== container env (PICO_*) =="
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER" | grep -E '^PICO_' | sort
    echo
    echo "== boot log lines =="
    docker logs "$CONTAINER" 2>&1 | grep -E "pico-entrypoint|Weights loaded|Engine ready|Serving|PLE|LoRA|Vision" | tail -15
} >"$OUT/boot.txt" 2>&1
curl -fsS --max-time 10 "$BASE/metrics" >"$OUT/metrics.txt" 2>&1 || true
{
    echo "slots_requested: $SLOTS"
    echo "profile: $PROFILE"
    echo "max_slots_metric: $(sed -n 's/^pico_qwen4_max_slots //p' "$OUT/metrics.txt")"
    echo "max_context_metric: $(sed -n 's/^pico_qwen4_max_context_tokens //p' "$OUT/metrics.txt")"
    echo "kv_cache_size_tokens: $(grep -o 'kv_cache_size_tokens="[0-9]*"' "$OUT/metrics.txt" | tail -1)"
    echo "uptime: $(sed -n 's/^pico_qwen4_uptime_seconds //p' "$OUT/metrics.txt")"
} >"$OUT/slot-check.txt" 2>&1
MS="$(sed -n 's/^max_slots_metric: //p' "$OUT/slot-check.txt")"
KV="$(sed -n 's/^kv_cache_size_tokens: //p' "$OUT/slot-check.txt")"
log "slot-check: max_slots_metric=$MS kv_cache_size_tokens=$KV"

# --- 5. probes -------------------------------------------------------------------------
probe snapshot snapshot --base-url "$BASE" --out-dir "$OUT/snapshot" --label "slots-$SLOTS"
probe "concurrency-$SLOTS" concurrency --base-url "$BASE" \
    --workload "$SCRIPT_REPO/benchmarks/workloads/longctx_8192.json" \
    --level "$SLOTS" --slots "$SLOTS" --out "$OUT/probe-concurrency-$SLOTS.json"
probe "concurrency-overflow" concurrency --base-url "$BASE" \
    --workload "$SCRIPT_REPO/benchmarks/workloads/longctx_8192.json" \
    --level "$((SLOTS + 1))" --slots "$SLOTS" --out "$OUT/probe-concurrency-$((SLOTS + 1)).json"
probe "needle-128k" needle --base-url "$BASE" \
    --workload "$SCRIPT_REPO/benchmarks/workloads/longctx_131072.json" \
    --replicates 1 --warmup 1 --out "$OUT/probe-needle-128k.json"

# --- 6. summary ----------------------------------------------------------------------------
python3 -I - "$OUT" "$SLOTS" "$PROFILE" "$DOWNTIME" "$MS" "$KV" "$WAITED" <<'EOF'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
slots, profile, downtime, ms, kv, waited = sys.argv[2:8]
def jload(p):
    p = out / p
    return json.loads(p.read_text()) if p.exists() else {}
summary = {
    "slots_requested": int(slots), "profile": profile,
    "downtime_seconds": int(downtime), "health_wait_seconds": int(waited),
    "max_slots_metric": ms, "kv_cache_size_tokens": kv,
    "expected_kv_tokens": int(slots) * 262144,
    "kv_ok": kv == f'kv_cache_size_tokens="{int(slots) * 262144}"',
    "slots_metric_ok": ms == slots,
}
for name, f in [(f"concurrency-{slots}", f"probe-concurrency-{slots}.json"),
                (f"concurrency-{int(slots)+1}", f"probe-concurrency-{int(slots)+1}.json"),
                ("needle-128k", "probe-needle-128k.json")]:
    j = jload(f)
    summary[name] = {k: j.get(k) for k in
                     ("ok", "aggregate_tps", "wall_window_s",
                      "max_requests_running_observed", "max_requests_waiting_observed",
                      "n_needle_hit", "n_measured") if k in j}
sn = jload("snapshot/snapshot.json")
if sn:
    summary["memory"] = sn.get("meminfo")
    summary["docker_stats"] = sn.get("docker_stats")
summary["ok"] = bool(summary["slots_metric_ok"] and summary["kv_ok"]
                     and summary.get(f"concurrency-{slots}", {}).get("ok")
                     and summary.get("needle-128k", {}).get("ok"))
(out / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
print(json.dumps(summary, indent=2, ensure_ascii=False))
EOF
log "=== T08 slot cycle done: slots=$SLOTS (see $OUT/summary.json) ==="