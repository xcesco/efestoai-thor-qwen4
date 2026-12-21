#!/usr/bin/env bash
set -uo pipefail
cd /home/odino/git/pico-qwen4
OUT=benchmarks/results/config-production-20261221
BASE=http://127.0.0.1:8030
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
make up PROFILE=production > "$OUT/05c-up.log" 2>&1
for i in $(seq 1 84); do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE/health" 2>/dev/null || true)
  [ "$code" = "200" ] && break
  sleep 5
done
echo "[$(ts)] health=$code after $i cycles" | tee -a "$OUT/05c-up.log"
python3 -I - "$OUT" <<'PYEOF' > "$OUT/05-multimodal-probes2.txt" 2>&1
import base64, io, json, subprocess, sys, time
BASE = "http://127.0.0.1:8030"
def post(payload, timeout=600):
    req = json.dumps(payload).encode()
    p = subprocess.run(["curl","-s","--max-time",str(timeout),"-w","\n__HTTP__%{http_code}__t__%{time_total}",
        "-H","Content-Type: application/json","--data-binary","@-", f"{BASE}/v1/chat/completions"],
        input=req, capture_output=True)
    out = p.stdout.decode(errors="replace")
    body,_,trailer = out.rpartition("\n__HTTP__"); code,_,ttotal = trailer.partition("__t__")
    return {"http":code,"time_total":ttotal,"body":body}
def png_b64(color):
    from PIL import Image
    buf = io.BytesIO(); Image.new("RGB",(64,64),color).save(buf,format="PNG")
    return "data:image/png;base64,"+base64.b64encode(buf.getvalue()).decode()
def show(name,r):
    print(f"--- {name} ---")
    print(f"http={r['http']} time_total={r['time_total']}s")
    try:
        j=json.loads(r["body"])
        if "error" in j: print("ERROR:",json.dumps(j["error"])[:600])
        else:
            m=j["choices"][0]["message"]
            print("content:",(m.get("content") or "")[:500])
            print("usage:",j.get("usage"))
    except Exception as e: print("raw:",r["body"][:600],"|",e)
    print()
print(f"probes run2 (max_tokens=512) start {time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime())}")
r=post({"model":"qwen4-35b-a3b","messages":[{"role":"user","content":[
 {"type":"text","text":"Three images follow, in order. Reply with ONLY the three color names, comma-separated, in order."},
 {"type":"image_url","image_url":{"url":png_b64("red")}},
 {"type":"image_url","image_url":{"url":png_b64("lime")}},
 {"type":"image_url","image_url":{"url":png_b64("blue")}}]}],"max_tokens":512,"temperature":0})
show("P1b frames-as-images (red/lime/blue), max_tokens=512", r)
r=post({"model":"qwen4-35b-a3b","messages":[{"role":"user","content":[
 {"type":"text","text":"Describe what happens in this video, one sentence."},
 {"type":"video_url","video_url":{"url":"data:video/mp4;base64,AAAAIGZ0eXBtc2Qx"}}]}],"max_tokens":512,"temperature":0})
show("P2b video_url probe, max_tokens=512", r)
r=post({"model":"qwen4-35b-a3b","messages":[{"role":"user","content":[
 {"type":"text","text":"What is said in this audio? One sentence."},
 {"type":"audio_url","audio_url":{"url":"data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEARKwAAIhUAQABAAgAZGF0YQAAAAA="}}]}],"max_tokens":512,"temperature":0})
show("P3b audio_url probe, max_tokens=512", r)
print(f"probes run2 end {time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime())}")
PYEOF
make vllm-restore > "$OUT/05c-restore.log" 2>&1
sleep 10
{ echo "== post state $(ts)"; docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico|mutex' || true; } > "$OUT/05c-post.txt" 2>&1
echo "[$(ts)] RUN2 COMPLETE"
