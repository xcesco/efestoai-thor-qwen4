#!/usr/bin/env bash
# t09-campaign.sh — T09 (issue #10): benchmark + agentic regression on the
# LIVE 8-slot production service (no restart).
#
# Runs, in order:
#   1. preflight        — /health + /metrics (max_slots=8, max_context=262144,
#                         DFlash2 acceptance-length gauge)
#   2. noise annotation — loadavg + docker ps at start (shared service:
#                         user Claude Code session, parallel T10/T11 agents)
#   3. snapshot (pre)   — t08_probe.py snapshot (meminfo+swap, docker stats,
#                         boot lines, gauges, tegrastats)
#   4. bench            — bench_runner.py over the 7U historical workload set
#                         (+ the new reasoning workload): warmup + 3
#                         replicates + TTFT passes + --full concurrency
#                         matrix 1..8 — the SAME harness/workloads as the
#                         7U reference campaign (apples-to-apples)
#   5. quality probe    — t09_probe.py quality (objective output checks:
#                         needle, JSON schema, C++ markers, reasoning answer)
#   6. claudecode probe — t09_probe.py claudecode (Anthropic /v1/messages:
#                         PONG correctness + streaming TTFT/tok/s)
#   7. toolquality      — t09_probe.py toolquality (multi-turn tool loop)
#   8. needle-260k      — t08_probe.py needle on the 260786-token workload
#                         (the 256K-side regression spot check; T08 holds the
#                         full context ladder)
#   9. vision probes    — t08_probe.py vision qa + vision longctx
#  10. agentic suite    — tests/agentic/test_agentic_suite.py (multi-turn,
#                         session isolation, history retention, cache TTFT)
#  11. snapshot (post)  — same evidence after the campaign
#  12. noise annotation — loadavg at end
#  13. summary.json     — aggregated PASS/FAIL per evidence
#
# Usage:  ./scripts/t09-campaign.sh [RESULTS_DIR]
# Env:    RUN_REPO (default /home/odino/git/pico-qwen4 — provides .env),
#         PICO_PORT (default from $RUN_REPO/.env),
#         T09_REPLICATES (default 3)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN_REPO="${RUN_REPO:-/home/odino/git/pico-qwen4}"
PORT="${PICO_PORT:-$(sed -n 's/^PICO_PORT=//p' "$RUN_REPO/.env" 2>/dev/null | head -1)}"
PORT="${PORT:-8000}"
BASE="http://127.0.0.1:$PORT"
TS="$(date +%Y%m%d-%H%M%S)"
RESULTS="${1:-$ROOT/benchmarks/results/t09-$TS}"
REPLICATES="${T09_REPLICATES:-3}"
FULLW="$ROOT/benchmarks/workloads/t08_262144full_seed7.json"

# The 7U historical set (7u-20261221/u-fp8-8slot/bench: n_workloads=7,
# 1 multi-turn skip) + the T09 reasoning workload + the agentic multiturn
# manifest (recorded as an explicit multi-turn skip, like tool_calling).
BENCH_WORKLOADS="text_prose code_programming code_edit json_structured \
reasoning_puzzle_seed7 longctx_8192 longctx_32768 tool_calling agentic_multiturn"

log() { echo "[t09 $(date -u +%FT%TZ)] $*" | tee -a "$RESULTS/campaign.log"; }
mkdir -p "$RESULTS"

# --- API key (repo .env fallback; never printed) -----------------------------
if [ -z "${PICO_API_KEY:-}" ] && [ -f "$RUN_REPO/.env" ]; then
    PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$RUN_REPO/.env" | head -1)"
fi
export PICO_API_KEY="${PICO_API_KEY:-}"

probe() { # probe <script.py> <subcommand+args...>
    local script="$1"; shift
    log "probe: $script $1"
    python3 -I "$ROOT/benchmarks/runner/$script" "$@" >>"$RESULTS/probes.log" 2>&1
    local rc=$?
    log "probe: $script rc=$rc"
    return $rc
}

log "=== T09 campaign start (8-slot production config, live service) ==="
log "base=$BASE run_repo=$RUN_REPO replicates=$REPLICATES results=$RESULTS"
{
    echo "host: $(uname -a)"
    echo "git: $(git -C "$ROOT" rev-parse HEAD 2>/dev/null) branch=$(git -C "$ROOT" branch --show-current 2>/dev/null)"
    echo "container: $(docker inspect -f '{{.Config.Image}} {{.State.Status}}' efestoai-thor-qwen4 2>/dev/null)"
} >>"$RESULTS/campaign.log" 2>&1

# --- 1. preflight -------------------------------------------------------------
if ! curl -fsS --max-time 10 "$BASE/health" >>"$RESULTS/campaign.log" 2>&1; then
    log "FATAL: /health not answering on $BASE"
    exit 1
fi
curl -fsS --max-time 10 "$BASE/metrics" 2>/dev/null \
    | grep -E "^pico_qwen4_(max_slots|max_context_tokens|decode_tokens_per_step_avg) " \
    >"$RESULTS/preflight-metrics.txt"
SLOTS_METRIC="$(sed -n 's/^pico_qwen4_max_slots //p' "$RESULTS/preflight-metrics.txt")"
CTX_METRIC="$(sed -n 's/^pico_qwen4_max_context_tokens //p' "$RESULTS/preflight-metrics.txt")"
AL_GAUGE="$(sed -n 's/^pico_qwen4_decode_tokens_per_step_avg //p' "$RESULTS/preflight-metrics.txt")"
log "preflight: /health OK; max_slots=$SLOTS_METRIC max_context=$CTX_METRIC AL_gauge=$AL_GAUGE (DFlash2 acceptance length)"
if [ "$SLOTS_METRIC" != "8" ] || [ "$CTX_METRIC" != "262144" ]; then
    log "WARNING: expected the 8-slot/262144 production config (got $SLOTS_METRIC/$CTX_METRIC)"
fi

# --- 2. noise annotation (start) ------------------------------------------------
{
    echo "ts: $(date -u +%FT%TZ)"
    echo "loadavg: $(cat /proc/loadavg)"
    echo "docker ps:"; docker ps --format '{{.Names}}\t{{.Status}}'
} >"$RESULTS/noise.log" 2>&1
log "noise annotation written (loadavg + docker ps)"

# --- 3. snapshot (pre) ----------------------------------------------------------
probe t08_probe.py snapshot --base-url "$BASE" \
    --out-dir "$RESULTS/snapshot-pre" --label pre-t09

# --- 4. bench (bench_runner, 7U set + reasoning) ----------------------------------
WLDIR="$RESULTS/workloads"
mkdir -p "$WLDIR"
for f in $BENCH_WORKLOADS; do
    cp "$ROOT/benchmarks/workloads/$f.json" "$WLDIR/" || { log "FATAL: workload $f.json missing"; exit 1; }
done
log "bench workloads: $BENCH_WORKLOADS"
python3 -I "$ROOT/benchmarks/runner/bench_runner.py" \
    --base-url "$BASE" \
    --results-dir "$RESULTS/bench" \
    --run-id "t09-bench-$TS" \
    --workloads-dir "$WLDIR" \
    --replicates "$REPLICATES" \
    --warmup 1 \
    --full 2>&1 | tee "$RESULTS/bench.log"
BENCH_RC=${PIPESTATUS[0]}
log "bench (bench_runner) rc=$BENCH_RC"

# --- 5..7. T09 probes ---------------------------------------------------------------
probe t09_probe.py quality --base-url "$BASE" \
    --workloads-dir "$ROOT/benchmarks/workloads" \
    --replicates "$REPLICATES" --out "$RESULTS/probe-quality.json"
probe t09_probe.py claudecode --base-url "$BASE" \
    --replicates "$REPLICATES" --out "$RESULTS/probe-claudecode.json"
probe t09_probe.py toolquality --base-url "$BASE" \
    --replicates "$REPLICATES" --out "$RESULTS/probe-toolquality.json"

# --- 8..9. 256K spot check + vision (t08_probe) ---------------------------------------
probe t08_probe.py needle --base-url "$BASE" --workload "$FULLW" \
    --replicates 2 --warmup 1 --out "$RESULTS/probe-needle-260k.json"
probe t08_probe.py vision --base-url "$BASE" --mode qa \
    --out "$RESULTS/probe-vision-qa.json"
probe t08_probe.py vision --base-url "$BASE" --mode longctx \
    --workload "$FULLW" --out "$RESULTS/probe-vision-longctx.json"

# --- 10. agentic suite ------------------------------------------------------------------
log "agentic suite (tests/agentic)"
python3 -I "$ROOT/tests/agentic/test_agentic_suite.py" \
    --base-url "$BASE" --output "$RESULTS/agentic-tests.json" \
    2>&1 | tee "$RESULTS/agentic-tests.log"
AGENTIC_RC=${PIPESTATUS[0]}
log "agentic suite rc=$AGENTIC_RC"

# --- 11. snapshot (post) -----------------------------------------------------------------
probe t08_probe.py snapshot --base-url "$BASE" \
    --out-dir "$RESULTS/snapshot-post" --label post-t09

# --- 12. noise annotation (end) -------------------------------------------------------------
{
    echo "ts: $(date -u +%FT%TZ)"
    echo "loadavg: $(cat /proc/loadavg)"
} >>"$RESULTS/noise.log" 2>&1
log "noise annotation (end) appended"

# --- 13. summary -----------------------------------------------------------------------------
python3 -I - "$RESULTS" "$BENCH_RC" "$AGENTIC_RC" "$TS" <<'EOF' | tee -a "$RESULTS/campaign.log"
import json, sys
from pathlib import Path
res = Path(sys.argv[1]); bench_rc = int(sys.argv[2]); agentic_rc = int(sys.argv[3]); ts = sys.argv[4]
summary = {"run_id": f"t09-{ts}", "phase": "t09-campaign",
           "bench_rc": bench_rc, "agentic_rc": agentic_rc}

def probe_entry(name, path, keys):
    p = res / path
    if not p.exists():
        return {"ok": False, "missing": True}
    j = json.loads(p.read_text())
    d = {k: j[k] for k in keys if k in j}
    return {"ok": bool(j.get("ok")), **d}

summary["quality"] = probe_entry("quality", "probe-quality.json",
                                 ("n_workloads", "n_failed"))
summary["claudecode"] = probe_entry("claudecode", "probe-claudecode.json",
                                    ("stream_ttft_s_median", "stream_decode_tps_median"))
summary["toolquality"] = probe_entry("toolquality", "probe-toolquality.json",
                                     ("w1_s_median", "w2_s_median"))
summary["needle-260k"] = probe_entry("needle-260k", "probe-needle-260k.json",
                                     ("needle_code", "n_measured", "n_needle_hit"))
summary["vision-qa"] = probe_entry("vision-qa", "probe-vision-qa.json", ("image_qa_ok",))
summary["vision-longctx"] = probe_entry("vision-longctx", "probe-vision-longctx.json",
                                        ("needle_hit", "image_ok", "image_token_cost"))
b = res / "bench" / "summary.json"
if b.exists():
    j = json.loads(b.read_text())
    summary["bench"] = {"n_measured": j.get("n_measured"),
                        "n_skips": j.get("n_skips"),
                        "n_failures": j.get("n_failures"),
                        "aggregate_decode_tps_median": j.get("aggregate_decode_tps_median"),
                        "power": j.get("power")}
a = res / "agentic-tests.json"
if a.exists():
    j = json.loads(a.read_text())
    tests = j.get("results") or j.get("tests") or []
    summary["agentic"] = {"n_tests": len(tests),
                          "n_pass": sum(1 for t in tests if t.get("status") == "PASS")}
summary["ok"] = (bench_rc == 0 and agentic_rc == 0 and
                 all(v.get("ok") for k, v in summary.items()
                     if isinstance(v, dict) and "ok" in v))
(res / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
print(json.dumps(summary, indent=2, ensure_ascii=False))
EOF
log "=== T09 campaign done ==="
