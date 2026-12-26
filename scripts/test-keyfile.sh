#!/usr/bin/env bash
# T03 — API key file validation against the running service (issue #23).
#
# Covers:
#   - key file mode 0600 (host side) and engine pickup (/health api_key);
#   - prefix-cache warm-up (baseline cached_tokens before rotation);
#   - console-driven rotation POST /api/admin/api-key {"action":"rotate"}
#     (works when the secrets mount is RW; on an :ro mount the engine must
#     fail cleanly with 400 "Cannot create temporary key file" — T02 note);
#   - host-side atomic rotation (tmp + rename in the same directory):
#     old key 401 / new key 200 WITHOUT restart, measured against the
#     ~250 ms mtime hot-reload window; container StartedAt unchanged;
#   - KV cache survival across rotation (cached_tokens > 0 again);
#   - secret hygiene: key absent from container log and PID1 argv;
#   - restore to the original key (final state = original, mode 0600).
#
# Usage: ./scripts/test-keyfile.sh [port]
# Env:   KEYFILE    host path of the 0600 key file (REQUIRED)
#        CONTAINER  docker container name (optional: StartedAt + log checks)
#
# Results: benchmarks/results/t03-keyfile-<ts>/ (matrix.log, summary.log).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8011}"
BASE="http://127.0.0.1:$PORT"
KEYFILE="${KEYFILE:-}"
CONTAINER="${CONTAINER:-}"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/t03-keyfile-$TS"
mkdir -p "$OUT"

if [ -z "$KEYFILE" ]; then
    echo "ERROR: KEYFILE env (host path of the key file) is required" >&2
    exit 2
fi
if [ ! -f "$KEYFILE" ]; then
    echo "ERROR: key file not found: $KEYFILE" >&2
    exit 2
fi

PASS=0; FAIL=0; WARN=0
MATRIX="$OUT/matrix.log"; SUMMARY="$OUT/summary.log"
: > "$MATRIX"; : > "$SUMMARY"
log()  { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
pass() { PASS=$((PASS+1)); log "[PASS] $*"; }
fail() { FAIL=$((FAIL+1)); log "[FAIL] $*"; }
warn() { WARN=$((WARN+1)); log "[WARN] $*"; }

# req <label> <expected-status> <key> <curl-args...>  (key: "" = no auth)
req() {
    local label="$1" expect="$2" key="$3"; shift 3
    local auth=(); [ -n "$key" ] && auth=(-H "Authorization: Bearer $key")
    local st
    st=$(curl -s -m 60 -o "$OUT/$label.body" -w '%{http_code}' "${auth[@]}" "$@") || st="000"
    printf '%-34s expect=%s got=%s\n' "$label" "$expect" "$st" >> "$MATRIX"
    if [ "$st" = "$expect" ]; then pass "$label -> HTTP $st"; else fail "$label -> HTTP $st (expected $expect)"; fi
}

ORIG="$(tr -d '[:space:]' < "$KEYFILE")"
if [ -n "$ORIG" ]; then MASK="${ORIG:0:8}...(len ${#ORIG})"; else MASK="<empty>"; fi

# write_keyfile <key> — atomic host-side rotation: tmp (0600) + rename in the
# same directory, so the engine's mtime watcher sees one consistent inode.
write_keyfile() {
    local tmp="$KEYFILE.tmp.$$"
    printf '%s\n' "$1" > "$tmp"
    chmod 600 "$tmp"
    mv -f "$tmp" "$KEYFILE"
}
CHAT='{"model":"qwen4","messages":[{"role":"user","content":"Reply with exactly: PONG"}],"max_tokens":32}'
J=(-H "Content-Type: application/json")
ADM=(-H "x-pico-admin: 1")

log "=== T03 key-file validation against $BASE (keyfile $KEYFILE, container ${CONTAINER:-<none>}) ==="
log "Original key: $MASK"
log

log "--- 1. Key file hygiene (host side) ---"
MODE=$(stat -c '%a' "$KEYFILE" 2>/dev/null)
printf '%-34s expect=600 got=%s\n' "keyfile-mode" "$MODE" >> "$MATRIX"
[ "$MODE" = "600" ] && pass "key file mode 0600" || fail "key file mode $MODE (expected 600)"
req health-apikey 200 "$ORIG" "$BASE/health"
if grep -q '"api_key":true' "$OUT/health-apikey.body" 2>/dev/null; then
    pass "/health reports api_key:true (engine picked the file up)"
else
    fail "/health missing api_key:true"
fi

log "--- 2. Prefix-cache warm-up (baseline for the KV-survival check) ---"
# ~6500-token deterministic prompt: the L2 prefix cache only checkpoints at
# >= kv_ram_min_tokens (4096 by default), so the prompt must clear that floor.
PROMPT=$(python3 -I -c "print(('Prefix caching reuses the computed key-value state of identical prompt prefixes across sessions and the scheduler dispatches work items to worker pools. ' )*250)")
BODY_WARM=$(python3 -I -c "import json,sys; print(json.dumps({'model':'qwen4','messages':[{'role':'user','content':sys.argv[1]}],'max_tokens':16}))" "$PROMPT")
req warm-1 200 "$ORIG" -X POST "$BASE/v1/chat/completions" "${J[@]}" -d "$BODY_WARM"
req warm-2 200 "$ORIG" -X POST "$BASE/v1/chat/completions" "${J[@]}" -d "$BODY_WARM"
CACHED_BEFORE=$(python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('usage',{}).get('prompt_tokens_details',{}).get('cached_tokens',0))" "$OUT/warm-2.body" 2>/dev/null || echo 0)
log "cached_tokens before rotation: $CACHED_BEFORE"
if [ "${CACHED_BEFORE:-0}" -gt 0 ] 2>/dev/null; then
    pass "prefix cache engaged before rotation (cached_tokens=$CACHED_BEFORE)"
    KV_CHECK=1
else
    warn "prefix cache did not engage (cached_tokens=0) — KV-survival check below is inconclusive"
    KV_CHECK=0
fi

log "--- 3. Console-driven rotation (POST /api/admin/api-key) ---"
ROT_CODE=$(curl -s -m 30 -o "$OUT/console-rotate.body" -w '%{http_code}' -X POST \
    -H "Authorization: Bearer $ORIG" -H 'x-pico-admin: 1' -H 'Content-Type: application/json' \
    -d '{"action":"rotate"}' "$BASE/api/admin/api-key") || ROT_CODE="000"
printf '%-34s got=%s\n' "console-rotate" "$ROT_CODE" >> "$MATRIX"
if [ "$ROT_CODE" = "200" ]; then
    NEWKEY=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1])).get('api_key',''))" "$OUT/console-rotate.body" 2>/dev/null)
    pass "console rotate -> 200 (secrets mount RW): new key ${NEWKEY:0:12}..."
    NOW=$(tr -d '[:space:]' < "$KEYFILE")
    [ "$NOW" = "$NEWKEY" ] && pass "key file updated on disk by the console rotation" \
                           || fail "key file on disk != rotated key"
    req post-console-rotate-oldkey 401 "$ORIG" "$BASE/v1/models"
    req post-console-rotate-newkey 200 "$NEWKEY" "$BASE/v1/models"
    # restore the original key through the same endpoint (explicit api_key)
    req console-restore 200 "$NEWKEY" -X POST "$BASE/api/admin/api-key" "${ADM[@]}" -H 'Content-Type: application/json' -d "{\"api_key\":\"$ORIG\"}"
    NOW=$(tr -d '[:space:]' < "$KEYFILE")
    [ "$NOW" = "$ORIG" ] && pass "original key restored on disk (0600 preserved)" \
                         || fail "restore failed: on disk = ${NOW:0:12}..."
elif [ "$ROT_CODE" = "400" ] && grep -qi 'temporary key file' "$OUT/console-rotate.body" 2>/dev/null; then
    pass "console rotate -> 400 'Cannot create temporary key file' (secrets mount :ro — host-side rotation below still applies; T02: mount the key dir :rw for the WebUI rotate button)"
    warn "console rotate unavailable on an :ro mount — verified host-side rotation instead"
else
    fail "console rotate -> HTTP $ROT_CODE (expected 200 on :rw, 400 on :ro)"
    head -c 200 "$OUT/console-rotate.body" | sed 's/^/       /' >> "$SUMMARY" || true
fi

log "--- 4. Host-side atomic rotation (tmp + rename) without restart ---"
NEWKEY="t03-rotated-key-$TS"
BEFORE_START=$(docker inspect -f '{{.State.StartedAt}}' "$CONTAINER" 2>/dev/null || echo "?")
cp -p "$KEYFILE" "$KEYFILE.bak"
T_MV=$(date +%s%N)
write_keyfile "$NEWKEY"
# Poll: old key must flip to 401 and the new key to 200 (250 ms mtime window).
OLD_FLIP_MS=""; NEW_FLIP_MS=""
for i in $(seq 1 40); do
    [ -z "$OLD_FLIP_MS" ] && { st=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ORIG" "$BASE/v1/models"); [ "$st" = "401" ] && OLD_FLIP_MS=$(( ($(date +%s%N) - T_MV) / 1000000 )); }
    [ -z "$NEW_FLIP_MS" ] && { st=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $NEWKEY" "$BASE/v1/models"); [ "$st" = "200" ] && NEW_FLIP_MS=$(( ($(date +%s%N) - T_MV) / 1000000 )); }
    [ -n "$OLD_FLIP_MS" ] && [ -n "$NEW_FLIP_MS" ] && break
    sleep 0.1
done
log "old key -> 401 after: ${OLD_FLIP_MS:-<4000>} ms; new key -> 200 after: ${NEW_FLIP_MS:-<4000>} ms (from atomic rename)"
if [ -n "$OLD_FLIP_MS" ] && [ "$OLD_FLIP_MS" -le 3000 ]; then
    pass "old key rejected (401) within ${OLD_FLIP_MS} ms of the rename"
else
    fail "old key flip: ${OLD_FLIP_MS:-timeout} (expected <=3000 ms)"
fi
if [ -n "$NEW_FLIP_MS" ] && [ "$NEW_FLIP_MS" -le 3000 ]; then
    pass "new key accepted (200) within ${NEW_FLIP_MS} ms of the rename (hot-reload ~250 ms window)"
else
    fail "new key flip: ${NEW_FLIP_MS:-timeout} (expected <=3000 ms)"
fi
req rotated-oldkey 401 "$ORIG" "$BASE/v1/models"
req rotated-newkey 200 "$NEWKEY" "$BASE/v1/models"
MODE=$(stat -c '%a' "$KEYFILE" 2>/dev/null)
printf '%-34s expect=600 got=%s\n' "keyfile-mode-after-rotation" "$MODE" >> "$MATRIX"
[ "$MODE" = "600" ] && pass "key file mode still 0600 after rotation" || fail "key file mode $MODE after rotation"
AFTER_START=$(docker inspect -f '{{.State.StartedAt}}' "$CONTAINER" 2>/dev/null || echo "?")
if [ "$BEFORE_START" != "?" ] && [ "$BEFORE_START" = "$AFTER_START" ]; then
    pass "container StartedAt unchanged ($AFTER_START) — zero-restart rotation"
elif [ "$BEFORE_START" = "?" ]; then
    warn "CONTAINER not set — StartedAt check skipped"
else
    fail "container restarted during rotation ($BEFORE_START -> $AFTER_START)"
fi

log "--- 5. KV cache survival across rotation ---"
if [ "$KV_CHECK" = "1" ]; then
    req kv-after-rotation 200 "$NEWKEY" -X POST "$BASE/v1/chat/completions" "${J[@]}" -d "$BODY_WARM"
    CACHED_AFTER=$(python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('usage',{}).get('prompt_tokens_details',{}).get('cached_tokens',0))" "$OUT/kv-after-rotation.body" 2>/dev/null || echo 0)
    log "cached_tokens after rotation: $CACHED_AFTER (before: $CACHED_BEFORE)"
    [ "${CACHED_AFTER:-0}" -gt 0 ] 2>/dev/null \
        && pass "prefix cache survived the rotation (cached_tokens=$CACHED_AFTER) — no KV loss, no restart" \
        || fail "prefix cache lost after rotation (cached_tokens=$CACHED_AFTER)"
else
    warn "skipped (warm-up inconclusive)"
fi

log "--- 6. Secret hygiene (logs + PID1 argv) ---"
if [ -n "$CONTAINER" ] && command -v docker >/dev/null 2>&1; then
    NLOG=$(docker logs "$CONTAINER" 2>&1 | grep -cF "$ORIG" || true)
    printf '%-34s expect=0 got=%s\n' "log-orig-key-count" "$NLOG" >> "$MATRIX"
    [ "$NLOG" = "0" ] && pass "container log: original key occurrences = 0" || fail "container log: $NLOG occurrences of the key"
    NARGV=$(docker exec "$CONTAINER" sh -c 'tr "\0" " " < /proc/1/cmdline' 2>/dev/null | grep -cF "$ORIG" || true)
    printf '%-34s expect=0 got=%s\n' "pid1-argv-key-count" "$NARGV" >> "$MATRIX"
    [ "$NARGV" = "0" ] && pass "PID1 argv: key occurrences = 0 (--api-key-file path only)" || fail "PID1 argv: $NLOG occurrences"
    if grep -qi 'hot-reloaded' "$OUT/console-rotate.body" 2>/dev/null || docker logs "$CONTAINER" 2>&1 | grep -qi 'hot-reloaded'; then
        pass "log records 'API key updated atomically and hot-reloaded live' (console rotation)"
    else
        warn "no 'hot-reloaded' log line (console rotation not exercised on this mount)"
    fi
else
    warn "CONTAINER/docker unavailable — log + argv checks skipped"
fi

log "--- 7. Restore original key ---"
write_keyfile "$ORIG"
rm -f "$KEYFILE.bak"
# The mtime watcher needs ~250 ms to reload: poll until the original key is
# accepted again before asserting the post-restore state (avoid a race).
R_OK=""
for i in $(seq 1 30); do
    st=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ORIG" "$BASE/v1/models") || st="000"
    [ "$st" = "200" ] && { R_OK=1; break; }
    sleep 0.1
done
if [ -n "$R_OK" ]; then
    pass "original key re-accepted after restore rename (poll $i/30)"
else
    fail "original key not re-accepted within 3 s of the restore rename"
fi
req restore-oldkey 200 "$ORIG" "$BASE/v1/models"
req restore-newkey 401 "$NEWKEY" "$BASE/v1/models"
MODE=$(stat -c '%a' "$KEYFILE" 2>/dev/null)
[ "$MODE" = "600" ] && pass "restored key file mode 0600" || fail "restored key file mode $MODE"

log
log "=== Summary: $PASS pass, $FAIL fail, $WARN warn — evidence: ${OUT#$ROOT/} ==="
[ "$FAIL" -eq 0 ]