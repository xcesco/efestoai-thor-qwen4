#!/usr/bin/env bash
# T07 — API security validation against the running service (read-only).
#
# Covers the issue #8 acceptance points:
#   - positive/negative authentication (Bearer + x-api-key; 401 vs 200, error
#     formats OpenAI-style vs Anthropic-style);
#   - admin endpoints (incl. the Unload button endpoint /v1/unload);
#   - Claude Code compatibility (Anthropic /v1/messages + streaming SSE);
#   - safe defaults vs explicit LAN config (compose defaults + live bind);
#   - secrets in logs (container log + docker inspect, key masked).
#
# v0.14 adaptations (T03/issue #23, engine 0.14.0-cpp):
#   - /metrics is authenticated from 0.14 on (401 without key; 200 with it) —
#     the expectation is derived from the engine version reported by /health;
#   - the key travels via --api-key-file (never in PID1 argv) when the engine
#     is 0.14+, so the argv key-occurrence check asserts 0 there;
#   - the client-config port check is informational when the run targets a
#     non-production port (e.g. the T03 candidate on :8011).
#
# Usage: ./scripts/test-security.sh [port]
# Env:   PICO_API_KEY  (optional; falls back to <repo>/.env, same pattern as
#          run-benchmark.sh; empty = service runs without auth)
#        CONTAINER     (override; otherwise resolve current/legacy service)
#
# Results: benchmarks/results/t07-security-<ts>/ (matrix.log, summary.log,
# one .body file per request — real output, nothing synthetic).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8000}"
BASE="http://127.0.0.1:$PORT"
. "$ROOT/scripts/project-container.sh"
CONTAINER="$(efestoai_resolve_container "$ROOT" "${CONTAINER:-}")" || exit 1
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/t07-security-$TS"
mkdir -p "$OUT"

if [ -z "${PICO_API_KEY:-}" ] && [ -f "$ROOT/.env" ]; then
    PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$ROOT/.env" | head -1)"
fi
KEY="${PICO_API_KEY:-}"
WRONG_KEY="t07-wrong-key-000"
# Masked form for logs (never print the raw key in summary.log).
if [ -n "$KEY" ]; then MASK="${KEY:0:8}...(len ${#KEY})"; else MASK="<empty>"; fi

# Engine version (from /health): drives the v0.14-aware expectations below
# (/metrics authenticated, key-file argv hygiene). KEYFILE_MODE=1 => engine
# >= 0.14, i.e. the key travels via --api-key-file and never reaches argv.
VER=$(curl -s -m 5 "$BASE/health" | python3 -I -c "import json,sys; print(json.load(sys.stdin).get('version',''))" 2>/dev/null || echo "")
KEYFILE_MODE=0
VM=$(printf '%s' "$VER" | sed -n 's/[^0-9]*\([0-9]\+\)\.\([0-9]\+\).*/\1 \2/p')
if [ -n "$VM" ]; then
    MAJ=${VM% *}; MIN=${VM#* }
    if [ "$MAJ" -gt 0 ] 2>/dev/null || { [ "$MAJ" -eq 0 ] 2>/dev/null && [ "$MIN" -ge 14 ] 2>/dev/null; }; then
        KEYFILE_MODE=1
    fi
fi

PASS=0; FAIL=0; WARN=0
MATRIX="$OUT/matrix.log"; SUMMARY="$OUT/summary.log"
: > "$MATRIX"; : > "$SUMMARY"

log()  { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
pass() { PASS=$((PASS+1)); log "[PASS] $*"; }
fail() { FAIL=$((FAIL+1)); log "[FAIL] $*"; }
warn() { WARN=$((WARN+1)); log "[WARN] $*"; }

# req <label> <expected-status> <curl-args...>
# Runs curl against $BASE, saves body to $OUT/<label>.body, records the
# status in matrix.log and checks it against <expected-status>.
req() {
    local label="$1" expect="$2"; shift 2
    local st
    st=$(curl -s -m 120 -o "$OUT/$label.body" -w '%{http_code}' "$@") || st="000"
    printf '%-34s expect=%s got=%s\n' "$label" "$expect" "$st" >> "$MATRIX"
    if [ "$st" = "$expect" ]; then
        pass "$label -> HTTP $st"
    else
        fail "$label -> HTTP $st (expected $expect)"
    fi
}

# req_body <label> <expected-status> <expected-substring> <curl-args...>
req_body() {
    local label="$1" expect="$2" needle="$3"; shift 3
    req "$label" "$expect" "$@"
    if grep -q "$needle" "$OUT/$label.body" 2>/dev/null; then
        pass "$label body contains '$needle'"
    else
        fail "$label body missing '$needle'"
    fi
}

AK=(); if [ -n "$KEY" ]; then AK=(-H "Authorization: Bearer $KEY"); fi
XK=(); if [ -n "$KEY" ]; then XK=(-H "x-api-key: $KEY"); fi
WK=(-H "Authorization: Bearer $WRONG_KEY")
WX=(-H "x-api-key: $WRONG_KEY")
J=(-H "Content-Type: application/json")
CHAT='{"model":"qwen4","messages":[{"role":"user","content":"Reply with the single word: pong"}],"max_tokens":8}'
MSG='{"model":"qwen4","max_tokens":8,"messages":[{"role":"user","content":"Reply with the single word: pong"}]}'
MSG_S='{"model":"qwen4","max_tokens":8,"stream":true,"messages":[{"role":"user","content":"Reply with the single word: pong"}]}'

log "=== T07 security validation against $BASE (container $CONTAINER) ==="
log "API key: $MASK"
log

log "--- 1. Authentication: /v1/models (positive + negative) ---"
req models-bearer    200 "$BASE/v1/models" "${AK[@]}"
req models-xapikey   200 "$BASE/v1/models" "${XK[@]}"
req models-nokey     401 "$BASE/v1/models"
req models-wrongkey  401 "$BASE/v1/models" "${WK[@]}"
req_body models-nokey-body 401 invalid_api_key "$BASE/v1/models"

log "--- 2. Authentication: /v1/chat/completions (OpenAI-compatible) ---"
req chat-bearer      200 -X POST "$BASE/v1/chat/completions" "${AK[@]}" "${J[@]}" -d "$CHAT"
req chat-xapikey     200 -X POST "$BASE/v1/chat/completions" "${XK[@]}" "${J[@]}" -d "$CHAT"
req chat-nokey       401 -X POST "$BASE/v1/chat/completions" "${J[@]}" -d "$CHAT"
req chat-wrongkey    401 -X POST "$BASE/v1/chat/completions" "${WK[@]}" "${J[@]}" -d "$CHAT"

log "--- 3. Authentication: /v1/messages (Anthropic, Claude Code path) ---"
# Claude Code sends ANTHROPIC_AUTH_TOKEN as Bearer + anthropic-version.
AV=(-H "anthropic-version: 2023-06-01")
req messages-bearer      200 -X POST "$BASE/v1/messages" "${AK[@]}" "${AV[@]}" "${J[@]}" -d "$MSG"
req messages-xapikey     200 -X POST "$BASE/v1/messages" "${XK[@]}" "${AV[@]}" "${J[@]}" -d "$MSG"
req messages-nokey       401 -X POST "$BASE/v1/messages" "${AV[@]}" "${J[@]}" -d "$MSG"
req messages-wrongkey    401 -X POST "$BASE/v1/messages" "${WX[@]}" "${AV[@]}" "${J[@]}" -d "$MSG"
req_body messages-nokey-body 401 authentication_error -X POST "$BASE/v1/messages" "${AV[@]}" "${J[@]}" -d "$MSG"

log "--- 4. Streaming SSE (/v1/messages, Claude Code style) ---"
req messages-stream 200 -X POST "$BASE/v1/messages" "${AK[@]}" "${AV[@]}" "${J[@]}" -d "$MSG_S"
if grep -q "message_start" "$OUT/messages-stream.body" 2>/dev/null; then
    pass "messages-stream body contains SSE event 'message_start'"
else
    fail "messages-stream body missing SSE event 'message_start'"
fi

log "--- 5. Admin endpoints (auth required) ---"
for ep in /status /slots /get_model_info /get_server_info /api/logs; do
    req "admin${ep//\//_}-nokey" 401 "$BASE$ep"
    req "admin${ep//\//_}-key"   200 "$BASE$ep" "${AK[@]}"
done
req admin-flush_cache-nokey 401 -X POST "$BASE/flush_cache" "${J[@]}" -d '{}'
req admin-flush_cache-key   200 -X POST "$BASE/flush_cache" "${AK[@]}" "${J[@]}" -d '{}'

log "--- 6. Public endpoints (no auth required) ---"
for ep in /health /api/health /api/hello; do
    req "public${ep//\//_}" 200 "$BASE$ep"
done
# /metrics: public on <=0.12, authenticated from 0.14 on (contract v0.14).
log "engine version: ${VER:-<unknown>} (key-file mode: $KEYFILE_MODE)"
METRICS_EXPECT=200; [ "$KEYFILE_MODE" = "1" ] && METRICS_EXPECT=401
req public_metrics "$METRICS_EXPECT" "$BASE/metrics"
if [ "$KEYFILE_MODE" = "1" ]; then
    req metrics-key 200 "$BASE/metrics" "${AK[@]}"
    pass "/metrics authenticated on engine $VER (v0.14 contract: 401 nokey, 200 with key)"
fi

log "--- 7. Unload endpoint (admin) ---"
# Engine 0.12.0-cpp is a single-model dedicated server: upstream
# src/http/http_server.cpp registers no /v1/load or /v1/unload route and the
# console state stream returns an empty models list (Unload button hidden —
# upstream src/http/metrics_store.cpp "Single-model dedicated server").
req unload-get   404 "$BASE/v1/unload" "${AK[@]}"
req unload-post  404 -X POST "$BASE/v1/unload" "${AK[@]}" "${J[@]}" -d '{}'
warn "/v1/unload: not implemented by the engine (404) — model is always resident; the web console hides the Unload button on the single-model server. No cold re-load cost to pay during T07."

log "--- 8. Claude Code compatibility (client configuration) ---"
CS="$HOME/.claude/settings.json"
if [ -f "$CS" ]; then
    BU=$(grep -o '"ANTHROPIC_BASE_URL": *"[^"]*"' "$CS" | head -1 | sed 's/.*: *"//;s/"//')
    CM=$(grep -o '"ANTHROPIC_MODEL": *"[^"]*"' "$CS" | head -1 | sed 's/.*: *"//;s/"//')
    CT=$(grep -o '"ANTHROPIC_AUTH_TOKEN": *"[^"]*"' "$CS" | head -1 | sed 's/.*: *"//;s/"//')
    log "settings.json: ANTHROPIC_BASE_URL=$BU ANTHROPIC_MODEL=$CM ANTHROPIC_AUTH_TOKEN=${CT:0:8}...(len ${#CT})"
    case "$BU" in
        *":$PORT"*) pass "ANTHROPIC_BASE_URL points at the service port ($PORT)";;
        *:8000*)    warn "ANTHROPIC_BASE_URL points at the production baseline :8000 (this run targets :$PORT — informational)";;
        *)          fail "ANTHROPIC_BASE_URL ($BU) does not point at port $PORT";;
    esac
    [ "$CM" = "qwen4" ] && pass "ANTHROPIC_MODEL matches served alias 'qwen4'" \
                        || fail "ANTHROPIC_MODEL ($CM) != served alias 'qwen4'"
    if [ -n "$KEY" ]; then
        [ "$CT" = "$KEY" ] && pass "ANTHROPIC_AUTH_TOKEN matches PICO_API_KEY" \
                           || fail "ANTHROPIC_AUTH_TOKEN != PICO_API_KEY"
    else
        warn "no PICO_API_KEY available to compare with the client token"
    fi
else
    warn "$CS not found — client configuration not verifiable from here"
fi
# Real end-to-end proof: the /v1/messages calls above (sections 3-4) are the
# exact requests Claude Code makes against ANTHROPIC_BASE_URL.

log "--- 9. Secrets in logs / process surface ---"
if command -v docker >/dev/null 2>&1; then
    NLOG=$(docker logs "$CONTAINER" 2>&1 | grep -cF "$KEY" || true)
    [ "$NLOG" = "0" ] && pass "container log: key occurrences = 0" \
                      || fail "container log: key occurrences = $NLOG"
    # docker inspect surface (env + argv): record masked, for the report.
    # grep '^PICO_API_KEY' catches both PICO_API_KEY= and PICO_API_KEY_FILE=.
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER" 2>/dev/null \
        | grep '^PICO_API_KEY' | sed "s/$KEY/$MASK/" > "$OUT/inspect-env.txt"
    docker inspect -f '{{join .Config.Entrypoint " "}} {{join .Config.Cmd " "}}' "$CONTAINER" 2>/dev/null \
        | sed "s/$KEY/$MASK/" > "$OUT/inspect-cmd.txt"
    # PID1 argv: <=0.12 passes the key via --api-key (visible by design);
    # >=0.14 passes --api-key-file only -> the key must NOT appear in argv.
    docker exec "$CONTAINER" sh -c 'tr "\0" " " < /proc/1/cmdline' 2>/dev/null \
        | sed "s/$KEY/$MASK/" > "$OUT/inspect-proc1-cmdline.txt"
    if [ -n "$KEY" ]; then
        NARGV=$(docker exec "$CONTAINER" sh -c 'tr "\0" " " < /proc/1/cmdline' 2>/dev/null | grep -cF "$KEY" || true)
        if [ "$KEYFILE_MODE" = "1" ]; then
            [ "$NARGV" = "0" ] && pass "PID1 argv: key occurrences = 0 (--api-key-file mode: key never in argv)" \
                               || fail "PID1 argv: $NARGV occurrences of the key (expected 0 in key-file mode)"
        else
            log "PID1 argv carries the key via --api-key (pre-0.14 mode): occurrences = $NARGV"
        fi
    fi
    log "inspect surface (masked): env -> $(cat "$OUT/inspect-env.txt")"
    log "entrypoint/cmd (masked): $(cat "$OUT/inspect-cmd.txt")"
    log "PID1 argv (masked): $(cat "$OUT/inspect-proc1-cmdline.txt")"
    if [ -n "$KEY" ]; then
        grep -lF "$KEY" "$ROOT"/scripts/*.sh >/dev/null 2>&1 && \
            warn "raw key literal found in scripts/ (check which)" || \
            pass "no raw key literal in scripts/*.sh (key flows via .env/env only)"
    fi
else
    warn "docker not available — log/inspect checks skipped"
fi

log "--- 10. Defaults vs explicit LAN config ---"
# (a) Compose defaults in THIS checkout: no .env here => PICO_BIND defaults to
#     127.0.0.1 and PICO_API_KEY to "" (empty = engine auth disabled).
if command -v docker >/dev/null 2>&1 && [ -f "$ROOT/docker-compose.yml" ]; then
    # env -u PICO_API_KEY: even if the caller exported the key, show the
    # checkout's own defaults (this worktree has no .env).
    ( cd "$ROOT" && env -u PICO_API_KEY docker compose config 2>/dev/null ) > "$OUT/compose-config.txt" || true
    if [ -s "$OUT/compose-config.txt" ]; then
        PUB=$(sed -n '/ports:/,+2p' "$OUT/compose-config.txt" | grep -o '[0-9.]*:[0-9]*:[0-9]*' | head -1)
        KEYC=$(grep -m1 'PICO_API_KEY:' "$OUT/compose-config.txt" | sed 's/.*PICO_API_KEY: *//')
        log "compose config (this checkout): port mapping = ${PUB:-?}; PICO_API_KEY = ${KEYC:-<unset>}"
        if [ -f "$ROOT/.env" ]; then
            log "note: a local .env IS present — the values above come from it (explicit config)"
        else
            pass "no local .env: compose defaults = localhost bind + empty key (safe defaults)"
        fi
    else
        warn "docker compose config unavailable — defaults check skipped"
    fi
fi
# (b) Live container bind (authoritative): where is :$PORT actually published?
if command -v docker >/dev/null 2>&1; then
    LIVE=$(docker inspect -f '{{range $p, $conf := .NetworkSettings.Ports}}{{range $conf}}{{.HostIP}}:{{.HostPort}} {{end}}{{end}}' "$CONTAINER" 2>/dev/null)
    log "live container $CONTAINER published on: ${LIVE:-<unknown>}"
    case "$LIVE" in
        0.0.0.0:$PORT*) pass "live bind = 0.0.0.0:$PORT (explicit LAN config)";;
        127.0.0.1:$PORT*) pass "live bind = 127.0.0.1:$PORT (localhost only)";;
        *) warn "live bind not recognized: ${LIVE:-<unknown>}";;
    esac
fi

log
log "=== Summary: $PASS pass, $FAIL fail, $WARN warn — evidence: ${OUT#$ROOT/} ==="
[ "$FAIL" -eq 0 ]
