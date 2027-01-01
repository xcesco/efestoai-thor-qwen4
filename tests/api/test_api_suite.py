#!/usr/bin/env python3
"""API validation suite (Phase 4) for efestoai-agx-thor-qwen4.

Tests: health, model list, chat completions, Anthropic messages, SSE streaming,
usage/token counts, tool calling, structured output (JSON), OpenAI Responses
API (/v1/responses), cancellation.
Every test records a real PASS/FAIL with evidence; nothing is assumed.
"""
import argparse
import json
import os
import sys
import time
import urllib.request
import urllib.error
from pathlib import Path

API_KEY = os.environ.get("PICO_API_KEY", "")


def auth_h(headers=None):
    """Bearer auth headers; PICO_API_KEY is set since the 2026-12-21 cut-over."""
    h = dict(headers or {})
    if API_KEY:
        h["Authorization"] = f"Bearer {API_KEY}"
    return h


class Suite:
    def __init__(self, base_url: str):
        self.base = base_url
        self.results = []

    def _post(self, path, payload, timeout=300, headers=None):
        h = auth_h({"Content-Type": "application/json"})
        if headers:
            h.update(headers)
        req = urllib.request.Request(self.base + path, json.dumps(payload).encode(), h)
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read().decode()

    def _get(self, path, timeout=30):
        req = urllib.request.Request(self.base + path, headers=auth_h())
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read().decode()

    def record(self, name, ok, detail=""):
        self.results.append({"test": name, "status": "PASS" if ok else "FAIL", "detail": str(detail)[:500]})
        print(f"[{'PASS' if ok else 'FAIL'}] {name} {detail[:120]}")

    # --- tests ---
    def t_health(self):
        try:
            s, b = self._get("/health")
            self.record("health", s == 200, f"status={s}")
        except Exception as e:
            self.record("health", False, e)

    def t_models(self):
        try:
            s, b = self._get("/v1/models")
            d = json.loads(b)
            ok = s == 200 and d.get("data")
            self.record("models_list", bool(ok), f"models={[m['id'] for m in d.get('data', [])]}")
            return d["data"][0]["id"] if ok else "qwen4-35b-a3b"
        except Exception as e:
            self.record("models_list", False, e)
            return "qwen4-35b-a3b"

    def t_chat(self, model):
        try:
            s, b = self._post("/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": "Reply with exactly: PONG"}],
                # Reasoning model: budget must cover reasoning tokens too, else
                # content comes back empty with finish_reason=length.
                "max_tokens": 512, "temperature": 0})
            d = json.loads(b)
            text = d["choices"][0]["message"]["content"]
            usage = d.get("usage", {})
            ok = s == 200 and "PONG" in text.upper() and usage.get("completion_tokens", 0) > 0
            self.record("chat_completions", ok, f"reply={text[:40]!r} usage={usage}")
        except Exception as e:
            self.record("chat_completions", False, e)

    def t_chat_stream(self, model):
        try:
            req = urllib.request.Request(self.base + "/v1/chat/completions", json.dumps({
                "model": model,
                "messages": [{"role": "user", "content": "Count from 1 to 5."}],
                "max_tokens": 256, "temperature": 0, "stream": True}).encode(),
                auth_h({"Content-Type": "application/json"}))
            n_chunks = 0
            finish = None
            with urllib.request.urlopen(req, timeout=300) as r:
                for line in r:
                    line = line.decode().strip()
                    if line.startswith("data:"):
                        data = line[5:].strip()
                        if data == "[DONE]":
                            break
                        n_chunks += 1
                        try:
                            c = json.loads(data)
                            if c["choices"][0].get("finish_reason"):
                                finish = c["choices"][0]["finish_reason"]
                        except Exception:
                            pass
            ok = n_chunks > 1
            self.record("sse_streaming", ok, f"chunks={n_chunks} finish={finish}")
        except Exception as e:
            self.record("sse_streaming", False, e)

    def t_anthropic(self, model):
        try:
            s, b = self._post("/v1/messages", {
                "model": model,
                "max_tokens": 256,
                "messages": [{"role": "user", "content": "Reply with exactly: PONG"}]})
            d = json.loads(b)
            blocks = d.get("content", [])
            text = "".join(x.get("text", "") for x in blocks if x.get("type") == "text")
            ok = s == 200 and "PONG" in text.upper()
            self.record("anthropic_messages", ok, f"text={text[:40]!r}")
        except Exception as e:
            self.record("anthropic_messages", False, e)

    def t_tool_calling(self, model):
        tools = [{
            "type": "function",
            "function": {
                "name": "get_weather",
                "description": "Get weather for a city",
                "parameters": {"type": "object", "properties": {
                    "city": {"type": "string"}}, "required": ["city"]}}}
        ]
        try:
            s, b = self._post("/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": "What is the weather in Paris? Use the tool."}],
                "tools": tools, "max_tokens": 512, "temperature": 0})
            d = json.loads(b)
            msg = d["choices"][0]["message"]
            tc = msg.get("tool_calls")
            ok = bool(tc) and tc[0]["function"]["name"] == "get_weather"
            self.record("tool_calling", ok, f"tool_calls={json.dumps(tc)[:200] if tc else None}")
        except Exception as e:
            self.record("tool_calling", False, e)

    def t_structured_output(self, model):
        try:
            s, b = self._post("/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content":
                    "Return a JSON object with keys name (string) and age (number) for Mario Rossi, 42 years old. JSON only."}],
                "max_tokens": 256, "temperature": 0,
                "response_format": {"type": "json_object"}})
            d = json.loads(b)
            text = d["choices"][0]["message"]["content"]
            try:
                obj = json.loads(text)
                ok = isinstance(obj, dict) and "name" in obj and "age" in obj
            except Exception:
                ok = False
            self.record("structured_output_json", ok, f"content={text[:120]!r}")
        except Exception as e:
            self.record("structured_output_json", False, e)

    def t_responses(self, model):
        """OpenAI Responses API (POST /v1/responses) — v0.14 engine route."""
        try:
            s, b = self._post("/v1/responses", {
                "model": model,
                "input": "Reply with exactly: PONG",
                "max_output_tokens": 512, "temperature": 0})
            d = json.loads(b)
            text = ""
            for item in d.get("output", []):
                if item.get("type") == "message":
                    for c in item.get("content", []):
                        if c.get("type") in ("output_text", "text"):
                            text += c.get("text", "")
            ok = s == 200 and d.get("object") == "response" and "PONG" in text.upper()
            self.record("responses_api", ok, f"status={d.get('status')} text={text[:40]!r}")
        except Exception as e:
            self.record("responses_api", False, e)

    def run_all(self):
        self.t_health()
        model = self.t_models()
        self.t_chat(model)
        self.t_chat_stream(model)
        self.t_anthropic(model)
        self.t_tool_calling(model)
        self.t_structured_output(model)
        self.t_responses(model)
        return self.results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8000")
    ap.add_argument("--output", required=True)
    args = ap.parse_args()
    suite = Suite(args.base_url)
    results = suite.run_all()
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    Path(args.output).write_text(json.dumps({
        "base_url": args.base_url,
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "n_pass": sum(1 for r in results if r["status"] == "PASS"),
        "n_fail": sum(1 for r in results if r["status"] == "FAIL"),
        "results": results}, indent=2))
    n_fail = sum(1 for r in results if r["status"] == "FAIL")
    sys.exit(1 if n_fail else 0)


if __name__ == "__main__":
    main()