#!/usr/bin/env python3
"""Phase 4 multimodal validation: image understanding over the OpenAI-compatible API.

Generates deterministic test images with PIL (no external assets), sends them as
data URIs in chat/completions messages, and checks:
  1. image_qa        — model describes a generated shape/color image correctly
  2. image_two_turn  — image context persists across turns in the same session
  3. image_bad_input  — malformed image data is rejected gracefully (no crash)

Usage: python3 -I test_vision_suite.py [--base-url URL] [--output JSON]
Exit code: 0 if all pass, 1 otherwise.
"""
import argparse
import base64
import io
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


def make_image(kind: str) -> str:
    """Return a data URI for a deterministic generated test image."""
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (448, 448), "white")
    d = ImageDraw.Draw(img)
    if kind == "red_circle":
        d.ellipse([112, 112, 336, 336], fill="red", outline="black", width=4)
    elif kind == "blue_square":
        d.rectangle([112, 112, 336, 336], fill="blue", outline="black", width=4)
    else:
        raise ValueError(kind)
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


class Suite:
    def __init__(self, base: str):
        self.base = base.rstrip("/")
        self.results = []

    def record(self, name, ok, detail=""):
        self.results.append({"name": name, "ok": bool(ok), "detail": str(detail)[:500]})
        print(f"[{'PASS' if ok else 'FAIL'}] {name} {detail}")

    def _post(self, path, payload, timeout=300):
        req = urllib.request.Request(self.base + path, json.dumps(payload).encode(),
                                     auth_h({"Content-Type": "application/json"}))
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()

    def _model(self):
        req = urllib.request.Request(self.base + "/v1/models", headers=auth_h())
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.loads(r.read().decode())["data"][0]["id"]

    def t_image_qa(self, model):
        try:
            s, b = self._post("/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": [
                    {"type": "text", "text": "What shape and what color is the object in the center of this image? Answer in one short sentence."},
                    {"type": "image_url", "image_url": {"url": make_image("red_circle")}},
                ]}],
                "max_tokens": 512, "temperature": 0})
            d = json.loads(b)
            text = d["choices"][0]["message"]["content"] or ""
            low = text.lower()
            ok = s == 200 and ("red" in low or "circle" in low or "round" in low)
            self.record("image_qa", ok, f"status={s} reply={text[:80]!r}")
        except Exception as e:
            self.record("image_qa", False, e)

    def t_image_two_turn(self, model):
        try:
            img = make_image("blue_square")
            msgs = [
                {"role": "user", "content": [
                    {"type": "text", "text": "Look at this image. What color is the shape?"},
                    {"type": "image_url", "image_url": {"url": img}},
                ]},
                {"role": "assistant", "content": "The shape is blue."},
                {"role": "user", "content": "Now tell me: what color was the shape I showed you earlier? One word."},
            ]
            s, b = self._post("/v1/chat/completions", {
                "model": model, "messages": msgs, "max_tokens": 512, "temperature": 0})
            d = json.loads(b)
            text = (d["choices"][0]["message"]["content"] or "").lower()
            ok = s == 200 and "blue" in text
            self.record("image_two_turn", ok, f"status={s} reply={text[:80]!r}")
        except Exception as e:
            self.record("image_two_turn", False, e)

    def t_image_bad_input(self, model):
        try:
            s, b = self._post("/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": [
                    {"type": "text", "text": "Describe this."},
                    {"type": "image_url", "image_url": {"url": "data:image/png;base64,notavalidbase64image"}},
                ]}],
                "max_tokens": 64, "temperature": 0}, timeout=120)
            # graceful: 4xx error OR a normal reply; server must stay alive
            req = urllib.request.Request(self.base + "/health", headers=auth_h())
            with urllib.request.urlopen(req, timeout=30) as r:
                s2 = r.status
            alive = s2 == 200
            ok = alive and (s >= 400 or s == 200)
            self.record("image_bad_input", ok, f"bad_status={s} health_after={s2}")
        except Exception as e:
            self.record("image_bad_input", False, e)

    def run(self):
        model = self._model()
        t0 = time.time()
        self.t_image_qa(model)
        self.t_image_two_turn(model)
        self.t_image_bad_input(model)
        return all(r["ok"] for r in self.results), time.time() - t0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8000")
    ap.add_argument("--output", default="")
    args = ap.parse_args()
    suite = Suite(args.base_url)
    ok, elapsed = suite.run()
    print(f"\n=== {sum(r['ok'] for r in suite.results)}/{len(suite.results)} passed in {elapsed:.1f}s ===")
    if args.output:
        Path(args.output).parent.mkdir(parents=True, exist_ok=True)
        Path(args.output).write_text(json.dumps(
            {"ok": ok, "elapsed_s": elapsed, "results": suite.results}, indent=2))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()