#!/usr/bin/env python3
"""T08 validation probes (issue #9 — 256K context and multimodality).

Companion to bench_runner.py: bench_runner covers the context ladder and the
concurrency matrix; this script covers the probes that need bespoke checks:

  needle        deterministic needle-in-haystack run(s) with usage fields,
                finish_reason and needle-recall quality check (code token
                extracted from the workload eval criteria)
  bound         context-limit semantics: (a) normal run, (b) max_tokens
                clamped by the engine so prompt+completion <= max_context,
                (c) prompt alone over the limit -> HTTP 400
  coldwarm      prefix cache: cold vs warm TTFT and cached_tokens on the
                same prompt, plus a shared-prefix pair (two questions over
                the same document)
  concurrency   C parallel requests; aggregate tok/s and engine slot
                occupancy sampled from /metrics (running / waiting)
  vision        multimodal: generated-image QA and image + full long
                context in ONE request (image tokens counted in the prompt)
  snapshot      host/container memory evidence: /proc/meminfo (incl. swap),
                docker stats, engine boot lines, selected /metrics gauges,
                tegrastats samples

Every probe writes a JSON result file (--out) and prints one summary line.
Token counts ALWAYS come from the service usage fields (never estimated);
the chars/token heuristic is only used to SIZE generated workloads.

Usage:
  python3 -I t08_probe.py <subcommand> --base-url URL [--api-key KEY] ...
Env: PICO_API_KEY (Bearer) when the service requires it.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

CODE_RE = re.compile(r"ZULU-\d+-[0-9A-F]{8}")


# ---------------------------------------------------------------- HTTP helpers

def headers(api_key: str) -> dict:
    h = {"Content-Type": "application/json"}
    if api_key:
        h["Authorization"] = f"Bearer {api_key}"
    return h


def http_json(base: str, path: str, payload: dict | None, api_key: str, timeout: int = 1800):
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


def scrape_metrics(base: str) -> dict:
    out = {}
    try:
        req = urllib.request.Request(base + "/metrics")
        with urllib.request.urlopen(req, timeout=30) as r:
            text = r.read().decode()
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
        # keep label-bearing samples we care about
        if "kv_cache_size_tokens" in line:
            m = re.search(r'kv_cache_size_tokens="(\d+)"', line)
            if m:
                out["kv_cache_size_tokens"] = float(m.group(1))
    return out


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


def one_completion(base: str, model: str, content, max_tokens: int, api_key: str,
                   temperature: float = 0.0, stream: bool = False) -> dict:
    """One chat completion. Non-streaming: usage authoritative. Streaming:
    wall-clock TTFT (first content/reasoning delta) + final usage when the
    service sends it; token counts are never taken from delta counts."""
    payload = {"model": model,
               "messages": [{"role": "user", "content": content}],
               "max_tokens": max_tokens, "temperature": temperature}
    if stream:
        payload["stream"] = True
    t0 = time.perf_counter()
    if not stream:
        status, resp = http_json(base, "/v1/chat/completions", payload, api_key)
        wall = time.perf_counter() - t0
        if status != 200:
            return {"status": status, "error": resp, "wall_s": wall}
        ch = (resp.get("choices") or [{}])[0]
        return {"status": 200, "wall_s": wall, "ttft_s": None,
                "finish_reason": ch.get("finish_reason"),
                "text": (ch.get("message") or {}).get("content") or "",
                **usage_fields(resp)}
    req = urllib.request.Request(base + "/v1/chat/completions",
                                 json.dumps(payload).encode(), headers=headers(api_key))
    ttft = None
    last = {}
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
            delta = (c.get("choices") or [{}])[0].get("delta") or {}
            if ttft is None and (delta.get("content") or delta.get("reasoning_content")):
                ttft = time.perf_counter() - t0
            ch0 = (c.get("choices") or [{}])[0]
            if ch0.get("finish_reason"):
                last["finish_reason"] = ch0["finish_reason"]
            if c.get("usage"):
                last.update(usage_fields(c))
    return {"status": 200, "wall_s": time.perf_counter() - t0, "ttft_s": ttft,
            **last}


def load_workload(path: str) -> dict:
    return json.loads(Path(path).read_text())


def needle_code(wl: dict) -> str | None:
    crit = ((wl.get("eval") or {}).get("criteria")) or ""
    m = CODE_RE.search(crit)
    return m.group(0) if m else None


def write_out(path: str, obj: dict):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps({k: obj[k] for k in obj.get("_summary_keys", []) if k in obj},
                     ensure_ascii=False))


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


# ---------------------------------------------------------------- probes

def probe_needle(a) -> dict:
    wl = load_workload(a.workload)
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    code = needle_code(wl)
    max_tokens = a.max_tokens or int((wl.get("params") or {}).get("max_tokens", 64))
    recs = []
    for phase in (["warmup"] * a.warmup) + ["measure"] * a.replicates:
        r = one_completion(base, model, wl["prompt"], max_tokens, api)
        r["phase"] = phase
        r["needle_code"] = code
        r["needle_hit"] = bool(code and code in (r.get("text") or ""))
        r["ts"] = now()
        recs.append(r)
        print(f"  [{phase}] prompt={r.get('prompt_tokens')} comp={r.get('completion_tokens')} "
              f"cached={r.get('cached_tokens')} fin={r.get('finish_reason')} "
              f"needle={'HIT' if r['needle_hit'] else 'MISS'} wall={r.get('wall_s', 0):.2f}s "
              f"text={(r.get('text') or '')[:60]!r}")
    # TTFT passes: first = cold (cache may already be warm from warmup ->
    # both recorded honestly), second = warm.
    ttfts = []
    for i in range(2):
        r = one_completion(base, model, wl["prompt"], max_tokens, api, stream=True)
        r["pass"] = i
        r["cached_tokens_note"] = "usage from final SSE chunk when present"
        ttfts.append(r)
        print(f"  [ttft{i}] ttft={r.get('ttft_s')}s wall={r.get('wall_s', 0):.2f}s "
              f"cached={r.get('cached_tokens')}")
    measured = [r for r in recs if r["phase"] == "measure"]
    ok = all(r.get("status") == 200 and r["needle_hit"] and
             (r.get("prompt_tokens") or 0) + (r.get("completion_tokens") or 0) <= 262144
             for r in measured) if measured else False
    out = {"probe": "needle", "workload": wl.get("id"), "workload_file": a.workload,
           "model": model, "max_tokens": max_tokens, "needle_code": code,
           "context_limit": 262144, "records": recs, "ttft_passes": ttfts,
           "finished_utc": now()}
    out["_summary_keys"] = ["probe", "workload", "needle_code", "max_tokens"]
    out["ok"] = ok
    out["n_measured"] = len(measured)
    out["n_needle_hit"] = sum(1 for r in measured if r["needle_hit"])
    write_out(a.out, out)
    return out


def probe_bound(a) -> dict:
    wl = load_workload(a.workload)
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    prompt = wl["prompt"]
    cases = []

    # (a) normal: prompt + max_tokens comfortably inside the context
    mt = a.max_tokens or 512
    r = one_completion(base, model, prompt, mt, api)
    r["case"] = f"a_normal_max_tokens_{mt}"
    cases.append(r)
    print(f"  [a] prompt={r.get('prompt_tokens')} comp={r.get('completion_tokens')} "
          f"fin={r.get('finish_reason')} status={r.get('status')}")

    # (b) clamp: huge max_tokens -> engine clamps so prompt+completion fits.
    # The needle question alone finishes in ~36 tokens (clamp invisible), so
    # case (b) asks an OPEN-ENDED question over the same document: the model
    # wants far more than avail = max_context - prompt - 1 tokens.
    mt_big = a.clamp_max_tokens or 4096
    marker = "END OF DOCUMENT."
    open_prompt = (prompt.split(marker, 1)[0] + marker +
                   "\n\nQuestion: Describe the document above in exhaustive "
                   "detail, covering every sentence topic in order.") \
        if marker in prompt else prompt
    r = one_completion(base, model, open_prompt, mt_big, api)
    r["case"] = f"b_clamp_max_tokens_{mt_big}"
    r["total_tokens"] = (r.get("prompt_tokens") or 0) + (r.get("completion_tokens") or 0)
    r["clamped"] = bool((r.get("completion_tokens") or 0) < mt_big)
    cases.append(r)
    print(f"  [b] requested={mt_big} prompt={r.get('prompt_tokens')} "
          f"comp={r.get('completion_tokens')} total={r.get('total_tokens')} "
          f"fin={r.get('finish_reason')} clamped={r['clamped']} "
          f"(clamp expected: total <= 262144)")

    # (c) overflow: prompt alone over the per-request limit (max_context-8)
    over_prompt = prompt + "\n\nOverflow filler paragraph. " * 400
    r = one_completion(base, model, over_prompt, 64, api)
    r["case"] = "c_prompt_overflow"
    r["prompt_chars"] = len(over_prompt)
    cases.append(r)
    print(f"  [c] status={r.get('status')} error={json.dumps(r.get('error') or {})[:220]}")

    out = {"probe": "bound", "workload": wl.get("id"), "workload_file": a.workload,
           "model": model, "cases": cases, "finished_utc": now()}
    out["_summary_keys"] = ["probe", "workload"]
    a_ok = cases[0].get("status") == 200
    # clamp proven when the run hits finish_reason=length BELOW the requested
    # budget (the engine capped max_tokens at avail = max_context-prompt-1)
    b_ok = (cases[1].get("total_tokens") or 0) <= 262144 and \
        cases[1].get("finish_reason") == "length" and cases[1].get("clamped")
    c_ok = cases[2].get("status") == 400 and \
        "context_length_exceeded" in json.dumps(cases[2].get("error") or {})
    out["ok"] = a_ok and b_ok and c_ok
    out["case_a_ok"], out["case_b_ok"], out["case_c_ok"] = a_ok, b_ok, c_ok
    write_out(a.out, out)
    return out


def probe_coldwarm(a) -> dict:
    wl = load_workload(a.workload)
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    prompt = wl["prompt"]
    mt = a.max_tokens or 256
    res = {}

    # cold vs warm: the unique tag goes at the FRONT of the prompt so the
    # engine prefix cache cannot match any earlier block (a suffix tag would
    # still hit on the shared document prefix).
    def uniq(tag: str) -> str:
        return f"[coldwarm-unique {tag}]\n" + prompt
    tag = a.unique or str(int(time.time()))
    # cold non-streaming (usage authoritative) on a fresh prompt, then the
    # SAME prompt warm; then fresh-prompt cold TTFT (streaming) and its warm
    # repeat.
    r_cold_nr = one_completion(base, model, uniq(f"{tag}-nr"), mt, api)
    r_warm_nr = one_completion(base, model, uniq(f"{tag}-nr"), mt, api)
    r_cold_tt = one_completion(base, model, uniq(f"{tag}-tt"), mt, api, stream=True)
    r_warm_tt = one_completion(base, model, uniq(f"{tag}-tt"), mt, api, stream=True)
    res["same_prompt"] = {
        "cold_nonstream": r_cold_nr, "warm_nonstream": r_warm_nr,
        "cold_stream_ttft": r_cold_tt, "warm_stream_ttft": r_warm_tt,
        "unique_tag": tag,
    }
    print(f"  [same-prompt] cold: cached={r_cold_nr.get('cached_tokens')} "
          f"wall={r_cold_nr.get('wall_s', 0):.2f}s ttft={r_cold_tt.get('ttft_s')}s | "
          f"warm: cached={r_warm_nr.get('cached_tokens')} "
          f"wall={r_warm_nr.get('wall_s', 0):.2f}s ttft={r_warm_tt.get('ttft_s')}s")

    # shared prefix: two DIFFERENT questions over the SAME document prefix.
    # The second request must reuse the document KV (cached_tokens ~ doc size).
    marker = "END OF DOCUMENT."
    if marker in prompt:
        doc, tail = prompt.split(marker, 1)
        doc = doc + marker
        q1 = tail.split("Question:", 1)[-1]
        q2 = ("Question: Repeat the LAST sentence of the document above verbatim, "
              "then answer: what does prefix caching reuse?")
        p1, p2 = doc + "\nQuestion:" + q1, doc + "\nQuestion:" + q2
        r1 = one_completion(base, model, p1, mt, api)
        r2 = one_completion(base, model, p2, mt, api)
        res["shared_prefix"] = {"q1": r1, "q2": r2,
                                "q2_cached_tokens": r2.get("cached_tokens"),
                                "q1_prompt_tokens": r1.get("prompt_tokens")}
        print(f"  [shared-prefix] q1 prompt={r1.get('prompt_tokens')} "
              f"cached={r1.get('cached_tokens')} | q2 prompt={r2.get('prompt_tokens')} "
              f"cached={r2.get('cached_tokens')} (hit expected ~ q1 prompt tokens)")
        res["shared_prefix_ok"] = bool(
            (r2.get("cached_tokens") or 0) >= 0.8 * (r1.get("prompt_tokens") or 0))
    else:
        res["shared_prefix"] = {"skipped": "no END OF DOCUMENT marker in workload"}
        res["shared_prefix_ok"] = None

    m0 = scrape_metrics(base)
    out = {"probe": "coldwarm", "workload": wl.get("id"), "workload_file": a.workload,
           "model": model, "max_tokens": mt, "unique_tag": a.unique,
           "results": res, "metrics_after": {k: v for k, v in m0.items()
                                             if k.startswith("pico_qwen4_prefix_cache_hit_ratio")
                                             or k == "pico_qwen4_prompt_tokens_cached_total"},
           "finished_utc": now()}
    out["_summary_keys"] = ["probe", "workload"]
    sp = res["same_prompt"]
    out["ok"] = bool(
        (sp["cold_nonstream"].get("cached_tokens") or 0) == 0 and
        (sp["warm_nonstream"].get("cached_tokens") or 0) > 0 and
        (sp.get("cold_stream_ttft", {}).get("ttft_s") or 9e9) >
        (sp.get("warm_stream_ttft", {}).get("ttft_s") or -1))
    write_out(a.out, out)
    return out


def probe_concurrency(a) -> dict:
    wl = load_workload(a.workload)
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    mt = int((wl.get("params") or {}).get("max_tokens", 64))
    level = a.level
    samples = []
    stop = threading.Event()

    def sampler():
        while not stop.is_set():
            m = scrape_metrics(base)
            samples.append({"ts": time.time(),
                            "running": m.get("pico_qwen4_requests_running"),
                            "waiting": m.get("pico_qwen4_requests_waiting"),
                            "in_flight": m.get("pico_qwen4_requests_in_flight")})
            time.sleep(0.25)

    th = threading.Thread(target=sampler, daemon=True)
    th.start()
    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=level) as ex:
        futs = [ex.submit(one_completion, base, model, wl["prompt"], mt, api)
                for _ in range(level)]
        recs = []
        for i, f in enumerate(futs):
            try:
                r = f.result()
            except Exception as e:  # noqa: BLE001
                r = {"status": "exc", "error": str(e)}
            r["index"] = i
            recs.append(r)
    wall = time.perf_counter() - t0
    stop.set()
    th.join(timeout=2)

    ok_recs = [r for r in recs if r.get("status") == 200]
    tot_tok = sum(r.get("completion_tokens") or 0 for r in ok_recs)
    agg = tot_tok / wall if wall else 0
    max_running = max((s["running"] or 0) for s in samples) if samples else 0
    max_waiting = max((s["waiting"] or 0) for s in samples) if samples else 0
    out = {"probe": "concurrency", "workload": wl.get("id"), "workload_file": a.workload,
           "model": model, "level": level, "wall_window_s": round(wall, 3),
           "total_completion_tokens": tot_tok, "aggregate_tps": round(agg, 2),
           "max_requests_running_observed": max_running,
           "max_requests_waiting_observed": max_waiting,
           "records": recs, "metrics_samples": samples, "finished_utc": now()}
    out["_summary_keys"] = ["probe", "level", "aggregate_tps",
                            "max_requests_running_observed",
                            "max_requests_waiting_observed"]
    out["ok"] = len(ok_recs) == level
    out["expected_max_running"] = min(level, a.slots) if a.slots else None
    write_out(a.out, out)
    return out


def probe_vision(a) -> dict:
    base, api = a.base_url, a.api_key
    model = model_id(base, api)
    from PIL import Image, ImageDraw
    import base64 as b64
    import io
    img = Image.new("RGB", (448, 448), "white")
    d = ImageDraw.Draw(img)
    d.ellipse([112, 112, 336, 336], fill="red", outline="black", width=4)
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    uri = "data:image/png;base64," + b64.b64encode(buf.getvalue()).decode()

    out = {"probe": "vision", "mode": a.mode, "model": model, "finished_utc": now()}
    if a.mode == "qa":
        r = one_completion(base, model, [
            {"type": "text", "text": "What shape and what color is the object in the "
                                     "center of this image? Answer in one short sentence."},
            {"type": "image_url", "image_url": {"url": uri}}], 512, api)
        text = (r.get("text") or "").lower()
        r["image_qa_ok"] = ("red" in text and "circle" in text)
        out["record"] = r
        out["ok"] = r.get("status") == 200 and r["image_qa_ok"]
        out["_summary_keys"] = ["probe", "mode", "image_qa_ok"]
        write_out(a.out, out)
        print(f"  [qa] status={r.get('status')} ok={r['image_qa_ok']} "
              f"prompt={r.get('prompt_tokens')} text={(r.get('text') or '')[:100]!r}")
        return out

    # longctx mode: image + FULL long-context document in one request.
    wl = load_workload(a.workload)
    code = needle_code(wl)
    q = ("Read the document, then answer TWO things in one short answer: "
         "(1) the secret access code for the vault (code only); "
         "(2) the shape and color of the object in the attached image.")
    content = [
        {"type": "text", "text": wl["prompt"].replace(
            "Question: What is the secret access code for the vault? "
            "Answer with the code only.", q)},
        {"type": "image_url", "image_url": {"url": uri}},
    ]
    # baseline without the image: the prompt_tokens delta is the image cost
    base_r = one_completion(base, model, wl["prompt"], 512, api)
    r = one_completion(base, model, content, 512, api)
    text = (r.get("text") or "").lower()
    r["needle_hit"] = bool(code and code in (r.get("text") or ""))
    r["image_ok"] = ("red" in text and "circle" in text)
    r["image_token_cost"] = (r.get("prompt_tokens") or 0) - (base_r.get("prompt_tokens") or 0)
    out["records"] = {"baseline_no_image": base_r, "image_plus_longctx": r}
    out["needle_code"] = code
    out["ok"] = (r.get("status") == 200 and r["needle_hit"] and r["image_ok"] and
                 (r.get("prompt_tokens") or 0) <= 262136)
    out["_summary_keys"] = ["probe", "mode", "needle_hit", "image_ok",
                            "image_token_cost"]
    write_out(a.out, out)
    print(f"  [longctx] status={r.get('status')} prompt={r.get('prompt_tokens')} "
          f"(image cost {r.get('image_token_cost')}) needle={'HIT' if r['needle_hit'] else 'MISS'} "
          f"image={'OK' if r['image_ok'] else 'MISS'} fin={r.get('finish_reason')} "
          f"text={(r.get('text') or '')[:120]!r}")
    return out


def probe_snapshot(a) -> dict:
    outdir = Path(a.out_dir)
    outdir.mkdir(parents=True, exist_ok=True)
    label = a.label or "snapshot"
    rec = {"probe": "snapshot", "label": label, "finished_utc": now()}

    # /proc/meminfo (full) + extracted keys (memory AND swap)
    mem = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        k, _, v = line.partition(":")
        mem[k.strip()] = v.strip()
    Path(outdir / "meminfo.txt").write_text(Path("/proc/meminfo").read_text())
    rec["meminfo"] = {k: mem.get(k) for k in
                      ("MemTotal", "MemFree", "MemAvailable", "SwapTotal",
                       "SwapFree", "SwapCached", "Buffers", "Cached")}

    # docker stats (no-stream)
    try:
        p = subprocess.run(["docker", "stats", "--no-stream", "--format",
                            "{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.PIDs}}",
                            "efestoai-thor-qwen4"],
                           capture_output=True, text=True, timeout=30)
        rec["docker_stats"] = (p.stdout.strip() or f"rc={p.returncode} {p.stderr.strip()[:200]}")
    except Exception as e:  # noqa: BLE001
        rec["docker_stats"] = f"unavailable: {e}"

    # engine boot lines from the container log (weights / engine ready / serving)
    try:
        p = subprocess.run(["docker", "logs", "efestoai-thor-qwen4"],
                           capture_output=True, text=True, timeout=60)
        boot = [l for l in (p.stdout + p.stderr).splitlines()
                if re.search(r"Weights loaded|Engine ready|Serving|PLE|LoRA|Vision", l)]
        rec["boot_lines_tail"] = boot[-12:]
    except Exception as e:  # noqa: BLE001
        rec["boot_lines_tail"] = f"unavailable: {e}"

    # selected engine metrics
    m = scrape_metrics(a.base_url)
    rec["metrics"] = {k: m.get(k) for k in
                      ("pico_qwen4_max_slots", "pico_qwen4_max_context_tokens",
                       "kv_cache_size_tokens", "pico_qwen4_prefix_cache_hit_ratio",
                       "pico_qwen4_prompt_tokens_cached_total",
                       "pico_qwen4_prompt_tokens_computed_total",
                       "pico_qwen4_uptime_seconds")}
    rec["metrics_raw_kv_line"] = None
    try:
        p = subprocess.run(["curl", "-fsS", a.base_url + "/metrics"],
                           capture_output=True, text=True, timeout=30)
        rec["metrics_raw_kv_line"] = [l for l in p.stdout.splitlines()
                                      if "kv_cache_size_tokens" in l][-1:]
    except Exception:  # noqa: BLE001
        pass

    # tegrastats: ~5 samples at 1 Hz (Jetson; nvidia-smi mem is N/A there).
    # stdbuf -oL keeps the pipe line-buffered so `timeout` TERM does not lose
    # the samples to block buffering.
    try:
        p = subprocess.run(["stdbuf", "-oL", "timeout", "6",
                            "tegrastats", "--interval", "1000"],
                           capture_output=True, text=True, timeout=15)
        lines = [l for l in p.stdout.splitlines() if l.strip()]
        rec["tegrastats_tail"] = lines[-5:] if lines else f"empty (rc={p.returncode})"
    except Exception as e:  # noqa: BLE001
        rec["tegrastats_tail"] = f"unavailable: {e}"
    try:
        p = subprocess.run(["nvidia-smi", "--query-gpu=memory.total,memory.used,memory.free",
                            "--format=csv"], capture_output=True, text=True, timeout=30)
        rec["nvidia_smi"] = p.stdout.strip()
    except Exception as e:  # noqa: BLE001
        rec["nvidia_smi"] = f"unavailable: {e}"

    rec["ok"] = rec["meminfo"].get("MemTotal") is not None
    rec["_summary_keys"] = ["probe", "label"]
    write_out(str(outdir / "snapshot.json"), rec)
    print(f"  [snapshot {label}] MemAvailable={rec['meminfo']['MemAvailable']} "
          f"SwapFree={rec['meminfo']['SwapFree']} slots={rec['metrics']['pico_qwen4_max_slots']} "
          f"kv_tokens={rec['metrics']['kv_cache_size_tokens']}")
    return rec


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(sp):
        sp.add_argument("--base-url", default="http://127.0.0.1:8000")
        sp.add_argument("--api-key", default=os.environ.get("PICO_API_KEY", ""))
        sp.add_argument("--out", required=True)

    sp = sub.add_parser("needle")
    common(sp)
    sp.add_argument("--workload", required=True)
    sp.add_argument("--replicates", type=int, default=2)
    sp.add_argument("--warmup", type=int, default=1)
    sp.add_argument("--max-tokens", type=int, default=0)

    sp = sub.add_parser("bound")
    common(sp)
    sp.add_argument("--workload", required=True)
    sp.add_argument("--max-tokens", type=int, default=0)
    sp.add_argument("--clamp-max-tokens", type=int, default=4096)

    sp = sub.add_parser("coldwarm")
    common(sp)
    sp.add_argument("--workload", required=True)
    sp.add_argument("--max-tokens", type=int, default=256)
    sp.add_argument("--unique", default="", help="tag appended to force a cold prompt")

    sp = sub.add_parser("concurrency")
    common(sp)
    sp.add_argument("--workload", required=True)
    sp.add_argument("--level", type=int, required=True)
    sp.add_argument("--slots", type=int, default=0,
                    help="configured slots (for expected_max_running annotation)")

    sp = sub.add_parser("vision")
    common(sp)
    sp.add_argument("--mode", choices=["qa", "longctx"], default="qa")
    sp.add_argument("--workload", default="")

    sp = sub.add_parser("snapshot")
    sp.add_argument("--base-url", default="http://127.0.0.1:8000")
    sp.add_argument("--out-dir", required=True)
    sp.add_argument("--label", default="")

    a = ap.parse_args()
    if a.cmd == "needle":
        probe_needle(a)
    elif a.cmd == "bound":
        probe_bound(a)
    elif a.cmd == "coldwarm":
        probe_coldwarm(a)
    elif a.cmd == "concurrency":
        probe_concurrency(a)
    elif a.cmd == "vision":
        if a.mode == "longctx" and not a.workload:
            ap.error("vision --mode longctx requires --workload")
        probe_vision(a)
    elif a.cmd == "snapshot":
        probe_snapshot(a)


if __name__ == "__main__":
    main()