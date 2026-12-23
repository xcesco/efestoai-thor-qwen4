#!/usr/bin/env bash
# migrate-container.sh — T06 runtime migration (issue #7, Epic #1).
#
# Recreates the inference container under the unified compose project
# `efestoai-thor-qwen4` (container_name efestoai-thor-qwen4), retiring the
# legacy project `pico-qwen4`, WITHOUT a double engine: the legacy container
# is stopped before the new one starts, and removed after the new one is
# verified healthy. Single GPU service on port 8000 the whole time.
#
# Why detached (Epic constraint): the container serving Claude Code is the
# one being migrated — a COLD model load takes ~6 min (single-core dequant;
# T04/T05 measurement 2026-12-23) and the orchestrating session may lose its
# endpoint mid-wait. Run it detached and let the watchdog + trap do the job:
#
#   nohup ./scripts/migrate-container.sh >/dev/null 2>&1 &
#   tail -f <OUT_DIR>/migrate.log        # persistent log (see below)
#
# Flow:
#   0. preflight  — image exists, legacy container exists, compose config
#                   resolves (container name, models mount, port)
#   1. gpu-mutex.sh ensure-pico-exclusive — stop the vLLM `qwen4` container
#      if up (viceversa rule: never two engines)
#   2. stop legacy `pico-qwen4` (compose -p pico-qwen4, docker stop fallback)
#   3. `docker compose --profile production up -d` of the NEW project
#      (COMPOSE_FILE + --project-directory RUN_REPO: .env/models live in the
#      main checkout, the compose file may come from a worktree)
#   4. watchdog — poll health every 10s up to HEALTH_TIMEOUT (default 900s),
#      heartbeat every 60s; early-exit detection (exited/restarting)
#   5. verify /health — status/version/model must match EXPECT_*
#   6. success — remove the legacy project (compose down), write evidence
#      (health.json, docker ps, engine log tail, summary) and exit 0
#
# Auto-restore (trap on INT/TERM + every failure path after step 2):
#   stop the new container (avoid a port-8000 clash), start the legacy one,
#   wait for its /health, log RESTORED / RESTORE-FAILED, exit 1. So even if
#   this script is killed mid-cold-load, the service Claude Code depends on
#   comes back on the legacy project.
#
# Usage:  ./scripts/migrate-container.sh     (or: make migrate)
# Env:
#   RUN_REPO        repo providing .env + models/ (default
#                   /home/odino/git/pico-qwen4 — the main checkout; a worktree
#                   has neither .env nor models/)
#   COMPOSE_FILE    compose file to UP (default: <script repo>/docker-compose.yml)
#   HEALTH_PORT     port of /health (default: PICO_PORT from RUN_REPO/.env, else 8000)
#   HEALTH_TIMEOUT  seconds to wait for the new container to become healthy
#                   (default 900; cold load ~360s + margin)
#   RESTORE_TIMEOUT seconds to wait for the legacy container after auto-restore
#                   (default 300)
#   LEGACY_HTTP200_RESTORE=1
#                   the legacy restore target answers /health with HTTP 200 and
#                   an EMPTY body (vLLM-style): the auto-restore health check
#                   degrades to "HTTP 200 is enough" instead of matching the
#                   Pico status/version/model fields
#   EXPECT_STATUS / EXPECT_VERSION / EXPECT_MODEL
#                   expected /health fields (default ok / 0.12.0-cpp / qwen4)
#   OUT_DIR         evidence dir (default <script repo>/benchmarks/results/migrate-<TS>)
#   DRY_RUN=1       log the plan, execute nothing
#
# Downtime is measured from the legacy stop to the verified /health and
# recorded in the evidence summary (criterion: no UNPLANNED stop — the only
# stop is this planned migration).

set -uo pipefail

SCRIPT_REPO=$(cd "$(dirname "$0")/.." && pwd)
RUN_REPO=${RUN_REPO:-/home/odino/git/pico-qwen4}
COMPOSE_FILE=${COMPOSE_FILE:-$SCRIPT_REPO/docker-compose.yml}
LEGACY_PROJECT=${LEGACY_PROJECT:-pico-qwen4}
LEGACY_CONTAINER=${LEGACY_CONTAINER:-pico-qwen4}
NEW_CONTAINER=${NEW_CONTAINER:-efestoai-thor-qwen4}
NEW_PROJECT=${NEW_PROJECT:-efestoai-thor-qwen4}
IMAGE=${PICO_IMAGE:-efestoai-thor-qwen4:runtime}
HEALTH_TIMEOUT=${HEALTH_TIMEOUT:-900}
RESTORE_TIMEOUT=${RESTORE_TIMEOUT:-300}
LEGACY_HTTP200_RESTORE=${LEGACY_HTTP200_RESTORE:-0}
EXPECT_STATUS=${EXPECT_STATUS:-ok}
EXPECT_VERSION=${EXPECT_VERSION:-0.12.0-cpp}
EXPECT_MODEL=${EXPECT_MODEL:-qwen4}
TS=$(date +%Y%m%d-%H%M%S)
OUT_DIR=${OUT_DIR:-$SCRIPT_REPO/benchmarks/results/migrate-$TS}
DRY=${DRY_RUN:-0}

# Persistent logs: $OUT_DIR/migrate.log (committed as evidence when OUT_DIR is
# under benchmarks/results) + a nohup-side copy under $RUN_REPO/logs when the
# orchestrator redirects there.
mkdir -p "$OUT_DIR" 2>/dev/null || true
LOG=$OUT_DIR/migrate.log

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[migrate $(ts)] $*" | tee -a "$LOG"; }

cstate() {
    local st
    st=$(docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null) || st=missing
    [ -n "$st" ] || st=missing
    echo "$st"
}

health_json() { # health_json <port>
    curl -fsS --max-time 5 "http://127.0.0.1:$1/health" 2>/dev/null
}

health_ok() { # health_ok <port> — status/version/model all match EXPECT_*
    local j
    j=$(health_json "$1") || return 1
    case "$j" in
        *"\"status\":\"$EXPECT_STATUS\""*) ;;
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

# wait_health <port> <timeout> <container> — poll docker health status AND
# /health until both agree; returns 0 on success, 1 on timeout/exit.
wait_health() {
    local port=$1 timeout=$2 name=$3 waited=0 st hst
    while [ "$waited" -lt "$timeout" ]; do
        st=$(cstate "$name")
        if [ "$st" = "exited" ] || [ "$st" = "dead" ]; then
            log "container '$name' exited during wait — aborting wait"
            return 1
        fi
        if [ "$st" = "running" ] && health_ok "$port"; then
            log "'$name': running + /health verified (${EXPECT_STATUS}/${EXPECT_VERSION}/${EXPECT_MODEL}) after ${waited}s"
            return 0
        fi
        if [ $((waited % 60)) -eq 0 ]; then # heartbeat once per minute
            hst=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$name" 2>/dev/null || echo n/a)
            log "watchdog: '$name' state=$st health=$hst waited=${waited}s/${timeout}s"
        fi
        sleep 10
        waited=$((waited + 10))
    done
    log "TIMEOUT: '$name' not healthy after ${timeout}s"
    return 1
}

# wait_restore_health <port> <timeout> <container> — restore-side health wait.
# With LEGACY_HTTP200_RESTORE=1 the legacy target is vLLM-style (/health =
# HTTP 200, empty body), so the Pico body match is not applicable.
wait_restore_health() {
    local port=$1 timeout=$2 name=$3 waited=0
    if [ "$LEGACY_HTTP200_RESTORE" != "1" ]; then
        wait_health "$port" "$timeout" "$name"
        return $?
    fi
    while [ "$waited" -lt "$timeout" ]; do
        if [ "$(cstate "$name")" = "running" ] \
            && curl -fsS -o /dev/null --max-time 5 "http://127.0.0.1:$port/health" 2>/dev/null; then
            log "'$name': running + HTTP 200 on /health after ${waited}s (vLLM-style restore)"
            return 0
        fi
        sleep 5
        waited=$((waited + 5))
    done
    log "TIMEOUT: '$name' not serving HTTP 200 after ${timeout}s"
    return 1
}

# --- auto-restore (trap target) ---------------------------------------------
RESTORED=0
restore_legacy() {
    [ "$RESTORED" = "0" ] || return 0
    RESTORED=1
    log "AUTO-RESTORE: bringing the legacy project back"
    if [ "$(cstate "$NEW_CONTAINER")" = "running" ]; then
        docker stop -t 30 "$NEW_CONTAINER" >>"$LOG" 2>&1 \
            && log "auto-restore: stopped '$NEW_CONTAINER' (port-8000 clash guard)" \
            || log "auto-restore: WARNING — docker stop '$NEW_CONTAINER' failed"
    fi
    if [ "$(cstate "$LEGACY_CONTAINER")" = "missing" ]; then
        log "auto-restore: ERROR — legacy container '$LEGACY_CONTAINER' is gone; manual recovery needed"
        return 1
    fi
    if docker start "$LEGACY_CONTAINER" >>"$LOG" 2>&1; then
        log "auto-restore: started '$LEGACY_CONTAINER' — waiting for /health (timeout ${RESTORE_TIMEOUT}s)"
        if wait_restore_health "$HEALTH_PORT" "$RESTORE_TIMEOUT" "$LEGACY_CONTAINER"; then
            log "AUTO-RESTORE: OK — legacy service healthy again (downtime absorbed by the trap)"
            return 0
        fi
        log "AUTO-RESTORE: WARNING — legacy started but /health not verified within ${RESTORE_TIMEOUT}s"
        return 1
    fi
    log "AUTO-RESTORE: ERROR — docker start '$LEGACY_CONTAINER' failed"
    return 1
}

on_term() { log "INT/TERM received"; restore_legacy; exit 1; }
trap on_term INT TERM

fail() { # fail <reason>
    log "FAIL: $1"
    restore_legacy || true
    exit 1
}

# --- resolve the health port from RUN_REPO/.env -----------------------------
HEALTH_PORT=${HEALTH_PORT:-$(sed -n 's/^PICO_PORT=//p' "$RUN_REPO/.env" 2>/dev/null | head -1)}
HEALTH_PORT=${HEALTH_PORT:-8000}

log "=== T06 migration start ==="
log "run_repo=$RUN_REPO compose_file=$COMPOSE_FILE legacy=$LEGACY_PROJECT/$LEGACY_CONTAINER new=$NEW_PROJECT/$NEW_CONTAINER image=$IMAGE port=$HEALTH_PORT timeout=${HEALTH_TIMEOUT}s dry_run=$DRY"
{
    echo "host: $(uname -a)"
    echo "pre-state:"
    docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' | head -20
} >>"$LOG" 2>&1

if [ "$DRY" = "1" ]; then
    log "DRY-RUN: plan = ensure-pico-exclusive -> stop $LEGACY_CONTAINER -> compose up -d ($NEW_PROJECT, profile production) -> wait healthy <=${HEALTH_TIMEOUT}s -> verify /health ($EXPECT_STATUS/$EXPECT_VERSION/$EXPECT_MODEL) -> compose down $LEGACY_PROJECT"
    exit 0
fi

# --- 0. preflight ------------------------------------------------------------
command -v docker >/dev/null 2>&1 || fail "docker not found"
docker image inspect "$IMAGE" >/dev/null 2>&1 || fail "image $IMAGE not found locally (build/promote it first — see report)"
[ -f "$RUN_REPO/.env" ] || fail "no .env in $RUN_REPO (PICO_API_KEY + port live there)"
[ -d "$RUN_REPO/models" ] || fail "no models/ in $RUN_REPO"
[ -f "$COMPOSE_FILE" ] || fail "compose file $COMPOSE_FILE not found"
[ "$(cstate "$LEGACY_CONTAINER")" != "missing" ] || fail "legacy container '$LEGACY_CONTAINER' does not exist — nothing to migrate"
if [ "$(cstate "$NEW_CONTAINER")" != "missing" ]; then
    log "container '$NEW_CONTAINER' already exists (state=$(cstate "$NEW_CONTAINER")) — refusing to double-create; remove it first or re-run after cleanup"
    fail "new container already present"
fi
# Compose config must resolve to the unified name, the models mount and the port.
if ! (cd "$RUN_REPO" && docker compose -f "$COMPOSE_FILE" --project-directory "$RUN_REPO" config 2>>"$LOG") \
        | grep -q "container_name: $NEW_CONTAINER"; then
    fail "compose config does not resolve container_name: $NEW_CONTAINER"
fi
log "preflight: OK (image, legacy container, .env, models, compose config)"

# --- 1. GPU mutex: vLLM yields before the migration --------------------------
"$SCRIPT_REPO/scripts/gpu-mutex.sh" ensure-pico-exclusive >>"$LOG" 2>&1 \
    || log "WARNING: gpu-mutex.sh ensure-pico-exclusive returned non-zero (continuing)"

# --- 2. stop the legacy container (the ONLY planned stop) ---------------------
T0=$(date +%s)
log "downtime clock starts: stopping '$LEGACY_CONTAINER'"
docker compose -p "$LEGACY_PROJECT" --profile production stop >>"$LOG" 2>&1 \
    || { docker stop -t 30 "$LEGACY_CONTAINER" >>"$LOG" 2>&1 \
         && log "legacy stopped via docker stop (compose fallback)" \
         || fail "could not stop '$LEGACY_CONTAINER'"; }
[ "$(cstate "$LEGACY_CONTAINER")" = "exited" ] || [ "$(cstate "$LEGACY_CONTAINER")" = "running" ] \
    || fail "legacy container state after stop: $(cstate "$LEGACY_CONTAINER")"
log "legacy '$LEGACY_CONTAINER' stopped (state=$(cstate "$LEGACY_CONTAINER"))"

# --- 3. bring up the NEW project ---------------------------------------------
log "up: docker compose -f $COMPOSE_FILE --project-directory $RUN_REPO --profile production up -d"
if ! (cd "$RUN_REPO" && docker compose -f "$COMPOSE_FILE" --project-directory "$RUN_REPO" --profile production up -d >>"$LOG" 2>&1); then
    fail "compose up failed (see $LOG)"
fi
[ "$(cstate "$NEW_CONTAINER")" != "missing" ] || fail "container '$NEW_CONTAINER' did not appear after up"
log "new container '$NEW_CONTAINER' created (state=$(cstate "$NEW_CONTAINER")) — waiting for healthy"

# --- 4/5. watchdog + /health verification ------------------------------------
if ! wait_health "$HEALTH_PORT" "$HEALTH_TIMEOUT" "$NEW_CONTAINER"; then
    fail "new container not healthy within ${HEALTH_TIMEOUT}s"
fi
T1=$(date +%s)
DOWNTIME=$((T1 - T0))
log "VERIFIED: /health = $(health_json "$HEALTH_PORT")"
log "downtime (legacy stop -> verified /health): ${DOWNTIME}s"

# --- evidence -----------------------------------------------------------------
{
    echo "== post-migration state ($(ts))"
    docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
    echo
    echo "restart policies:"
    echo "  $NEW_CONTAINER: $(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$NEW_CONTAINER" 2>/dev/null)"
    echo "  qwen4 (vLLM, retired rollback): $(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' qwen4 2>/dev/null)"
    echo
    echo "image: $(docker inspect -f '{{.Config.Image}} {{.Image}}' "$NEW_CONTAINER" 2>/dev/null)"
    echo "slots/ctx env:"
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NEW_CONTAINER" 2>/dev/null | grep -E 'PICO_MAX_SLOTS|PICO_MAX_CONTEXT|PICO_ALIAS|PICO_PORT' | sort
    echo
    echo "engine boot log (Weights loaded / Engine ready):"
    docker logs "$NEW_CONTAINER" 2>&1 | grep -E "Weights loaded|Engine ready|Serving" | tail -5
} >"$OUT_DIR/post-migration.txt" 2>&1
health_json "$HEALTH_PORT" >"$OUT_DIR/health.json" 2>&1 || true
{
    echo "migration: $LEGACY_PROJECT/$LEGACY_CONTAINER -> $NEW_PROJECT/$NEW_CONTAINER"
    echo "image: $IMAGE ($(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null))"
    echo "downtime_seconds: $DOWNTIME"
    echo "downtime_window: $(date -u -d "@$T0" +%FT%TZ) .. $(date -u -d "@$T1" +%FT%TZ)"
    echo "health: $(cat "$OUT_DIR/health.json" 2>/dev/null)"
} >"$OUT_DIR/summary.txt"
log "evidence: $OUT_DIR/{migrate.log,post-migration.txt,health.json,summary.txt}"

# --- 6. remove the legacy project ---------------------------------------------
log "removing legacy project '$LEGACY_PROJECT' (container '$LEGACY_CONTAINER' stopped)"
docker compose -p "$LEGACY_PROJECT" --profile production down >>"$LOG" 2>&1 \
    || log "WARNING: legacy compose down returned non-zero (container kept stopped — harmless)"
log "=== T06 migration COMPLETE (exit 0, downtime ${DOWNTIME}s) ==="
exit 0