#!/usr/bin/env bash
# Validation: production profile (U-fp8 + LoRA uncensored, 8 slots x 256K, vision).
# Evidence -> benchmarks/results/config-production-20261221/
# Runs the full window: up (mutex stops qwen4) -> checks -> probes -> teardown
# (make vllm-restore: pico stopped, qwen4 back up).
set -uo pipefail
cd /home/odino/git/pico-qwen4
OUT=benchmarks/results/config-production-20261221
rm -rf "$OUT"; mkdir -p "$OUT"
BASE=http://127.0.0.1:8030
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

echo "[$(ts)] STEP 0: pre-state"
{
  echo "== pre-state $(ts)"
  docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true
  echo
  ./scripts/gpu-mutex.sh status 2>&1 | head -8
  echo
  grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/00-pre.txt" 2>&1

echo "[$(ts)] STEP 1: make up PROFILE=production"
{
  echo "== make up PROFILE=production $(ts)"
  make up PROFILE=production 2>&1
  echo "make up rc=$? $(ts)"
} > "$OUT/01-up.log" 2>&1

health_ok=0
for i in $(seq 1 84); do   # up to 7 min
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE/health" 2>/dev/null || true)
  if [ "$code" = "200" ]; then health_ok=1; break; fi
  sleep 5
done
echo "[$(ts)] health_ok=$health_ok after loop ($i cycles)" | tee -a "$OUT/01-up.log"

echo "[$(ts)] STEP 2: boot snapshot"
{
  echo "== docker logs pico-qwen4 (head 30) $(ts)"
  docker logs pico-qwen4 2>&1 | head -30
  echo
  echo "== container state"
  docker inspect pico-qwen4 --format 'status={{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} started={{.State.StartedAt}}' 2>/dev/null || true
  echo
  echo "== docker stats (no-stream)"
  docker stats --no-stream pico-qwen4 2>/dev/null || true
  echo
  echo "== host mem"
  grep -E 'MemTotal|MemAvailable' /proc/meminfo
} > "$OUT/02-boot.txt" 2>&1

if [ "$health_ok" != "1" ]; then
  echo "[$(ts)] HEALTH FAILED — skipping probes, going to teardown"
  {
    echo "== /health probe (failed) $(ts)"
    curl -s -o /dev/null -w 'http_code=%{http_code}\n' --max-time 5 "$BASE/health" || true
    echo; docker logs pico-qwen4 2>&1 | tail -30
  } > "$OUT/03-health-FAILED.txt" 2>&1
else
  echo "[$(ts)] STEP 3: health / models / metrics"
  {
    echo "== /health $(ts)"
    curl -s --max-time 10 "$BASE/health"; echo
    echo; echo "== /v1/models $(ts)"
    curl -s --max-time 10 "$BASE/v1/models"; echo
    echo; echo "== /metrics context/KV lines $(ts)"
    curl -s --max-time 15 "$BASE/metrics" | grep -E 'max_context|kv_cache_size_tokens|max_slots' | head -8
  } > "$OUT/03-health.txt" 2>&1

  echo "[$(ts)] STEP 4: vision suite (host)"
  ./scripts/test-multimodal.sh >> "$OUT/04-vision-suite.log" 2>&1
  vrc=$?
  echo "vision suite rc=$vrc $(ts)" >> "$OUT/04-vision-suite.log"
  VDIR=$(ls -dt benchmarks/results/vision-test-* 2>/dev/null | head -1)
  if [ -n "$VDIR" ]; then
    mkdir -p "$OUT/04-vision"
    cp "$VDIR"/vision-tests.json "$VDIR"/vision-tests.log "$OUT/04-vision/" 2>/dev/null || true
    echo "vision output copied from $VDIR" >> "$OUT/04-vision-suite.log"
  fi

  echo "[$(ts)] STEP 5: multimodal probes (frames-as-video, video_url, audio_url)"
  python3 -I - "$OUT" <<'PYEOF' > "$OUT/05-multimodal-probes.txt" 2>&1
import base64, io, json, subprocess, sys, time
OUT = sys.argv[1]
BASE = "http://127.0.0.1:8030"

def post(payload, timeout=300):
    req = json.dumps(payload).encode()
    t0 = time.time()
    p = subprocess.run(
        ["curl", "-s", "--max-time", str(timeout), "-w", "\n__HTTP__%{http_code}__t__%{time_total}",
         "-H", "Content-Type: application/json", "--data-binary", "@-",
         f"{BASE}/v1/chat/completions"],
        input=req, capture_output=True, text=True)
    wall = time.time() - t0
    body, _, trailer = p.stdout.rpartition("\n__HTTP__")
    code, _, ttotal = trailer.partition("__t__")
    return {"http": code, "time_total": ttotal, "wall": round(wall, 2), "body": body}

def png_b64(color):
    from PIL import Image
    buf = io.BytesIO()
    Image.new("RGB", (64, 64), color).save(buf, format="PNG")
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()

def show(name, r):
    print(f"--- {name} ---")
    print(f"http={r['http']} time_total={r['time_total']}s wall={r['wall']}s")
    try:
        j = json.loads(r["body"])
        if "error" in j:
            print("ERROR:", json.dumps(j["error"])[:600])
        else:
            msg = j["choices"][0]["message"]["content"]
            print("content:", (msg or "")[:400])
            print("usage:", j.get("usage"))
    except Exception as e:
        print("raw body (first 600):", r["body"][:600], "| parse err:", e)
    print()

print(f"probes start {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}")

# P1: three frames as separate image parts (the supported 'video-like' path)
r = post({"model": "qwen4-35b-a3b", "messages": [{"role": "user", "content": [
    {"type": "text", "text": "Three images follow, in order. Reply with ONLY the three color names, comma-separated, in order."},
    {"type": "image_url", "image_url": {"url": png_b64("red")}},
    {"type": "image_url", "image_url": {"url": png_b64("lime")}},
    {"type": "image_url", "image_url": {"url": png_b64("blue")}}
]}], "max_tokens": 32, "temperature": 0})
show("P1 frames-as-images (red/lime/blue)", r)

# P2: video_url part (engine inserts <|video_pad|> placeholder; no decoder)
r = post({"model": "qwen4-35b-a3b", "messages": [{"role": "user", "content": [
    {"type": "text", "text": "Describe what happens in this video, one sentence."},
    {"type": "video_url", "video_url": {"url": "data:video/mp4;base64,AAAAIGZ0eXBtc2Qx"}}
]}], "max_tokens": 64, "temperature": 0})
show("P2 video_url probe (placeholder path)", r)

# P3: audio_url part (no audio tower in checkpoint)
r = post({"model": "qwen4-35b-a3b", "messages": [{"role": "user", "content": [
    {"type": "text", "text": "What is said in this audio? One sentence."},
    {"type": "audio_url", "audio_url": {"url": "data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEARKwAAIhUAQABAAgAZGF0YQAAAAA="}}
]}], "max_tokens": 64, "temperature": 0})
show("P3 audio_url probe (no audio tower)", r)
print(f"probes end {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}")
PYEOF

  echo "[$(ts)] STEP 6: long-context needle tests (128K + 255K)"
  for LC in longctx_131072 longctx_255000_seed7_p25; do
    echo "--- $LC $(ts)" >> "$OUT/06-longctx.txt"
    python3 -I - "$LC" <<'PYEOF' > /tmp/lc-req.json
import json, sys
name = sys.argv[1]
w = json.load(open(f"benchmarks/workloads/{name}.json"))
req = {"model": "qwen4-35b-a3b",
       "messages": [{"role": "user", "content": w["prompt"]}],
       "max_tokens": w.get("params", {}).get("max_tokens", 64),
       "temperature": w.get("params", {}).get("temperature", 0.0)}
if "seed" in w.get("params", {}):
    req["seed"] = w["params"]["seed"]
json.dump(req, sys.stdout)
PYEOF
    sz=$(stat -c%s /tmp/lc-req.json)
    echo "request bytes: $sz" >> "$OUT/06-longctx.txt"
    curl -s --max-time 1200 -w '\n__HTTP__%{http_code}__t__%{time_total}\n' \
      -H 'Content-Type: application/json' --data-binary @/tmp/lc-req.json \
      "$BASE/v1/chat/completions" > /tmp/lc-resp.txt 2>>"$OUT/06-longctx.txt"
    python3 -I - "$LC" <<'PYEOF' >> "$OUT/06-longctx.txt" 2>&1
import json, sys, re
name = sys.argv[1]
raw = open("/tmp/lc-resp.txt").read()
body, _, trailer = raw.rpartition("\n__HTTP__")
code, _, ttotal = trailer.partition("__t__")
print(f"HTTP {code}  time_total {ttotal}s")
try:
    j = json.loads(body)
    if "error" in j:
        print("ERROR:", json.dumps(j["error"])[:800])
    else:
        u = j.get("usage", {})
        print("usage:", json.dumps(u))
        msg = j["choices"][0]["message"]["content"] or ""
        print("answer:", msg[:300])
        w = json.load(open(f"benchmarks/workloads/{name}.json"))
        crit = (w.get("eval") or {}).get("criteria", "")
        m = re.search(r"esatto:\s*(.+)", crit)
        needle = m.group(1).strip().rstrip(".") if m else ""
        if needle:
            tok = needle.split()[-1]
            print(f"needle expected: {needle!r}")
            print(f"needle FULL in answer: {needle in msg} | needle TOKEN ({tok!r}) in answer: {tok in msg}")
except Exception as e:
    print("parse error:", e, "| body head:", body[:400])
PYEOF
    echo "--- $LC done $(ts)" >> "$OUT/06-longctx.txt"
  done
fi

echo "[$(ts)] STEP 7: teardown — make vllm-restore (pico stopped, qwen4 up)"
{
  echo "== make vllm-restore $(ts)"
  make vllm-restore 2>&1
  echo "restore rc=$? $(ts)"
} > "$OUT/07-restore.log" 2>&1

echo "[$(ts)] STEP 8: post-state (wait qwen4 healthy, up to 4 min)"
q4=000
for i in $(seq 1 48); do
  q4=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:8000/health 2>/dev/null || echo 000)
  [ "$q4" = "200" ] && break
  sleep 5
done
{
  echo "== post-state $(ts)"
  docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true
  echo
  ./scripts/gpu-mutex.sh status 2>&1 | head -6
  echo
  echo "qwen4 health: $q4 (after $i cycles)"
  echo "marker: $(ls .gpu-mutex/ 2>/dev/null || echo none)"
} > "$OUT/08-post.txt" 2>&1

echo "[$(ts)] VALIDATION WINDOW COMPLETE"