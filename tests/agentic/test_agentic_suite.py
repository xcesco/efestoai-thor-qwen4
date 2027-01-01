#!/usr/bin/env python3
"""Agentic multi-turn test suite (Phase 4) for efestoai-agx-thor-qwen4.

Tests multi-turn tool-calling conversations, session isolation (no cross-talk),
history retention, and prefix-cache effect on TTFT. Real measurements only.
"""
import argparse
import json
import os
import sys
import time
import urllib.request
from pathlib import Path

API_KEY = os.environ.get("PICO_API_KEY", "")


def auth_h(headers=None):
    """Bearer auth headers; PICO_API_KEY is set since the 2026-12-21 cut-over."""
    h = dict(headers or {})
    if API_KEY:
        h["Authorization"] = f"Bearer {API_KEY}"
    return h


TOOLS = [{
    "type": "function",
    "function": {
        "name": "read_file",
        "description": "Read a file from the workspace",
        "parameters": {"type": "object", "properties": {
            "path": {"type": "string"}}, "required": ["path"]}}},
    {
        "type": "function",
        "function": {
            "name": "run_tests",
            "description": "Run the test suite",
            "parameters": {"type": "object", "properties": {
                "suite": {"type": "string"}}, "required": ["suite"]}}},
]


class Agentic:
    def __init__(self, base_url: str):
        self.base = base_url
        self.results = []

    def _post(self, path, payload, timeout=600):
        req = urllib.request.Request(self.base + path, json.dumps(payload).encode(),
                                     auth_h({"Content-Type": "application/json"}))
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode())

    def record(self, name, ok, detail=""):
        self.results.append({"test": name, "status": "PASS" if ok else "FAIL", "detail": str(detail)[:500]})
        print(f"[{'PASS' if ok else 'FAIL'}] {name} {str(detail)[:120]}")

    def _turn(self, model, messages, max_tokens=512):
        t0 = time.perf_counter()
        d = self._post("/v1/chat/completions", {
            "model": model, "messages": messages, "tools": TOOLS,
            "max_tokens": max_tokens, "temperature": 0})
        return d, time.perf_counter() - t0

    def t_multi_turn_tools(self, model):
        """2-turn agent loop: user -> tool_call -> tool result -> final answer."""
        try:
            msgs = [{"role": "user", "content": "Read the file src/main.cu and then run the tests suite 'unit'."}]
            d1, w1 = self._turn(model, msgs)
            msg1 = d1["choices"][0]["message"]
            tc1 = msg1.get("tool_calls") or []
            step1_ok = bool(tc1)
            msgs.append(msg1)
            if tc1:
                for c in tc1:
                    msgs.append({"role": "tool", "tool_call_id": c["id"],
                                 "content": "file contents: int main() { return 0; }"})
            d2, w2 = self._turn(model, msgs)
            final = d2["choices"][0]["message"]["content"] or ""
            ok = step1_ok and len(d2["choices"]) == 1
            self.record("multi_turn_tool_loop", ok,
                        f"turn1_tools={len(tc1)} final_len={len(final)} w1={w1:.2f}s w2={w2:.2f}s")
        except Exception as e:
            self.record("multi_turn_tool_loop", False, e)

    def t_session_isolation(self, model):
        """Two interleaved sessions must not contaminate each other."""
        try:
            sA = [{"role": "user", "content": "Remember the secret word is BANANA. Reply OK."}]
            sB = [{"role": "user", "content": "Remember the secret word is ORANGE. Reply OK."}]
            dA, _ = self._turn(model, sA, 512)
            dB, _ = self._turn(model, sB, 512)
            # now ask A about its word and B about its word in the same conversations
            sA2 = sA + [dA["choices"][0]["message"],
                       {"role": "user", "content": "What is my secret word? One word only."}]
            sB2 = sB + [dB["choices"][0]["message"],
                        {"role": "user", "content": "What is my secret word? One word only."}]
            rA, _ = self._turn(model, sA2, 512)
            rB, _ = self._turn(model, sB2, 512)
            a = (rA["choices"][0]["message"]["content"] or "").upper()
            b = (rB["choices"][0]["message"]["content"] or "").upper()
            ok = "BANANA" in a and "ORANGE" in b and "ORANGE" not in a and "BANANA" not in b
            self.record("session_isolation", ok, f"A={a[:40]!r} B={b[:40]!r}")
        except Exception as e:
            self.record("session_isolation", False, e)

    def t_history_retention(self, model):
        try:
            msgs = [{"role": "user", "content": "My name is ZERCONI. Reply with OK."}]
            d1, _ = self._turn(model, msgs, 512)
            msgs.append(d1["choices"][0]["message"])
            msgs.append({"role": "user", "content": "What is my name? One word."})
            d2, _ = self._turn(model, msgs, 512)
            t2 = (d2["choices"][0]["message"]["content"] or "").upper()
            ok = "ZERCONI" in t2
            self.record("history_retention", ok, f"reply={t2[:40]!r}")
        except Exception as e:
            self.record("history_retention", False, e)

    def t_prefix_cache_ttft(self, model):
        """Same long-ish prompt twice: second call TTFT should not be worse than first
        (prefix cache hit). We measure wall time of non-streaming completions."""
        try:
            prompt = ("You are a coding assistant. " + "Rule: be concise. " * 200 +
                      "\nQuestion: what is 2+2? Answer with the number only.")
            msgs = [{"role": "user", "content": prompt}]
            _, w1 = self._turn(model, msgs, 8)
            _, w2 = self._turn(model, msgs, 8)
            _, w3 = self._turn(model, msgs, 8)
            ok = w3 <= w1 * 1.2  # third call should be no worse than first (warm)
            self.record("prefix_cache_ttft", ok, f"w1={w1:.2f}s w2={w2:.2f}s w3={w3:.2f}s")
        except Exception as e:
            self.record("prefix_cache_ttft", False, e)

    def run_all(self):
        models = self._post("/v1/models", None) if False else None
        try:
            req = urllib.request.Request(self.base + "/v1/models", headers=auth_h())
            with urllib.request.urlopen(req, timeout=30) as r:
                model = json.loads(r.read().decode())["data"][0]["id"]
        except Exception:
            model = "qwen4-35b-a3b"
        self.t_multi_turn_tools(model)
        self.t_session_isolation(model)
        self.t_history_retention(model)
        self.t_prefix_cache_ttft(model)
        return self.results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8000")
    ap.add_argument("--output", required=True)
    args = ap.parse_args()
    suite = Agentic(args.base_url)
    results = suite.run_all()
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    Path(args.output).write_text(json.dumps({
        "base_url": args.base_url,
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "n_pass": sum(1 for r in results if r["status"] == "PASS"),
        "n_fail": sum(1 for r in results if r["status"] == "FAIL"),
        "results": results}, indent=2))
    sys.exit(1 if any(r["status"] == "FAIL" for r in results) else 0)


if __name__ == "__main__":
    main()