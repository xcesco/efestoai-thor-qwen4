#!/usr/bin/env python3
"""T09 quality probes (issue #10 — benchmark and agentic regression).

Companion to bench_runner.py (timings) and t08_probe.py (256K/multimodal
probes). bench_runner measures performance but only checks the long-context
needle; these probes add the OBJECTIVE quality checks for the remaining
benchmark dimensions and the two API paths the Epic contract names:

  quality      objective output checks on the single-prompt benchmark
               workloads (code-edit, C++, JSON, reasoning, needle):
               temperature is fixed per workload (0.0 except prose 0.7),
               so N replicates must agree; every replicate is checked.
  claudecode   the Anthropic /v1/messages path Claude Code actually uses:
               (a) exact-reply correctness (PONG), (b) streaming SSE with
               TTFT + tok/s from the service usage fields (never from event
               counts) and message_start presence.
  toolquality  multi-turn tool-calling loop (OpenAI tools API): turn 1 must
               emit valid tool_calls (known function names, parsable JSON
               arguments with the required keys), turn 2 a non-empty final
               answer; per-replicate wall times, median reported.
  budget       thinking-budget diagnostic for the quality workloads whose
               criteria failed at the manifest budget: manifest budget
               (thinking on, the default), the same budget with
               enable_thinking=false, and an escalated budget (thinking on)
               — documents when the eval criteria become reachable.

Token counts ALWAYS come from the service usage fields. Every probe writes
one JSON result file (--out) and prints per-replicate lines.

Usage:
  python3 -I t09_probe.py <subcommand> --base-url URL [--api-key KEY] ...
Env: PICO_API_KEY (Bearer) when the service requires it.
"""
import argparse
import json
import os
import re
import statistics
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

CODE_RE = re.compile(r"ZULU-\d+-[0-9A-F]{8}")

# Default quality set: the single-prompt benchmark workloads with an
# objective criterion (prose is timing-only, eval type "none").
DEFAULT_QUALITY_IDS = [
    "code-edit-python-01",
    "code-programming-cpp-01",
    "json-structured-01",
    "reasoning-puzzle-01",
    "longctx-8k-seed7",
    "longctx-32k-seed7",
]


# ---------------------------------------------------------------- HTTP helpers

def headers(api_key: str) -> dict:
    h = {"Content-Type": "application/json"}
    if api_key:
        h["Authorization"] = f"Bearer {api_key}"
    return h


def http_json(base: str, path: str, payload: dict | None, api_key: str,
              timeout: int = 1800):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(base + path, data=data, headers=headers(api_key))
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors="replace")
        try:
            return e.code, json.loads(body)
        except json.JSONDecodeError:
            return e.code, {"raw": body[:500]}


def model_id(base: str, api_key: str) -> str:
    _, j = http_json(base, "/v1/models", None, api_key, timeout=30)
    data = j.get("data") or []
    return data[0]["id"] if data else "qwen4"


def usage_fields(resp: dict) -> dict:
    u = resp.get("usage") or {}
    return {
        "prompt_tokens": u.get("prompt_tokens"),
        "completion_tokens": u.get("completion_tokens"),
        "cached_tokens": ((u.get("prompt_tokens_details") or {}).get("cached_tokens")) or 0,
        "reasoning_tokens": ((u.get("completion_tokens_details") or {}).get("reasoning_tokens")) or 0,
    }


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def write_out(path: str, obj: dict):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n")


# ---------------------------------------------------------------- quality checks

def check_quality(wl: dict, text: str) -> tuple[bool, str]:
    """Objective per-workload check. Returns (ok, reason)."""
    ev = wl.get("eval") or {}
    etype = ev.get("type")
    t = (text or "")
    if etype == "needle":
        m = CODE_RE.search(((ev.get("criteria")) or ""))
        code = m.group(0) if m else None
        if not code:
            return False, "no needle code found in eval criteria"
        return (code in t), f"needle {code} {'HIT' if code in t else 'MISS'}"
    if etype == "json_schema":
        s = t.strip()
        s = re.sub(r"^```(?:json)?\s*", "", s)
        s = re.sub(r"\s*```$", "", s)
        try:
            obj = json.loads(s)
        except json.JSONDecodeError as e:
            return False, f"invalid JSON: {e}"
        if not isinstance(obj, dict):
            return False, "JSON is not an object"
        missing = [k for k in ("name", "date", "amount") if k not in obj]
        if missing:
            return False, f"missing keys {missing}"
        if not isinstance(obj["amount"], (int, float)) and \
                not str(obj["amount"]).replace(".", "", 1).replace("-", "", 1).isdigit():
            return False, f"amount not numeric: {obj['amount']!r}"
        return True, "valid JSON object with name/date/amount (amount numeric)"
    if etype == "contains":
        wid = wl.get("id", "")
        if wid == "code-edit-python-01":
            low = t.lower()
            ok = "extend" in low or ("append" in low and ("while" in low or "for" in low))
            return ok, "fixed function uses extend/append loop" if ok else "no extend/append loop found"
        if wid == "code-programming-cpp-01":
            ok = "shared_mutex" in t and "template" in t
            return ok, "shared_mutex+template present" if ok else "shared_mutex/template missing"
        if wid == "reasoning-puzzle-01":
            ok = "144" in t
            return ok, "exact answer 144 present" if ok else "answer 144 missing"
        return False, f"contains-check not implemented for {wid}"
    if etype == "none":
        return bool(t.strip()), "non-empty output" if t.strip() else "empty output"
    return False, f"unknown eval type {etype!r}"


def load_workloads(wdir: Path) -> list[dict]:
    out = []
    for p in sorted(wdir.glob("*.json")):
        try:
            d = json.loads(p.read_text())
        except Exception as e:  # noqa: BLE001
            print(f"[warn] cannot parse {p.name}: {e}", file=sys.stderr)
            continue
        d["_file"] = p.name
        out.append(d)
    return out


# ---------------------------------------------------------------- probes

def probe_quality(a) -> dict:
    wdir = Path(a.workloads_dir)
    ids = [s.strip() for s in a.only.split(",") if s.strip()]
    wls = {w.get("id", w.get("_file")): w
           for w in load_workloads(wdir) if "prompt" in w}
    missing = [i for i in ids if i not in wls]
    if missing:
        print(f"[error] workloads not found: {missing}", file=sys.stderr)
        sys.exit(2)

    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    results = []
    for wid in ids:
        wl = wls[wid]
        params = wl.get("params") or {}
        mt = int(params.get("max_tokens", 256))
        temp = float(params.get("temperature", 0.0))
        reps = []
        for i in range(a.replicates):
            t0 = time.perf_counter()
            status, resp = http_json(base, "/v1/chat/completions", {
                "model": model,
                "messages": [{"role": "user", "content": wl["prompt"]}],
                "max_tokens": mt, "temperature": temp,
                **({"response_format": params["response_format"]}
                   if params.get("response_format") else {}),
            }, api)
            wall = time.perf_counter() - t0
            rec = {"replicate": i, "status": status, "wall_s": round(wall, 4)}
            if status == 200:
                ch = (resp.get("choices") or [{}])[0]
                text = (ch.get("message") or {}).get("content") or ""
                rec.update(usage_fields(resp))
                rec["finish_reason"] = ch.get("finish_reason")
                rec["text_head"] = text[:200]
                ok, reason = check_quality(wl, text)
                rec["quality_ok"] = ok
                rec["quality_reason"] = reason
                rec["decode_tps"] = round((rec.get("completion_tokens") or 0) / wall, 2) \
                    if wall else None
            else:
                rec["error"] = resp
                rec["quality_ok"] = False
                rec["quality_reason"] = f"HTTP {status}"
            reps.append(rec)
            print(f"  [{wid} rep{i}] status={status} "
                  f"comp={rec.get('completion_tokens')} "
                  f"reasoning={rec.get('reasoning_tokens')} "
                  f"quality={'OK' if rec['quality_ok'] else 'FAIL'} "
                  f"({rec['quality_reason']}) wall={wall:.2f}s")
        results.append({
            "workload": wid, "category": wl.get("category"),
            "eval_type": (wl.get("eval") or {}).get("type"),
            "replicates": reps,
            "ok": all(r["quality_ok"] for r in reps),
        })

    out = {"probe": "quality", "model": model, "workloads": results,
           "finished_utc": now()}
    out["ok"] = all(r["ok"] for r in results) if results else False
    out["n_workloads"] = len(results)
    out["n_failed"] = sum(1 for r in results if not r["ok"])
    write_out(a.out, out)
    print(f"quality: {out['n_workloads']} workloads, "
          f"{out['n_failed']} failed -> ok={out['ok']}")
    return out


def probe_claudecode(a) -> dict:
    """Anthropic /v1/messages path: correctness + streaming performance."""
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    reps = []

    # (a) exact-reply correctness (non-streaming), the Claude Code health
    # pattern used by tests/api and tests/security.
    for i in range(a.replicates):
        t0 = time.perf_counter()
        status, resp = http_json(base, "/v1/messages", {
            "model": model, "max_tokens": 64,
            "messages": [{"role": "user", "content": "Reply with exactly: PONG"}],
        }, api)
        wall = time.perf_counter() - t0
        text = ""
        if status == 200:
            text = "".join(b.get("text", "") for b in (resp.get("content") or [])
                           if b.get("type") == "text")
        ok = status == 200 and text.strip() == "PONG"
        reps.append({"check": "pong", "replicate": i, "status": status,
                     "text": text[:80], "ok": ok, "wall_s": round(wall, 4)})
        print(f"  [pong rep{i}] status={status} text={text.strip()[:40]!r} ok={ok}")

    # (b) streaming SSE with a realistic instruction: TTFT on the FIRST delta
    # (thinking or text — Claude Code renders both), tok/s from usage fields.
    prompt = ("Esegi una CLI: elenca in 3 punti i passi per validare un "
              "checkpoint di modello su Jetson. Rispondi in italiano.")
    for i in range(a.replicates):
        payload = {"model": model, "max_tokens": 512, "stream": True,
                   "messages": [{"role": "user", "content": prompt}]}
        req = urllib.request.Request(base + "/v1/messages",
                                     json.dumps(payload).encode(),
                                     headers=headers(api))
        t0 = time.perf_counter()
        ttft = None
        events = {"message_start": False, "content_block_start": 0,
                  "content_block_delta": 0, "message_delta": False,
                  "message_stop": False}
        usage = {}
        finish = None
        with urllib.request.urlopen(req, timeout=1800) as r:
            for raw in r:
                line = raw.decode(errors="replace").strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    c = json.loads(data)
                except json.JSONDecodeError:
                    continue
                et = c.get("type")
                if et in events:
                    events[et] = events[et] + 1 if isinstance(events[et], int) else True
                if et == "content_block_delta":
                    delta = c.get("delta") or {}
                    if delta.get("type") == "text_delta" and ttft is None:
                        ttft = time.perf_counter() - t0
                    if delta.get("type") == "thinking_delta" and ttft is None:
                        ttft = time.perf_counter() - t0
                if c.get("usage") and et == "message_delta":
                    usage.update(c["usage"])
                if c.get("delta", {}).get("stop_reason"):
                    finish = c["delta"]["stop_reason"]
        wall = time.perf_counter() - t0
        out_tok = usage.get("output_tokens")
        rec = {"check": "stream", "replicate": i, "ttft_s": round(ttft, 4) if ttft else None,
               "wall_s": round(wall, 4), "events": events, "usage": usage,
               "stop_reason": finish,
               "decode_tps": round(out_tok / wall, 2) if (out_tok and wall) else None}
        ok = (ttft is not None and events["message_start"] and
              events["message_stop"] and (out_tok or 0) > 0)
        rec["ok"] = ok
        reps.append(rec)
        print(f"  [stream rep{i}] ttft={rec['ttft_s']}s wall={wall:.2f}s "
              f"out_tokens={out_tok} tok/s={rec['decode_tps']} ok={ok}")

    out = {"probe": "claudecode", "model": model, "replicates": reps,
           "finished_utc": now()}
    out["ok"] = all(r["ok"] for r in reps) if reps else False
    pong = [r["wall_s"] for r in reps if r["check"] == "pong"]
    stream = [r for r in reps if r["check"] == "stream"]
    out["pong_wall_s_median"] = statistics.median(pong) if pong else None
    out["stream_ttft_s_median"] = statistics.median(
        [r["ttft_s"] for r in stream if r["ttft_s"] is not None]) if stream else None
    out["stream_decode_tps_median"] = statistics.median(
        [r["decode_tps"] for r in stream if r["decode_tps"] is not None]) if stream else None
    write_out(a.out, out)
    print(f"claudecode: ok={out['ok']} ttft_med={out['stream_ttft_s_median']} "
          f"tok/s_med={out['stream_decode_tps_median']}")
    return out


def probe_toolquality(a) -> dict:
    """Multi-turn tool loop (OpenAI tools API): valid tool_calls on turn 1,
    non-empty final answer on turn 2; per-replicate timings."""
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    tools = [
        {"type": "function", "function": {
            "name": "read_file", "description": "Read a file from the workspace",
            "parameters": {"type": "object", "properties": {
                "path": {"type": "string"}}, "required": ["path"]}}},
        {"type": "function", "function": {
            "name": "run_tests", "description": "Run the test suite",
            "parameters": {"type": "object", "properties": {
                "suite": {"type": "string"}}, "required": ["suite"]}}},
    ]
    first_user = "Read the file src/main.cu and then run the tests suite 'unit'."
    reps = []
    for i in range(a.replicates):
        msgs = [{"role": "user", "content": first_user}]
        t0 = time.perf_counter()
        s1, r1 = http_json(base, "/v1/chat/completions", {
            "model": model, "messages": msgs, "tools": tools,
            "max_tokens": 512, "temperature": 0.0}, api)
        w1 = time.perf_counter() - t0
        tc = ((r1.get("choices") or [{}])[0].get("message") or {}).get("tool_calls") or [] \
            if s1 == 200 else []
        names = [c.get("function", {}).get("name") for c in tc]
        args_ok = True
        for c in tc:
            fn = c.get("function", {})
            try:
                args = json.loads(fn.get("arguments") or "{}")
            except json.JSONDecodeError:
                args_ok = False
                break
            need = {"read_file": {"path"}, "run_tests": {"suite"}}.get(fn.get("name"), set())
            if fn.get("name") not in ("read_file", "run_tests") or \
                    not need.issubset(args.keys()):
                args_ok = False
                break
        msgs.append((r1.get("choices") or [{}])[0].get("message") if s1 == 200 else {})
        for c in tc:
            fn = c.get("function", {})
            content = ("file contents: int main() { return 0; }"
                       if fn.get("name") == "read_file" else "3 passed, 0 failed")
            msgs.append({"role": "tool", "tool_call_id": c.get("id"),
                         "content": content})
        t0 = time.perf_counter()
        s2, r2 = http_json(base, "/v1/chat/completions", {
            "model": model, "messages": msgs, "tools": tools,
            "max_tokens": 512, "temperature": 0.0}, api)
        w2 = time.perf_counter() - t0
        final = ((r2.get("choices") or [{}])[0].get("message") or {}).get("content") or "" \
            if s2 == 200 else ""
        ok = s1 == 200 and bool(tc) and args_ok and s2 == 200 and bool(final.strip())
        reps.append({"replicate": i, "turn1_status": s1, "tool_calls": names,
                     "args_ok": args_ok, "turn2_status": s2,
                     "final_head": final[:120], "w1_s": round(w1, 4),
                     "w2_s": round(w2, 4), "ok": ok})
        print(f"  [tool rep{i}] tools={names} args_ok={args_ok} "
              f"final={final[:60]!r} w1={w1:.2f}s w2={w2:.2f}s ok={ok}")

    out = {"probe": "toolquality", "model": model, "replicates": reps,
           "finished_utc": now()}
    out["ok"] = all(r["ok"] for r in reps) if reps else False
    out["w1_s_median"] = statistics.median([r["w1_s"] for r in reps]) if reps else None
    out["w2_s_median"] = statistics.median([r["w2_s"] for r in reps]) if reps else None
    write_out(a.out, out)
    print(f"toolquality: ok={out['ok']} w1_med={out['w1_s_median']} "
          f"w2_med={out['w2_s_median']}")
    return out


def probe_budget(a) -> dict:
    """Thinking-budget diagnostic (T09): quality workloads at the manifest
    budget (default thinking-on), with thinking off, and at an escalated
    budget. Documents when the eval criteria become reachable under v0.12's
    verbose reasoning."""
    wdir = Path(a.workloads_dir)
    wls = {w.get("id", w.get("_file")): w
           for w in load_workloads(wdir) if "prompt" in w}
    ids = [s.strip() for s in a.only.split(",") if s.strip()]
    missing = [i for i in ids if i not in wls]
    if missing:
        print(f"[error] workloads not found: {missing}", file=sys.stderr)
        sys.exit(2)

    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    results = []
    for wid in ids:
        wl = wls[wid]
        params = wl.get("params") or {}
        mt = int(params.get("max_tokens", 256))
        temp = float(params.get("temperature", 0.0))
        rf = params.get("response_format")
        esc = min(mt * 4, a.max_escalate)
        configs = [("manifest", mt, True), ("manifest-thinking-off", mt, False),
                   (f"escalated-{esc}", esc, True)]
        rows = []
        for name, mt_c, thinking in configs:
            payload = {
                "model": model,
                "messages": [{"role": "user", "content": wl["prompt"]}],
                "max_tokens": mt_c, "temperature": temp,
            }
            if rf:
                payload["response_format"] = rf
            if not thinking:
                payload["enable_thinking"] = False
            t0 = time.perf_counter()
            status, resp = http_json(base, "/v1/chat/completions", payload, api)
            wall = time.perf_counter() - t0
            rec = {"config": name, "max_tokens": mt_c,
                   "enable_thinking": thinking, "status": status,
                   "wall_s": round(wall, 4)}
            if status == 200:
                ch = (resp.get("choices") or [{}])[0]
                text = (ch.get("message") or {}).get("content") or ""
                rec.update(usage_fields(resp))
                rec["finish_reason"] = ch.get("finish_reason")
                rec["text_head"] = text[:200]
                ok, reason = check_quality(wl, text)
                rec["quality_ok"] = ok
                rec["quality_reason"] = reason
                rec["decode_tps"] = round((rec.get("completion_tokens") or 0) / wall, 2) \
                    if wall else None
            else:
                rec["error"] = str(resp)[:200]
                rec["quality_ok"] = False
                rec["quality_reason"] = f"HTTP {status}"
            rows.append(rec)
            print(f"  [{wid} {name}] comp={rec.get('completion_tokens')} "
                  f"reasoning={rec.get('reasoning_tokens')} "
                  f"finish={rec.get('finish_reason')} "
                  f"quality={'OK' if rec['quality_ok'] else 'FAIL'} "
                  f"({rec['quality_reason']}) wall={wall:.2f}s")
        results.append({"workload": wid, "category": wl.get("category"),
                        "runs": rows})

    out = {"probe": "budget", "model": model, "workloads": results,
           "finished_utc": now()}
    out["ok"] = all(any(r.get("quality_ok") for r in w["runs"])
                    for w in results) if results else False
    write_out(a.out, out)
    print(f"budget: ok={out['ok']} (criteria reachable in >=1 config per workload)")
    return out


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(sp):
        sp.add_argument("--base-url", default="http://127.0.0.1:8000")
        sp.add_argument("--api-key", default=os.environ.get("PICO_API_KEY", ""))
        sp.add_argument("--out", required=True)

    sp = sub.add_parser("quality")
    common(sp)
    sp.add_argument("--workloads-dir", default=str(
        Path(__file__).resolve().parent.parent / "workloads"))
    sp.add_argument("--only", default=",".join(DEFAULT_QUALITY_IDS))
    sp.add_argument("--replicates", type=int, default=3)

    sp = sub.add_parser("claudecode")
    common(sp)
    sp.add_argument("--replicates", type=int, default=3)

    sp = sub.add_parser("toolquality")
    common(sp)
    sp.add_argument("--replicates", type=int, default=3)

    sp = sub.add_parser("budget")
    common(sp)
    sp.add_argument("--workloads-dir", default=str(
        Path(__file__).resolve().parent.parent / "workloads"))
    sp.add_argument("--only", default="code-programming-cpp-01,json-structured-01")
    sp.add_argument("--max-escalate", type=int, default=4096)

    a = ap.parse_args()
    if a.cmd == "quality":
        probe_quality(a)
    elif a.cmd == "claudecode":
        probe_claudecode(a)
    elif a.cmd == "toolquality":
        probe_toolquality(a)
    elif a.cmd == "budget":
        probe_budget(a)


if __name__ == "__main__":
    main()
