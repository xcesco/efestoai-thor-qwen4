#!/usr/bin/env bash
set -uo pipefail
cd /home/odino/git/pico-qwen4
OUT=benchmarks/results/config-production-20261221
BASE=http://127.0.0.1:8030
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

echo "[$(ts)] up production (rerun window)"
make up PROFILE=production > "$OUT/05b-up.log" 2>&1
for i in $(seq 1 84); do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE/health" 2>/dev/null || true)
  [ "$code" = "200" ] && break
  sleep 5
done
echo "[$(ts)] health=$code after $i cycles" | tee -a "$OUT/05b-up.log"

python3 -I - "$OUT" <<'PYEOF' > "$OUT/05-multimodal-probes.txt" 2>&1
import base64, io, json, subprocess, sys, time
OUT = sys.argv[1]
BASE = "http://127.0.0.1:8030"

def post(payload, timeout=600):
    req = json.dumps(payload).encode()
    t0 = time.time()
    p = subprocess.run(
        ["curl", "-s", "--max-time", str(timeout), "-w", "\n__HTTP__%{http_code}__t__%{time_total}",
         "-H", "Content-Type: application/json", "--data-binary", "@-",
         f"{BASE}/v1/chat/completions"],
        input=req, capture_output=True)
    wall = time.time() - t0
    out = p.stdout.decode(errors="replace")
    body, _, trailer = out.rpartition("\n__HTTP__")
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

print(f"probes rerun start {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}")

# P0: decode sanity at production config (short prompt -> tps approximation)
r = post({"model": "qwen4-35b-a3b", "messages": [{"role": "user",
    "content": "Count from 1 to 30, one number per line, nothing else."}],
    "max_tokens": 128, "temperature": 0})
show("P0 decode sanity (128 max_tokens)", r)
try:
    j = json.loads(r["body"]); ct = j["usage"]["completion_tokens"]
    print(f"P0 approx decode: {ct}/{r['time_total']}s = {ct/float(r['time_total']):.1f} tok/s (short prompt, prefill negligible)")
except Exception:
    pass
print()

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
print(f"probes rerun end {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}")
PYEOF

echo "[$(ts)] teardown"
make vllm-restore > "$OUT/05b-restore.log" 2>&1
sleep 15
{
  echo "== post-probe state $(ts)"
  docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true
  docker logs pico-qwen4 2>&1 | tail -5
} > "$OUT/05b-post.txt" 2>&1
echo "[$(ts)] RERUN COMPLETE"
