#!/usr/bin/env python3
"""T02 validations of the frozen client assumptions against the official
vLLM server (stream_options.include_usage, ignore_eos, seed, usage chunk
shape, prefix-cache cached_tokens, reasoning exposure)."""
import json, os, sys, time, urllib.request

BASE = "http://127.0.0.1:8000"
KEY = os.environ["PICO_API_KEY"]

def post(path, payload, timeout=300):
    req = urllib.request.Request(BASE + path, json.dumps(payload).encode(),
        {"Content-Type": "application/json", "Authorization": f"Bearer {KEY}"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())

def stream(path, payload):
    payload = dict(payload, stream=True, stream_options={"include_usage": True})
    req = urllib.request.Request(BASE + path, json.dumps(payload).encode(),
        {"Content-Type": "application/json", "Authorization": f"Bearer {KEY}"})
    chunks, usage, finish, text_parts, reasoning_parts = [], None, None, [], []
    t0 = time.perf_counter(); ttft = None
    with urllib.request.urlopen(req, timeout=300) as r:
        for raw in r:
            line = raw.decode().strip()
            if not line.startswith("data:"): continue
            data = line[5:].strip()
            if data == "[DONE]": break
            c = json.loads(data); chunks.append(c)
            ch = (c.get("choices") or [{}])[0]
            d = ch.get("delta") or {}
            if isinstance(d.get("content"), str) and d["content"]:
                text_parts.append(d["content"])
                if ttft is None: ttft = time.perf_counter() - t0
            if isinstance(d.get("reasoning_content"), str) and d["reasoning_content"]:
                reasoning_parts.append(d["reasoning_content"])
                if ttft is None: ttft = time.perf_counter() - t0
            if ch.get("finish_reason"): finish = ch["finish_reason"]
            if c.get("usage"): usage = c["usage"]
    return {"n_chunks": len(chunks), "usage": usage, "finish": finish,
            "ttft_s": round(ttft, 4) if ttft else None,
            "text": "".join(text_parts)[:120],
            "reasoning_len": len("".join(reasoning_parts)),
            "e2e_s": round(time.perf_counter() - t0, 3)}

out = {}
# 1) stream_options.include_usage on chat + completions, usage chunk shape
out["chat_stream_usage"] = stream("/v1/chat/completions",
    {"model": "qwen4", "messages": [{"role": "user", "content": "Say PONG."}],
     "max_tokens": 32, "temperature": 0, "seed": 42})
out["completions_stream_usage"] = stream("/v1/completions",
    {"model": "qwen4", "prompt": "The capital of France is",
     "max_tokens": 16, "temperature": 0, "seed": 42})

# 2) ignore_eos on completions: output must be exactly max_tokens
out["ignore_eos"] = stream("/v1/completions",
    {"model": "qwen4", "prompt": "The capital of France is",
     "max_tokens": 32, "temperature": 0, "seed": 42, "ignore_eos": True})

# 3) seed determinism (temperature 0): two identical requests
a = stream("/v1/completions", {"model": "qwen4", "prompt": "Count 1 to 5.",
    "max_tokens": 24, "temperature": 0, "seed": 42})
b = stream("/v1/completions", {"model": "qwen4", "prompt": "Count 1 to 5.",
    "max_tokens": 24, "temperature": 0, "seed": 42})
out["seed_determinism"] = {"same_text": a["text"] == b["text"],
                          "text_a": a["text"], "text_b": b["text"]}

# 4) prefix cache characterization: same long prompt twice, cached_tokens
long_prompt = ("Document filler paragraph for prefix-cache characterization. " * 200)
r1 = stream("/v1/completions", {"model": "qwen4", "prompt": long_prompt,
    "max_tokens": 8, "temperature": 0, "seed": 42})
r2 = stream("/v1/completions", {"model": "qwen4", "prompt": long_prompt,
    "max_tokens": 8, "temperature": 0, "seed": 42})
def cached(u):
    return ((u or {}).get("prompt_tokens_details") or {}).get("cached_tokens")
out["prefix_cache"] = {"run1_cached": cached(r1["usage"]),
                       "run2_cached": cached(r2["usage"]),
                       "run1_prompt_tokens": (r1["usage"] or {}).get("prompt_tokens"),
                       "run1_usage": r1["usage"], "run2_usage": r2["usage"]}

# 5) reasoning exposure on chat (reasoning-parser qwen4)
out["chat_reasoning"] = {"reasoning_len": out["chat_stream_usage"]["reasoning_len"],
                         "usage": out["chat_stream_usage"]["usage"]}

print(json.dumps(out, indent=2))
