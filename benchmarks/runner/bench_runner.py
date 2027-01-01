#!/usr/bin/env python3
"""Benchmark runner for efestoai-agx-thor-qwen4 (Phase 5).

Measurement policy (hard rules):
- Token counts ALWAYS come from model-reported usage fields, never from SSE
  event counts. The streaming pass is used ONLY for wall-clock TTFT timing.
- Warm-up iteration + N replicates per configuration; medians and percentiles
  (p50/p95/p99) are reported.
- Cold (prefix-cache miss) vs warm (cache hit) is distinguished via the
  model-reported `usage.prompt_tokens_details.cached_tokens` field.
- Acceptance rate (DFlash2) and cache-hit ratio are scraped from the engine's
  Prometheus /metrics endpoint (delta around each measured pass).
- Configurations that cannot run (context too long, slots unavailable, errors)
  are recorded as explicit skips/failures with the reason, never silently.

Usage:
  python3 -I bench_runner.py --base-url http://127.0.0.1:8030 \
      --results-dir <dir> --run-id <id> [--quick] [--full] [--replicates N]
"""
import argparse
import csv
import json
import os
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

METRICS_LOCK = threading.Lock()


class PowerSampler:
    """Samples tegrastats (Jetson) at 1 Hz into power.csv: VDD_GPU, VIN, temps, RAM.

    Runs without root on L4T. If tegrastats is unavailable, sampling is skipped
    and the summary records power as unavailable (never invented).
    """

    def __init__(self, path: Path, interval_ms: int = 1000):
        self.path = path
        self.interval_ms = interval_ms
        self.proc = None
        self.thread = None
        self.stop_flag = threading.Event()
        self.samples = []

    def start(self):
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
            rec = {
                "ts": ts,
                "vdd_gpu_mw": int(gpu.group(1)) if gpu else "",
                "vin_mw": int(vin.group(1)) if vin else "",
                "gpu_c": float(gput.group(1)) if gput else "",
                "cpu_c": float(cput.group(1)) if cput else "",
                "ram_used_mb": int(ram.group(1)) if ram else "",
            }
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
        return out


# ---------------------------------------------------------------- HTTP helpers

def auth_headers() -> dict:
    """Bearer auth when the service requires PICO_API_KEY (T04: the production
    profile rejects keyless requests with 401 invalid_api_key)."""
    key = os.environ.get("PICO_API_KEY", "")
    return {"Authorization": f"Bearer {key}"} if key else {}


def http_json(base_url: str, path: str, payload: dict | None = None, timeout: int = 1800):
    url = base_url + path
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {"Content-Type": "application/json", **auth_headers()}
    req = urllib.request.Request(url, data=data, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


def scrape_metrics(base_url: str) -> dict:
    """Parse the Prometheus text endpoint into {name: float} (sample values only).

    v0.14: /metrics is authenticated (401 without key) — send the Bearer so
    max_slots/max_context detection keeps working (T03/issue #23)."""
    out = {}
    try:
        req = urllib.request.Request(base_url + "/metrics", headers=auth_headers())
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
    return out


def percentile(values, p):
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100.0
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return s[f] + (s[c] - s[f]) * (k - f)


# ---------------------------------------------------------------- measurement

def run_single(base_url: str, model: str, prompt, max_tokens: int,
               temperature: float = 0.0) -> dict:
    """One non-streaming completion; timings + model-reported usage."""
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": temperature,
    }
    t0 = time.perf_counter()
    resp = http_json(base_url, "/v1/chat/completions", payload)
    wall = time.perf_counter() - t0
    usage = resp.get("usage", {}) or {}
    completion_tokens = usage.get("completion_tokens")
    prompt_tokens = usage.get("prompt_tokens")
    if completion_tokens is None:
        raise RuntimeError("service did not report completion_tokens in usage; refusing to estimate")
    cached = ((usage.get("prompt_tokens_details") or {}).get("cached_tokens")) or 0
    reasoning = ((usage.get("completion_tokens_details") or {}).get("reasoning_tokens")) or 0
    msg = resp["choices"][0]["message"]
    return {
        "wall_s": wall,
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "cached_tokens": cached,
        "reasoning_tokens": reasoning,
        "finish_reason": resp["choices"][0].get("finish_reason"),
        "text": (msg.get("content") or "")[:800],
    }


def run_ttft_stream(base_url: str, model: str, prompt, max_tokens: int) -> dict:
    """Streaming pass used ONLY for wall-clock TTFT (first delta with content
    or reasoning_content). Token counts are never taken from this pass."""
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": 0.0,
        "stream": True,
    }
    req = urllib.request.Request(base_url + "/v1/chat/completions",
                                 json.dumps(payload).encode(),
                                 {"Content-Type": "application/json", **auth_headers()})
    t0 = time.perf_counter()
    ttft = None
    n_deltas = 0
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
            n_deltas += 1
            if ttft is None and (delta.get("content") or delta.get("reasoning_content")):
                ttft = time.perf_counter() - t0
    return {"ttft_s": ttft, "n_deltas": n_deltas,
            "wall_s": time.perf_counter() - t0}


def metrics_delta(base_url: str, before: dict, after: dict, names) -> dict:
    out = {}
    for n in names:
        if n in after and n in before:
            out[n] = after[n] - before[n]
        elif n in after:
            out[n] = after[n]
    return out


# ---------------------------------------------------------------- workload io

def load_workloads(wdir: Path):
    wls = []
    for p in sorted(wdir.glob("*.json")):
        try:
            d = json.loads(p.read_text())
        except Exception as e:
            print(f"[warn] cannot parse {p.name}: {e}", file=sys.stderr)
            continue
        d["_file"] = p.name
        wls.append(d)
    return wls


def workload_content(wl: dict):
    """Build the chat message content (text or multimodal list)."""
    prompt = wl["prompt"]
    images = wl.get("images") or []
    if not images:
        return prompt
    content = [{"type": "text", "text": prompt}]
    for img in images:
        content.append({"type": "image_url", "image_url": {"url": img}})
    return content


def estimate_prompt_tokens(wl: dict) -> int:
    gen = wl.get("generation") or {}
    if gen.get("approx_tokens"):
        return int(gen["approx_tokens"])
    p = wl["prompt"]
    return len(p) // 4  # heuristic, clearly labeled; usage fields are authoritative


def needle_code(wl: dict):
    crit = ((wl.get("eval") or {}).get("criteria")) or ""
    m = re.search(r"codice esatto:\s*(\S+?)\.?\s*$", crit)
    return m.group(1).rstrip(".") if m else None


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8030")
    ap.add_argument("--results-dir", required=True)
    ap.add_argument("--run-id", required=True)
    ap.add_argument("--quick", action="store_true", help="smoke: first workload only, 1 replicate")
    ap.add_argument("--full", action="store_true", help="add the concurrency matrix (1..max_slots)")
    ap.add_argument("--replicates", type=int, default=3)
    ap.add_argument("--warmup", type=int, default=1)
    ap.add_argument("--workloads-dir", default="")
    args = ap.parse_args()

    out = Path(args.results_dir)
    out.mkdir(parents=True, exist_ok=True)
    base = args.base_url.rstrip("/")

    models = http_json(base, "/v1/models")
    model = models["data"][0]["id"] if models.get("data") else "qwen4-35b-a3b"

    m0 = scrape_metrics(base)
    max_slots = int(m0.get("pico_qwen4_max_slots", 0)) or None
    max_ctx_srv = int(m0.get("pico_qwen4_max_context_tokens", 0)) or None

    wl_dir = Path(args.workloads_dir) if args.workloads_dir else \
        Path(__file__).resolve().parent.parent / "workloads"
    workloads = load_workloads(wl_dir)
    if args.quick:
        workloads = [next((w for w in workloads if "prompt" in w), {})] or []

    replicates = 1 if args.quick else args.replicates
    warmup = 0 if args.quick else args.warmup

    config = {
        "base_url": base, "model": model, "quick": args.quick, "full": args.full,
        "replicates": replicates, "warmup": warmup,
        "max_slots_reported": max_slots, "max_context_reported": max_ctx_srv,
        "n_workloads": len(workloads),
    }
    (out / "configuration.json").write_text(json.dumps(config, indent=2))

    rows, raw, skips, failures = [], [], [], []

    power = PowerSampler(out / "power.jsonl")
    power_available = power.start()
    if not power_available:
        print("[warn] tegrastats non disponibile: power non misurato (non inventato)",
              file=sys.stderr)

    def add_row(wl, phase, replicate, rec, status="ok", note="", conc=1):
        row = {
            "workload": wl.get("id", wl.get("_file", "?")),
            "category": wl.get("category", ""),
            "phase": phase, "replicate": replicate, "concurrency": conc,
            "wall_s": round(rec.get("wall_s", 0), 4),
            "ttft_s": round(rec["ttft_s"], 4) if rec.get("ttft_s") is not None else "",
            "tpot_s": "", "decode_tps": "",
            "prompt_tokens": rec.get("prompt_tokens", ""),
            "completion_tokens": rec.get("completion_tokens", ""),
            "cached_tokens": rec.get("cached_tokens", ""),
            "reasoning_tokens": rec.get("reasoning_tokens", ""),
            "al": rec.get("al", ""),
            "status": status, "note": note,
        }
        ct = rec.get("completion_tokens") or 0
        wall = rec.get("wall_s") or 0
        ttft = rec.get("ttft_s")
        if ct and wall:
            row["decode_tps"] = round(ct / wall, 3)
            if ttft is not None and ct > 1:
                row["tpot_s"] = round((wall - ttft) / (ct - 1), 5)
        rows.append(row)
        raw.append({**{k: v for k, v in row.items()}, "detail": rec})

    # ---------------- sequential phase: per-workload warmup + replicates + TTFT
    for wl in workloads:
        wid = wl.get("id", wl.get("_file", "?"))
        if "prompt" not in wl:
            note = ("workload multi-turno (turns/tools): copertura funzionale in "
                    "tests/agentic; profiling multi-turno rinviato (profili eterogenei Fase 5)")
            skips.append({"workload": wid, "reason": note})
            add_row(wl, "skip", 0, {}, status="skip", note=note)
            print(f"[skip] {wid}: {note}")
            continue
        params = wl.get("params") or {}
        max_tokens = int(params.get("max_tokens", 256))
        est = estimate_prompt_tokens(wl)
        ctx_limit = max_ctx_srv or 262144
        if est + max_tokens > ctx_limit:
            note = (f"prompt stimato ~{est} token + max_tokens {max_tokens} > "
                    f"contesto servizio {ctx_limit}; workload rinviato a finestra dedicata")
            skips.append({"workload": wid, "reason": note})
            add_row(wl, "skip", 0, {}, status="skip", note=note)
            print(f"[skip] {wid}: {note}")
            continue

        content = workload_content(wl)
        needle = needle_code(wl)
        print(f"[run ] {wid} (est ~{est} tok, max_tokens={max_tokens}, "
              f"replicates={replicates}, warmup={warmup})")

        # warmup (excluded from stats; also warms prefix cache for cold/warm split)
        for w in range(warmup):
            try:
                before = scrape_metrics(base)
                rec = run_single(base, model, content, max_tokens,
                                float(params.get("temperature", 0.0)))
                after = scrape_metrics(base)
                d = metrics_delta(base, before, after,
                                  ["pico_qwen4_prompt_tokens_cached_total",
                                   "pico_qwen4_decode_tokens_per_step_avg"])
                rec["al"] = round(after.get("pico_qwen4_decode_tokens_per_step_avg", 0), 3)
                add_row(wl, "warmup", w, rec, note="warmup escluso dalle statistiche")
            except Exception as e:
                failures.append({"workload": wid, "phase": "warmup", "error": str(e)})
                add_row(wl, "warmup", w, {}, status="fail", note=str(e))

        # measured replicates (non-streaming: usage fields authoritative)
        walls, tps, ttfts = [], [], []
        for i in range(replicates):
            try:
                before = scrape_metrics(base)
                rec = run_single(base, model, content, max_tokens,
                                float(params.get("temperature", 0.0)))
                after = scrape_metrics(base)
                d_cached = metrics_delta(base, before, after,
                                         ["pico_qwen4_prompt_tokens_cached_total"])
                rec["metrics_cached_delta"] = d_cached.get(
                    "pico_qwen4_prompt_tokens_cached_total")
                rec["al"] = round(after.get("pico_qwen4_decode_tokens_per_step_avg", 0), 3)
                rec["phase_cache"] = "warm" if (rec.get("cached_tokens") or 0) > 0 else "cold"
                if needle:
                    rec["needle_ok"] = needle in (rec.get("text") or "")
                walls.append(rec["wall_s"])
                tps.append(rec["completion_tokens"] / rec["wall_s"] if rec["wall_s"] else 0)
                add_row(wl, "measure", i, rec)
                print(f"        rep{i}: {rec['completion_tokens']} tok in {rec['wall_s']:.2f}s "
                      f"({rec['completion_tokens']/max(rec['wall_s'],1e-9):.1f} tok/s, "
                      f"cached={rec.get('cached_tokens')}, AL={rec['al']})")
            except Exception as e:
                failures.append({"workload": wid, "phase": "measure", "replicate": i,
                                 "error": str(e)})
                add_row(wl, "measure", i, {}, status="fail", note=str(e))

        # TTFT pass (streaming; timing only)
        try:
            t = run_ttft_stream(base, model, content, max_tokens)
            if t["ttft_s"] is not None:
                ttfts.append(t["ttft_s"])
            add_row(wl, "ttft", 0, {"wall_s": t["wall_s"], "ttft_s": t["ttft_s"],
                                    "completion_tokens": ""},
                    note=f"deltas={t['n_deltas']} (solo timing, nessun conteggio token)")
        except Exception as e:
            failures.append({"workload": wid, "phase": "ttft", "error": str(e)})
            add_row(wl, "ttft", 0, {}, status="fail", note=str(e))

        # per-workload summary block
        raw.append({"_summary": wid,
                    "wall_p50": percentile(walls, 50), "wall_p95": percentile(walls, 95),
                    "decode_tps_p50": percentile(tps, 50),
                    "ttft_p50": percentile(ttfts, 50),
                    "n": len(walls)})

    # ---------------- concurrency phase (full matrix, bounded by reported slots)
    if args.full:
        levels = [c for c in range(1, (max_slots or 2) + 1)]
        with_prompt = [w for w in workloads if "prompt" in w]
        conc_wl = next((w for w in with_prompt if w.get("category") == "text"), None) \
            or next((w for w in with_prompt if estimate_prompt_tokens(w) <= 8192), None) \
            or (with_prompt[0] if with_prompt else None)
        if conc_wl is None:
            skips.append({"workload": "concurrency", "reason": "nessun workload disponibile"})
        else:
            params = conc_wl.get("params") or {}
            content = workload_content(conc_wl)
            max_tokens = int(params.get("max_tokens", 256))
            for c in levels:
                print(f"[conc] {conc_wl.get('id')} @ concurrency={c}")
                t_start = time.perf_counter()
                with ThreadPoolExecutor(max_workers=c) as ex:
                    futs = [ex.submit(run_single, base, model, content, max_tokens,
                                       float(params.get("temperature", 0.0)))
                            for _ in range(c)]
                    recs = []
                    for f in futs:
                        try:
                            recs.append(f.result())
                        except Exception as e:
                            failures.append({"workload": conc_wl.get("id"),
                                             "phase": f"concurrency={c}", "error": str(e)})
                t_end = time.perf_counter()
                tot_tok = sum(r.get("completion_tokens") or 0 for r in recs)
                agg = tot_tok / max(t_end - t_start, 1e-9)
                for i, r in enumerate(recs):
                    r["concurrency"] = c
                    add_row(conc_wl, "concurrency", i, r, conc=c,
                            note=f"agg={agg:.1f} tok/s su {c} richieste")
                raw.append({"_concurrency": {"workload": conc_wl.get("id"), "level": c,
                                             "wall_window_s": round(t_end - t_start, 3),
                                             "total_tokens": tot_tok,
                                             "agg_decode_tps": round(agg, 2)}})
            # levels above reported slots are explicit skips
            if max_slots:
                for c in range(max_slots + 1, 5):
                    skips.append({"workload": "concurrency",
                                  "reason": f"concorrenza {c} > slot servizio ({max_slots}); "
                                            "richiede finestra dedicata (R-03)"})

    # ---------------- outputs
    power.stop()
    power_stats = power.stats()

    fields = ["workload", "category", "phase", "replicate", "concurrency", "wall_s",
              "ttft_s", "tpot_s", "decode_tps", "prompt_tokens", "completion_tokens",
              "cached_tokens", "reasoning_tokens", "al", "status", "note"]
    with open(out / "metrics.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for r in rows:
            w.writerow(r)

    with open(out / "raw-results.jsonl", "w") as f:
        for r in raw:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")

    measured = [r for r in rows if r["phase"] == "measure" and r["status"] == "ok"]
    summary = {
        "run_id": args.run_id,
        "finished_utc": datetime.now(timezone.utc).isoformat(),
        "n_workloads": len(workloads),
        "n_measured": len(measured),
        "n_skips": len(skips),
        "n_failures": len(failures),
        "aggregate_decode_tps_median": statistics.median(
            [r["decode_tps"] for r in measured if r.get("decode_tps") != ""]) if measured else None,
        "power": power_stats,
        "skips": skips,
        "failures": failures,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False))
    print(json.dumps({k: summary[k] for k in
                     ("run_id", "n_workloads", "n_measured", "n_skips", "n_failures",
                      "aggregate_decode_tps_median")}, indent=2))
    if summary["n_failures"]:
        sys.exit(1)


if __name__ == "__main__":
    main()