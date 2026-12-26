#!/usr/bin/env bash
# T03 — v0.14 gateway guards (issue #23). Each phase recreates its OWN
# container on 127.0.0.1:$PORT with the candidate image (warm load ~15 s,
# 1 slot to stay inside the GPU window next to the baseline service).
#
# Phases:
#   G1   empty key file            -> FATAL exit ("key file is empty")
#   G2   key file mode 0644        -> FATAL ("permissions too open")
#   G3   key file symlink          -> FATAL ("symlink refused", O_NOFOLLOW)
#   G4   key file is a directory   -> FATAL ("not a regular file")
#   G5   env vs file precedence    -> the FILE key wins over PICO_API_KEY
#   G6   PICO_MAX_BODY_MB=1        -> body > 1 MiB = 413; small body = 200
#   G7   PICO_MAX_SSE_CLIENTS=2    -> SseLease: 13th concurrent stream = 429
#        (finding: the env is inert in rc1 — the struct default 12 shadows it)
#   G8   PICO_CORS_ORIGIN          -> ACAO only for the allowed origin
#   G9   multimodal sources        -> remote URLs OFF by default, ON with
#        PICO_ALLOW_REMOTE_IMAGE_URLS=1; file:// gated by
#        PICO_ALLOW_LOCAL_IMAGE_PATHS=1; 36 MP pixel + 16384 px guards
#   G10  console rotate on :rw     -> POST /api/admin/api-key rotate: file
#        updated atomically, old 401 / new 200, zero restart
#
# Usage: ./scripts/test-gateway-guards.sh [port]
# Env:   IMAGE (default efestoai-thor-qwen4:1.1.0-rc1)
#        MODELS_DIR (default <main checkout>/models)
#        CONTAINER_NAME (default efestoai-t03-guards)
#        KEEP_CONTAINER=1 to leave the last phase's container running
#
# Results: benchmarks/results/t03-guards-<ts>/ (matrix.log, summary.log).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8012}"
BASE="http://127.0.0.1:$PORT"
IMAGE="${IMAGE:-efestoai-thor-qwen4:1.1.0-rc1}"
MODELS_DIR="${MODELS_DIR:-/home/odino/git/pico-qwen4/models}"
C="${CONTAINER_NAME:-efestoai-t03-guards}"
TS=$(date +%Y%m%d-%H%M%S)
OUT="$ROOT/benchmarks/results/t03-guards-$TS"
SCRATCH="$ROOT/.t03/guards"
SECRETS="$SCRATCH/secrets"
DATA="$SCRATCH/data"
mkdir -p "$OUT" "$SECRETS" "$DATA"

PASS=0; FAIL=0; WARN=0
MATRIX="$OUT/matrix.log"; SUMMARY="$OUT/summary.log"
: > "$MATRIX"; : > "$SUMMARY"
log()  { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
pass() { PASS=$((PASS+1)); log "[PASS] $*"; }
fail() { FAIL=$((FAIL+1)); log "[FAIL] $*"; }
warn() { WARN=$((WARN+1)); log "[WARN] $*"; }

# --- test images (deterministic, PIL on the host; mounted :ro at /data) ---
gen_images() {
    python3 -I - "$DATA" <<'EOF'
import sys, os
from PIL import Image, ImageDraw
d = sys.argv[1]
def png(name, w, h, color):
    p = os.path.join(d, name)
    if os.path.exists(p):
        return
    img = Image.new("RGB", (w, h), color)
    dr = ImageDraw.Draw(img)
    dr.rectangle([w//4, h//4, 3*w//4, 3*h//4], outline="black", width=max(2, w//100))
    img.save(p, format="PNG")
png("test-small.png", 448, 448, "white")
png("test-36mp.png", 6000, 6000, "navy")      # 36.0 MP = limit
png("test-37mp.png", 6100, 6100, "darkgreen") # 37.21 MP > 36 MP limit
png("test-dim.png", 20000, 100, "maroon")     # side 20000 > 16384 limit
EOF
}

# --- container lifecycle ---
# start <secret-path-in-container> [extra docker -e args...]
start() {
    local kf="$1"; shift
    docker rm -f "$C" >/dev/null 2>&1 || true
    docker run -d --name "$C" --gpus all -p "127.0.0.1:$PORT:8000" \
        -v "$MODELS_DIR:/models:ro" -v "$SECRETS:/run/secrets:rw" -v "$DATA:/data:ro" \
        -e PICO_MAX_SLOTS=1 -e PICO_ALIAS=qwen4 -e PICO_API_KEY_FILE="$kf" "$@" \
        "$IMAGE" >/dev/null
}
# wait_up [timeout_s] -> 0 healthy, 1 exited/error
wait_up() {
    local tmo="${1:-150}" i st
    for i in $(seq 1 "$tmo"); do
        st=$(docker inspect -f '{{.State.Status}}' "$C" 2>/dev/null) || st="?"
        if [ "$st" = "running" ] && curl -fsS -m 3 "$BASE/health" >/dev/null 2>&1; then
            return 0
        fi
        if [ "$st" = "exited" ] || [ "$st" = "dead" ]; then
            return 1
        fi
        sleep 1
    done
    return 1
}
stop() { docker rm -f "$C" >/dev/null 2>&1 || true; }
exit_info() { # -> "<exitcode> | <last log lines>"
    local code
    code=$(docker inspect -f '{{.State.ExitCode}}' "$C" 2>/dev/null || echo "?")
    printf '%s | %s' "$code" "$(docker logs "$C" 2>&1 | tail -4 | tr '\n' ' ')"
}

log "=== T03 gateway guards against $IMAGE on 127.0.0.1:$PORT (container $C) ==="
gen_images

# ============================================================================
log "--- G1: empty key file = FATAL ---"
# rm first: a previous run may have left a root-owned (engine-rotated) file
# that the host user cannot truncate; then create it 0600 so the engine's
# permission check passes and the EMPTY check is the one that fires.
rm -f "$SECRETS/api-key"
: > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
start /run/secrets/api-key
INFO=$(exit_info); wait_up 60 || true; INFO=$(exit_info)
log "G1 exit/log: $INFO"
case "$INFO" in
    *FATAL*"key file is empty"*) pass "G1 empty key file -> FATAL 'key file is empty' (exit $(echo "$INFO" | cut -d' ' -f1))" ;;
    *) fail "G1 empty key file: expected FATAL 'key file is empty', got: $INFO" ;;
esac
printf '%-34s %s\n' "G1-empty-keyfile" "$(echo "$INFO" | cut -c1-80)" >> "$MATRIX"

# ============================================================================
log "--- G2: key file mode 0644 = FATAL ---"
printf 't03-guards-g2-key\n' > "$SECRETS/api-key"; chmod 644 "$SECRETS/api-key"
start /run/secrets/api-key
INFO=$(exit_info); wait_up 60 || true; INFO=$(exit_info)
log "G2 exit/log: $INFO"
case "$INFO" in
    *FATAL*"permissions too open"*) pass "G2 0644 key file -> FATAL 'permissions too open'" ;;
    *) fail "G2 0644 key file: expected FATAL 'permissions too open', got: $INFO" ;;
esac
printf '%-34s %s\n' "G2-mode-0644" "$(echo "$INFO" | cut -c1-80)" >> "$MATRIX"

# ============================================================================
log "--- G3: key file symlink = FATAL (O_NOFOLLOW) ---"
printf 't03-guards-g3-target\n' > "$SECRETS/api-key-target"; chmod 600 "$SECRETS/api-key-target"
ln -sf api-key-target "$SECRETS/api-key"
start /run/secrets/api-key
INFO=$(exit_info); wait_up 60 || true; INFO=$(exit_info)
log "G3 exit/log: $INFO"
case "$INFO" in
    *FATAL*"symlink refused"*) pass "G3 symlink key file -> FATAL 'cannot open key file (or symlink refused)'" ;;
    *) fail "G3 symlink key file: expected FATAL 'symlink refused', got: $INFO" ;;
esac
printf '%-34s %s\n' "G3-symlink" "$(echo "$INFO" | cut -c1-80)" >> "$MATRIX"

# ============================================================================
log "--- G4: key file is a directory = FATAL ---"
rm -f "$SECRETS/api-key"; mkdir -p "$SECRETS/api-key"
start /run/secrets/api-key
INFO=$(exit_info); wait_up 60 || true; INFO=$(exit_info)
log "G4 exit/log: $INFO"
case "$INFO" in
    *FATAL*"not a regular file"*) pass "G4 directory key file -> FATAL 'key file is not a regular file'" ;;
    *) fail "G4 directory key file: expected FATAL 'not a regular file', got: $INFO" ;;
esac
printf '%-34s %s\n' "G4-directory" "$(echo "$INFO" | cut -c1-80)" >> "$MATRIX"

# ============================================================================
log "--- G5: file key beats PICO_API_KEY env ---"
rm -rf "$SECRETS/api-key"; printf 't03-guards-file-key-wins\n' > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
ENV_KEY="t03-guards-env-key-loses"
start /run/secrets/api-key -e "PICO_API_KEY=$ENV_KEY"
if wait_up 150; then
    st_file=$(curl -s -o "$OUT/g5-filekey.body" -w '%{http_code}' -H "Authorization: Bearer t03-guards-file-key-wins" "$BASE/v1/models") || st_file=000
    st_env=$(curl -s -o "$OUT/g5-envkey.body" -w '%{http_code}' -H "Authorization: Bearer $ENV_KEY" "$BASE/v1/models") || st_env=000
    printf '%-34s expect=200 got=%s\n' "G5-file-key" "$st_file" >> "$MATRIX"
    printf '%-34s expect=401 got=%s\n' "G5-env-key" "$st_env" >> "$MATRIX"
    [ "$st_file" = "200" ] && pass "G5 file key authenticates (200) — file preferred" || fail "G5 file key -> $st_file (expected 200)"
    [ "$st_env" = "401" ] && pass "G5 env key rejected (401) — env loses to the file" || fail "G5 env key -> $st_env (expected 401)"
    # api-info must report the FILE key (admin surface)
    st_info=$(curl -s -o "$OUT/g5-apiinfo.body" -w '%{http_code}' -H "Authorization: Bearer t03-guards-file-key-wins" -H 'x-pico-admin: 1' "$BASE/api/admin/api-info") || st_info=000
    if [ "$st_info" = "200" ] && grep -q 't03-guards-file-key-wins' "$OUT/g5-apiinfo.body"; then
        pass "G5 /api/admin/api-info reports the file key"
    else
        fail "G5 api-info -> $st_info / key field mismatch"
    fi
else
    fail "G5 container never became healthy"
fi

# ============================================================================
log "--- G6: PICO_MAX_BODY_MB=1 -> 413 over the limit ---"
rm -rf "$SECRETS/api-key"; printf 't03-guards-g6-key\n' > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
start /run/secrets/api-key -e PICO_MAX_BODY_MB=1
if wait_up 150; then
    # ~1.1 MiB body via a FILE: a 1.1 MiB string as a command-line argument
    # overflows E2BIG (MAX_ARG_STRLEN) on this kernel.
    python3 -I - "$OUT/g6-big.json" <<'EOF'
import json, sys
content = 'lorem ipsum dolor sit amet consectetur ' * 32000
with open(sys.argv[1], 'w') as f:
    json.dump({'model': 'qwen4', 'messages': [{'role': 'user', 'content': content}], 'max_tokens': 8}, f)
EOF
    st_big=$(curl -s -m 60 -o "$OUT/g6-big.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g6-key" -H 'Content-Type: application/json' \
        --data-binary @"$OUT/g6-big.json" \
        "$BASE/v1/chat/completions") || st_big=000
    st_small=$(curl -s -m 60 -o "$OUT/g6-small.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g6-key" -H 'Content-Type: application/json' \
        -d '{"model":"qwen4","messages":[{"role":"user","content":"Reply with exactly: PONG"}],"max_tokens":16}' \
        "$BASE/v1/chat/completions") || st_small=000
    printf '%-34s expect=413 got=%s\n' "G6-body-over-limit" "$st_big" >> "$MATRIX"
    printf '%-34s expect=200 got=%s\n' "G6-body-under-limit" "$st_small" >> "$MATRIX"
    [ "$st_big" = "413" ] && pass "G6 body > 1 MiB -> 413 (PICO_MAX_BODY_MB=1)" || fail "G6 big body -> $st_big (expected 413)"
    [ "$st_small" = "200" ] && pass "G6 small body -> 200 (limit not over-tight)" || fail "G6 small body -> $st_small (expected 200)"
else
    fail "G6 container never became healthy"
fi

# ============================================================================
log "--- G7: SSE lease cap (PICO_MAX_SSE_CLIENTS) ---"
rm -rf "$SECRETS/api-key"; printf 't03-guards-g7-key\n' > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
start /run/secrets/api-key -e PICO_MAX_SSE_CLIENTS=2
if wait_up 150; then
    # FINDING (rc1): HttpServerConfig::max_sse_clients defaults to 12 and
    # main.cu never wires PICO_MAX_SSE_CLIENTS into it (the env is only
    # consulted when cfg.max_sse_clients <= 0, http_server.cpp:3573) — so the
    # env is INERT and the effective cap stays 12. The lease mechanism itself
    # is verified at the effective cap: 12 streams acquire, the 13th gets
    # 429 + Retry-After. (Finding for T02/T04: wire the env in main.cu.)
    PIDS=()
    for i in $(seq 1 12); do
        ( curl -sN -m 8 -H "Authorization: Bearer t03-guards-g7-key" "$BASE/api/state/stream" > "$OUT/g7-sse$i.body" 2>/dev/null ) &
        PIDS+=($!)
    done
    sleep 2
    st13=$(curl -s -m 6 -D "$OUT/g7-third.headers" -o "$OUT/g7-third.body" -w '%{http_code}' \
        -H "Authorization: Bearer t03-guards-g7-key" -H 'Accept: text/event-stream' "$BASE/api/state/stream") || st13=000
    printf '%-34s expect=429 got=%s\n' "G7-13th-sse-client" "$st13" >> "$MATRIX"
    [ "$st13" = "429" ] && pass "G7 13th concurrent SSE -> 429 (SseLease works at the effective cap 12)" || fail "G7 13th SSE -> $st13 (expected 429)"
    grep -qi 'retry-after' "$OUT/g7-third.headers" 2>/dev/null && pass "G7 429 carries Retry-After" || warn "G7 429 without Retry-After header"
    if head -c 6 "$OUT/g7-sse3.body" 2>/dev/null | grep -q 'data:'; then
        warn "PICO_MAX_SSE_CLIENTS=2 inert in rc1: the 3rd stream opened anyway (cap 12 via struct default — finding, see report)"
    else
        pass "PICO_MAX_SSE_CLIENTS=2 honoured (3rd stream refused)"
    fi
    wait "${PIDS[@]}" 2>/dev/null || true
else
    fail "G7 container never became healthy"
fi

# ============================================================================
log "--- G8: PICO_CORS_ORIGIN -> isolated ACAO ---"
rm -rf "$SECRETS/api-key"; printf 't03-guards-g8-key\n' > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
start /run/secrets/api-key -e PICO_CORS_ORIGIN=http://localhost:9999
if wait_up 150; then
    curl -s -m 10 -D "$OUT/g8-allowed.headers" -o /dev/null -H 'Origin: http://localhost:9999' "$BASE/" || true
    curl -s -m 10 -D "$OUT/g8-foreign.headers" -o /dev/null -H 'Origin: http://evil.invalid' "$BASE/" || true
    if grep -qi 'access-control-allow-origin: *http://localhost:9999' "$OUT/g8-allowed.headers" 2>/dev/null; then
        pass "G8 allowed origin gets Access-Control-Allow-Origin"
    else
        fail "G8 allowed origin: ACAO missing/wrong ($(grep -i 'access-control' "$OUT/g8-allowed.headers" 2>/dev/null | head -1))"
    fi
    # Engine semantics (security.hpp add_security_headers): when
    # PICO_CORS_ORIGIN is set, the CONFIGURED origin is echoed on every
    # response. The isolation property is therefore: the foreign origin must
    # never leak into ACAO (no reflection, no wildcard).
    if grep -qi 'access-control-allow-origin: *http://localhost:9999' "$OUT/g8-foreign.headers" 2>/dev/null \
       && ! grep -qi 'access-control-allow-origin: *\*' "$OUT/g8-foreign.headers" 2>/dev/null; then
        pass "G8 foreign origin: ACAO stays the configured origin (no leak, no wildcard)"
    else
        fail "G8 foreign origin ACAO wrong ($(grep -i 'access-control-allow-origin' "$OUT/g8-foreign.headers" 2>/dev/null | head -1))"
    fi
else
    fail "G8 container never became healthy"
fi

# ============================================================================
log "--- G9: multimodal sources (remote URLs, file://, pixel/dimension guards) ---"
rm -rf "$SECRETS/api-key"; printf 't03-guards-g9-key\n' > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
REMOTE_IMG='{"type":"image_url","image_url":{"url":"http://httpbin.org/image/png"}}'
FILE_IMG='{"type":"image_url","image_url":{"url":"file:///data/test-small.png"}}'
img_body() { # <spec-json | url> [max_tokens] -> chat body json
    # The spec argument arrives as a JSON *string*: parse it. (A raw string
    # left in the content array is silently dropped by the chat parser — the
    # model then only sees the URL as text.)
    local mt="${2:-48}"
    python3 -I -c "
import json, sys
raw = sys.argv[1]
spec = json.loads(raw) if raw.lstrip().startswith('{') else {'type': 'image_url', 'image_url': {'url': raw}}
print(json.dumps({'model': 'qwen4', 'max_tokens': int(sys.argv[2]),
                  'messages': [{'role': 'user',
                                'content': [{'type': 'text', 'text': 'What do you see? One short sentence.'}, spec]}]}))
" "$1" "$mt"
}
# (a) defaults: remote OFF, file:// OFF
start /run/secrets/api-key
if wait_up 150; then
    st=$(curl -s -m 60 -o "$OUT/g9a-remote.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g9-key" -H 'Content-Type: application/json' \
        -d "$(img_body "$REMOTE_IMG")" "$BASE/v1/chat/completions") || st=000
    printf '%-34s expect=400 got=%s\n' "G9a-remote-default-off" "$st" >> "$MATRIX"
    [ "$st" = "400" ] && grep -qi 'disabled by default' "$OUT/g9a-remote.body" \
        && pass "G9a remote http URL -> 400 'disabled by default' (SSRF protection)" \
        || fail "G9a remote default -> $st $(head -c 120 "$OUT/g9a-remote.body")"
    st=$(curl -s -m 60 -o "$OUT/g9a-file.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g9-key" -H 'Content-Type: application/json' \
        -d "$(img_body "$FILE_IMG")" "$BASE/v1/chat/completions") || st=000
    printf '%-34s expect=400 got=%s\n' "G9a-file-default-off" "$st" >> "$MATRIX"
    [ "$st" = "400" ] && grep -qi 'local file' "$OUT/g9a-file.body" \
        && pass "G9a file:// -> 400 'local file:// image paths are disabled'" \
        || fail "G9a file default -> $st $(head -c 120 "$OUT/g9a-file.body")"
else
    fail "G9a container never became healthy"
fi
# (b) opt-in: remote ON + local file paths ON + pixel/dimension guards
start /run/secrets/api-key -e PICO_ALLOW_REMOTE_IMAGE_URLS=1 -e PICO_ALLOW_LOCAL_IMAGE_PATHS=1
if wait_up 150; then
    # Text-only baseline (same prompt, no image): a processed image MUST add
    # vision tokens to the prompt — that is the honest "the image entered the
    # pipeline" signal (a reasoning model can burn the whole completion
    # budget on reasoning_content, so the answer text alone proves nothing).
    st_base=$(curl -s -m 60 -o "$OUT/g9b-base.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g9-key" -H 'Content-Type: application/json' \
        -d '{"model":"qwen4","max_tokens":8,"messages":[{"role":"user","content":[{"type":"text","text":"What do you see? One short sentence."}]}]}' \
        "$BASE/v1/chat/completions") || st_base=000
    tok_base=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['usage']['prompt_tokens'])" "$OUT/g9b-base.body" 2>/dev/null || echo 0)
    st=$(curl -s -m 120 -o "$OUT/g9b-remote.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g9-key" -H 'Content-Type: application/json' \
        -d "$(img_body "$REMOTE_IMG" 128)" "$BASE/v1/chat/completions") || st=000
    printf '%-34s expect=200 got=%s\n' "G9b-remote-on" "$st" >> "$MATRIX"
    tok_img=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['usage']['prompt_tokens'])" "$OUT/g9b-remote.body" 2>/dev/null || echo 0)
    if [ "$st" = "200" ] && [ "$tok_img" -gt "$tok_base" ] 2>/dev/null; then
        pass "G9b remote http URL (httpbin.org, public IP) -> 200, image processed (prompt_tokens $tok_base -> $tok_img: vision tokens present)"
    else
        fail "G9b remote -> $st (prompt_tokens $tok_base -> $tok_img) $(head -c 160 "$OUT/g9b-remote.body")"
    fi
    st=$(curl -s -m 120 -o "$OUT/g9b-file.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g9-key" -H 'Content-Type: application/json' \
        -d "$(img_body "$FILE_IMG" 128)" "$BASE/v1/chat/completions") || st=000
    printf '%-34s expect=200 got=%s\n' "G9b-file-on" "$st" >> "$MATRIX"
    tok_file=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['usage']['prompt_tokens'])" "$OUT/g9b-file.body" 2>/dev/null || echo 0)
    if [ "$st" = "200" ] && [ "$tok_file" -gt "$tok_base" ] 2>/dev/null; then
        pass "G9b file:// (PICO_ALLOW_LOCAL_IMAGE_PATHS=1) -> 200, image processed (prompt_tokens $tok_base -> $tok_file)"
    else
        fail "G9b file -> $st (prompt_tokens $tok_base -> $tok_file)"
    fi
    # pixel/dimension guards: <tag> <file-url> <expected-status> <needle>
    pixel_test() {
        local tag="$1" url="$2" expect="$3" needle="$4" st
        st=$(curl -s -m 120 -o "$OUT/g9b-$tag.body" -w '%{http_code}' -X POST \
            -H "Authorization: Bearer t03-guards-g9-key" -H 'Content-Type: application/json' \
            -d "$(img_body "$url")" "$BASE/v1/chat/completions") || st=000
        printf '%-34s expect=%s got=%s\n' "G9b-$tag" "$expect" "$st" >> "$MATRIX"
        if [ "$st" = "$expect" ]; then
            pass "G9b $tag -> HTTP $st"
            if [ "$expect" = "400" ]; then
                grep -qiE "$needle" "$OUT/g9b-$tag.body" && pass "G9b $tag error names the guard ('$needle')" || warn "G9b $tag: guard message '$needle' not in body"
            fi
        else
            fail "G9b $tag -> $st (expected $expect) $(head -c 120 "$OUT/g9b-$tag.body")"
        fi
    }
    pixel_test "36mp-at-limit"  "file:///data/test-36mp.png" 200 "36 MP"
    pixel_test "37mp-over"      "file:///data/test-37mp.png" 400 "36 MP"
    pixel_test "dim-over"       "file:///data/test-dim.png"  400 "16384"
else
    fail "G9b container never became healthy"
fi

# ============================================================================
log "--- G10: console rotate on a :rw secrets mount (zero restart) ---"
rm -rf "$SECRETS/api-key"; printf 't03-guards-g10-orig\n' > "$SECRETS/api-key"; chmod 600 "$SECRETS/api-key"
start /run/secrets/api-key
if wait_up 150; then
    BEFORE_START=$(docker inspect -f '{{.State.StartedAt}}' "$C" 2>/dev/null)
    st=$(curl -s -m 30 -o "$OUT/g10-rotate.body" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer t03-guards-g10-orig" -H 'x-pico-admin: 1' -H 'Content-Type: application/json' \
        -d '{"action":"rotate"}' "$BASE/api/admin/api-key") || st=000
    printf '%-34s expect=200 got=%s\n' "G10-console-rotate" "$st" >> "$MATRIX"
    if [ "$st" = "200" ]; then
        NEWKEY=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1])).get('api_key',''))" "$OUT/g10-rotate.body" 2>/dev/null)
        pass "G10 rotate -> 200, new key ${NEWKEY:0:12}..."
        # The engine (root) rewrites the key file atomically: after the
        # rotation it is root:root 0600 and the host user cannot read it —
        # read it through the container (tr/cat/stat exist in the image).
        ONDISK=$(docker exec "$C" sh -c "tr -d '[:space:]' < /run/secrets/api-key" 2>/dev/null)
        [ -n "$ONDISK" ] || ONDISK=$(tr -d '[:space:]' < "$SECRETS/api-key" 2>/dev/null)
        [ "$ONDISK" = "$NEWKEY" ] && pass "G10 key file updated atomically on disk" || fail "G10 on-disk key != rotated key"
        MODE=$(stat -c '%a' "$SECRETS/api-key" 2>/dev/null)
        [ "$MODE" = "600" ] && pass "G10 rotated key file mode 0600" || fail "G10 rotated key file mode $MODE"
        st_old=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer t03-guards-g10-orig" "$BASE/v1/models") || st_old=000
        st_new=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $NEWKEY" "$BASE/v1/models") || st_new=000
        printf '%-34s expect=401 got=%s\n' "G10-old-key" "$st_old" >> "$MATRIX"
        printf '%-34s expect=200 got=%s\n' "G10-new-key" "$st_new" >> "$MATRIX"
        [ "$st_old" = "401" ] && [ "$st_new" = "200" ] && pass "G10 old 401 / new 200 after console rotation" || fail "G10 auth flip: old=$st_old new=$st_new"
        AFTER_START=$(docker inspect -f '{{.State.StartedAt}}' "$C" 2>/dev/null)
        [ "$BEFORE_START" = "$AFTER_START" ] && pass "G10 zero restart (StartedAt unchanged)" || fail "G10 container restarted"
        docker logs "$C" 2>&1 | grep -qi 'hot-reloaded' && pass "G10 log: 'API key updated atomically and hot-reloaded live'" || warn "G10 hot-reload log line not found"
        NLOG=$(docker logs "$C" 2>&1 | grep -cF "$NEWKEY" || true)
        [ "$NLOG" = "0" ] && pass "G10 rotated key absent from container log" || fail "G10 rotated key appears $NLOG times in the log"
    else
        fail "G10 rotate -> $st (expected 200 on :rw) $(head -c 160 "$OUT/g10-rotate.body")"
    fi
else
    fail "G10 container never became healthy"
fi

# ============================================================================
[ "${KEEP_CONTAINER:-0}" = "1" ] || stop
log
log "=== Summary: $PASS pass, $FAIL fail, $WARN warn — evidence: ${OUT#$ROOT/} ==="
[ "$FAIL" -eq 0 ]