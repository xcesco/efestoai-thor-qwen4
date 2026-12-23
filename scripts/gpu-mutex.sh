#!/bin/sh
# gpu-mutex.sh — mutual exclusion between the Pico inference service
# (container `efestoai-thor-qwen4`; legacy name `pico-qwen4` supported
# until the T06 runtime migration recreates the container) and the user's
# vLLM service (container `qwen4`) sharing the single GPU / unified memory
# of this Jetson AGX Thor host.
#
# User directive 2026-12-21: "quando lancio Pico, il modello qwen4 sia spento
# e viceversa" — when Pico is launched, qwen4 must be off, and vice versa.
#
# Why (risk R-16): vLLM reserves ~0.7 x 122.7 GiB of unified memory at
# startup; if pico holds ~25-38 GiB, vLLM fails to start and crash-loops
# (696-restart incident 2026-12-20/21). The two services must never be up
# at the same time.
#
# Subcommands:
#   status                 show state of both containers, watcher, marker, log tail
#   ensure-pico-exclusive   stop qwen4 (if up/restarting) BEFORE launching pico
#   restore-qwen4          stop pico (if running), then start qwen4 ("viceversa")
#   watch-once             one conflict check: qwen4 up AND pico up -> stop pico
#   watch                  watch-once in a loop (MUTEX_WATCH_INTERVAL, default 5s)
#
# Safety rules:
#   * `watch`/`watch-once` NEVER stop qwen4 — only pico yields.
#   * `ensure-pico-exclusive` stops qwen4 ONLY as part of a pico launch
#     (explicit user authorization, 2026-12-21).
#   * DRY_RUN=1 prints the actions instead of executing them.
#
# Env:
#   GPU_MUTEX_VLLM_CONTAINER (default qwen4)
#   GPU_MUTEX_PICO_CONTAINER (default efestoai-thor-qwen4; falls back to the
#                             legacy `pico-qwen4` if the new name is missing
#                             and the legacy container exists — remove this
#                             fallback after T06)
#   GPU_MUTEX_WATCHER_CONTAINER (default pico-mutex)
#   GPU_MUTEX_STATE_DIR      (default <repo>/.gpu-mutex, gitignored)
#   MUTEX_WATCH_INTERVAL     (default 5 seconds)
#
# POSIX sh: runs on the host and inside the docker:cli watcher container.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VLLM=${GPU_MUTEX_VLLM_CONTAINER:-qwen4}
PICO=${GPU_MUTEX_PICO_CONTAINER:-efestoai-thor-qwen4}
# Legacy container name (pre-T01 runtime migration). Used only when the new
# name does not exist on this host and the legacy one does (T06 note).
PICO_LEGACY=pico-qwen4
WATCHER=${GPU_MUTEX_WATCHER_CONTAINER:-pico-mutex}
STATE_DIR=${GPU_MUTEX_STATE_DIR:-$ROOT/.gpu-mutex}
LOG=$STATE_DIR/mutex.log
MARKER=$STATE_DIR/qwen4-auto-stopped
DRY=${DRY_RUN:-0}
INTERVAL=${MUTEX_WATCH_INTERVAL:-5}

mkdir -p "$STATE_DIR" 2>/dev/null || true

log() {
    line="[gpu-mutex $(date -u +%FT%TZ)] $*"
    echo "$line"
    echo "$line" >> "$LOG" 2>/dev/null || true
}

# Container state: running | restarting | exited | created | paused | missing
cstate() {
    st=$(docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null) || st=missing
    [ -n "$st" ] || st=missing
    echo "$st"
}

# True if the container is up or restart-looping (R-16 crash-loop detection).
is_up() {
    case $(cstate "$1") in
        running|restarting) return 0 ;;
        *) return 1 ;;
    esac
}

# do_stop <container> <reason> — respects DRY_RUN, logs the action.
do_stop() {
    if [ "$DRY" = "1" ]; then
        log "DRY-RUN: would stop '$1' — $2"
        return 0
    fi
    if docker stop -t 30 "$1" >/dev/null 2>&1; then
        log "stopped '$1' — $2"
        return 0
    fi
    log "ERROR: docker stop '$1' failed — $2"
    return 1
}

cmd_status() {
    echo "vLLM    '$VLLM': $(cstate "$VLLM")"
    echo "Pico    '$PICO': $(cstate "$PICO")"
    echo "Watcher '$WATCHER': $(cstate "$WATCHER")"
    if [ -f "$MARKER" ]; then
        echo "marker: qwen4 was auto-stopped by the mutex at $(cat "$MARKER")"
    fi
    if [ -f "$LOG" ]; then
        echo "--- mutex log (last 10) ---"
        tail -n 10 "$LOG"
    fi
}

cmd_ensure_pico_exclusive() {
    if is_up "$VLLM"; then
        do_stop "$VLLM" "launching Pico requires exclusive GPU (user directive 2026-12-21)" || return 1
        [ "$DRY" = "1" ] || date -u +%FT%TZ > "$MARKER" 2>/dev/null || true
        log "vLLM '$VLLM' is down; restore later with: ./scripts/gpu-mutex.sh restore-qwen4 (or: make vllm-restore)"
        return 0
    fi
    st=$(cstate "$VLLM")
    if [ "$st" = "missing" ]; then
        log "no vLLM container '$VLLM' on this host — nothing to do"
        return 0
    fi
    log "vLLM '$VLLM' not up (state=$st) — Pico may launch"
    rm -f "$MARKER" 2>/dev/null || true
    return 0
}

cmd_restore_qwen4() {
    if is_up "$PICO"; then
        do_stop "$PICO" "viceversa rule: qwen4 launch stops pico (user directive 2026-12-21)" || return 1
    fi
    st=$(cstate "$VLLM")
    case $st in
        running|restarting)
            log "vLLM '$VLLM' already up (state=$st)" ;;
        missing)
            log "ERROR: vLLM container '$VLLM' does not exist — cannot restore"
            return 1 ;;
        *)
            if [ "$DRY" = "1" ]; then
                log "DRY-RUN: would start vLLM '$VLLM' (state=$st)"
            else
                docker start "$VLLM" >/dev/null 2>&1 || { log "ERROR: docker start '$VLLM' failed"; return 1; }
                log "started vLLM '$VLLM' (state=$st)"
            fi ;;
    esac
    rm -f "$MARKER" 2>/dev/null || true
    return 0
}

cmd_watch_once() {
    if is_up "$VLLM" && is_up "$PICO" ; then
        vs=$(cstate "$VLLM")
        psc=$(cstate "$PICO")
        log "CONFLICT: vLLM '$VLLM' ($vs) up while pico '$PICO' ($psc) running"
        do_stop "$PICO" "viceversa rule: qwen4 takes precedence, pico yields (the watcher NEVER stops qwen4)" || return 1
        return 0
    fi
    return 0
}

cmd_watch() {
    log "watcher started (interval=${INTERVAL}s, vllm=$VLLM, pico=$PICO, dry_run=$DRY)"
    while true; do
        cmd_watch_once || log "watch cycle failed (will retry)"
        sleep "$INTERVAL"
    done
}

# Legacy-name fallback: if the unified name is missing but the legacy
# container exists, operate on the legacy container (migration window T01->T06).
if [ "$(cstate "$PICO")" = "missing" ] && [ "$(cstate "$PICO_LEGACY")" != "missing" ]; then
    PICO="$PICO_LEGACY"
fi

case ${1:-status} in
    status) cmd_status ;;
    ensure-pico-exclusive) cmd_ensure_pico_exclusive ;;
    restore-qwen4) cmd_restore_qwen4 ;;
    watch-once) cmd_watch_once ;;
    watch) cmd_watch ;;
    *)
        echo "usage: gpu-mutex.sh {status|ensure-pico-exclusive|restore-qwen4|watch-once|watch}" >&2
        exit 2 ;;
esac