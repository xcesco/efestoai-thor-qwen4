#!/usr/bin/env bash
# t08-phase1.sh — T08 phase 1 (issue #9): the 8-slot production configuration.
#
# Runs, against the LIVE service (no restart):
#   1. preflight          — /health, /metrics (max_slots=8, max_context=262144)
#   2. snapshot (pre)     — meminfo+swap, docker stats, boot lines, tegrastats
#   3. context ladder     — bench_runner.py over 8K/32K/128K/212K/260K needle
#                           workloads (+ text_prose), warmup + replicates,
#                           TTFT passes; --full adds the 1..8 concurrency matrix
#   4. probes             — t08_probe.py: bound (context-limit semantics),
#                           coldwarm (prefix cache cold vs warm + shared
#                           prefix), needle (quality/no-truncation at 260K),
#                           vision qa + vision longctx (image IN the 256K
#                           context), concurrency 8 (slot occupancy samples)
#   5. snapshot (post)    — same evidence after the campaign
#   6. summary.json       — aggregated PASS/FAIL per evidence
#
# Usage:  ./scripts/t08-phase1.sh [RESULTS_DIR]
# Env:    RUN_REPO (default /home/odino/git/pico-qwen4 — provides .env),
#         PICO_PORT (default 8000), T08_REPLICATES (default 2),
#         T08_FULL_MATRIX (default 1), T08_LADDER_WORKLOADS (override)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN_REPO="${RUN_REPO:-/home/odino/git/pico-qwen4}"
PORT="${PICO_PORT:-$(sed -n 's/^PICO_PORT=//p' "$RUN_REPO/.env" 2>/dev/null | head -1)}"
PORT="${PORT:-8000}"
BASE="http://127.0.0.1:$PORT"
TS="$(date +%Y%m%d-%H%M%S)"
RESULTS="${1:-$ROOT/benchmarks/results/t08-$TS-8slot}"
REPLICATES="${T08_REPLICATES:-2}"
FULL_MATRIX="${T08_FULL_MATRIX:-1}"
LADDER="${T08_LADDER_WORKLOADS:-text_prose longctx_8192 longctx_32768 longctx_131072 longctx_262144_seed7_p25 t08_262144full_seed7}"
FULLW="$ROOT/benchmarks/workloads/t08_262144full_seed7.json"

log() { echo "[t08-p1 $(date -u +%FT%TZ)] $*" | tee -a "$RESULTS/phase1.log"; }
mkdir -p "$RESULTS"

# --- API key (repo .env fallback; never printed) -----------------------------
if [ -z "${PICO_API_KEY:-}" ] && [ -f "$RUN_REPO/.env" ]; then
    PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$RUN_REPO/.env" | head -1)"
fi
export PICO_API_KEY="${PICO_API_KEY:-}"

probe() { # probe <name> <args...> — run a t08_probe.py subcommand, tee log
    local name="$1"; shift
    log "probe: $name $*"
    python3 -I "$ROOT/benchmarks/runner/t08_probe.py" "$@" \
        >>"$RESULTS/probes.log" 2>&1
    local rc=$?
    log "probe: $name rc=$rc"
    return $rc
}

log "=== T08 phase 1 start (8-slot production config) ==="
log "base=$BASE run_repo=$RUN_REPO replicates=$REPLICATES full_matrix=$FULL_MATRIX results=$RESULTS"
{
    echo "host: $(uname -a)"
    echo "git: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null)"
    echo "compose project container: $(docker inspect -f '{{.Config.Image}}' efestoai-thor-qwen4 2>/dev/null)"
    docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' | head -5
} >>"$RESULTS/phase1.log" 2>&1

# --- 1. preflight -------------------------------------------------------------
if ! curl -fsS --max-time 10 "$BASE/health" >>"$RESULTS/phase1.log" 2>&1; then
    log "FATAL: /health not answering on $BASE"
    exit 1
fi
curl -fsS --max-time 10 "$BASE/metrics" 2>/dev/null \
    | grep -E "^pico_qwen4_(max_slots|max_context_tokens) " >"$RESULTS/preflight-metrics.txt"
SLOTS_METRIC="$(sed -n 's/^pico_qwen4_max_slots //p' "$RESULTS/preflight-metrics.txt")"
CTX_METRIC="$(sed -n 's/^pico_qwen4_max_context_tokens //p' "$RESULTS/preflight-metrics.txt")"
log "preflight: /health OK; max_slots=$SLOTS_METRIC max_context=$CTX_METRIC"
if [ "$SLOTS_METRIC" != "8" ] || [ "$CTX_METRIC" != "262144" ]; then
    log "WARNING: expected the 8-slot/262144 production config (got $SLOTS_METRIC/$CTX_METRIC)"
fi

# --- 2. snapshot (pre) ----------------------------------------------------------
probe snapshot snapshot --base-url "$BASE" --out-dir "$RESULTS/snapshot-pre" --label pre-phase1

# --- 3. context ladder (bench_runner) -------------------------------------------
WLDIR="$RESULTS/workloads"
mkdir -p "$WLDIR"
for f in $LADDER; do
    cp "$ROOT/benchmarks/workloads/$f.json" "$WLDIR/" || { log "FATAL: workload $f.json missing"; exit 1; }
done
log "ladder workloads: $LADDER"
FULLARG=""
[ "$FULL_MATRIX" = "1" ] && FULLARG="--full"
# shellcheck disable=SC2086
python3 -I "$ROOT/benchmarks/runner/bench_runner.py" \
    --base-url "$BASE" \
    --results-dir "$RESULTS/ladder" \
    --run-id "t08-ladder-$TS" \
    --workloads-dir "$WLDIR" \
    --replicates "$REPLICATES" \
    --warmup 1 \
    $FULLARG 2>&1 | tee "$RESULTS/ladder.log"
LADDER_RC=${PIPESTATUS[0]}
log "ladder (bench_runner) rc=$LADDER_RC"

# --- 4. probes -------------------------------------------------------------------
probe bound bound --base-url "$BASE" --workload "$FULLW" --out "$RESULTS/probe-bound.json"
probe coldwarm coldwarm --base-url "$BASE" --workload "$ROOT/benchmarks/workloads/longctx_131072.json" \
    --max-tokens 256 --out "$RESULTS/probe-coldwarm.json"
probe needle260k needle --base-url "$BASE" --workload "$FULLW" \
    --replicates "$REPLICATES" --warmup 1 --out "$RESULTS/probe-needle-260k.json"
probe vision-qa vision --base-url "$BASE" --mode qa --out "$RESULTS/probe-vision-qa.json"
probe vision-longctx vision --base-url "$BASE" --mode longctx --workload "$FULLW" \
    --out "$RESULTS/probe-vision-longctx.json"
probe concurrency8 concurrency --base-url "$BASE" --workload "$ROOT/benchmarks/workloads/longctx_8192.json" \
    --level 8 --slots 8 --out "$RESULTS/probe-concurrency-8.json"

# --- 5. snapshot (post) -----------------------------------------------------------
probe snapshot snapshot --base-url "$BASE" --out-dir "$RESULTS/snapshot-post" --label post-phase1

# --- 6. summary --------------------------------------------------------------------
python3 -I - "$RESULTS" "$LADDER_RC" "$TS" <<'EOF' | tee -a "$RESULTS/phase1.log"
import json, sys
from pathlib import Path
res = Path(sys.argv[1]); ladder_rc = int(sys.argv[1+1]); ts = sys.argv[3]
summary = {"run_id": f"t08-{ts}-8slot", "phase": "phase1-8slot",
           "ladder_rc": ladder_rc}
def probe_ok(name, path):
    p = res / path
    if not p.exists():
        return False, "missing"
    j = json.loads(p.read_text())
    return bool(j.get("ok")), {k: j[k] for k in
        ("needle_hit", "image_ok", "image_token_cost", "case_a_ok", "case_b_ok",
         "case_c_ok", "aggregate_tps", "max_requests_running_observed",
         "max_requests_waiting_observed") if k in j}
for name, path in [
    ("bound", "probe-bound.json"),
    ("coldwarm", "probe-coldwarm.json"),
    ("needle-260k", "probe-needle-260k.json"),
    ("vision-qa", "probe-vision-qa.json"),
    ("vision-longctx", "probe-vision-longctx.json"),
    ("concurrency-8", "probe-concurrency-8.json"),
]:
    ok, detail = probe_ok(name, path)
    summary[name] = {"ok": ok, **detail}
lad = res / "ladder" / "summary.json"
if lad.exists():
    j = json.loads(lad.read_text())
    summary["ladder"] = {"n_measured": j.get("n_measured"),
                         "n_failures": j.get("n_failures"),
                         "n_skips": j.get("n_skips"),
                         "aggregate_decode_tps_median": j.get("aggregate_decode_tps_median")}
summary["ok"] = (ladder_rc == 0 and all(v.get("ok") for k, v in summary.items()
                                        if isinstance(v, dict) and "ok" in v))
(res / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
print(json.dumps(summary, indent=2, ensure_ascii=False))
EOF
log "=== T08 phase 1 done ==="