#!/usr/bin/env python3
"""Suite di benchmark comparativa DFlash2 (D00/D01/D02) per pico-qwen4-jetson-thor.

Sezioni:
  smoke        — health, modelli, una richiesta OpenAI + una Anthropic.
  single       — decode single-stream: 7 workload, greedy + stocastico +
                 profilo Claude Code (Anthropic Messages, thinking high, stream).
  concurrency  — C1..C8 omogenei (engine /api/bench), eterogenei (chat API),
                 arrividuring generazione (chat API, start scaglionato).
  longctx      — prefill engine-measured 8K..256K + needle-in-haystack via
                 chat API + memoria effettiva (tegrastats).
  agentic      — runner agentico deterministico (Anthropic + OpenAI), C1/C2/C4,
                 riuso prefix cache, tool calling, risposte strutturate.
  multimodal   — smoke multimodale su entrambe le API (immagine generata).
  quality      — confronto greedy contro il riferimento spec-off (ref-greedy.json),
                 validità tool/JSON, test automatico sul codice generato.

Modalità --ref-mode: esegue SOLO il set di riferimento greedy (usa dalla
boot con drafter disattivato, --no-dflash) e salva ref-greedy.json.

Regole di misura (ereditate da bench_runner.py):
- I conteggi token vengono SEMPRE dai campi usage del modello, mai dagli
  eventi SSE. Lo streaming serve solo per i timing TTFT.
- Warm-up escluso dalle statistiche; N repliche; mediana/percentili.
- Cold (prefix cache miss) vs warm distinguibili via usage.prompt_tokens_details.
- Le metriche non disponibili sono registrate come vuote, mai inventate.

Uso:
  python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 \
      --candidate D00 --out benchmarks/results/<run>/D00 [--sections ...] \
      [--replicates 3] [--quick]
"""
import argparse
import csv
import difflib
import json
import os
import random
import re
import statistics
import subprocess
import sys
import threading
import time
import urllib.request
import urllib.error
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

WORKLOADS_DIR = Path(__file__).resolve().parent.parent / "benchmarks" / "workloads"
EXTRA_WORKLOADS = Path(__file__).resolve().parent / "workloads"

SINGLE_STREAM_WORKLOADS = [
    "code_edit.json",
    "code_programming.json",
    "json_structured.json",
    "text_prose.json",
    "reasoning_it.json",
    "tool_calling.json",          # multi-turno (turns/tools)
    "agentic_multiturn.json",     # multi-turno (turns/tools)
]
QUALITY_WORKLOADS = [
    "code_edit.json",
    "code_programming.json",
    "json_structured.json",
    "text_prose.json",
    "reasoning_it.json",
]
LONGCTX_WORKLOADS = [
    ("longctx_8192.json", "8K"),
    ("longctx_32768.json", "32K"),
    ("longctx_65536.json", "64K"),
    ("longctx_131072.json", "128K"),
    ("longctx_262144_seed7_p25.json", "256K"),
]

AGENTIC_TOOLS = [
    {"type": "function", "function": {
        "name": "read_file", "description": "Read a file from the workspace",
        "parameters": {"type": "object", "properties": {"path": {"type": "string"}},
                       "required": ["path"]}}},
    {"type": "function", "function": {
        "name": "write_file", "description": "Write a file",
        "parameters": {"type": "object",
                       "properties": {"path": {"type": "string"},
                                      "content": {"type": "string"}},
                       "required": ["path", "content"]}}},
    {"type": "function", "function": {
        "name": "run_tests", "description": "Run the test suite",
        "parameters": {"type": "object", "properties": {"suite": {"type": "string"}},
                       "required": ["suite"]}}},
]

# Canned tool results (deterministic agent workspace).
def canned_tool_result(name: str, args: dict) -> str:
    if name == "read_file":
        path = str(args.get("path", ""))
        if path.endswith("README.md"):
            return ("# pico-thor-qwen4\n\nPico is a containerized LLM inference engine for "
                    "NVIDIA Jetson AGX Thor. It serves Qwen4-35B-A3B with DFlash2 speculative "
                    "decoding, DDTree, FP8 KV cache and an OpenAI/Anthropic compatible API.")
        if path.endswith("main.cu") or path.endswith("engine.cu"):
            return ("int main() { return 0; }\n// BUG: merge_sorted drops tail elements "
                    "(see docs/risk-register.md R-02).")
        return f"content of {path} (37 lines)"
    if name == "write_file":
        return "ok"
    if name == "run_tests":
        suite = str(args.get("suite", ""))
        if suite == "integration":
            return "18 passed, 0 failed"
        return "12 passed, 0 failed"
    return "ok"


AGENTIC_SCENARIO = [
    # (user prompt, expected tool calls or None, check)
    ("Analyse this repository. The file tree is: README.md, Makefile, src/main.cu, "
     "src/engine.cu. Use the read_file tool on README.md, then summarise the project "
     "in two sentences.",
     ["read_file"], "summary"),
    ("There is a bug in src/main.cu: merge_sorted drops the tail elements of a and b. "
     "Use write_file to store the corrected function in src/main.cu, then run the "
     "'unit' test suite with run_tests.",
     ["write_file", "run_tests"], "fix"),
    ("Return ONLY a JSON object of the form {\"files_touched\": [...], "
     "\"tests\": \"...\"} listing the files you touched and the test result. "
     "No prose around it.",
     None, "json"),
    ("Correction: the test suite is called 'integration', not 'unit'. Rerun the tests "
     "with run_tests using the correct suite name and report the result.",
     ["run_tests"], "rerun"),
    ("Confirm completion in one line.", None, "confirm"),
]


# ---------------------------------------------------------------- HTTP helpers

class Client:
    def __init__(self, base_url: str, api_key: str = ""):
        self.base = base_url.rstrip("/")
        self.key = api_key
        self.auth = {"Authorization": f"Bearer {api_key}"} if api_key else {}

    def _headers(self, extra=None):
        h = {"Content-Type": "application/json"}
        h.update(self.auth)
        if extra:
            h.update(extra)
        return h

    def post(self, path: str, payload: dict, timeout: int = 1800):
        req = urllib.request.Request(self.base + path, json.dumps(payload).encode(),
                                     self._headers())
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode())

    def get(self, path: str, timeout: int = 60):
        req = urllib.request.Request(self.base + path)
        for k, v in self._headers().items():
            if k != "Content-Type":
                req.add_header(k, v)
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.read().decode()

    def metrics(self) -> dict:
        out = {}
        try:
            text = self.get("/metrics", timeout=30)
        except Exception:
            return out
        for line in text.splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.rsplit(" ", 1)
            if len(parts) != 2:
                continue
            name = parts[0].split("{")[0].strip()
            try:
                out[name] = float(parts[1])
            except ValueError:
                pass
        return out


def percentile(values, p):
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100.0
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return s[f] + (s[c] - s[f]) * (k - f)


def stats_block(values):
    if not values:
        return {"n": 0}
    return {
        "n": len(values),
        "median": round(statistics.median(values), 3),
        "min": round(min(values), 3),
        "max": round(max(values), 3),
        "p50": round(percentile(values, 50), 3) if len(values) > 2 else "",
        "p95": round(percentile(values, 95), 3) if len(values) > 2 else "",
        "p99": round(percentile(values, 99), 3) if len(values) > 2 else "",
        "stdev": round(statistics.pstdev(values), 3) if len(values) > 1 else 0.0,
        "cv_pct": round(100 * statistics.pstdev(values) / statistics.median(values), 2)
                  if len(values) > 1 and statistics.median(values) else "",
    }


# ---------------------------------------------------------------- power sampler

class PowerSampler:
    """Campiona tegrastats a 1 Hz (VDD_GPU, VIN, temperature, RAM usata)."""

    def __init__(self, path: Path, interval_ms: int = 1000):
        self.path = path
        self.interval_ms = interval_ms
        self.proc = None
        self.thread = None
        self.stop_flag = threading.Event()
        self.samples = []

    def start(self) -> bool:
        try:
            self.proc = subprocess.Popen(
                ["tegrastats", "--interval", str(self.interval_ms)],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        except (OSError, FileNotFoundError):
            self.proc = None
            return False
        self.thread = threading.Thread(target=self._loop, daemon=True)
        self.thread.start()
        return True

    def _loop(self):
        assert self.proc and self.proc.stdout
        for line in self.proc.stdout:
            if self.stop_flag.is_set():
                break
            ts = datetime.now(timezone.utc).isoformat()
            gpu = re.search(r"VDD_GPU\s+(\d+)mW", line)
            vin = re.search(r"VIN\s+(\d+)mW", line)
            gput = re.search(r"gpu@([\d.]+)C", line)
            cput = re.search(r"cpu@([\d.]+)C", line)
            ram = re.search(r"RAM\s+(\d+)/", line)
            if not (gpu or vin):
                continue
            rec = {"ts": ts,
                   "vdd_gpu_mw": int(gpu.group(1)) if gpu else "",
                   "vin_mw": int(vin.group(1)) if vin else "",
                   "gpu_c": float(gput.group(1)) if gput else "",
                   "cpu_c": float(cput.group(1)) if cput else "",
                   "ram_used_mb": int(ram.group(1)) if ram else ""}
            self.samples.append(rec)
            with open(self.path, "a") as f:
                f.write(json.dumps(rec) + "\n")

    def stop(self):
        self.stop_flag.set()
        if self.proc:
            try:
                self.proc.terminate()
                self.proc.wait(timeout=5)
            except Exception:
                pass

    def stats(self) -> dict:
        if not self.samples:
            return {"available": False}
        g = [s["vdd_gpu_mw"] for s in self.samples if s["vdd_gpu_mw"] != ""]
        v = [s["vin_mw"] for s in self.samples if s["vin_mw"] != ""]
        t = [s["gpu_c"] for s in self.samples if s["gpu_c"] != ""]
        r = [s["ram_used_mb"] for s in self.samples if s["ram_used_mb"] != ""]
        out = {"available": True, "n_samples": len(self.samples)}
        if g:
            out["vdd_gpu_mw_avg"] = round(statistics.mean(g), 1)
            out["vdd_gpu_mw_max"] = max(g)
        if v:
            out["vin_mw_avg"] = round(statistics.mean(v), 1)
            out["vin_mw_max"] = max(v)
        if t:
            out["gpu_c_avg"] = round(statistics.mean(t), 2)
            out["gpu_c_max"] = max(t)
        if r:
            out["ram_used_mb_avg"] = round(statistics.mean(r), 1)
            out["ram_used_mb_max"] = max(r)
        return out


# ---------------------------------------------------------------- workload io

def load_workload(name: str) -> dict:
    for d in (WORKLOADS_DIR, EXTRA_WORKLOADS):
        p = d / name
        if p.exists():
            return json.loads(p.read_text())
    raise FileNotFoundError(name)


def workload_content(wl: dict):
    prompt = wl["prompt"]
    images = wl.get("images") or []
    if not images:
        return prompt
    content = [{"type": "text", "text": prompt}]
    for img in images:
        content.append({"type": "image_url", "image_url": {"url": img}})
    return content


def needle_code(wl: dict):
    crit = ((wl.get("eval") or {}).get("criteria")) or ""
    m = re.search(r"codice esatto:\s*(.+?)\.?\s*$", crit)
    return m.group(1).rstrip(".") if m else None


# ---------------------------------------------------------------- run helpers

DF_DRAFTS_PER_STEP = 7  # kDfDrafts = kDfBlock - 1 (common.cuh:95-96)


def spec_delta(before: dict, after: dict):
    """Metriche speculative derivate dai delta /metrics (valori ingegnerizzati:
    drafts_offered = verify_steps * 7; drafts_accepted = gen_tokens - steps;
    acceptance rate = accepted / offered. Derivate, non lette dal motore —
    etichettate come tali nel report)."""
    dg = after.get("pico_qwen4_completed_generation_tokens_total", 0) - \
        before.get("pico_qwen4_completed_generation_tokens_total", 0)
    ds = after.get("pico_qwen4_decode_verify_steps_total", 0) - \
        before.get("pico_qwen4_decode_verify_steps_total", 0)
    al = round(dg / ds, 3) if ds else ""
    offered = ds * DF_DRAFTS_PER_STEP
    accepted = max(0, dg - ds)
    acc = round(accepted / offered, 4) if offered else ""
    return {"al": al, "acc_rate": acc, "drafts_offered": offered,
            "drafts_accepted": accepted}


def run_openai(client: Client, model: str, content, max_tokens: int,
               temperature: float, seed=None, tools=None, stream_timing=False):
    """One OpenAI Chat Completions call. Returns timing + usage + text.

    Token counts always from usage fields. If stream_timing, a streaming pass
    provides TTFT only (counts still come from the non-streaming call made by
    the caller — here we do a single streaming call and take usage from the
    final message delta when available, else wall-clock only).
    """
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": content}]
                    if isinstance(content, str) else content,
        "max_tokens": max_tokens,
        "temperature": temperature,
    }
    if seed is not None:
        payload["seed"] = seed
    if tools:
        payload["tools"] = tools
    t0 = time.perf_counter()
    resp = client.post("/v1/chat/completions", payload)
    wall = time.perf_counter() - t0
    usage = resp.get("usage") or {}
    msg = resp["choices"][0]["message"]
    return {
        "wall_s": wall,
        "prompt_tokens": usage.get("prompt_tokens"),
        "completion_tokens": usage.get("completion_tokens"),
        "cached_tokens": ((usage.get("prompt_tokens_details") or {}).get("cached_tokens")) or 0,
        "reasoning_tokens": ((usage.get("completion_tokens_details") or {}).get("reasoning_tokens")) or 0,
        "finish_reason": resp["choices"][0].get("finish_reason"),
        "text": msg.get("content") or "",
        "tool_calls": msg.get("tool_calls") or None,
    }


def run_openai_stream_ttft(client: Client, model: str, content, max_tokens: int):
    """Streaming pass for TTFT timing only."""
    payload = {"model": model, "messages": [{"role": "user", "content": content}],
               "max_tokens": max_tokens, "temperature": 0.0, "stream": True}
    req = urllib.request.Request(client.base + "/v1/chat/completions",
                                 json.dumps(payload).encode(), client._headers())
    t0 = time.perf_counter()
    ttft = None
    n = 0
    with urllib.request.urlopen(req, timeout=1800) as r:
        for raw in r:
            line = raw.decode().strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                break
            try:
                c = json.loads(data)
            except json.JSONDecodeError:
                continue
            delta = (c.get("choices") or [{}])[0].get("delta") or {}
            n += 1
            if ttft is None and (delta.get("content") or delta.get("reasoning_content")):
                ttft = time.perf_counter() - t0
    return {"ttft_s": ttft, "n_deltas": n, "wall_s": time.perf_counter() - t0}


ANTHROPIC_SYSTEM = ("You are a precise coding assistant working on a Jetson AGX Thor "
                    "inference engine repository. Answer concisely and correctly.")


def run_anthropic(client: Client, model: str, user_text: str, max_tokens: int = 1024,
                  thinking: bool = True, stream: bool = True,
                  tools=None, messages=None, system=ANTHROPIC_SYSTEM,
                  temperature=None):
    """Anthropic Messages API call (optionally streaming, thinking, tools).

    Returns wall/ttft/tokens/blocks. Token counts from usage fields.
    """
    payload = {"model": model, "max_tokens": max_tokens, "system": system}
    if messages is not None:
        payload["messages"] = messages
    else:
        payload["messages"] = [{"role": "user", "content": user_text}]
    if temperature is not None:
        payload["temperature"] = temperature
    if thinking:
        payload["thinking"] = {"type": "enabled", "budget_tokens": 4000}
    if tools:
        payload["tools"] = tools
    if stream:
        payload["stream"] = True
        req = urllib.request.Request(client.base + "/v1/messages",
                                     json.dumps(payload).encode(), client._headers())
        t0 = time.perf_counter()
        ttft = None
        blocks = []          # aggregated content blocks
        cur = None
        usage_in = usage_out = 0
        cached = 0
        with urllib.request.urlopen(req, timeout=1800) as r:
            for raw in r:
                line = raw.decode().strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    ev = json.loads(data)
                except json.JSONDecodeError:
                    continue
                et = ev.get("type")
                if et == "content_block_start":
                    cur = {"type": ev["content_block"].get("type"),
                           "text": "", "id": ev["content_block"].get("id"),
                           "name": ev["content_block"].get("name"),
                           "input_json": ""}
                elif et == "content_block_delta":
                    d = ev.get("delta") or {}
                    if cur is not None:
                        if d.get("type") == "thinking_delta":
                            cur["text"] += d.get("thinking", "")
                        elif d.get("type") == "text_delta":
                            cur["text"] += d.get("text", "")
                        elif d.get("type") == "input_json_delta":
                            cur["input_json"] += d.get("partial_json", "")
                    if ttft is None and cur is not None and \
                            (cur["text"] or cur["type"] == "tool_use"):
                        ttft = time.perf_counter() - t0
                elif et == "content_block_stop":
                    if cur is not None:
                        blocks.append(cur)
                        cur = None
                elif et == "message_delta":
                    u = ev.get("usage") or {}
                    usage_out = u.get("output_tokens", usage_out)
                elif et == "message_start":
                    u = (ev.get("message") or {}).get("usage") or {}
                    usage_in = u.get("input_tokens", 0)
                    cached = ((u.get("cache_read_input_tokens") or 0) +
                              (u.get("cache_creation_input_tokens") or 0))
        wall = time.perf_counter() - t0
        return {"wall_s": wall, "ttft_s": ttft, "blocks": blocks,
                "prompt_tokens": usage_in, "completion_tokens": usage_out,
                "cached_tokens": cached, "finish_reason": "stream_done"}
    t0 = time.perf_counter()
    resp = client.post("/v1/messages", payload)
    wall = time.perf_counter() - t0
    usage = resp.get("usage") or {}
    blocks = []
    for b in resp.get("content") or []:
        blocks.append({"type": b.get("type"), "text": b.get("text") or b.get("thinking") or "",
                       "id": b.get("id"), "name": b.get("name"),
                       "input_json": json.dumps(b.get("input") or {})})
    return {"wall_s": wall, "ttft_s": None, "blocks": blocks,
            "prompt_tokens": usage.get("input_tokens"),
            "completion_tokens": usage.get("output_tokens"),
            "cached_tokens": (usage.get("cache_read_input_tokens") or 0) +
                             (usage.get("cache_creation_input_tokens") or 0),
            "finish_reason": resp.get("stop_reason")}


def run_multi_turn_openai(client: Client, model: str, wl: dict, replicate: int,
                          temperature: float, seed=None):
    """Deterministic multi-turn iteration over a workload's turns/tools."""
    tools = wl.get("tools") or []
    turns = wl.get("turns") or []
    params = wl.get("params") or {}
    max_tokens = int(params.get("max_tokens", 512))
    messages = []
    per_turn = []
    tool_ok = True
    tool_calls_seen = 0
    results_pool = None
    for entry in turns:
        role = entry.get("role")
        if role == "assistant":
            results_pool = entry.get("tool_results") or []
            continue
        if role != "user":
            continue
        messages.append({"role": "user", "content": entry["content"]})
        before = client.metrics()
        t0 = time.perf_counter()
        payload = {"model": model, "messages": messages, "max_tokens": max_tokens,
                   "temperature": temperature}
        if seed is not None:
            payload["seed"] = seed
        if tools:
            payload["tools"] = tools
        resp = client.post("/v1/chat/completions", payload)
        wall = time.perf_counter() - t0
        after = client.metrics()
        usage = resp.get("usage") or {}
        msg = resp["choices"][0]["message"]
        tcs = msg.get("tool_calls") or []
        tool_calls_seen += len(tcs)
        per_turn.append({
            "user": entry["content"][:80], "wall_s": round(wall, 3),
            "prompt_tokens": usage.get("prompt_tokens"),
            "completion_tokens": usage.get("completion_tokens"),
            "cached_tokens": ((usage.get("prompt_tokens_details") or {}).get("cached_tokens")) or 0,
            "al": spec_delta(before, after)["al"],
            "acc_rate": spec_delta(before, after)["acc_rate"],
            "tool_calls": [{"name": t["function"]["name"],
                            "args": t["function"].get("arguments")} for t in tcs],
            "text": (msg.get("content") or "")[:200],
        })
        messages.append({"role": "assistant", "content": msg.get("content") or "",
                         "tool_calls": tcs} if tcs else
                        {"role": "assistant", "content": msg.get("content") or ""})
        if tcs and results_pool:
            for i, t in enumerate(tcs):
                name = t["function"]["name"]
                res = None
                for r in results_pool:
                    if name in r:
                        res = r[name]
                        break
                if res is None:
                    res = canned_tool_result(name, {})
                    tool_ok = False
                messages.append({"role": "tool", "tool_call_id": t.get("id", f"c{i}"),
                                 "content": str(res)})
            results_pool = None
    total_wall = sum(t["wall_s"] for t in per_turn)
    return {"per_turn": per_turn, "total_wall_s": round(total_wall, 3),
            "tool_calls_seen": tool_calls_seen, "tool_results_canned_fallback": not tool_ok,
            "final_text": per_turn[-1]["text"] if per_turn else ""}


# ---------------------------------------------------------------- agentic runner

def agentic_session(client: Client, model: str, api: str, session_id: int,
                    warm: bool = False):
    """One deterministic scripted agent session over both APIs.

    api='anthropic': /v1/messages streaming + thinking high + tools.
    api='openai':    /v1/chat/completions streaming + tools.
    """
    turns_out = []
    tool_calls_expected_ok = True
    json_ok = None
    hist = []
    for turn_idx, (prompt, expected_tools, check) in enumerate(AGENTIC_SCENARIO):
        t_start = time.perf_counter()
        if api == "anthropic":
            res = _anthropic_turn(client, model, prompt, hist=hist)
        else:
            res = _openai_turn(client, model, prompt, hist=hist)
        hist = res.get("hist") or hist
        wall = time.perf_counter() - t_start
        rec = {"turn": turn_idx + 1, "check": check, "wall_s": round(wall, 3),
               "ttft_s": res.get("ttft_s"), "text": res.get("text", "")[:300],
               "tool_calls": res.get("tool_calls") or [],
               "prompt_tokens": res.get("prompt_tokens"),
               "completion_tokens": res.get("completion_tokens"),
               "cached_tokens": res.get("cached_tokens", 0)}
        # tool correctness
        if expected_tools:
            got = [t.get("name") for t in rec["tool_calls"]]
            rec["tools_ok"] = all(t in got for t in expected_tools)
            if not rec["tools_ok"]:
                tool_calls_expected_ok = False
        if check == "json":
            try:
                json.loads(rec["text"])
                rec["json_ok"] = True
            except Exception:
                rec["json_ok"] = False
            json_ok = rec["json_ok"]
        turns_out.append(rec)
    total_wall = sum(t["wall_s"] for t in turns_out)
    total_out = sum(t.get("completion_tokens") or 0 for t in turns_out)
    return {"session_id": session_id, "api": api, "turns": turns_out,
            "e2e_s": round(total_wall, 3), "output_tokens": total_out,
            "agg_tps": round(total_out / total_wall, 2) if total_wall else None,
            "tools_ok": tool_calls_expected_ok,
            "json_ok": json_ok}


def _anthropic_turn(client: Client, model: str, prompt: str, hist=None):
    messages = list(hist or [])
    messages.append({"role": "user", "content": prompt})
    res = run_anthropic(client, model, "", max_tokens=2048, thinking=True,
                        stream=True, tools=AGENTIC_TOOLS, messages=messages)
    # build assistant blocks for history
    assistant_content = []
    tool_calls = []
    text_parts = []
    for b in res["blocks"]:
        if b["type"] == "tool_use":
            try:
                args = json.loads(b.get("input_json") or "{}")
            except Exception:
                args = {}
            tool_calls.append({"name": b.get("name"), "args": args, "id": b.get("id")})
            assistant_content.append({"type": "tool_use", "id": b.get("id"),
                                      "name": b.get("name"), "input": args})
        elif b["type"] == "text":
            text_parts.append(b.get("text", ""))
            assistant_content.append({"type": "text", "text": b.get("text", "")})
        elif b["type"] == "thinking":
            assistant_content.append({"type": "thinking", "thinking": b.get("text", ""),
                                      "signature": ""})
    # execute tools against canned workspace and append results
    user_blocks = []
    for t in tool_calls:
        out = canned_tool_result(t["name"], t["args"])
        user_blocks.append({"type": "tool_result", "tool_use_id": t.get("id"),
                            "content": out})
    messages.append({"role": "assistant", "content": assistant_content})
    if user_blocks:
        messages.append({"role": "user", "content": user_blocks})
    return {"ttft_s": res.get("ttft_s"), "text": " ".join(text_parts),
            "tool_calls": tool_calls, "prompt_tokens": res.get("prompt_tokens"),
            "completion_tokens": res.get("completion_tokens"),
            "cached_tokens": res.get("cached_tokens", 0), "hist": messages}


def _openai_turn(client: Client, model: str, prompt: str, hist=None):
    messages = list(hist or [])
    messages.append({"role": "user", "content": prompt})
    t0 = time.perf_counter()
    payload = {"model": model, "messages": messages, "max_tokens": 2048,
               "temperature": 0.0, "tools": AGENTIC_TOOLS, "stream": True,
               "stream_options": {"include_usage": True}}
    req = urllib.request.Request(client.base + "/v1/chat/completions",
                                 json.dumps(payload).encode(), client._headers())
    ttft = None
    text_parts = []
    tool_calls = {}
    usage = {}
    finish = None
    with urllib.request.urlopen(req, timeout=1800) as r:
        for raw in r:
            line = raw.decode().strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                break
            try:
                ev = json.loads(data)
            except json.JSONDecodeError:
                continue
            if ev.get("usage"):
                usage = ev["usage"]
            ch = (ev.get("choices") or [{}])[0]
            delta = ch.get("delta") or {}
            if delta.get("content") and ttft is None:
                ttft = time.perf_counter() - t0
            if delta.get("content"):
                text_parts.append(delta["content"])
            for tc in delta.get("tool_calls") or []:
                i = tc.get("index", 0)
                slot = tool_calls.setdefault(i, {"name": "", "args": "", "id": tc.get("id")})
                fn = tc.get("function") or {}
                if fn.get("name"):
                    slot["name"] = fn["name"]
                if fn.get("arguments"):
                    slot["args"] += fn["arguments"]
            if ch.get("finish_reason"):
                finish = ch["finish_reason"]
    wall = time.perf_counter() - t0
    calls = []
    for i in sorted(tool_calls):
        slot = tool_calls[i]
        try:
            args = json.loads(slot["args"] or "{}")
        except Exception:
            args = {"_raw": slot["args"]}
        calls.append({"name": slot["name"], "args": args, "id": slot.get("id") or f"c{i}"})
    messages.append({"role": "assistant",
                     "content": "".join(text_parts),
                     "tool_calls": [{"id": c["id"], "type": "function",
                                     "function": {"name": c["name"],
                                                  "arguments": json.dumps(c["args"])}}
                                    for c in calls]} if calls else
                    {"role": "assistant", "content": "".join(text_parts)})
    for c in calls:
        out = canned_tool_result(c["name"], c["args"])
        messages.append({"role": "tool", "tool_call_id": c["id"], "content": out})
    return {"ttft_s": ttft, "text": "".join(text_parts), "tool_calls": calls,
            "prompt_tokens": usage.get("prompt_tokens"),
            "completion_tokens": usage.get("completion_tokens"),
            "cached_tokens": ((usage.get("prompt_tokens_details") or {}).get("cached_tokens")) or 0,
            "hist": messages, "wall_s": wall, "finish": finish}


# ---------------------------------------------------------------- suite rows

class Suite:
    def __init__(self, out: Path, candidate: str):
        self.out = out
        self.candidate = candidate
        self.rows = []
        self.raw = []
        self.sections = {}

    def row(self, section, workload, phase, replicate, rec, status="ok", note="",
            concurrency=1, api="openai", extra=None):
        ct = rec.get("completion_tokens") or 0
        wall = rec.get("wall_s") or 0
        ttft = rec.get("ttft_s")
        r = {
            "candidate": self.candidate, "section": section, "workload": workload,
            "phase": phase, "replicate": replicate, "concurrency": concurrency,
            "api": api,
            "wall_s": round(wall, 4) if wall else "",
            "ttft_s": round(ttft, 4) if ttft is not None else "",
            "tpot_s": round((wall - ttft) / (ct - 1), 5)
                      if (ttft is not None and ct > 1 and wall) else "",
            "decode_tps": round(ct / wall, 3) if (ct and wall) else "",
            "prefill_tps": round((rec.get("prompt_tokens") or 0) / ttft, 1)
                           if (rec.get("prompt_tokens") and ttft) else "",
            "prompt_tokens": rec.get("prompt_tokens", ""),
            "completion_tokens": ct,
            "cached_tokens": rec.get("cached_tokens", ""),
            "reasoning_tokens": rec.get("reasoning_tokens", ""),
            "al": rec.get("al", ""),
            "acc_rate": rec.get("acc_rate", ""),
            "status": status, "note": note,
        }
        if extra:
            r.update(extra)
        self.rows.append(r)
        self.raw.append({**r, "detail": rec})

    def write(self, run_id: str):
        fields = ["candidate", "section", "workload", "phase", "replicate",
                  "concurrency", "api", "wall_s", "ttft_s", "tpot_s", "decode_tps",
                  "prefill_tps", "prompt_tokens", "completion_tokens", "cached_tokens",
                  "reasoning_tokens", "al", "acc_rate", "status", "note"]
        with open(self.out / "metrics.csv", "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
            w.writeheader()
            for r in self.rows:
                w.writerow(r)
        with open(self.out / "raw-results.jsonl", "w") as f:
            for r in self.raw:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
        for name, data in self.sections.items():
            (self.out / f"{name}.json").write_text(
                json.dumps(data, indent=1, ensure_ascii=False))
        summary = {
            "run_id": run_id, "candidate": self.candidate,
            "finished_utc": datetime.now(timezone.utc).isoformat(),
            "n_rows": len(self.rows),
            "sections": {k: (v.get("status") if isinstance(v, dict) else "?")
                         for k, v in self.sections.items()},
        }
        (self.out / "summary.json").write_text(json.dumps(summary, indent=1))


# ---------------------------------------------------------------- sections

def section_smoke(suite: Suite, client: Client, model: str, quick: bool):
    out = {"status": "ok", "checks": []}

    def chk(name, fn):
        t0 = time.perf_counter()
        try:
            detail = fn()
            out["checks"].append({"name": name, "status": "ok",
                                  "wall_s": round(time.perf_counter() - t0, 3),
                                  "detail": str(detail)[:200]})
        except Exception as e:
            out["checks"].append({"name": name, "status": "fail", "error": str(e)[:200]})
            out["status"] = "fail"

    chk("health", lambda: client.get("/health")[:80])
    chk("models", lambda: [m["id"] for m in json.loads(client.get("/v1/models"))["data"]])
    chk("openai_completion", lambda: run_openai(
        client, model, "Rispondi con una sola parola: OK", 16, 0.0, seed=42)["text"][:40])
    chk("anthropic_completion", lambda: (run_anthropic(
        client, model, "Rispondi con una sola parola: OK", max_tokens=64,
        thinking=False, stream=False) or {})["blocks"][0]["text"][:40])
    if not quick:
        chk("anthropic_stream", lambda: run_anthropic(
            client, model, "Conta da 1 a 5.", max_tokens=128, thinking=True,
            stream=True)["ttft_s"])
    # disponibilita' dei campi spec nella UI JSON (/status): draft_len,
    # drafts_offered, drafts_accepted (metrics_store.cpp:1011-1014).
    def status_probe():
        # i campi speculativi sono per-slot in /slots (draft_len,
        # drafts_offered, drafts_accepted); /status non li espone
        sl = json.loads(client.get("/slots"))
        first = sl[0] if isinstance(sl, list) and sl else (sl if isinstance(sl, dict) else {})
        keys = sorted(k for k in first if "draft" in k.lower() or "spec" in k.lower())
        return {"spec_fields": keys}
    chk("status_spec_fields", status_probe)
    suite.sections["smoke"] = out
    return out


def section_single(suite: Suite, client: Client, model: str, replicates: int,
                   quick: bool):
    out = {"status": "ok", "workloads": {}}
    n_rep = 1 if quick else replicates
    for fname in SINGLE_STREAM_WORKLOADS:
        wl = load_workload(fname)
        wid = wl.get("id", fname)
        params = wl.get("params") or {}
        max_tokens = int(params.get("max_tokens", 512))
        wout = {"status": "ok"}
        try:
            if wl.get("turns"):
                # multi-turno: greedy reps via itera deterministica
                reps = []
                for i in range(n_rep):
                    before = client.metrics()
                    rec = run_multi_turn_openai(client, model, wl, i, 0.0, seed=42)
                    after = client.metrics()
                    rec.update(spec_delta(before, after))
                    reps.append(rec)
                    suite.row("single", wid, "measure", i, rec,
                              note=f"multi-turno {len(rec['per_turn'])} turni, "
                                   f"tool_calls={rec['tool_calls_seen']}")
                walls = [r["total_wall_s"] for r in reps]
                wout["multiturn"] = {"reps": reps,
                                     "total_wall_stats": stats_block(walls)}
            else:
                content = workload_content(wl)
                # warmup
                suite.row("single", wid, "warmup", 0,
                          run_openai(client, model, content, max_tokens, 0.0, seed=42),
                          note="warmup escluso")
                # greedy
                greeds = []
                for i in range(n_rep):
                    before = client.metrics()
                    rec = run_openai(client, model, content, max_tokens, 0.0, seed=42)
                    rec.update(spec_delta(before, client.metrics()))
                    greeds.append(rec)
                    suite.row("single", wid, "greedy", i, rec)
                # stocastico
                stochs = []
                for i in range(n_rep):
                    before = client.metrics()
                    rec = run_openai(client, model, content, max_tokens, 0.7, seed=1234)
                    rec.update(spec_delta(before, client.metrics()))
                    stochs.append(rec)
                    suite.row("single", wid, "stochastic", i, rec,
                              note="temperature=0.7 seed=1234")
                # TTFT (streaming, solo timing)
                tt = run_openai_stream_ttft(client, model, content, max_tokens)
                suite.row("single", wid, "ttft", 0,
                          {"wall_s": tt["wall_s"], "ttft_s": tt["ttft_s"]},
                          note=f"deltas={tt['n_deltas']} (solo timing)")
                # profilo Claude Code: Anthropic Messages, thinking high, streaming
                cc = run_anthropic(client, model,
                                   "Spiega in 3 punti come funziona lo speculative "
                                   "decoding DFlash2 su Jetson Thor.",
                                   max_tokens=1024, thinking=True, stream=True)
                suite.row("single", wid, "claude_code_profile", 0, cc, api="anthropic",
                          note="thinking budget 4000, streaming")
                wout["greedy"] = {
                    "texts": [g["text"] for g in greeds],
                    "decode_tps_stats": stats_block(
                        [g["completion_tokens"] / g["wall_s"] for g in greeds
                         if g["wall_s"] and g["completion_tokens"]]),
                    "wall_stats": stats_block([g["wall_s"] for g in greeds]),
                }
                wout["stochastic"] = {
                    "decode_tps_stats": stats_block(
                        [s["completion_tokens"] / s["wall_s"] for s in stochs
                         if s["wall_s"] and s["completion_tokens"]]),
                    "finish_reasons": [s["finish_reason"] for s in stochs],
                }
                wout["ttft_s"] = tt["ttft_s"]
                wout["claude_code_profile"] = {
                    "wall_s": cc["wall_s"], "ttft_s": cc["ttft_s"],
                    "output_tokens": cc["completion_tokens"]}
        except Exception as e:
            wout["status"] = "fail"
            wout["error"] = str(e)[:300]
            suite.row("single", wid, "error", 0, {}, status="fail", note=str(e)[:200])
        out["workloads"][wid] = wout
    suite.sections["single"] = out
    return out


def section_concurrency(suite: Suite, client: Client, model: str, quick: bool):
    out = {"status": "ok"}
    # --- omogenei C1..C8 via engine /api/bench (finestre engine-measured) ---
    for prompt_type in ("code", "prose"):
        body = {"mode": "decode", "concurrency": list(range(1, 9)),
                "prompt_type": prompt_type, "max_tokens": 256,
                "temperature": 0.0, "thinking": False, "start_ctx": 0,
                "flush_cache": True}
        # POST SSE via /api/bench (finestre engine-measured)
        req = urllib.request.Request(client.base + "/api/bench",
                                     json.dumps(body).encode(), client._headers())
        results = []
        with urllib.request.urlopen(req, timeout=3600) as r:
            for raw in r:
                line = raw.decode().strip()
                if not line.startswith("data:"):
                    continue
                try:
                    ev = json.loads(line[5:].strip())
                except json.JSONDecodeError:
                    continue
                if ev.get("concurrency") and ev.get("aggregateDecodeTps") is not None:
                    results.append(ev)
                    c = ev["concurrency"]
                    suite.row("concurrency", f"homogeneous-{prompt_type}", "measure",
                              c, {"wall_s": 256 / ev["aggregateDecodeTps"]
                                  if ev["aggregateDecodeTps"] else 0,
                                  "completion_tokens": ev.get("totalCompletionTokens"),
                                  "al": ev.get("al")},
                              concurrency=c,
                              extra={"decode_tps": ev.get("aggregateDecodeTps"),
                                     "note": f"engine-measured agg={ev.get('aggregateDecodeTps')} "
                                             f"mean={ev.get('meanDecodeTps')} "
                                             f"ttft={ev.get('meanTtftMs')}ms"})
        out[f"homogeneous_{prompt_type}"] = results
    # --- eterogenei: C8 con 4 workload x 2 richieste ---
    het_wls = [load_workload(f) for f in
               ("code_edit.json", "json_structured.json", "text_prose.json",
                "reasoning_it.json")]
    jobs = []
    for wl in het_wls:
        params = wl.get("params") or {}
        for _ in range(2):
            jobs.append((wl, int(params.get("max_tokens", 512))))
    t0 = time.perf_counter()
    recs = []
    with ThreadPoolExecutor(max_workers=8) as ex:
        futs = [ex.submit(run_openai, client, model, workload_content(wl), mt, 0.0, 42)
                for wl, mt in jobs]
        for f in futs:
            try:
                recs.append(f.result())
            except Exception as e:
                recs.append({"wall_s": 0, "error": str(e)[:120]})
    wall_window = time.perf_counter() - t0
    tot_tok = sum(r.get("completion_tokens") or 0 for r in recs)
    agg = tot_tok / wall_window if wall_window else 0
    for i, r in enumerate(recs):
        suite.row("concurrency", f"het-{het_wls[i // 2]['id']}", "measure", i, r,
                  concurrency=8,
                  extra={"decode_tps": r.get("completion_tokens", 0) / r["wall_s"]
                         if r.get("wall_s") else "",
                         "note": f"agg={agg:.1f} tok/s su 8 richieste"})
    out["heterogeneous"] = {"window_s": round(wall_window, 3),
                            "total_tokens": tot_tok, "agg_tps": round(agg, 2),
                            "per_request": recs}
    # --- arrivi during generazione: C4 + 2 ritardi (+5s, +10s) ---
    wl = load_workload("text_prose.json")
    params = wl.get("params") or {}
    mt = int(params.get("max_tokens", 512))
    arr = []

    def late_request(delay):
        time.sleep(delay)
        return run_openai(client, model, workload_content(wl), mt, 0.0, seed=42)

    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=6) as ex:
        base_futs = [ex.submit(run_openai, client, model, workload_content(wl), mt,
                               0.0, seed=42) for _ in range(4)]
        late1 = ex.submit(late_request, 5)
        late2 = ex.submit(late_request, 10)
        base_recs = [f.result() for f in base_futs]
        l1, l2 = late1.result(), late2.result()
    window = time.perf_counter() - t0
    out["arrivals"] = {
        "window_s": round(window, 3),
        "base": [{"wall_s": round(r["wall_s"], 3),
                  "completion_tokens": r.get("completion_tokens")} for r in base_recs],
        "late_5s": {"wall_s": round(l1["wall_s"], 3),
                    "completion_tokens": l1.get("completion_tokens")},
        "late_10s": {"wall_s": round(l2["wall_s"], 3),
                     "completion_tokens": l2.get("completion_tokens")},
    }
    for i, r in enumerate(base_recs):
        suite.row("concurrency", "arrivals-base", "measure", i, r, concurrency=4)
    suite.row("concurrency", "arrivals-late", "measure", 0, l1, concurrency=5,
              note="arrivo a +5s")
    suite.row("concurrency", "arrivals-late", "measure", 1, l2, concurrency=6,
              note="arrivo a +10s")
    suite.sections["concurrency"] = out
    return out


def section_longctx(suite: Suite, client: Client, model: str, replicates: int,
                    quick: bool):
    out = {"status": "ok", "prefill_engine": [], "needle": {}}
    n_rep = 1 if quick else max(1, replicates - 1)  # needle: 1 warmup + rep
    # --- prefill engine-measured (flush cache: cold) ---
    body = {"mode": "prefill", "sizes": [8192, 32768, 65536, 131072, 262144]}
    req = urllib.request.Request(client.base + "/api/bench",
                                 json.dumps(body).encode(), client._headers())
    with urllib.request.urlopen(req, timeout=3600) as r:
        for raw in r:
            line = raw.decode().strip()
            if not line.startswith("data:"):
                continue
            try:
                ev = json.loads(line[5:].strip())
            except json.JSONDecodeError:
                continue
            if ev.get("promptTokens"):
                out["prefill_engine"].append(ev)
                suite.row("longctx", f"prefill-{ev.get('targetTokens')}", "measure", 0,
                          {"wall_s": ev.get("ttftMs", 0) / 1000.0,
                           "prompt_tokens": ev.get("promptTokens"),
                           "prefill_tps": ev.get("prefillTps")},
                          extra={"note": f"engine prefillTps={ev.get('prefillTps')} "
                                         f"ttft={ev.get('ttftMs')}ms cached={ev.get('cachedTokens')}"})
    # --- needle via chat API, contesto reale dai campi usage ---
    for fname, label in LONGCTX_WORKLOADS:
        wl = load_workload(fname)
        wid = wl.get("id", fname)
        params = wl.get("params") or {}
        mt = int(params.get("max_tokens", 64))
        needle = needle_code(wl)
        content = workload_content(wl)
        reps = []
        try:
            # warmup (anche per warm-cache)
            suite.row("longctx", wid, "warmup", 0,
                      run_openai(client, model, content, mt, 0.0, seed=7))
            for i in range(n_rep):
                before = client.metrics()
                rec = run_openai(client, model, content, mt, 0.0, seed=7)
                rec.update(spec_delta(before, client.metrics()))
                rec["needle_ok"] = (needle in rec["text"]) if needle else None
                rec["context_occupied_tokens"] = rec.get("prompt_tokens")
                reps.append(rec)
                suite.row("longctx", wid, "measure", i, rec,
                          extra={"note": f"needle_ok={rec['needle_ok']} "
                                         f"ctx_occupato={rec.get('prompt_tokens')} "
                                         f"(configurato 262144 per il 256K)"})
            out["needle"][wid] = {
                "label": label, "reps": reps,
                "needle_ok_all": all(r.get("needle_ok") for r in reps),
                "prompt_tokens": reps[0].get("prompt_tokens") if reps else None,
                "decode_tps_stats": stats_block(
                    [r["completion_tokens"] / r["wall_s"] for r in reps
                     if r["wall_s"] and r.get("completion_tokens")]),
                "ttft_note": "cold prefill misurato dalla sezione engine prefill",
            }
        except Exception as e:
            out["needle"][wid] = {"status": "fail", "error": str(e)[:300]}
            suite.row("longctx", wid, "error", 0, {}, status="fail", note=str(e)[:200])
    # --- 256K con spazio output/reasoning (headroom esplicito) ---
    wl = load_workload("longctx_262144_seed7_p25.json")
    try:
        before = client.metrics()
        rec = run_openai(client, model, workload_content(wl), 1024, 0.0, seed=7)
        rec.update(spec_delta(before, client.metrics()))
        out["headroom_256k"] = {
            "max_tokens": 1024, "prompt_tokens": rec.get("prompt_tokens"),
            "completion_tokens": rec.get("completion_tokens"),
            "reasoning_tokens": rec.get("reasoning_tokens"),
            "wall_s": round(rec["wall_s"], 3),
            "finish_reason": rec.get("finish_reason")}
        suite.row("longctx", "256k-headroom", "measure", 0, rec,
                  note="256K con max_tokens=1024 (spazio output/reasoning)")
    except Exception as e:
        out["headroom_256k"] = {"status": "fail", "error": str(e)[:300]}
    suite.sections["longctx"] = out
    return out


def section_agentic(suite: Suite, client: Client, model: str, quick: bool,
                    reps: int = 1):
    out = {"status": "ok", "sessions": [], "prefix_cache": {}}
    levels = [1] if quick else [1, 2, 4]
    for api in ("anthropic", "openai"):
        for c in levels:
            for r in range(reps):
                t0 = time.perf_counter()
                sessions = []
                with ThreadPoolExecutor(max_workers=c) as ex:
                    futs = [ex.submit(agentic_session, client, model, api, sid)
                            for sid in range(c)]
                    for f in futs:
                        try:
                            sessions.append(f.result())
                        except Exception as e:
                            sessions.append({"error": str(e)[:200]})
                window = time.perf_counter() - t0
                tot_out = sum(s.get("output_tokens") or 0 for s in sessions)
                rec = {"api": api, "concurrency": c, "rep": r,
                       "window_s": round(window, 3),
                       "sessions": sessions, "total_output_tokens": tot_out,
                       "agg_tps": round(tot_out / window, 2) if window else None,
                       "all_tools_ok": all(s.get("tools_ok", True) for s in sessions),
                       "all_json_ok": all(s.get("json_ok", True)
                                          for s in sessions if s.get("json_ok") is not None)}
                out["sessions"].append(rec)
                for s in sessions:
                    suite.row("agentic", f"agent-{api}", "measure",
                              r * 10 + s.get("session_id", 0),
                              {"wall_s": s.get("e2e_s", 0),
                               "completion_tokens": s.get("output_tokens"),
                               "prompt_tokens": sum(t.get("prompt_tokens") or 0
                                                    for t in s.get("turns", []))},
                              concurrency=c, api=api,
                              extra={"note": f"rep={r} e2e={s.get('e2e_s')}s "
                                             f"tools_ok={s.get('tools_ok')} "
                                             f"json_ok={s.get('json_ok')} agg={rec['agg_tps']}"})
    # --- riuso prefix cache: stessa sessione 2 volte (anthropic) ---
    s1 = agentic_session(client, model, "anthropic", 900)
    ttft_cold = [t.get("ttft_s") for t in s1["turns"] if t.get("ttft_s")]
    s2 = agentic_session(client, model, "anthropic", 901)
    ttft_warm = [t.get("ttft_s") for t in s2["turns"] if t.get("ttft_s")]
    out["prefix_cache"] = {
        "note": "sessione agentica ripetuta: il prefix (system+tool schema+turni) "
                "dovrebbe essere riusato dalla cache; TTFT turno 1 a confronto",
        "run1_turn1_ttft_s": ttft_cold[0] if ttft_cold else None,
        "run2_turn1_ttft_s": ttft_warm[0] if ttft_warm else None,
        "run1_cached_tokens": sum(t.get("cached_tokens") or 0 for t in s1["turns"]),
        "run2_cached_tokens": sum(t.get("cached_tokens") or 0 for t in s2["turns"]),
    }
    suite.sections["agentic"] = out
    return out


def section_multimodal(suite: Suite, client: Client, model: str):
    out = {"status": "ok"}
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    img_path = suite.out / "mm-test-chart.png"
    fig, ax = plt.subplots(figsize=(4, 3), dpi=100)
    ax.bar(["A", "B", "C"], [3, 7, 5], color="#4477AA")
    ax.set_title("PICO BENCH CHART")
    fig.savefig(img_path)
    plt.close(fig)
    import base64
    b64 = base64.b64encode(img_path.read_bytes()).decode()
    data_url = f"data:image/png;base64,{b64}"
    question = ("Che tipo di grafico è? Leggi il titolo esatto e i valori delle tre "
                "barre (A, B, C) e rispondi in una frase.")
    # OpenAI Chat Completions
    try:
        rec = run_openai(client, model,
                         [{"type": "text", "text": question},
                          {"type": "image_url", "image_url": {"url": data_url}}],
                         256, 0.0, seed=42)
        out["openai"] = {"wall_s": round(rec["wall_s"], 3),
                         "completion_tokens": rec.get("completion_tokens"),
                         "text": rec["text"][:300],
                         "mentions_title": "PICO BENCH CHART" in rec["text"].upper()}
        suite.row("multimodal", "image-openai", "measure", 0, rec, api="openai",
                  note=f"title_ok={out['openai']['mentions_title']}")
    except Exception as e:
        out["openai"] = {"status": "fail", "error": str(e)[:200]}
    # Anthropic Messages
    try:
        res = run_anthropic(client, model, question, max_tokens=256,
                            thinking=False, stream=False)
        # rebuild with image: run_anthropic text-only -> inline payload here
        payload = {"model": model, "max_tokens": 256,
                   "system": ANTHROPIC_SYSTEM,
                   "messages": [{"role": "user", "content": [
                       {"type": "image", "source": {"type": "base64",
                                                    "media_type": "image/png",
                                                    "data": b64}},
                       {"type": "text", "text": question}]}]}
        t0 = time.perf_counter()
        resp = client.post("/v1/messages", payload)
        wall = time.perf_counter() - t0
        text = " ".join(b.get("text") or "" for b in resp.get("content") or [])
        usage = resp.get("usage") or {}
        out["anthropic"] = {"wall_s": round(wall, 3),
                            "completion_tokens": usage.get("output_tokens"),
                            "text": text[:300],
                            "mentions_title": "PICO BENCH CHART" in text.upper()}
        suite.row("multimodal", "image-anthropic", "measure", 0,
                  {"wall_s": wall, "completion_tokens": usage.get("output_tokens")},
                  api="anthropic",
                  note=f"title_ok={out['anthropic']['mentions_title']}")
    except Exception as e:
        out["anthropic"] = {"status": "fail", "error": str(e)[:200]}
    suite.sections["multimodal"] = out
    return out


def run_code_tests(text: str):
    """Estrae la funzione merge_sorted dal testo e la testa."""
    m = re.search(r"def merge_sorted.*?(?:\n\n|\Z)", text, re.S)
    code = m.group(0) if m else text
    try:
        ns = {}
        exec(code, ns)
        f = ns.get("merge_sorted")
        if not f:
            return {"ok": False, "reason": "merge_sorted non trovato"}
        cases = [(([1, 3, 5], [2, 4]), [1, 2, 3, 4, 5]),
                 (([], [1]), [1]), (([1], []), [1]),
                 (([1, 2], [3, 4]), [1, 2, 3, 4])]
        fails = 0
        for a, b, exp in cases:
            if f(list(a), list(b)) != exp:
                fails += 1
        return {"ok": fails == 0, "n_cases": len(cases), "fails": fails}
    except Exception as e:
        return {"ok": False, "reason": str(e)[:150]}


def section_quality(suite: Suite, client: Client, model: str, quick: bool):
    ref_path = suite.out.parent / "REF-NOSPEC" / "ref-greedy.json"
    out = {"status": "ok", "reference": str(ref_path), "comparisons": []}
    ref = {}
    if ref_path.exists():
        ref = json.loads(ref_path.read_text())
    else:
        out["status"] = "no-reference"
        out["note"] = "ref-greedy.json assente: confronto rinviato"
    # i testi di riferimento sono annidati sotto ref["texts"]
    ref_texts = ref.get("texts") or {}
    n_rep = 1 if quick else 2
    for fname in QUALITY_WORKLOADS:
        wl = load_workload(fname)
        wid = wl.get("id", fname)
        params = wl.get("params") or {}
        # pavimento 2048: il thinking di default può consumare tutto
        # max_tokens lasciando content vuoto (confronto vacuo col ref)
        mt = max(int(params.get("max_tokens", 512)), 2048)
        content = workload_content(wl)
        texts = []
        for i in range(n_rep):
            rec = run_openai(client, model, content, mt, 0.0, seed=42)
            texts.append(rec["text"])
            suite.row("quality", wid, "greedy", i, rec)
        comp = {"workload": wid}
        if ref_texts.get(wid):
            rtext = ref_texts[wid]["text"]
            ctext = texts[0]
            comp["exact_match"] = (rtext.strip() == ctext.strip())
            comp["similarity"] = round(
                difflib.SequenceMatcher(None, rtext, ctext).ratio(), 4)
            # prima divergenza
            dpos = None
            for i, (a, b) in enumerate(zip(rtext, ctext)):
                if a != b:
                    dpos = i
                    break
            comp["first_divergence_char"] = dpos
            comp["ref_len"] = len(rtext)
            comp["cand_len"] = len(ctext)
            if wid == "code-edit-python-01":
                comp["code_tests"] = run_code_tests(ctext)
            if wid == "json-structured-01":
                try:
                    json.loads(ctext)
                    comp["json_valid"] = True
                except Exception:
                    # cerca un blocco JSON dentro il testo
                    m = re.search(r"\{.*\}", ctext, re.S)
                    try:
                        json.loads(m.group(0))
                        comp["json_valid"] = True
                    except Exception:
                        comp["json_valid"] = False
        else:
            comp["reference"] = "assente"
        if wid == "code-edit-python-01" and "code_tests" not in comp:
            comp["code_tests"] = run_code_tests(texts[0])
        out["comparisons"].append(comp)
    # tool calling: validità delle tool call al turno 1
    wl = load_workload("tool_calling.json")
    try:
        rec = run_multi_turn_openai(client, model, wl, 0, 0.0, seed=42)
        t1 = rec["per_turn"][0] if rec["per_turn"] else {}
        names = [t["name"] for t in t1.get("tool_calls") or []]
        out["tool_calling"] = {
            "turn1_tool_calls": names,
            "valid": all(n in ("read_file", "run_tests") for n in names) and len(names) > 0,
            "tool_calls_seen": rec["tool_calls_seen"],
        }
        suite.row("quality", "tool-calling-single-01", "toolcheck", 0,
                  {"wall_s": rec["total_wall_s"],
                   "completion_tokens": sum(t.get("completion_tokens") or 0
                                            for t in rec["per_turn"])},
                  note=f"turn1={names}")
    except Exception as e:
        out["tool_calling"] = {"status": "fail", "error": str(e)[:200]}
    # sanity stocastico: nessuna esplosione di ripetizioni, finish ragionato
    wl = load_workload("code_edit.json")
    params = wl.get("params") or {}
    sanity = []
    for i in range(1 if quick else 2):
        rec = run_openai(client, model, workload_content(wl),
                         int(params.get("max_tokens", 512)), 0.7, seed=1234)
        txt = rec["text"]
        # ripetizione: la stessa frase di >40 char non deve dominare
        sents = [s.strip() for s in re.split(r"[.!?]\s+", txt) if len(s.strip()) > 40]
        rep_ratio = 0.0
        if sents:
            from collections import Counter
            cnt = Counter(sents)
            rep_ratio = cnt.most_common(1)[0][1] / len(sents)
        sanity.append({"finish_reason": rec.get("finish_reason"),
                       "n_chars": len(txt), "rep_ratio": round(rep_ratio, 2),
                       "code_tests": run_code_tests(txt)})
        suite.row("quality", "code-edit-python-01", "stochastic-sanity", i, rec,
                  note=f"rep_ratio={rep_ratio:.2f}")
    out["stochastic_sanity"] = sanity
    suite.sections["quality"] = out
    return out


def section_ref(suite: Suite, client: Client, model: str):
    """--ref-mode: set di riferimento greedy (drafter OFF)."""
    out = {"status": "ok", "texts": {}}
    for fname in QUALITY_WORKLOADS:
        wl = load_workload(fname)
        wid = wl.get("id", fname)
        params = wl.get("params") or {}
        # stesso pavimento di section_quality: ref e candidati confrontabili
        mt = max(int(params.get("max_tokens", 512)), 2048)
        rec = run_openai(client, model, workload_content(wl), mt, 0.0, seed=42)
        out["texts"][wid] = {"text": rec["text"],
                             "completion_tokens": rec.get("completion_tokens"),
                             "wall_s": round(rec["wall_s"], 3)}
        suite.row("ref", wid, "greedy", 0, rec)
    wl = load_workload("tool_calling.json")
    rec = run_multi_turn_openai(client, model, wl, 0, 0.0, seed=42)
    out["tool_calling_turn1"] = {
        "tool_calls": [t["name"] for t in (rec["per_turn"][0].get("tool_calls") or [])]
                      if rec["per_turn"] else [],
        "total_wall_s": rec["total_wall_s"]}
    (suite.out / "ref-greedy.json").write_text(json.dumps(out, indent=1, ensure_ascii=False))
    suite.sections["ref"] = out
    return out


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8000")
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--run-id", default="")
    ap.add_argument("--sections", default="smoke,single,concurrency,longctx,agentic,multimodal,quality")
    ap.add_argument("--replicates", type=int, default=3)
    ap.add_argument("--agentic-reps", type=int, default=1,
                    help="repliche per cella (api × C) della suite agentica "
                         "deterministica; default 1 = comportamento storico")
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--ref-mode", action="store_true",
                    help="esegue solo il set di riferimento greedy")
    args = ap.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    api_key = os.environ.get("PICO_API_KEY", "")
    client = Client(args.base_url, api_key)
    models = json.loads(client.get("/v1/models"))
    model = models["data"][0]["id"] if models.get("data") else "qwen4"

    suite = Suite(out, args.candidate)
    power = PowerSampler(out / "power.jsonl")
    power.start()

    sections = ["ref"] if args.ref_mode else \
        [s.strip() for s in args.sections.split(",") if s.strip()]
    errors = []
    for sec in sections:
        t0 = time.time()
        print(f"[{args.candidate}] section {sec} ...", flush=True)
        try:
            if sec == "smoke":
                section_smoke(suite, client, model, args.quick)
            elif sec == "single":
                section_single(suite, client, model, args.replicates, args.quick)
            elif sec == "concurrency":
                section_concurrency(suite, client, model, args.quick)
            elif sec == "longctx":
                section_longctx(suite, client, model, args.replicates, args.quick)
            elif sec == "agentic":
                section_agentic(suite, client, model, args.quick,
                                args.agentic_reps)
            elif sec == "multimodal":
                section_multimodal(suite, client, model)
            elif sec == "quality":
                section_quality(suite, client, model, args.quick)
            elif sec == "ref":
                section_ref(suite, client, model)
            else:
                print(f"[warn] sezione sconosciuta: {sec}", file=sys.stderr)
        except Exception as e:
            errors.append({"section": sec, "error": str(e)[:300]})
            suite.sections[sec] = {"status": "fail", "error": str(e)[:300]}
            print(f"[fail] {sec}: {e}", file=sys.stderr, flush=True)
        print(f"[{args.candidate}] section {sec} done in {time.time() - t0:.1f}s",
              flush=True)

    power.stop()
    suite.sections["power"] = power.stats()
    suite.write(args.run_id or args.candidate)
    summary = {"candidate": args.candidate, "errors": errors,
               "power": power.stats()}
    (out / "summary.json").write_text(json.dumps(
        {**json.loads((out / "summary.json").read_text()), **summary},
        indent=1, ensure_ascii=False))
    print(f"[{args.candidate}] suite complete -> {out}", flush=True)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())