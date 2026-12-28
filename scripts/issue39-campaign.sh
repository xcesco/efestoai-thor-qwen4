#!/usr/bin/env bash
# issue39-campaign.sh — orchestratore autonomo della campagna A/B/C #39.
#
# Indipendente dall'LLM: nohup + detached; heartbeat in $RESULTS/status.json;
# timeout per block / per health / globale; trap EXIT-TERM-INT -> restore
# produzione (docker start del container fermato, NON rimosso: configurazione
# e numero di slot originali intatti). Il watchdog esterno
# (scripts/issue39-watchdog.sh) garantisce il restore anche se questo
# script muore.
#
# Uso:  ./scripts/issue39-campaign.sh
# Env:  RESULTS (default benchmarks/results/20261228-issue39)
#       REPS=10  SMOKE=1  MAIN_REPO=/home/odino/git/pico-qwen4
#       HEALTH_TIMEOUT_S=1500 BLOCK_TIMEOUT_MIN=45 PROBE_TIMEOUT_MIN=15
#       GLOBAL_MAX_MIN=960  IMG_A/IMG_B/IMG_C (override tag/ID immagini)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAIN_REPO="${MAIN_REPO:-/home/odino/git/pico-qwen4}"
RESULTS="${RESULTS:-$ROOT/benchmarks/results/20261228-issue39}"
REPS="${REPS:-10}"
SMOKE="${SMOKE:-0}"
BASE="${BASE:-http://127.0.0.1:8000}"
CAND_PROJECT=efestoai-issue39
CAND_NAME=issue39-candidate
PROD_NAME=efestoai-qwen4
HEALTH_TIMEOUT_S="${HEALTH_TIMEOUT_S:-1500}"
BLOCK_TIMEOUT_MIN="${BLOCK_TIMEOUT_MIN:-45}"
PROBE_TIMEOUT_MIN="${PROBE_TIMEOUT_MIN:-15}"
GLOBAL_MAX_MIN="${GLOBAL_MAX_MIN:-960}"
STRESS_WORKLOAD="${STRESS_WORKLOAD:-$ROOT/benchmarks/workloads/longctx_32768.json}"
T0=$(date +%s)

mkdir -p "$RESULTS"/{inventory,smoke,measurements}

# --- image IDs (immutable) from the build manifest --------------------------
IMAGES_TSV="$ROOT/experiments/issue39/images.tsv"
img_of() { # img_of <profile a|b|c> — env IMG_A/IMG_B/IMG_C override
    local p tag ov
    p="$(echo "$1" | tr 'A-Z' 'a-z')"
    tag="$(awk -F'\t' -v p="dev-39-$p" '$1==p {print $5}' "$IMAGES_TSV" | tail -1)"
    ov="$(eval "echo \${IMG_$(echo "$p" | tr 'a-z' 'A-Z'):-}")"
    echo "${ov:-$tag}"
}

# --- API key (main repo .env; never printed) --------------------------------
KEY="$(sed -n 's/^PICO_API_KEY=//p' "$MAIN_REPO/.env" 2>/dev/null | head -1)"
export PICO_API_KEY="$KEY"
export PICO_PORT=8000 JB_RUNTIME=pico

log() { echo "[issue39 $(date -u +%FT%TZ)] $*" | tee -a "$RESULTS/campaign.log"; }

beat() { # beat <phase> <detail>
    local phase="$1" detail="$2"
    printf '{"phase":"%s","detail":"%s","utc":"%s","elapsed_min":%s}\n' \
        "$phase" "$detail" "$(date -u +%FT%TZ)" \
        "$(( ($(date +%s) - T0) / 60 ))" > "$RESULTS/status.json.tmp"
    mv "$RESULTS/status.json.tmp" "$RESULTS/status.json"
}

cand_up() { # cand_up <image-tag-or-id> — recreate the candidate container
    ( cd "$ROOT" && \
      EFESTOAI_PROJECT_NAME="$CAND_PROJECT" \
      EFESTOAI_CONTAINER_NAME="$CAND_NAME" \
      EFESTOAI_IMAGE="$1" \
      EFESTOAI_MODELS_DIR="$MAIN_REPO/models" \
      EFESTOAI_BIND=127.0.0.1 \
      EFESTOAI_PORT=8000 \
      PICO_MAX_SLOTS=8 \
      PICO_PLE_CACHE_MB=512 \
      docker compose up -d ) >>"$RESULTS/campaign.log" 2>&1
    local got want
    got="$(docker inspect "$CAND_NAME" --format '{{.Image}}' 2>/dev/null)"
    want="$(docker image inspect "$1" --format '{{.Id}}' 2>/dev/null)"
    [ -n "$got" ] && [ "$got" = "$want" ]
}

cand_health() { # cand_health [timeout_s]
    local t="${1:-$HEALTH_TIMEOUT_S}" i=0
    while [ "$i" -lt "$t" ]; do
        if docker inspect "$CAND_NAME" --format '{{.State.Running}}' 2>/dev/null | grep -q true \
           && curl -fsS -m 5 "$BASE/health" >/dev/null 2>&1; then
            return 0
        fi
        sleep 15; i=$((i + 15))
    done
    return 1
}

cand_down() {
    ( cd "$ROOT" && EFESTOAI_PROJECT_NAME="$CAND_PROJECT" \
        docker compose down --remove-orphans ) >>"$RESULTS/campaign.log" 2>&1 || true
}

scrape() { # scrape <outfile>
    curl -fsS -m 20 -H "Authorization: Bearer $KEY" "$BASE/metrics" >"$1" 2>/dev/null || echo "# scrape failed" >"$1"
}

acceptance_gauges() { # acceptance_gauges <infile>
    grep -E '^pico_qwen4_(decode_verify_steps_total|decode_tokens_per_step_avg|prefix_cache_hit_ratio|max_slots|max_context_tokens) ' "$1" 2>/dev/null
}

restore_prod() { # restore_prod — idempotent
    [ "${RESTORED:-0}" = "1" ] && return 0
    RESTORED=1
    log "RESTORE: candidate down + production start"
    cand_down
    docker start "$PROD_NAME" >/dev/null 2>&1 || true
    local i=0
    while [ "$i" -lt 1200 ]; do
        curl -fsS -m 5 "$BASE/health" >/dev/null 2>&1 && break
        sleep 15; i=$((i + 15))
    done
    {
        echo "=== restore $(date -u +%FT%TZ) ==="
        echo "--- health ---"; curl -fsS -m 10 "$BASE/health"; echo
        echo "--- identity ---"
        docker inspect "$PROD_NAME" --format 'image={{.Config.Image}} id={{.Image}} status={{.State.Status}} started={{.State.StartedAt}} restarts={{.RestartCount}}'
        docker inspect "$PROD_NAME" --format '{{range .Config.Env}}{{println .}}{{end}}' | grep -E 'PICO_MAX_SLOTS|PICO_MAX_CONTEXT|PICO_IMAGE|PICO_DFLASH2' || true
        docker port "$PROD_NAME" 2>/dev/null || true
        docker inspect "$PROD_NAME" --format '{{range .Mounts}}{{.Source}}:{{.Destination}} rw={{.RW}}{{println}}{{end}}'
        echo "--- smoke OpenAI ---"
        curl -fsS -m 120 -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
            -d '{"model":"qwen4","messages":[{"role":"user","content":"Reply with exactly: PONG39"}],"max_tokens":64,"stream":false}' \
            "$BASE/v1/chat/completions"; echo
        echo "--- smoke Anthropic ---"
        curl -fsS -m 180 -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
            -d '{"model":"qwen4","max_tokens":256,"messages":[{"role":"user","content":"Reply with exactly: PONG39"}],"stream":false}' \
            "$BASE/v1/messages"; echo
    } >"$RESULTS/inventory/post-restore.txt" 2>&1
    log "RESTORE: done (see inventory/post-restore.txt)"
}

on_exit() { local rc=$?; restore_prod; beat "exit" "rc=$rc"; exit "$rc"; }
trap on_exit EXIT
trap 'log "signal received"; exit 143' TERM INT

run_probe() { # run_probe <logfile> <cmd...>
    local logf="$1"; shift
    timeout "$((PROBE_TIMEOUT_MIN * 60))" "$@" >>"$logf" 2>&1
    local rc=$?
    log "probe rc=$rc: $(basename "${@: -1}") ${*:2}"
    return "$rc"
}

run_block() { # run_block <profile> <rep:NN> <dir> [bench extra args...]
    local P="$1" rep="$2" dir="$3"; shift 3
    mkdir -p "$dir"
    beat "block" "$P rep$rep"
    log "BLOCK $P rep$rep -> $dir"

    # tegrastats window for the whole block (temp/freq/power evidence)
    stdbuf -oL timeout "$((BLOCK_TIMEOUT_MIN * 60 + 300))" tegrastats --interval 1000 \
        >"$dir/tegrastats-block.log" 2>/dev/null &
    local tgid=$!

    # 1. preflight + container identity
    scrape "$dir/preflight-metrics.txt"
    acceptance_gauges "$dir/preflight-metrics.txt" >"$dir/preflight-acceptance.txt"
    docker inspect "$CAND_NAME" --format 'image={{.Config.Image}} id={{.Image}}' \
        >"$dir/container-image.txt" 2>&1
    local slots ctx
    slots="$(sed -n 's/^pico_qwen4_max_slots //p' "$dir/preflight-metrics.txt")"
    ctx="$(sed -n 's/^pico_qwen4_max_context_tokens //p' "$dir/preflight-metrics.txt")"
    log "preflight $P rep$rep: slots=$slots ctx=$ctx"
    if [ "$slots" != "8" ] || [ "$ctx" != "262144" ]; then
        log "PREFLIGHT MISMATCH $P rep$rep (slots=$slots ctx=$ctx) — recorded, block continues"
    fi

    # 2. main protocol (jetson_bench, protocol #26 frozen)
    timeout "$((BLOCK_TIMEOUT_MIN * 60))" \
        "$ROOT/scripts/run-jetson-bench.sh" "$dir/bench" \
        --suites throughput,speedbench,longctx \
        --concurrency 1,4,8 --replicates 1 "$@" \
        >>"$RESULTS/campaign.log" 2>&1
    log "bench $P rep$rep rc=$?"

    # 3. agentic replay (objective probes, 1 replicate each)
    mkdir -p "$dir/agentic"
    run_probe "$dir/agentic/probes.log" python3 -I "$ROOT/benchmarks/runner/t09_probe.py" quality \
        --base-url "$BASE" --api-key "$KEY" --replicates 1 --out "$dir/agentic/quality.json"
    run_probe "$dir/agentic/probes.log" python3 -I "$ROOT/benchmarks/runner/t09_probe.py" claudecode \
        --base-url "$BASE" --api-key "$KEY" --replicates 1 --out "$dir/agentic/claudecode.json"
    run_probe "$dir/agentic/probes.log" python3 -I "$ROOT/benchmarks/runner/t09_probe.py" toolquality \
        --base-url "$BASE" --api-key "$KEY" --replicates 1 --out "$dir/agentic/toolquality.json"

    # 4. stress: distinct sessions C4 then C8
    mkdir -p "$dir/stress"
    run_probe "$dir/stress/probes.log" python3 -I "$ROOT/benchmarks/runner/t08_probe.py" concurrency \
        --base-url "$BASE" --api-key "$KEY" --workload "$STRESS_WORKLOAD" \
        --level 4 --slots 8 --out "$dir/stress/c4.json"
    run_probe "$dir/stress/probes.log" python3 -I "$ROOT/benchmarks/runner/t08_probe.py" concurrency \
        --base-url "$BASE" --api-key "$KEY" --workload "$STRESS_WORKLOAD" \
        --level 8 --slots 8 --out "$dir/stress/c8.json"

    # 5. snapshot (RAM/swap/tegrastats tail) + docker stats + post metrics
    mkdir -p "$dir/snapshot"
    run_probe "$dir/snapshot/probe.log" python3 -I "$ROOT/benchmarks/runner/t08_probe.py" snapshot \
        --base-url "$BASE" --out-dir "$dir/snapshot" --label "issue39-$P-rep$rep"
    docker stats --no-stream --format '{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.PIDs}}' \
        "$CAND_NAME" >"$dir/docker-stats.txt" 2>&1 || true
    scrape "$dir/metrics-after.txt"
    acceptance_gauges "$dir/metrics-after.txt" >"$dir/after-acceptance.txt"

    kill "$tgid" 2>/dev/null || true
    wait "$tgid" 2>/dev/null || true
    log "BLOCK $P rep$rep done"
}

rotation() { # rotation <rep 1-based> -> three profile letters
    case $(( ($1 - 1) % 3 )) in
        0) echo "A B C" ;;
        1) echo "B C A" ;;
        *) echo "C A B" ;;
    esac
}

elapsed_min() { echo $(( ($(date +%s) - T0) / 60 )); }

# ================================ main ======================================
log "=== issue #39 campaign start (REPS=$REPS SMOKE=$SMOKE) ==="
log "images: A=$(img_of a) B=$(img_of b) C=$(img_of c)"

# original configuration snapshot (before anything is stopped)
{
    echo "=== config originale $(date -u +%FT%TZ) ==="
    echo "--- docker ps ---"; docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
    echo "--- production inspect ---"
    docker inspect "$PROD_NAME" --format 'image={{.Config.Image}} id={{.Image}} status={{.State.Status}} restarts={{.RestartCount}}'
    docker inspect "$PROD_NAME" --format '{{range .Config.Env}}{{println .}}{{end}}'
    docker inspect "$PROD_NAME" --format '{{range .Mounts}}{{.Source}}:{{.Destination}} rw={{.RW}}{{println}}{{end}}'
    echo "--- compose config (main repo) ---"
    ( cd "$MAIN_REPO" && docker compose config 2>/dev/null ) | head -120
    echo "--- .env (main repo, key redatta) ---"
    sed 's/^PICO_API_KEY=.*/PICO_API_KEY=<redacted>/' "$MAIN_REPO/.env"
} >"$RESULTS/inventory/config-original.txt" 2>&1

# pre-stop smoke on production
{
    echo "=== smoke pre-stop $(date -u +%FT%TZ) ==="
    curl -fsS -m 30 -H "Authorization: Bearer $KEY" "$BASE/v1/models"; echo
    curl -fsS -m 120 -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
        -d '{"model":"qwen4","messages":[{"role":"user","content":"Reply with exactly: PONG39"}],"max_tokens":64,"stream":false}' \
        "$BASE/v1/chat/completions"; echo
} >"$RESULTS/inventory/smoke-pre-stop.txt" 2>&1 || log "WARN pre-stop smoke failed"

log "STOP produzione ($PROD_NAME) — un solo motore alla volta"
docker stop "$PROD_NAME" >>"$RESULTS/campaign.log" 2>&1
beat "stopped-prod" "candidate phase"

# --- smoke block (plumbing validation on profile A) --------------------------
if [ "$SMOKE" = "1" ]; then
    log "SMOKE: candidate up on A"
    if cand_up "$(img_of a)" && cand_health 900; then
        run_block A 99 "$RESULTS/smoke" \
            --speedbench-limit 4 --num-requests 6 --longctx-sizes 32768
        log "SMOKE: block rc recorded; campaign continues"
    else
        log "SMOKE: candidate failed to come up — ABORT"
        exit 1
    fi
fi

# --- the 10 paired replicates ------------------------------------------------
GLOBAL_HIT=0
for r in $(seq -w 1 "$REPS"); do
    if [ "$(elapsed_min)" -ge "$GLOBAL_MAX_MIN" ]; then
        log "GLOBAL deadline ${GLOBAL_MAX_MIN} min reached at rep $r — restoring"
        GLOBAL_HIT=1
        break
    fi
    read -r -a order <<<"$(rotation "$((10#$r))")"
    for P in "${order[@]}"; do
        if [ "$(elapsed_min)" -ge "$GLOBAL_MAX_MIN" ]; then GLOBAL_HIT=1; break; fi
        img="$(img_of "$(echo "$P" | tr 'A-Z' 'a-z')")"
        beat "up" "$P rep$r ($img)"
        if ! cand_up "$img"; then
            log "UP FAIL $P rep$r — retry once (down+up)"
            cand_down; sleep 5
            cand_up "$img" || { log "UP FAIL 2nd $P rep$r — block skipped"; continue; }
        fi
        if ! cand_health; then
            log "HEALTH FAIL $P rep$r — retry once"
            cand_down; sleep 5
            cand_up "$img" && cand_health || { log "HEALTH FAIL 2nd $P rep$r — block skipped"; continue; }
        fi
        run_block "$P" "$r" "$RESULTS/profiles/$P/rep$r"
    done
done

beat "campaign" "done global_hit=$GLOBAL_HIT"
log "=== campaign loop finished (global_hit=$GLOBAL_HIT) ==="
# restore happens via the EXIT trap