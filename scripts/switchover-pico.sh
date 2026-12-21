#!/usr/bin/env bash
# switchover-pico.sh — replace the vLLM 'qwen4' service with Pico on port 8000.
#
# User directive 2026-12-21: Pico must take over the qwen4 slot (port 8000,
# served-model name 'qwen4', same API token) so existing clients — including
# Claude Code (ANTHROPIC_BASE_URL=http://127.0.0.1:8000/) — keep working
# unchanged. Pico natively serves the Anthropic Messages API (/v1/messages
# with tools + streaming) plus OpenAI-compatible endpoints.
#
# Port/token/alias come from the local .env (NOT committed, never echoed here).
# On any failure the script rolls back: Pico is stopped and qwen4 is restarted
# with its original 'unless-stopped' policy.
#
# Usage:  ./scripts/switchover-pico.sh            # from the repo root
# Env:    SWITCH_GRACE_SECONDS=90                 # pause before touching qwen4
#         QWEN4_RESTART_DISABLE=1                 # set 'no' as qwen4 restart policy
#         OUT_DIR=benchmarks/results/switchover-pico-20261221
set -u
cd "$(dirname "$0")/.."
REPO="$PWD"

OUT_DIR="${OUT_DIR:-benchmarks/results/switchover-pico-20261221}"
GRACE="${SWITCH_GRACE_SECONDS:-90}"
DISABLE_RESTART="${QWEN4_RESTART_DISABLE:-1}"
BASE="http://127.0.0.1:8000"
HEALTH_TIMEOUT=420

mkdir -p "$OUT_DIR"
LOG="$OUT_DIR/switch.log"
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[$(ts)] $*" | tee -a "$LOG"; }

# Load the token from .env (local file; must never be logged or committed).
PICO_API_KEY_VALUE="$(grep -s '^PICO_API_KEY=' .env | head -1 | cut -d= -f2-)"
if [ -z "$PICO_API_KEY_VALUE" ]; then
    echo "FATAL: PICO_API_KEY empty in .env — refusing to switch over" >&2
    exit 2
fi

log "=== switchover start (grace ${GRACE}s) ==="
{
  echo "== pre-state $(ts)"
  docker ps --format '{{.Names}}\t{{.Status}}\t{{.Ports}}' | head -20
  echo "qwen4 restart policy: $(docker inspect qwen4 --format '{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null)"
} >> "$LOG" 2>&1

rollback() {
    log "ROLLBACK: stopping Pico and restarting qwen4"
    docker compose --profile standard --profile uncensored --profile production down >> "$LOG" 2>&1 || true
    docker start qwen4 >> "$LOG" 2>&1 || true
    docker update --restart=unless-stopped qwen4 >> "$LOG" 2>&1 || true
    log "ROLLBACK done — qwen4 should be Up on :8000 (check: docker ps; curl $BASE/health)"
}

fail() { log "FAIL: $*"; rollback; exit 1; }

# Grace period: let the orchestrating session finish its reply first.
log "grace period ${GRACE}s before touching qwen4 ..."
sleep "$GRACE"

# 1. Stop qwen4 and prevent it from auto-starting again (container-level only).
log "stopping qwen4"
docker stop qwen4 >> "$LOG" 2>&1 || fail "docker stop qwen4 failed"
if [ "$DISABLE_RESTART" = "1" ]; then
    docker update --restart=no qwen4 >> "$LOG" 2>&1 || log "WARN: could not update restart policy"
    log "qwen4 restart policy set to 'no' (rollback restores 'unless-stopped')"
fi

# 2. Make sure no Pico profile is left over, then run the standard guard.
docker compose --profile standard --profile uncensored --profile production down >> "$LOG" 2>&1 || true
./scripts/gpu-mutex.sh ensure-pico-exclusive >> "$LOG" 2>&1 || fail "gpu-mutex ensure-pico-exclusive failed"

# 3. Bring up Pico production profile on :8000 (knobs pinned in compose).
log "starting pico (profile=production, port 8000)"
docker compose --profile production up -d >> "$LOG" 2>&1 || fail "compose up failed"

# 4. Wait for health.
log "waiting for health at $BASE/health (timeout ${HEALTH_TIMEOUT}s)"
deadline=$(( $(date +%s) + HEALTH_TIMEOUT ))
healthy=0
while [ "$(date +%s)" -lt "$deadline" ]; do
    if curl -fsS -m 5 "$BASE/health" >/dev/null 2>>"$LOG"; then healthy=1; break; fi
    sleep 5
done
[ "$healthy" = "1" ] || fail "pico not healthy after ${HEALTH_TIMEOUT}s"
log "pico healthy"

# 5. Smoke tests (token from .env; never echoed).
AUTH=(-H "Authorization: Bearer $PICO_API_KEY_VALUE")
XAUTH=(-H "x-api-key: $PICO_API_KEY_VALUE")
JSON=(-H "Content-Type: application/json")

log "smoke: /v1/models"
models=$(curl -fsS -m 10 "${AUTH[@]}" "$BASE/v1/models" 2>>"$LOG") || fail "/v1/models failed"
echo "$models" | grep -q '"qwen4"' || fail "/v1/models does not serve 'qwen4'"
log "smoke: /v1/models OK (serves 'qwen4')"

log "smoke: /v1/messages non-stream"
resp=$(curl -fsS -m 120 "${XAUTH[@]}" "${JSON[@]}" -d '{
  "model": "qwen4", "max_tokens": 16,
  "messages": [{"role": "user", "content": "Reply with exactly: PONG"}]
}' "$BASE/v1/messages" 2>>"$LOG") || fail "/v1/messages non-stream failed"
echo "$resp" | grep -qi "pong" || fail "/v1/messages: no PONG in response"
log "smoke: /v1/messages non-stream OK"

log "smoke: /v1/messages streaming"
stream=$(curl -fsS -N -m 120 "${XAUTH[@]}" "${JSON[@]}" -d '{
  "model": "qwen4", "max_tokens": 16, "stream": true,
  "messages": [{"role": "user", "content": "Say hi"}]
}' "$BASE/v1/messages" 2>>"$LOG" | head -c 4096) || fail "/v1/messages stream failed"
echo "$stream" | grep -q "message_start" || fail "/v1/messages stream: no message_start event"
log "smoke: /v1/messages streaming OK (message_start seen)"

log "smoke: /v1/messages tool_use"
toolresp=$(curl -fsS -m 120 "${XAUTH[@]}" "${JSON[@]}" -d '{
  "model": "qwen4", "max_tokens": 256,
  "tools": [{"name": "get_weather", "description": "Get weather for a city",
            "input_schema": {"type": "object",
                             "properties": {"city": {"type": "string"}},
                             "required": ["city"]}}],
  "messages": [{"role": "user", "content": "What is the weather in Paris? Use the tool."}]
}' "$BASE/v1/messages" 2>>"$LOG") || fail "/v1/messages tools failed"
echo "$toolresp" | grep -q '"tool_use"' || fail "/v1/messages tools: no tool_use block"
log "smoke: /v1/messages tool_use OK"

log "smoke: auth negative test (no key -> 401)"
code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${JSON[@]}" -d '{
  "model": "qwen4", "max_tokens": 8,
  "messages": [{"role": "user", "content": "hi"}]
}' "$BASE/v1/messages" 2>>"$LOG") || fail "negative auth test curl error"
[ "$code" = "401" ] || fail "expected 401 without key, got $code"
log "smoke: auth OK (401 without key)"

# 6. Post-state.
{
  echo "== post-state $(ts)"
  docker ps --format '{{.Names}}\t{{.Status}}\t{{.Ports}}' | head -20
  echo "qwen4 restart policy: $(docker inspect qwen4 --format '{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null)"
} >> "$LOG" 2>&1

log "=== SWITCHOVER OK: Pico production now serves 'qwen4' on :8000 ==="
log "rollback (if ever needed): docker compose --profile production down && docker start qwen4 && docker update --restart=unless-stopped qwen4"
exit 0