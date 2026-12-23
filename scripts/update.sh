#!/usr/bin/env bash
# Transactional upstream update (Epic #1 / T05).
#
# Pipeline: fetch + checkout VERIFIED -> candidate image -> regression gate
# -> promotion only after PASS. The previous commit (submodule gitlink),
# the configuration (docker-compose.yml / .env, never touched here), the
# image digest and the previous image itself are preserved so a failed
# update rolls back cleanly.
#
# Usage:
#   ./scripts/update.sh [REF] [options]
#     REF        new upstream ref (tag/commit/branch). When omitted: the
#                recorded ref (verified no-op update) if stdin is not a
#                TTY, prompted otherwise.
#     --dry-run  print the plan, change nothing (UPDATE_DRY_RUN=1 too)
#     --help     this header
#
# Env knobs (simulation and automation):
#   UPDATE_REF=<ref>           same as the positional argument
#   UPDATE_DRY_RUN=1           print the plan, change nothing
#   UPDATE_NO_FETCH=1          skip `git fetch --tags origin` (offline runs)
#   UPDATE_SKIP_BUILD=1        tag an existing image as the candidate instead
#                              of `docker build` (worktrees where
#                              patches/jetson-thor is untracked: T04 R-T04-1)
#   UPDATE_CANDIDATE_SRC=<img> source for the candidate tag (default: the
#                              current efestoai-thor-qwen4:runtime image)
#   UPDATE_FAIL_BUILD=1        simulate a build failure (exercises rollback)
#   UPDATE_FAIL_TESTS=1        simulate a regression failure (rollback)
#   UPDATE_GATE=engine         regression gate: engine (default,
#                              test-engine.sh --docker on the candidate) |
#                              engine+model (+ test-model.sh, needs
#                              PICO_MODEL_DIR / PICO_DFLASH2_DIR) |
#                              none (promote with an explicit warning)
#   UPDATE_COMMIT=1            commit the submodule ref bump on promotion
#                              (default: print the command only)
#
# Exit codes:
#   0  promoted (or dry-run plan printed)
#   1  build or gate failed — rollback executed and verified in the log
#   2  usage error, missing prerequisite, or REF not resolvable
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2

SUB_REL="upstream/pico-thor-qwen4"
SUB="$ROOT/$SUB_REL"
RUNTIME_TAG="efestoai-thor-qwen4:runtime"
PREV_TAG="efestoai-thor-qwen4:runtime-prev"
CAND_TAG="efestoai-thor-qwen4:runtime-candidate"
STATE_FILE="$ROOT/.update-state"

DRY_RUN="${UPDATE_DRY_RUN:-0}"
NO_FETCH="${UPDATE_NO_FETCH:-0}"
SKIP_BUILD="${UPDATE_SKIP_BUILD:-0}"
CAND_SRC="${UPDATE_CANDIDATE_SRC:-}"
FAIL_BUILD="${UPDATE_FAIL_BUILD:-0}"
FAIL_TESTS="${UPDATE_FAIL_TESTS:-0}"
GATE="${UPDATE_GATE:-engine}"
COMMIT_BUMP="${UPDATE_COMMIT:-0}"

POS=()
for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=1 ;;
        --help|-h)
            awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"
            exit 0 ;;
        -*) echo "update.sh: unknown option '$arg' (see --help)" >&2; exit 2 ;;
        *) POS+=("$arg") ;;
    esac
done
case "$GATE" in
    engine|engine+model|none) ;;
    *) echo "update.sh: UPDATE_GATE='$GATE' (expected engine|engine+model|none)" >&2; exit 2 ;;
esac

TS=$(date +%Y%m%d-%H%M%S)
RUN_DIR="$ROOT/benchmarks/results/update-$TS"
LOG="$RUN_DIR/update.log"

log() {
    printf '%s %s\n' "$(date '+%H:%M:%S')" "$*"
    if [ -n "${LOG:-}" ] && [ -e "${LOG}" ]; then
        printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$LOG"
    fi
    return 0
}

write_state() { # key=value... — overwrites .update-state with the last run
    {
        echo "# update.sh state — last run $(date -Iseconds) (run $TS)"
        echo "RUN_ID=$TS"
        local kv
        for kv in "$@"; do echo "$kv"; done
    } > "$STATE_FILE"
}

command -v docker >/dev/null 2>&1 || { echo "update.sh: docker not found" >&2; exit 2; }

# --- refs -------------------------------------------------------------------

recorded_ref() { # gitlink recorded in the superproject index (authoritative)
    git ls-tree HEAD "$SUB_REL" 2>/dev/null | awk '{print $3}'
}
submodule_ready() {
    [ -e "$SUB/.git" ] && git -C "$SUB" rev-parse --git-dir >/dev/null 2>&1
}
resolve_ref() { # $1=ref -> commit sha (empty when unresolvable)
    submodule_ready && git -C "$SUB" rev-parse --verify --quiet "$1^{commit}" 2>/dev/null
}
cand_id() {
    docker image inspect -f '{{.Id}}' "$CAND_TAG" 2>/dev/null
}

PREV_SHA=$(recorded_ref)
[ -n "$PREV_SHA" ] || { echo "update.sh: cannot read the recorded submodule ref" >&2; exit 2; }

NEW_REF="${POS[0]:-${UPDATE_REF:-}}"
if [ -z "$NEW_REF" ]; then
    if [ -t 0 ]; then
        read -r -p ">>> New upstream ref (tag/commit/branch) [$PREV_SHA]: " NEW_REF
    fi
    NEW_REF="${NEW_REF:-$PREV_SHA}"
fi

if ! submodule_ready; then
    log "initializing submodule $SUB_REL ..."
    git submodule update --init -- "$SUB_REL" >/dev/null 2>&1 || true
fi

NEW_SHA=$(resolve_ref "$NEW_REF")
if [ -z "$NEW_SHA" ]; then
    log "ERROR: ref '$NEW_REF' not resolvable in $SUB_REL"
    exit 2
fi

# --- dry run: print the plan, change nothing ---------------------------------

if [ "$DRY_RUN" = "1" ]; then
    echo ">>> DRY RUN — transactional update plan (nothing changed)"
    echo "    previous ref : $PREV_SHA (recorded gitlink)"
    echo "    new ref      : $NEW_REF -> $NEW_SHA"
    if [ "$SKIP_BUILD" = "1" ]; then
        src_plan="${CAND_SRC:-}"
        [ -n "$src_plan" ] || src_plan=$(docker image inspect -f '{{.Id}}' "$RUNTIME_TAG" 2>/dev/null || echo '<missing>')
        echo "    candidate    : tag of $src_plan -> $CAND_TAG (UPDATE_SKIP_BUILD=1)"
    else
        echo "    candidate    : docker build --target runtime -t $CAND_TAG"
    fi
    echo "    gate         : $GATE"
    echo "    promotion    : previous image kept as $PREV_TAG; $RUNTIME_TAG -> candidate"
    if [ "$COMMIT_BUMP" = "1" ]; then
        echo "    commit bump  : yes (gitlink committed on promotion)"
    else
        echo "    commit bump  : print the command only"
    fi
    exit 0
fi
mkdir -p "$RUN_DIR"

# --- state at start ----------------------------------------------------------

PREV_IMAGE_ID=$(docker image inspect -f '{{.Id}}' "$RUNTIME_TAG" 2>/dev/null || true)
log ">>> Transactional update: $PREV_SHA -> $NEW_REF ($NEW_SHA)"
log "    gate=$GATE skip_build=$SKIP_BUILD commit_bump=$COMMIT_BUMP"
log "    current $RUNTIME_TAG: ${PREV_IMAGE_ID:-<missing>}"

# --- 1. fetch + checkout, verified -------------------------------------------

if [ "$NO_FETCH" != "1" ] && submodule_ready; then
    log ">>> Fetching tags from origin ..."
    fetch_out=$(git -C "$SUB" fetch --tags origin 2>&1)
    fetch_rc=$?
    if [ "$fetch_rc" -ne 0 ]; then
        log "    WARNING: fetch failed (rc=$fetch_rc) — continuing with local refs"
    else
        printf '%s\n' "$fetch_out" | tail -2 | while read -r l; do log "    $l"; done
    fi
else
    log ">>> Fetch skipped (UPDATE_NO_FETCH=1 or submodule not ready)"
fi

checkout_verified() { # $1 = sha; checkout --detach and verify HEAD
    local want="$1" head
    git -C "$SUB" checkout --detach --quiet "$want" 2>>"${LOG:-/dev/null}" || return 1
    head=$(git -C "$SUB" rev-parse HEAD 2>/dev/null)
    if [ "$head" != "$want" ]; then
        log "    checkout verify FAILED: HEAD=$head want=$want"
        return 1
    fi
    return 0
}

log ">>> Checking out $NEW_REF ($NEW_SHA) ..."
if ! checkout_verified "$NEW_SHA"; then
    log ">>> CHECKOUT FAILED (rc=1) — rolling back to $PREV_SHA"
    checkout_verified "$PREV_SHA" \
        && log ">>> Rollback: submodule back at $PREV_SHA — VERIFIED" \
        || log ">>> Rollback: submodule checkout back to $PREV_SHA FAILED"
    write_state "PREV_REF=$PREV_SHA" "NEW_REF=$NEW_REF" "NEW_SHA=$NEW_SHA" \
        "PREV_IMAGE_ID=${PREV_IMAGE_ID:-}" "GATE=$GATE" \
        "OUTCOME=rolled-back" "FAILED_STAGE=checkout"
    log "    state: $STATE_FILE — run log: $LOG"
    exit 1
fi
log ">>> Checkout verified: HEAD = $(git -C "$SUB" rev-parse HEAD)"

# --- 2. candidate image ------------------------------------------------------

build_candidate() {
    if [ "$FAIL_BUILD" = "1" ]; then
        log ">>> [SIMULATED] candidate build failure (UPDATE_FAIL_BUILD=1)"
        return 1
    fi
    if [ "$SKIP_BUILD" = "1" ]; then
        local src="${CAND_SRC:-$PREV_IMAGE_ID}"
        if [ -z "$src" ]; then
            log ">>> ERROR: no source image for the candidate (set UPDATE_CANDIDATE_SRC)"
            return 1
        fi
        log ">>> Candidate = tag of existing image $src (UPDATE_SKIP_BUILD=1)"
        docker tag "$src" "$CAND_TAG" || return 1
        return 0
    fi
    log ">>> Building candidate image (docker build --target runtime -t $CAND_TAG) ..."
    docker build --target runtime -t "$CAND_TAG" . >>"$LOG" 2>&1
    local rc=$?
    log "    docker build rc=$rc (tail in $LOG)"
    return $rc
}

fail_and_rollback() { # $1=stage $2=rc — submodule back to PREV, candidate removed
    local stage="$1" rc="$2"
    log ">>> $stage FAILED (rc=$rc) — rolling back"
    if checkout_verified "$PREV_SHA"; then
        log ">>> Rollback: submodule back at $PREV_SHA — VERIFIED"
    else
        log ">>> Rollback: submodule checkout back to $PREV_SHA FAILED"
    fi
    if [ -n "$(cand_id)" ]; then
        docker rmi "$CAND_TAG" >/dev/null 2>&1 \
            && log ">>> Candidate tag $CAND_TAG removed" \
            || log ">>> Candidate tag removal failed (kept)"
    fi
    log ">>> Runtime image untouched: ${PREV_IMAGE_ID:-<missing>} ($RUNTIME_TAG)"
    write_state "PREV_REF=$PREV_SHA" "NEW_REF=$NEW_REF" "NEW_SHA=$NEW_SHA" \
        "PREV_IMAGE_ID=${PREV_IMAGE_ID:-}" "GATE=$GATE" \
        "OUTCOME=rolled-back" "FAILED_STAGE=$stage" "FAILED_RC=$rc"
    log "    state: $STATE_FILE — run log: $LOG"
    exit 1
}

build_candidate; build_rc=$?
if [ "$build_rc" -ne 0 ]; then
    fail_and_rollback build "$build_rc"
fi
CAND_ID=$(cand_id)
[ -n "$CAND_ID" ] || fail_and_rollback candidate-missing 1
log ">>> Candidate image ready: $CAND_TAG -> $CAND_ID"

# --- 3. regression gate ------------------------------------------------------

run_gate() {
    local rc mark d out glog="$RUN_DIR/gate.log"
    if [ "$GATE" = "none" ]; then
        log ">>> Gate: NONE (UPDATE_GATE=none) — promoting without validation"
        return 0
    fi
    mark=$(mktemp)
    if [ "$GATE" = "engine" ]; then
        log ">>> Regression gate: test-engine.sh --docker (PICO_TEST_IMAGE=$CAND_TAG)"
        PICO_TEST_IMAGE="$CAND_TAG" ./scripts/test-engine.sh --docker 2>&1 | tee -a "$glog"
        rc=${PIPESTATUS[0]}
    else # engine+model
        log ">>> Regression gate: engine + model (test-engine.sh --docker, then test-model.sh)"
        PICO_TEST_IMAGE="$CAND_TAG" ./scripts/test-engine.sh --docker 2>&1 | tee -a "$glog"
        rc=${PIPESTATUS[0]}
        if [ "$rc" -eq 0 ]; then
            ./scripts/test-model.sh 2>&1 | tee -a "$glog"
            rc=${PIPESTATUS[0]}
        fi
    fi
    # Move the test output dirs created by the gate under the run dir so the
    # working tree stays tidy (they are committed as evidence).
    out=$(find "$ROOT/benchmarks/results" -maxdepth 1 -type d \
        \( -name 'engine-test-*' -o -name 'model-test-*' \) -newer "$mark" 2>/dev/null)
    rm -f "$mark"
    if [ -n "$out" ]; then
        mkdir -p "$RUN_DIR/gate"
        for d in $out; do
            mv "$d" "$RUN_DIR/gate/" \
                && log ">>> Gate logs: $RUN_DIR/gate/$(basename "$d")"
        done
    fi
    if [ "$FAIL_TESTS" = "1" ]; then
        log ">>> [SIMULATED] regression failure (UPDATE_FAIL_TESTS=1)"
        rc=1
    fi
    return $rc
}

run_gate; gate_rc=$?
if [ "$gate_rc" -ne 0 ]; then
    fail_and_rollback gate "$gate_rc"
fi
log ">>> Regression gate PASSED"

# --- 4. promotion (only after the gate) --------------------------------------

log ">>> Promoting: previous image preserved, runtime tag -> candidate"
if [ -n "$PREV_IMAGE_ID" ]; then
    docker tag "$PREV_IMAGE_ID" "$PREV_TAG" \
        && log ">>> Previous image preserved as $PREV_TAG ($PREV_IMAGE_ID)"
fi
docker tag "$CAND_ID" "$RUNTIME_TAG" || fail_and_rollback promote 1
# The candidate tag is temporary: drop it once the runtime tag points at it.
docker rmi "$CAND_TAG" >/dev/null 2>&1 \
    && log ">>> Temporary candidate tag removed" \
    || true
NEW_IMAGE_ID=$(docker image inspect -f '{{.Id}}' "$RUNTIME_TAG")
NEW_DIGEST=$(docker image inspect -f '{{index .RepoDigests 0}}' "$RUNTIME_TAG" 2>/dev/null || echo n/a)
log ">>> $RUNTIME_TAG -> $NEW_IMAGE_ID (digest: $NEW_DIGEST)"
log ">>> Configuration untouched: docker-compose.yml + .env (compose reads the tag)"

if [ "$COMMIT_BUMP" = "1" ] && submodule_ready; then
    git add "$SUB_REL"
    if git diff --cached --quiet -- "$SUB_REL"; then
        log ">>> Submodule ref bump already committed (nothing staged)"
    else
        git commit --quiet \
            -m "chore(upstream): update to $NEW_REF ($NEW_SHA)" \
            -m "Co-Authored-By: Claude Code <noreply@anthropic.com>" \
            && log ">>> Submodule ref bump committed"
    fi
else
    log ">>> To commit the new submodule ref:"
    log "      git add $SUB_REL && git commit -m 'chore(upstream): update to $NEW_REF ($NEW_SHA)'"
fi

write_state "PREV_REF=$PREV_SHA" "NEW_REF=$NEW_REF" "NEW_SHA=$NEW_SHA" \
    "PREV_IMAGE_ID=${PREV_IMAGE_ID:-}" "NEW_IMAGE_ID=$NEW_IMAGE_ID" \
    "NEW_DIGEST=$NEW_DIGEST" "GATE=$GATE" "GATE_RC=0" \
    "OUTCOME=promoted"
log ">>> UPDATE PROMOTED: $NEW_REF ($NEW_SHA), image $NEW_IMAGE_ID"
log "    state: $STATE_FILE — run log: $LOG"
exit 0