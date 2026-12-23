#!/usr/bin/env bash
# test-ci.sh — static CI suite: no GPU, no service, no model (T11).
#
# Steps:
#   1. scripts/verify-pins.sh   — build pins (gitlink, PICO_REF, digests);
#   2. bash -n                   — syntax check of every shell script;
#   3. shellcheck -S error       — lint gate (host binary when present,
#      else koalaman/shellcheck:stable via docker). Warning-level findings
#      are reported but do not fail the gate (baseline recorded in
#      reports/consolidation-1.0.0/T11.md);
#   4. docker compose config -q  — compose file validation (all profiles);
#   5. tests/github-workflow/run-tests.sh — ghw protocol tests (mock gh).
#
# Usage: scripts/test-ci.sh [--offline] [-h|--help]
#   --offline passed through to verify-pins.sh (skip registry checks).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

OFFLINE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --offline) OFFLINE=1 ;;
        -h|--help) awk 'NR>1 && /^set -euo/{exit} NR>1{print}' "$0"; exit 0 ;;
        *) echo "test-ci.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done

PASS=0; FAIL=0
step() { printf '\n== %s ==\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# Every shell script in the repo that the CI gates (deliberate list: the
# calibration/phase helpers are repo utilities too — all of them must pass).
SHELL_SCRIPTS=(
    "$ROOT"/scripts/*.sh
    "$ROOT"/scripts/github-workflow/ghw.sh
    "$ROOT"/tests/github-workflow/run-tests.sh
    "$ROOT"/tests/github-workflow/bin/gh
)

# --- 1. build pins ------------------------------------------------------------
step "1/5 verify-pins (build pins)"
if "$ROOT/scripts/verify-pins.sh" $([ "$OFFLINE" = 1 ] && echo --offline); then
    ok "verify-pins"
else
    bad "verify-pins"
fi

# --- 2. bash -n syntax check --------------------------------------------------
step "2/5 bash -n (syntax)"
SYN_BAD=0
for f in "${SHELL_SCRIPTS[@]}"; do
    if ! bash -n "$f" 2>/dev/null; then
        bad "bash -n ${f#"$ROOT"/}"
        SYN_BAD=1
    fi
done
[ "$SYN_BAD" = 0 ] && ok "bash -n on ${#SHELL_SCRIPTS[@]} scripts"

# --- 3. shellcheck -------------------------------------------------------------
step "3/5 shellcheck -S error (lint gate)"
REL_SCRIPTS=()
for f in "${SHELL_SCRIPTS[@]}"; do REL_SCRIPTS+=("${f#"$ROOT"/}"); done
SC_MODE=none
if command -v shellcheck >/dev/null 2>&1; then
    SC_MODE=host
    echo "  using: host shellcheck $(shellcheck --version | awk '/^version:/{print $2}')"
elif command -v docker >/dev/null 2>&1 \
    && docker image inspect koalaman/shellcheck:stable >/dev/null 2>&1; then
    SC_MODE=docker
    echo "  using: docker koalaman/shellcheck:stable (entrypoint /bin/shellcheck)"
else
    echo "  SKIP  shellcheck unavailable (no host binary, no koalaman/shellcheck:stable image)"
fi
run_sc() {
    local severity="$1"; shift
    if [ "$SC_MODE" = host ]; then
        shellcheck -S "$severity" -f gcc "$@"
    else
        # NOTE: the koalaman/shellcheck image has ENTRYPOINT /bin/shellcheck
        # (empty CMD) — do NOT repeat the "shellcheck" command word here.
        docker run --rm -v "$ROOT:/wd" -w /wd koalaman/shellcheck:stable \
            -S "$severity" -f gcc "$@"
    fi
}
if [ "$SC_MODE" != none ]; then
    if run_sc error "${REL_SCRIPTS[@]}" > /tmp/t11-sc-errors.txt 2>&1; then
        ok "shellcheck -S error clean (${#REL_SCRIPTS[@]} scripts)"
    else
        bad "shellcheck -S error findings:"
        sed 's/^/    /' /tmp/t11-sc-errors.txt
    fi
    # Informational: warning-level baseline (does not fail the gate).
    WARN_N="$(run_sc warning "${REL_SCRIPTS[@]}" 2>/dev/null | grep -c 'SC[0-9]' || true)"
    echo "  info: $WARN_N warning-level findings (baseline, gate = error only)"
fi

# --- 4. compose validation -----------------------------------------------------
step "4/5 docker compose config -q (each profile)"
if command -v docker >/dev/null 2>&1; then
    # Each profile is validated SEPARATELY: the three profiles share one
    # container_name (efestoai-thor-qwen4) and are mutually exclusive by
    # design, so enabling all three at once trips the duplicate-name check.
    COMPOSE_OK=1
    for profile in standard uncensored production; do
        if (cd "$ROOT" && docker compose --profile "$profile" config -q) >/dev/null 2>&1; then
            ok "compose config valid (profile $profile)"
        else
            bad "compose config invalid (profile $profile)"
            (cd "$ROOT" && docker compose --profile "$profile" config) 2>&1 | tail -5 | sed 's/^/    /'
            COMPOSE_OK=0
        fi
    done
else
    echo "  SKIP  docker compose (no docker)"
fi

# --- 5. GitHub Agentic Workflow tests ------------------------------------------
step "5/5 github-workflow protocol tests"
if "$ROOT/tests/github-workflow/run-tests.sh" > /tmp/t11-ghw.txt 2>&1; then
    ok "ghw tests ($(grep -E 'PASS=' /tmp/t11-ghw.txt | tail -1 | tr -s ' '))"
else
    bad "ghw tests"
    tail -5 /tmp/t11-ghw.txt | sed 's/^/    /'
fi

# --- summary --------------------------------------------------------------------
printf '\n==============================================\n'
printf 'test-ci: PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
printf '==============================================\n'
[ "$FAIL" -eq 0 ] || exit 1
exit 0