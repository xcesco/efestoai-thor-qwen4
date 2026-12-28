#!/usr/bin/env bash
# verify-pins.sh — verify the build pins before `make build` (T11).
#
# The superproject is the authoritative source of the upstream revision:
# the gitlink of upstream/pico-thor-qwen4. This script checks:
#
#   1. gitlink upstream/pico-thor-qwen4 == the pinned SHA, read from the
#      superproject (`git ls-tree HEAD` — works even with the submodule not
#      initialized);
#   2. when the submodule IS initialized: its HEAD == the gitlink and
#      the pinned ref resolves to the same SHA (a tag up to 1.1.0, the
#      campaign branch epic30/lab since 1.2.0 — a local or remote-tracking
#      ref both count);
#   3. Dockerfile: `ARG PICO_REF` default == the pinned ref (the build ARG
#      must not drift away from the gitlink);
#   4. Dockerfile: the base-image digest pins (CUDA devel builder,
#      ubuntu runtime, python benchmark) == the expected manifest
#      digests recorded below;
#   5. best-effort (docker + network): the pinned digests still resolve
#      to the same registry tags. Skipped with --offline, or when
#      docker/buildx is unavailable. A MISMATCH is a WARNING, not a
#      failure: the digest pin (check 4) is what makes the build
#      reproducible; a moved tag only means "re-pin if you want the
#      newer bytes" (observed 2026-12-23: python:3.12-slim drifted
#      d3483490 -> df5f432e within the hour; benchmark stage only).
#
# Usage: scripts/verify-pins.sh [--offline] [-h|--help]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOCKERFILE="$ROOT/Dockerfile"

# --- Pins (single source of truth: this script; the Dockerfile must match) --
# 1.2.0 (Epic #30): the pin moves from the upstream tag v0.14.0
# (5a127b9ffb2101dd37402215681098c31b3d40ab) to the campaign branch
# epic30/lab @ 638188b41d0108b286f6a3a7b4ed4fc2a51db966 = v0.14.0 plus the
# four campaign patches (MoE ddf3b59, LM head ae5ad76, DFlash2 fcb4430,
# QSA 638188b). Issue #37 (milestone v1.2.2): the pin moves to
# issue37-38/dashboard @ 0ce02c4ff8abcdb34c06be80848e3a2f4275f454, stacked
# on 638188b with the unified-memory telemetry + dashboard sections.
# Issue #38: the pin moves to issue38-precision @ d4379ca, stacked on the #37
# branch with the per-component precision telemetry + dashboard block.
# Rollback = restore both lines to the epic30/lab pair.
PICO_REF=issue38-precision
PICO_SHA=d4379ca13a46f28e7156def1df2de359141a3547
CUDA_IMAGE=nvcr.io/nvidia/cuda:13.5.1-devel-ubuntu24.04
CUDA_DIGEST=sha256:eb219cfc50a7073426a21de46fdd8756394ca71ed115b6a33963536ceb199971
UBUNTU_IMAGE=ubuntu:24.04
UBUNTU_DIGEST=sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09
PYTHON_IMAGE=python:3.12-slim
PYTHON_DIGEST=sha256:d348349087e79cfc52b4a3eda389c62ff9cee8f71f01cafb9e0f4e3e7eb70c14

OFFLINE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --offline) OFFLINE=1 ;;
        -h|--help) awk 'NR>1 && /^set -euo/{exit} NR>1{print}' "$0"; exit 0 ;;
        *) echo "verify-pins.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done

PASS=0; FAIL=0; SKIP=0; WARN=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
skip() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }
warn() { WARN=$((WARN+1)); printf '  WARN  %s\n' "$1"; }

echo "verify-pins: checking build pins (offline=$OFFLINE)"

# --- 1. superproject gitlink (authoritative, always checkable) --------------
GITLINK="$(git -C "$ROOT" ls-tree HEAD upstream/pico-thor-qwen4 2>/dev/null | awk '{print $3}')"
if [ "$GITLINK" = "$PICO_SHA" ]; then
    ok "gitlink upstream/pico-thor-qwen4 == $PICO_SHA ($PICO_REF)"
else
    bad "gitlink upstream/pico-thor-qwen4 = ${GITLINK:-<missing>} (expected $PICO_SHA)"
fi

# --- 2. submodule checkout + pinned ref (when initialized) ------------------
if git -C "$ROOT/upstream/pico-thor-qwen4" rev-parse --git-dir >/dev/null 2>&1; then
    SUB_HEAD="$(git -C "$ROOT/upstream/pico-thor-qwen4" rev-parse HEAD)"
    if [ "$SUB_HEAD" = "$PICO_SHA" ]; then
        ok "submodule HEAD == $PICO_SHA"
    else
        bad "submodule HEAD = $SUB_HEAD (expected $PICO_SHA)"
    fi
    SUB_GIT="$ROOT/upstream/pico-thor-qwen4"
    REF_SHA="$(git -C "$SUB_GIT" rev-parse "${PICO_REF}^{commit}" 2>/dev/null \
        || git -C "$SUB_GIT" rev-parse "origin/${PICO_REF}^{commit}" 2>/dev/null \
        || true)"
    if [ "$REF_SHA" = "$PICO_SHA" ]; then
        ok "pinned ref $PICO_REF resolves to $PICO_SHA"
    else
        bad "pinned ref $PICO_REF resolves to ${REF_SHA:-<missing>} (expected $PICO_SHA)"
    fi
    # 2b. Reachability of the pinned commit from the SUBMODULE REMOTE. A
    # campaign branch that lives only in this clone makes the gitlink
    # unreachable from a fresh `git clone --recursive` / `submodule update`:
    # the published image stays reproducible, the source tree does not.
    # (tu95/pico-thor is read-only for the current GitHub account, so the
    # campaign branch needs an account with write access or a fork.)
    if REMOTE_REFS="$(git -C "$SUB_GIT" ls-remote --heads origin "$PICO_REF" 2>/dev/null)"; then
        if [ -n "$REMOTE_REFS" ]; then
            ok "pinned ref $PICO_REF is reachable from the submodule remote"
        else
            warn "pinned ref $PICO_REF is LOCAL-ONLY (no $PICO_REF branch on the submodule remote): push it from an account with write access, or document the fork — a fresh clone cannot fetch $PICO_SHA"
        fi
    else
        skip "pinned ref remote reachability (submodule remote unreachable)"
    fi
else
    skip "submodule not initialized (gitlink check above is authoritative)"
fi

# --- 3. Dockerfile ARG PICO_REF default -------------------------------------
REF_DEFAULT="$(sed -n 's/^ARG[[:space:]]\+PICO_REF=\([^[:space:]]*\).*/\1/p' "$DOCKERFILE" | head -1)"
if [ "$REF_DEFAULT" = "$PICO_REF" ]; then
    ok "Dockerfile ARG PICO_REF default == $PICO_REF"
else
    bad "Dockerfile ARG PICO_REF default = '${REF_DEFAULT:-<missing>}' (expected $PICO_REF)"
fi

# --- 4. Dockerfile base-image digest pins ------------------------------------
for pair in "$CUDA_IMAGE $CUDA_DIGEST" "$UBUNTU_IMAGE $UBUNTU_DIGEST" "$PYTHON_IMAGE $PYTHON_DIGEST"; do
    # shellcheck disable=SC2086  # intentional word splitting
    set -- $pair
    image="$1"; digest="$2"
    if grep -qF "$digest" "$DOCKERFILE"; then
        ok "Dockerfile pins $image @ $digest"
    else
        bad "Dockerfile does not pin $image @ $digest"
    fi
done

# --- 5. remote resolution of the pinned digests (best-effort) ----------------
if [ "$OFFLINE" = 1 ]; then
    skip "remote digest check (--offline)"
elif ! command -v docker >/dev/null 2>&1; then
    skip "remote digest check (no docker)"
else
    for pair in "$CUDA_IMAGE $CUDA_DIGEST" "$UBUNTU_IMAGE $UBUNTU_DIGEST" "$PYTHON_IMAGE $PYTHON_DIGEST"; do
        # shellcheck disable=SC2086  # intentional word splitting
        set -- $pair
        image="$1"; digest="$2"
        # NOTE: buildx 0.30.1 ignores --format '{{.Manifest.Digest}}' here
        # (falls back to the full listing), so parse the "Digest:" line.
        remote="$(docker buildx imagetools inspect "$image" 2>/dev/null \
            | awk '/^Digest:/{print $2; exit}')"
        if [ "$remote" = "$digest" ]; then
            ok "registry $image still resolves to $digest"
        elif [ -z "$remote" ]; then
            skip "registry $image unreachable (network?)"
        else
            warn "registry tag $image moved: now $remote (pinned $digest — re-pin optional)"
        fi
    done
fi

echo "verify-pins: PASS=$PASS FAIL=$FAIL SKIP=$SKIP WARN=$WARN"
[ "$FAIL" -eq 0 ] || exit 1
exit 0