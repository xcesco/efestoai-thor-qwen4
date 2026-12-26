#!/usr/bin/env bash
# T03 — Web console v0.14 validation against the running service (read-only).
#
# Covers the issue #23 acceptance points for the console:
#   - static assets served with the ?v=0140 cache-buster (200, confined);
#   - path-traversal confinement (/web/../../etc/passwd and encoded variants);
#   - security headers: CSP (default-src 'self', frame-ancestors 'self'),
#     X-Frame-Options SAMEORIGIN, X-Content-Type-Options nosniff;
#   - mobile/desktop layout hooks: meta viewport in the served index.html;
#   - the 7 tabs (Requests, Slots, Hardware, Logs, Benchmark, API & Key,
#     Inspector) present in the SERVED assets (not just the repo copy);
#   - console endpoint auth matrix: public vs key-protected vs x-pico-admin,
#     ?key= query rejected (v0.14 removal);
#   - SSE streams that feed the Logs/Hardware tabs (/api/state/stream,
#     /api/logs/stream);
#   - real metrics: a chat request must show up in /slots, /api/monitor,
#     /metrics (no synthetic numbers);
#   - served app.js identical to the image copy (CONTAINER set + docker).
#
# Usage: ./scripts/test-console.sh [port]
# Env:   PICO_API_KEY  (optional; falls back to <repo>/.env)
#        CONTAINER     (optional; if set and docker is available, the served
#                       app.js is diffed against /opt/pico/web/app.js inside)
#
# Results: benchmarks/results/t03-console-<ts>/ (matrix.log, summary.log,
# one .body file per request — real output, nothing synthetic).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8011}"
BASE="http://127.0.0.1:$PORT"
CONTAINER="${CONTAINER:-}"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/t03-console-$TS"
mkdir -p "$OUT"

if [ -z "${PICO_API_KEY:-}" ] && [ -f "$ROOT/.env" ]; then
    PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' "$ROOT/.env" | head -1)"
fi
KEY="${PICO_API_KEY:-}"
WRONG_KEY="t03-wrong-key-000"
if [ -n "$KEY" ]; then MASK="${KEY:0:8}...(len ${#KEY})"; else MASK="<empty>"; fi

PASS=0; FAIL=0; WARN=0
MATRIX="$OUT/matrix.log"; SUMMARY="$OUT/summary.log"
: > "$MATRIX"; : > "$SUMMARY"

log()  { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
pass() { PASS=$((PASS+1)); log "[PASS] $*"; }
fail() { FAIL=$((FAIL+1)); log "[FAIL] $*"; }
warn() { WARN=$((WARN+1)); log "[WARN] $*"; }

# req <label> <expected-status> <curl-args...>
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

# req_hdr <label> <expected-status> <header-grep> <curl-args...>
req_hdr() {
    local label="$1" expect="$2" needle="$3"; shift 3
    local hdr="$OUT/$label.headers"
    local st
    st=$(curl -s -m 120 -D "$hdr" -o "$OUT/$label.body" -w '%{http_code}' "$@") || st="000"
    printf '%-34s expect=%s got=%s\n' "$label" "$expect" "$st" >> "$MATRIX"
    if [ "$st" != "$expect" ]; then
        fail "$label -> HTTP $st (expected $expect)"
    fi
    if grep -qi "$needle" "$hdr" 2>/dev/null; then
        pass "$label header matches '$needle'"
    else
        fail "$label header missing '$needle'"
    fi
}

AK=(); if [ -n "$KEY" ]; then AK=(-H "Authorization: Bearer $KEY"); fi
WK=(-H "Authorization: Bearer $WRONG_KEY")
J=(-H "Content-Type: application/json")
ADM=(-H "x-pico-admin: 1")
CHAT='{"model":"qwen4","messages":[{"role":"user","content":"Reply with exactly: PONG"}],"max_tokens":64}'

log "=== T03 console validation against $BASE (container ${CONTAINER:-<none>}) ==="
log "API key: $MASK"
log

log "--- 1. Console root: status, type, security headers, viewport ---"
req_hdr root-html      200 'content-type: text/html' "$BASE/"
req_hdr root-csp       200 "default-src 'self'"      "$BASE/"
req_hdr root-csp-fa    200 "frame-ancestors 'self'"  "$BASE/"
req_hdr root-xfo       200 'x-frame-options: SAMEORIGIN' "$BASE/"
req_hdr root-nosniff   200 'x-content-type-options: nosniff' "$BASE/"
if grep -q 'name="viewport"' "$OUT/root-html.body" 2>/dev/null; then
    pass "index.html has meta viewport (mobile/desktop layout)"
else
    fail "index.html missing meta viewport"
fi
grep -o 'content="[^"]*viewport[^"]*"' "$OUT/root-html.body" 2>/dev/null | head -1 | sed 's/^/       /' >> "$SUMMARY" || true

log "--- 2. Static assets (?v=0140) served ---"
ASSETS="app.js api-hub.js bench.js logs.js monitor.js i18n.js i18n-en.js i18n-zh.js i18n-es.js i18n-ru.js app.css favicon.svg favicon-32.png apple-touch-icon.png mark.svg monitor.html"
for a in $ASSETS; do
    req "asset-$a" 200 "$BASE/web/$a?v=0140"
done
req "asset-font-geist"      200 "$BASE/web/fonts/geist-latin-wght.woff2"
req "asset-font-geist-mono" 200 "$BASE/web/fonts/geist-mono-latin-wght.woff2"

log "--- 3. Path-traversal confinement ---"
# Never 200 with the passwd content: the static handler must reject/confine.
for v in "/web/../../etc/passwd" "/web/..%2f..%2fetc/passwd" "/web/%2e%2e/%2e%2e/etc/passwd" "/web/app.js/../../etc/passwd" "/web/%2e%2e%2f%2e%2e%2fetc%2fpasswd"; do
    st=$(curl -s -m 30 --path-as-is -o "$OUT/traversal.body" -w '%{http_code}' "$BASE$v") || st="000"
    printf '%-34s expect=403/404 got=%s\n' "traversal $v" "$st" >> "$MATRIX"
    if [ "$st" = "403" ] || [ "$st" = "404" ]; then
        pass "traversal '$v' -> HTTP $st (confined)"
    else
        fail "traversal '$v' -> HTTP $st (expected 403/404)"
    fi
    if grep -q '^root:' "$OUT/traversal.body" 2>/dev/null; then
        fail "traversal '$v' leaked /etc/passwd content"
    fi
done

log "--- 4. The 7 tabs in the SERVED assets ---"
# Requests | Slots | Hardware | Logs | Benchmark | API & Key | Inspector
req "served-appjs"   200 "$BASE/web/app.js?v=0140"
req "served-i18n-en" 200 "$BASE/web/i18n-en.js?v=0140"
for t in requests slots hardware logs bench; do
    if grep -q "tabs.$t" "$OUT/served-appjs.body" 2>/dev/null; then
        pass "app.js draws tab 'tabs.$t'"
    else
        fail "app.js missing tab 'tabs.$t'"
    fi
done
if grep -q 'tabs.api' "$OUT/served-appjs.body" 2>/dev/null && grep -q 'tabs.monitor' "$OUT/served-appjs.body" 2>/dev/null; then
    pass "app.js draws tabs 'tabs.api' + 'tabs.monitor'"
else
    fail "app.js missing tabs.api / tabs.monitor"
fi
# English labels (the i18n table the tabs render through).
for lbl in '"Requests"' '"Slots"' '"Hardware"' '"Logs"' '"Benchmark"' '"API & Key"' '"Inspector"'; do
    if grep -q "$lbl" "$OUT/served-i18n-en.body" 2>/dev/null; then
        pass "i18n-en has label $lbl"
    else
        fail "i18n-en missing label $lbl"
    fi
done
# All 4 languages shipped (issue: "relative lingue").
for l in en zh es ru; do
    req "i18n-$l-file" 200 "$BASE/web/i18n-$l.js?v=0140"
done

log "--- 5. Console endpoint auth matrix ---"
# Public (no key): console HTML, health probes, version.
for ep in "/" "/health" "/api/health" "/api/hello" "/api/extra/version" "/monitor"; do
    req "public${ep//\//_}" 200 "$BASE$ep"
done
# Key-protected: state, slots, admin info, metrics (v0.14: authenticated).
for ep in "/status" "/slots" "/get_model_info" "/get_server_info" "/metrics" "/v1/models" "/api/monitor" "/api/logs" "/api/state"; do
    req "prot${ep//\//_}-nokey"  401 "$BASE$ep"
    req "prot${ep//\//_}-key"    200 "$BASE$ep" "${AK[@]}"
done
# Admin surface: key alone is NOT enough — x-pico-admin required (CSRF/admin gate).
req "admin-apiinfo-nokey"     401 "$BASE/api/admin/api-info"
req "admin-apiinfo-keyonly"   403 "$BASE/api/admin/api-info" "${AK[@]}"
req "admin-apiinfo-key-adm"   200 "$BASE/api/admin/api-info" "${AK[@]}" "${ADM[@]}"
# v0.14 removal: ?key= query no longer authenticates.
req "querykey-rejected"       401 "$BASE/v1/models?key=${KEY:-none}"
# Wrong key rejected everywhere.
req "wrongkey-slots"          401 "$BASE/slots" "${WK[@]}"

log "--- 6. SSE streams feeding Logs / Hardware tabs ---"
SSE_STATE="$OUT/sse-state.body"; SSE_LOGS="$OUT/sse-logs.body"
timeout 8 curl -sN -m 6 -H "Authorization: Bearer $KEY" -H 'Accept: text/event-stream' "$BASE/api/state/stream" > "$SSE_STATE" 2>/dev/null
if grep -q '^data:' "$SSE_STATE" 2>/dev/null && grep -q '"engine"' "$SSE_STATE" 2>/dev/null; then
    pass "/api/state/stream delivers engine state events"
else
    fail "/api/state/stream delivered no engine state event"
fi
timeout 8 curl -sN -m 6 -H "Authorization: Bearer $KEY" "$BASE/api/logs/stream" > "$SSE_LOGS" 2>/dev/null
if grep -q '^data:' "$SSE_LOGS" 2>/dev/null && grep -q '"lines"' "$SSE_LOGS" 2>/dev/null; then
    pass "/api/logs/stream delivers log-line events"
else
    fail "/api/logs/stream delivered no log event"
fi

log "--- 7. Real metrics after a real request ---"
req chat-real 200 -X POST "$BASE/v1/chat/completions" "${AK[@]}" "${J[@]}" -d "$CHAT"
if grep -q 'PONG' "$OUT/chat-real.body" 2>/dev/null; then
    pass "chat reply contains PONG (reasoning model: content present)"
else
    fail "chat reply missing PONG"
fi
req slots-after 200 "$BASE/slots" "${AK[@]}"
if python3 -I - "$OUT/slots-after.body" <<'EOF' 2>/dev/null
import json, sys
slots = json.load(open(sys.argv[1]))
s0 = slots[0]
ok = s0.get("prompt_tokens", 0) > 0 and s0.get("ctx_used", 0) > 0
sys.exit(0 if ok else 1)
EOF
then
    pass "/slots reports real prompt_tokens/ctx_used for the request just served"
else
    fail "/slots missing real metrics (prompt_tokens/ctx_used)"
fi
req monitor-after 200 "$BASE/api/monitor" "${AK[@]}"
# The list carries metadata; the transcript (input/output/reasoning) comes
# from /api/monitor?id=<record> (what the Inspector tab pulls). The engine
# returns the records NEWEST-FIRST (2026-12-26 live service: records[-1] was
# the OLDEST record once the monitor held more than one entry), so select the
# newest /v1/chat/completions record — the suite's own chat-real request —
# instead of assuming the list ends with it.
MON_ID=$(python3 -I -c "import json,sys
recs = json.load(open(sys.argv[1]))['records']
cc = [r for r in recs if r.get('path') == '/v1/chat/completions']
r = max(cc or recs, key=lambda r: r.get('started_at', 0))
print(r['id'])" "$OUT/monitor-after.body" 2>/dev/null)
if [ -n "$MON_ID" ]; then
    req "monitor-detail" 200 "$BASE/api/monitor?id=$MON_ID" "${AK[@]}"
    if grep -q 'PONG' "$OUT/monitor-detail.body" 2>/dev/null; then
        pass "/api/monitor?id= (Inspector) serves the transcript with the reply"
    else
        fail "/api/monitor?id= transcript missing the reply content"
    fi
else
    fail "/api/monitor list exposed no record id"
fi
req metrics-after 200 "$BASE/metrics" "${AK[@]}"
if grep -q 'max_slots' "$OUT/metrics-after.body" 2>/dev/null; then
    pass "/metrics exposes engine config (max_slots)"
else
    fail "/metrics missing max_slots"
fi

log "--- 8. Served assets == image copy (optional, needs CONTAINER + docker) ---"
if [ -n "$CONTAINER" ] && command -v docker >/dev/null 2>&1; then
    if docker exec "$CONTAINER" test -f /opt/pico/web/app.js 2>/dev/null; then
        docker exec "$CONTAINER" cat /opt/pico/web/app.js > "$OUT/image-appjs.js" 2>/dev/null
        if cmp -s "$OUT/image-appjs.js" "$OUT/served-appjs.body"; then
            pass "served app.js byte-identical to $CONTAINER:/opt/pico/web/app.js"
        else
            fail "served app.js differs from the image copy"
        fi
    else
        warn "docker exec into $CONTAINER failed — asset identity check skipped"
    fi
else
    warn "CONTAINER/docker unavailable — asset identity check skipped"
fi

log
log "=== Summary: $PASS pass, $FAIL fail, $WARN warn — evidence: ${OUT#$ROOT/} ==="
[ "$FAIL" -eq 0 ]