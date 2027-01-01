#!/usr/bin/env python3
"""Unified benchmark client for EfestoAI Pico (pico-thor) and upstream vLLM.

Epic #26 / issue #27 (T01), repo xcesco/efestoai-agx-thor-qwen4. One client, one
semantic endpoint behaviour, one post-processing for both runtimes:

- EfestoAI Pico  : OpenAI-compatible API on port 8000 (Bearer key optional).
- vLLM ufficiale : OpenAI-compatible server (any port), same code path.

`vllm bench serve` is kept as the reference client (NVIDIA tutorial +
jetson-llm-benchmark skill), but it is not installed on the Odino host and
runs in a separate container; per the issue we therefore ship this minimal
stdlib-only adapter that reproduces the same definitions and the same request
calendar (num-prompts, input/output lengths, continuous arrivals at max
concurrency, warmup pass excluded from results).

Measurement policy (hard rules, inherited from bench_runner.py):
- Token counts ALWAYS come from the model-reported `usage` fields (final SSE
  chunk with stream_options.include_usage), never from SSE event counts.
- TTFT = wall time from request send to first non-empty delta.
- ITL = inter-chunk latency (chunk-level; a chunk may carry several tokens —
  documented divergence from vllm bench serve per-token ITL).
- TPOT (per-request decode estimate) = (e2e - ttft) / (completion_tokens - 1),
  only when completion_tokens > 1. Pure decode is NOT claimed unless measured
  this way; the historical `decode_tps` field of bench_runner.py (completion
  tokens / whole wall) is NOT reused as pure decode.
- Output token throughput (suite level) = total generated tokens / total
  window duration (first request start -> last request end), matching the
  NVIDIA tutorial definition ("total generated tokens / total benchmark
  time", including TTFT).
- Warmup passes are recorded (phase="warmup") and excluded from statistics.
- Errors never disappear: every request produces one raw JSONL record
  (status ok|error) and every suite summary counts them. The run exits 1 if
  anything failed, unless --allow-errors.
- Resume: completed units (suite x subset x concurrency x replicate) are
  checkpointed; re-running the same command with the same output dir and a
  matching protocol hash skips them (--force to redo, --no-resume to ignore).

Endpoint / EOS policy per suite (verified on Pico v0.14 live, see report):
- throughput : /v1/completions, max_tokens=128, ignore_eos=true (Pico's
  completions path never emits EOS anyway — output is always exactly
  max_tokens; vLLM honours ignore_eos), temperature 0.
- speedbench : /v1/chat/completions, natural termination (no ignore_eos),
  max_tokens=256 cap; finish_reason and actual completion_tokens recorded.
- longctx    : /v1/chat/completions, natural termination, max_tokens=64,
  concurrency 1; explicit cold/warm probes via usage cached_tokens.

Usage:
  PICO_API_KEY=... python3 -I benchmarks/runner/jetson_bench.py \
      --base-url http://127.0.0.1:8000 --model qwen4 \
      --suites throughput,speedbench,longctx \
      --concurrency 1,8 --replicates 3 \
      --output-dir benchmarks/results/<run-id>
"""
import argparse
import csv
import hashlib
import json
import os
import queue
import statistics
import sys
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
WORKLOADS = REPO / "benchmarks" / "workloads"
SPEEDBENCH_DIR = WORKLOADS / "speedbench"
THROUGHPUT_PROMPTS = WORKLOADS / "throughput" / "throughput_random_seed42.json"

SCHEMA = 1


# ---------------------------------------------------------------- utilities

def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def percentile(values, p):
    """Linear-interpolation percentile (same convention as bench_runner.py)."""
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100.0
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return round(s[f] + (s[c] - s[f]) * (k - f), 4)


def now_utc():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def mask(secret: str) -> str:
    if not secret:
        return "<none>"
    return secret[:4] + "..." + secret[-2:] if len(secret) > 8 else "***"


# ---------------------------------------------------------------- HTTP / SSE

def auth_headers(api_key: str) -> dict:
    return {"Authorization": f"Bearer {api_key}"} if api_key else {}


def stream_request(base_url: str, path: str, payload: dict, api_key: str,
                   timeout: float) -> dict:
    """One streaming request. Returns a raw record; never raises for HTTP or
    stream errors (they become status="error" records with partial timings)."""
    headers = {"Content-Type": "application/json", **auth_headers(api_key)}
    req = urllib.request.Request(base_url + path, json.dumps(payload).encode(),
                                 headers)
    rec = {
        "status": "ok", "error": None,
        "t_start": time.perf_counter(), "ttft_s": None, "itls_s": [],
        "n_deltas": 0, "finish_reason": None, "usage": None,
        "http_status": None,
    }
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            rec["http_status"] = r.status
            for raw in r:
                line = raw.decode("utf-8", errors="replace").strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    chunk = json.loads(data)
                except json.JSONDecodeError:
                    continue
                now = time.perf_counter()
                choices = chunk.get("choices") or []
                delta = None
                if choices:
                    delta = choices[0].get("delta") or choices[0].get("text")
                text = ""
                if isinstance(delta, str):
                    text = delta
                elif isinstance(delta, dict):
                    # reasoning deltas count as deltas (TTFT/ITL = first delta
                    # of ANY kind). Field name differs per runtime: Pico
                    # streams "reasoning_content", the official vLLM build
                    # streams "reasoning" (verified live 2026-12-27).
                    text = (delta.get("content")
                            or delta.get("reasoning_content")
                            or delta.get("reasoning") or "")
                if text:
                    rec["n_deltas"] += 1
                    if rec["ttft_s"] is None:
                        rec["ttft_s"] = now - rec["t_start"]
                    elif rec["itls_s"] is not None and rec["last_t"] is not None:
                        rec["itls_s"].append(now - rec["last_t"])
                    rec["last_t"] = now
                if choices and choices[0].get("finish_reason"):
                    rec["finish_reason"] = choices[0]["finish_reason"]
                if chunk.get("usage"):
                    rec["usage"] = chunk["usage"]
    except urllib.error.HTTPError as e:
        body = ""
        try:
            body = e.read().decode("utf-8", errors="replace")[:300]
        except Exception:
            pass
        rec["status"] = "error"
        rec["http_status"] = e.code
        rec["error"] = f"HTTP {e.code}: {body}"
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        rec["status"] = "error"
        rec["error"] = f"{type(e).__name__}: {e}"
    except Exception as e:  # stream cut mid-body, etc.
        rec["status"] = "error"
        rec["error"] = f"{type(e).__name__}: {e}"
    rec["e2e_s"] = time.perf_counter() - rec["t_start"]
    rec.pop("t_start", None)
    rec.pop("last_t", None)
    return rec


def usage_fields(rec: dict) -> dict:
    u = rec.get("usage") or {}
    det = u.get("prompt_tokens_details") or {}
    cdet = u.get("completion_tokens_details") or {}
    return {
        "prompt_tokens": u.get("prompt_tokens"),
        "completion_tokens": u.get("completion_tokens"),
        "cached_tokens": det.get("cached_tokens") or 0,
        "reasoning_tokens": cdet.get("reasoning_tokens") or 0,
    }


# ---------------------------------------------------------------- scheduler

def run_unit(prompts, *, base_url, path, model, api_key, timeout,
             concurrency, max_tokens, ignore_eos, temperature, seed) -> dict:
    """Run `len(prompts)` requests with continuous arrivals under `concurrency`
    workers (closed loop: a worker picks the next prompt as soon as it frees).
    Returns {window_s, records:[...] } where each record is one raw request."""
    q = queue.Queue()
    for i, p in enumerate(prompts):
        q.put((i, p))
    records = [None] * len(prompts)
    lock = threading.Lock()
    window = {"t0": None, "t1": None}

    def worker():
        while True:
            try:
                i, p = q.get_nowait()
            except queue.Empty:
                return
            with lock:
                if window["t0"] is None:
                    window["t0"] = time.perf_counter()
            if path == "/v1/chat/completions":
                payload = {"model": model,
                           "messages": [{"role": "user", "content": p}],
                           "max_tokens": max_tokens, "temperature": temperature,
                           "seed": seed, "stream": True,
                           "stream_options": {"include_usage": True}}
            else:
                payload = {"model": model, "prompt": p,
                           "max_tokens": max_tokens, "temperature": temperature,
                           "seed": seed, "stream": True,
                           "stream_options": {"include_usage": True}}
            if ignore_eos:
                payload["ignore_eos"] = True
            rec = stream_request(base_url, path, payload, api_key, timeout)
            rec["index"] = i
            records[i] = rec
            with lock:
                window["t1"] = time.perf_counter()

    workers = [threading.Thread(target=worker, daemon=True)
               for _ in range(max(1, concurrency))]
    t0 = time.perf_counter()
    for w in workers:
        w.start()
    for w in workers:
        w.join()
    window["t0"] = min(window["t0"] or t0, t0)
    window["t1"] = max(window["t1"] or time.perf_counter(),
                       window["t0"])
    return {"window_s": window["t1"] - window["t0"], "records": records}


# ---------------------------------------------------------------- aggregation

def aggregate(records, window_s) -> dict:
    ok = [r for r in records if r["status"] == "ok"]
    errs = [r for r in records if r["status"] == "error"]
    toks = []
    ttfts, tpots, itls, e2e = [], [], [], []
    finish = {}
    cached_total = 0
    reasoning_total = 0
    usage_missing = 0
    for r in ok:
        u = usage_fields(r)
        if u["completion_tokens"] is None:
            usage_missing += 1
            continue
        toks.append(u["completion_tokens"])
        cached_total += u["cached_tokens"]
        reasoning_total += u["reasoning_tokens"]
        if r["ttft_s"] is not None:
            ttfts.append(r["ttft_s"])
        if r["itls_s"]:
            itls.extend(r["itls_s"])
        if r["ttft_s"] is not None and u["completion_tokens"] > 1:
            tpots.append((r["e2e_s"] - r["ttft_s"]) / (u["completion_tokens"] - 1))
        e2e.append(r["e2e_s"])
        fr = r["finish_reason"] or "none"
        finish[fr] = finish.get(fr, 0) + 1
    total_tokens = sum(toks)
    return {
        "n_requests": len(records), "n_ok": len(ok), "n_error": len(errs),
        "usage_missing": usage_missing,
        "window_s": round(window_s, 4),
        "total_completion_tokens": total_tokens,
        "output_tok_s": round(total_tokens / window_s, 3) if window_s > 0 else None,
        "req_tok_s": round(len(ok) / window_s, 4) if window_s > 0 else None,
        "cached_tokens_total": cached_total,
        "reasoning_tokens_total": reasoning_total,
        "finish_reasons": finish,
        "ttft_s": {"mean": round(statistics.mean(ttfts), 4) if ttfts else None,
                    "p50": percentile(ttfts, 50), "p95": percentile(ttfts, 95),
                    "p99": percentile(ttfts, 99)},
        "tpot_s": {"mean": round(statistics.mean(tpots), 5) if tpots else None,
                    "p50": percentile(tpots, 50), "p99": percentile(tpots, 99)},
        "itl_s": {"mean": round(statistics.mean(itls), 5) if itls else None,
                   "p50": percentile(itls, 50), "p99": percentile(itls, 99)},
        "e2e_s": {"mean": round(statistics.mean(e2e), 4) if e2e else None,
                   "p50": percentile(e2e, 50), "p99": percentile(e2e, 99)},
        "errors": [r["error"] for r in errs][:10],
    }


def median_of_per_replicate(per_rep: list) -> dict:
    """Median across replicates of the scalar metrics (replicates >= 3 by
    protocol default)."""
    def med(key_fn):
        vals = [key_fn(r) for r in per_rep if key_fn(r) is not None]
        return round(statistics.median(vals), 4) if vals else None
    out = {
        "n_replicates": len({r.get("replicate") for r in per_rep}),
        "output_tok_s_median": med(lambda r: r.get("output_tok_s")),
        "output_tok_s_per_replicate": [r.get("output_tok_s") for r in per_rep],
        "ttft_s_p50_median": med(lambda r: (r.get("ttft_s") or {}).get("p50")),
        "ttft_s_p99_median": med(lambda r: (r.get("ttft_s") or {}).get("p99")),
        "tpot_s_p50_median": med(lambda r: (r.get("tpot_s") or {}).get("p50")),
        "itl_s_p50_median": med(lambda r: (r.get("itl_s") or {}).get("p50")),
        "e2e_s_p50_median": med(lambda r: (r.get("e2e_s") or {}).get("p50")),
        "n_error_total": sum(r.get("n_error", 0) for r in per_rep),
    }
    return out


# ---------------------------------------------------------------- workloads

def load_speedbench(subset: str) -> list:
    p = SPEEDBENCH_DIR / f"{subset}.jsonl"
    if not p.exists():
        raise SystemExit(f"missing frozen subset {p} "
                         "(run benchmarks/runner/freeze_speedbench.py)")
    out = []
    with open(p, encoding="utf-8") as f:
        for line in f:
            rec = json.loads(line)
            # plain prompt string: run_unit puts it verbatim into the request
            # body (T02 fix — the old (question_id, prompt) tuple was
            # serialized as a JSON array and rejected by strict servers).
            out.append(rec["prompt"])
    return out


def load_throughput_prompts() -> list:
    if not THROUGHPUT_PROMPTS.exists():
        raise SystemExit(f"missing frozen prompts {THROUGHPUT_PROMPTS} "
                         "(run benchmarks/runner/gen_throughput_prompts.py)")
    doc = json.loads(THROUGHPUT_PROMPTS.read_text())
    # plain prompt strings (see load_speedbench: no id/tuple wrapper).
    return [p["text"] for p in doc["prompts"]]


def resolve_longctx_workload(size: int) -> dict:
    """Pick the frozen long-context workload whose context_target_tokens is
    the closest to `size` (>= 90% of it when possible)."""
    cands = []
    for p in sorted(WORKLOADS.glob("longctx_*.json")):
        try:
            d = json.loads(p.read_text())
        except json.JSONDecodeError:
            continue
        t = d.get("context_target_tokens")
        if t:
            cands.append((abs(t - size) if t >= size * 0.9 else 10 ** 9 + abs(t - size),
                          t, p, d))
    if not cands:
        raise SystemExit(f"no long-context workload near {size} tokens")
    cands.sort(key=lambda c: c[0])
    return cands[0][3]


# ---------------------------------------------------------------- run state

class RunState:
    def __init__(self, args, protocol: dict, raw_path: Path,
                 checkpoints_path: Path):
        self.args = args
        self.protocol = protocol
        self.raw_path = raw_path
        self.checkpoints_path = checkpoints_path
        self.lock = threading.Lock()
        self.protocol_hash = hashlib.sha256(
            json.dumps(protocol, sort_keys=True).encode()).hexdigest()[:16]
        self.completed = set()
        if checkpoints_path.exists() and not args.no_resume and not args.force:
            try:
                cp = json.loads(checkpoints_path.read_text())
                if cp.get("protocol_hash") == self.protocol_hash:
                    self.completed = set(cp.get("completed", []))
            except json.JSONDecodeError:
                pass
        self.summary_rows = []   # one dict per completed unit (replicate level)
        self.suite_medians = {}  # (suite, subset, concurrency) -> medians

    def unit_key(self, suite, subset, concurrency, replicate):
        return f"{suite}:{subset}:{concurrency}:rep{replicate}"

    def args_base(self):
        a = self.args
        return a.base_url.rstrip("/"), a.model, resolve_api_key(a)

    def is_done(self, key):
        return key in self.completed

    def mark_done(self, key):
        with self.lock:
            self.completed.add(key)
            self.checkpoints_path.write_text(json.dumps(
                {"protocol_hash": self.protocol_hash,
                 "updated_utc": now_utc(),
                 "completed": sorted(self.completed)}, indent=1) + "\n")

    def write_raw(self, rec: dict):
        with self.lock:
            with open(self.raw_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")

    def truncate_raw(self):
        with self.lock:
            open(self.raw_path, "w").close()


# ---------------------------------------------------------------- main

def build_parser():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument("--base-url", default="http://127.0.0.1:8000")
    ap.add_argument("--model", default="qwen4", help="served model alias")
    ap.add_argument("--runtime", default="pico",
                    help="label only: pico|vllm (recorded in the manifest)")
    ap.add_argument("--api-key", default=None,
                    help="Bearer key (else env PICO_API_KEY / BENCH_API_KEY "
                         "or --key-file; never logged)")
    ap.add_argument("--key-file", default=None)
    ap.add_argument("--suites", default="throughput,speedbench,longctx")
    ap.add_argument("--speedbench-subsets", default="writing,summarization")
    ap.add_argument("--speedbench-limit", type=int, default=0,
                    help="use only the first N frozen samples per subset "
                         "(0 = all 80; for smoke/dry-runs)")
    ap.add_argument("--num-requests", type=int, default=50)
    ap.add_argument("--input-tokens", type=int, default=2048,
                    help="target input length of the throughput suite "
                         "(authoritative count from usage at run time)")
    ap.add_argument("--output-tokens", type=int, default=128)
    ap.add_argument("--speedbench-output-tokens", type=int, default=256)
    ap.add_argument("--longctx-sizes", default="32768,131072,255000")
    ap.add_argument("--longctx-output-tokens", type=int, default=64)
    ap.add_argument("--concurrency", default="1,8")
    ap.add_argument("--longctx-concurrency", type=int, default=1)
    ap.add_argument("--replicates", type=int, default=3)
    ap.add_argument("--warmup-throughput", type=int, default=10,
                    help="warmup requests per throughput pass (excluded)")
    ap.add_argument("--warmup-speedbench", type=int, default=2)
    ap.add_argument("--temperature", type=float, default=0.0)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--timeout", type=float, default=600.0)
    ap.add_argument("--output-dir", required=True)
    ap.add_argument("--force", action="store_true",
                    help="ignore existing checkpoints and rerun everything")
    ap.add_argument("--no-resume", action="store_true")
    ap.add_argument("--allow-errors", action="store_true",
                    help="exit 0 even when requests failed (still recorded)")
    ap.add_argument("--list-units", action="store_true",
                    help="print the unit calendar and exit (no requests)")
    return ap


def resolve_api_key(args) -> str:
    if args.api_key:
        return args.api_key
    if args.key_file:
        return Path(args.key_file).read_text().strip()
    return os.environ.get("PICO_API_KEY") or os.environ.get("BENCH_API_KEY") or ""


def main():
    args = build_parser().parse_args()
    api_key = resolve_api_key(args)
    base = args.base_url.rstrip("/")
    out = Path(args.output_dir)
    out.mkdir(parents=True, exist_ok=True)
    raw_path = out / "raw-results.jsonl"
    cp_path = out / "checkpoints.json"

    suites = [s.strip() for s in args.suites.split(",") if s.strip()]
    unknown = [s for s in suites
               if s not in ("throughput", "speedbench", "longctx")]
    if unknown:
        raise SystemExit(f"unknown suites: {unknown}")
    if args.replicates < 1:
        raise SystemExit("--replicates must be >= 1 (protocol default: 3)")
    concurrencies = [int(c) for c in args.concurrency.split(",") if c.strip()]

    # ---- protocol (frozen into the manifest; drives the resume hash)
    wl_checksums = {}
    for p in (THROUGHPUT_PROMPTS, SPEEDBENCH_DIR / "writing.jsonl",
              SPEEDBENCH_DIR / "summarization.jsonl"):
        if p.exists():
            wl_checksums[p.name] = sha256_file(p)
    protocol = {
        "schema": SCHEMA,
        "runtime_label": args.runtime,
        "base_url": base, "model": args.model,
        "suites": suites,
        "speedbench_subsets": args.speedbench_subsets.split(","),
        "speedbench_limit": args.speedbench_limit,
        "num_requests": args.num_requests,
        "input_tokens_target": args.input_tokens,
        "output_tokens": args.output_tokens,
        "speedbench_output_tokens": args.speedbench_output_tokens,
        "longctx_sizes": [int(s) for s in args.longctx_sizes.split(",")],
        "longctx_output_tokens": args.longctx_output_tokens,
        "concurrency": concurrencies,
        "longctx_concurrency": args.longctx_concurrency,
        "replicates": args.replicates,
        "warmup_throughput": args.warmup_throughput,
        "warmup_speedbench": args.warmup_speedbench,
        "temperature": args.temperature, "seed": args.seed,
        "timeout_s": args.timeout,
        "api_key": mask(api_key),
        "workload_checksums": wl_checksums,
    }

    state = RunState(args, protocol, raw_path, cp_path)
    if args.force or not state.is_done("__init__"):
        state.truncate_raw()
        state.mark_done("__init__")

    git = "unknown"
    try:
        import subprocess
        git = subprocess.run(["git", "-C", str(REPO), "rev-parse", "HEAD"],
                             capture_output=True, text=True,
                             timeout=10).stdout.strip() or "unknown"
    except Exception:
        pass

    manifest = {
        "schema": SCHEMA,
        "run_id": out.name,
        "started_utc": now_utc(),
        "protocol": protocol,
        "protocol_hash": state.protocol_hash,
        "git_commit": git,
        "hostname": os.uname().nodename,
        "kernel": os.uname().release,
        "python": sys.version.split()[0],
        "client": "benchmarks/runner/jetson_bench.py",
    }
    (out / "manifest.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")

    # ---- unit calendar
    units = []  # (key, runner_fn)
    for suite in suites:
        if suite == "throughput":
            prompts = load_throughput_prompts()[:args.num_requests]
            warm = prompts[:args.warmup_throughput] or prompts[:1]
            for c in concurrencies:
                for rep in range(args.replicates):
                    key = state.unit_key("throughput", "-", c, rep)
                    units.append((key, lambda c=c, rep=rep, prompts=prompts,
                                    warm=warm: run_throughput_unit(
                                        state, prompts, warm, c, rep)))
        elif suite == "speedbench":
            for subset in [s.strip() for s in args.speedbench_subsets.split(",")]:
                prompts = load_speedbench(subset)
                if args.speedbench_limit > 0:
                    prompts = prompts[:args.speedbench_limit]
                warm = prompts[:args.warmup_speedbench]
                for c in concurrencies:
                    for rep in range(args.replicates):
                        key = state.unit_key("speedbench", subset, c, rep)
                        units.append((key, lambda c=c, rep=rep, subset=subset,
                                        prompts=prompts, warm=warm:
                                        run_speedbench_unit(state, prompts,
                                                            warm, c, rep,
                                                            subset)))
        elif suite == "longctx":
            for size in [int(s) for s in args.longctx_sizes.split(",")]:
                wl = resolve_longctx_workload(size)
                for rep in range(args.replicates):
                    key = state.unit_key("longctx", str(size),
                                         args.longctx_concurrency, rep)
                    units.append((key, lambda rep=rep, wl=wl, size=size:
                                    run_longctx_unit(state, wl, size, rep)))

    if args.list_units:
        for key, _ in units:
            print(("done " if state.is_done(key) else "todo ") + key)
        return

    n_err_total = 0
    for key, fn in units:
        if state.is_done(key):
            print(f"[skip] {key} (checkpoint)")
            continue
        print(f"[run ] {key}", flush=True)
        agg = fn()
        n_err_total += agg.get("n_error", 0)
        state.mark_done(key)

    # ---- summary (JSON + CSV) from raw records
    write_summary(state, args, out, manifest, n_err_total)

    if n_err_total and not args.allow_errors:
        print(f"ERROR: {n_err_total} request errors across units "
              "(see raw-results.jsonl / summary.json)", file=sys.stderr)
        sys.exit(1)
    print(f"OK: run {out.name} finished "
          f"({n_err_total} errors{' (allowed)' if args.allow_errors else ''})")


# ---------------------------------------------------------------- units

def _emit_unit(state, suite, subset, concurrency, replicate, prompts, *,
               path, max_tokens, ignore_eos):
    """Shared unit execution: measured pass (warmup handled by the caller)."""
    base, model, api_key = state.args_base()
    res = run_unit(prompts, base_url=base, path=path, model=model,
                   api_key=api_key, timeout=state.args.timeout,
                   concurrency=concurrency, max_tokens=max_tokens,
                   ignore_eos=ignore_eos,
                   temperature=state.args.temperature, seed=state.args.seed)
    agg = aggregate(res["records"], res["window_s"])
    unit_rec = {
        "schema": SCHEMA, "kind": "unit_summary",
        "suite": suite, "subset": subset, "concurrency": concurrency,
        "replicate": replicate, "phase": "measure",
        "window_s": agg["window_s"], **agg,
    }
    state.write_raw(unit_rec)
    for i, r in enumerate(res["records"]):
        state.write_raw({"schema": SCHEMA, "kind": "request",
                         "suite": suite, "subset": subset,
                         "concurrency": concurrency, "replicate": replicate,
                         "phase": "measure", "index": i, **r})
    return agg


def _run_warmup(state, suite, subset, prompts, concurrency, replicate, *,
                path, max_tokens, ignore_eos):
    """Warmup pass: same calendar shape as the measured pass, recorded with
    phase="warmup" and excluded from the summary."""
    base, model, api_key = state.args_base()
    res = run_unit(prompts, base_url=base, path=path, model=model,
                   api_key=api_key, timeout=state.args.timeout,
                   concurrency=concurrency, max_tokens=max_tokens,
                   ignore_eos=ignore_eos, temperature=state.args.temperature,
                   seed=state.args.seed)
    agg = aggregate(res["records"], res["window_s"])
    state.write_raw({"schema": SCHEMA, "kind": "unit_summary",
                     "suite": suite, "subset": subset,
                     "concurrency": concurrency, "replicate": replicate,
                     "phase": "warmup", "window_s": agg["window_s"], **agg})
    for i, r in enumerate(res["records"]):
        state.write_raw({"schema": SCHEMA, "kind": "request",
                         "suite": suite, "subset": subset,
                         "concurrency": concurrency, "replicate": replicate,
                         "phase": "warmup", "index": i, **r})


def run_throughput_unit(state, prompts, warm_prompts, concurrency, replicate):
    _run_warmup(state, "throughput", "-", warm_prompts, concurrency, replicate,
                path="/v1/completions", max_tokens=state.args.output_tokens,
                ignore_eos=True)
    return _emit_unit(state, "throughput", "-", concurrency, replicate,
                      prompts, path="/v1/completions",
                      max_tokens=state.args.output_tokens, ignore_eos=True)


def run_speedbench_unit(state, prompts, warm_prompts, concurrency, replicate,
                        subset):
    _run_warmup(state, "speedbench", subset, warm_prompts, concurrency,
                replicate, path="/v1/chat/completions",
                max_tokens=state.args.speedbench_output_tokens,
                ignore_eos=False)
    return _emit_unit(state, "speedbench", subset, concurrency, replicate,
                      prompts, path="/v1/chat/completions",
                      max_tokens=state.args.speedbench_output_tokens,
                      ignore_eos=False)


def run_longctx_unit(state, wl, size, replicate):
    base, model, api_key = state.args_base()
    prompt = wl["prompt"]
    c = state.args.longctx_concurrency
    # explicit cold/warm probes: two identical sequential requests; the
    # classification below uses the *observed* cached_tokens, never assumed.
    out = []
    for probe in ("probe-1", "probe-2"):
        # plain prompt string (T02 fix: the (label, prompt) tuple was
        # serialized as a JSON array and rejected by strict servers).
        res = run_unit([prompt], base_url=base,
                       path="/v1/chat/completions", model=model,
                       api_key=api_key, timeout=state.args.timeout,
                       concurrency=c,
                       max_tokens=state.args.longctx_output_tokens,
                       ignore_eos=False, temperature=state.args.temperature,
                       seed=state.args.seed)
        agg = aggregate(res["records"], res["window_s"])
        u = usage_fields(res["records"][0])
        cache_state = ("warm" if (u["cached_tokens"] or 0) > 0 else "cold")
        rec = {"schema": SCHEMA, "kind": "unit_summary",
               "suite": "longctx", "subset": str(size), "concurrency": c,
               "replicate": replicate, "phase": probe,
               "workload_id": wl.get("id"), "observed_cache": cache_state,
               "window_s": agg["window_s"], **agg}
        state.write_raw(rec)
        for i, r in enumerate(res["records"]):
            state.write_raw({"schema": SCHEMA, "kind": "request",
                             "suite": "longctx", "subset": str(size),
                             "concurrency": c, "replicate": replicate,
                             "phase": probe, "index": i, **r})
        out.append((cache_state, agg))
    # the unit's reported aggregate = probe-2 (warm expected); both recorded.
    # Error policy: BOTH probes feed the run-level error total, so a probe-1
    # failure still drives exit 1 even when probe-2 succeeds (T02 defect fix).
    agg = dict(out[-1][1])
    agg["n_error"] = sum(a.get("n_error", 0) for _, a in out)
    return agg


# ---------------------------------------------------------------- outputs

def write_summary(state, args, out: Path, manifest: dict, n_err_total: int):
    units = []
    with open(state.raw_path, encoding="utf-8") as f:
        for line in f:
            rec = json.loads(line)
            if rec.get("kind") == "unit_summary" and rec.get("phase") != "warmup":
                units.append(rec)

    csv_fields = ["suite", "subset", "phase", "observed_cache",
                  "concurrency", "replicate",
                  "n_requests", "n_ok", "n_error", "window_s",
                  "output_tok_s", "total_completion_tokens",
                  "cached_tokens_total", "reasoning_tokens_total",
                  "ttft_s_p50", "ttft_s_p99", "tpot_s_p50", "itl_s_p50",
                  "e2e_s_p50", "finish_reasons", "usage_missing"]
    with open(out / "summary.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=csv_fields, extrasaction="ignore")
        w.writeheader()
        for u in units:
            w.writerow({
                "suite": u["suite"], "subset": u["subset"],
                "phase": u.get("phase"), "observed_cache": u.get("observed_cache"),
                "concurrency": u["concurrency"], "replicate": u["replicate"],
                "n_requests": u["n_requests"], "n_ok": u["n_ok"],
                "n_error": u["n_error"], "window_s": u["window_s"],
                "output_tok_s": u["output_tok_s"],
                "total_completion_tokens": u["total_completion_tokens"],
                "cached_tokens_total": u["cached_tokens_total"],
                "reasoning_tokens_total": u["reasoning_tokens_total"],
                "ttft_s_p50": (u.get("ttft_s") or {}).get("p50"),
                "ttft_s_p99": (u.get("ttft_s") or {}).get("p99"),
                "tpot_s_p50": (u.get("tpot_s") or {}).get("p50"),
                "itl_s_p50": (u.get("itl_s") or {}).get("p50"),
                "e2e_s_p50": (u.get("e2e_s") or {}).get("p50"),
                "finish_reasons": json.dumps(u.get("finish_reasons") or {}),
                "usage_missing": u.get("usage_missing"),
            })

    groups = {}
    for u in units:
        phase = "" if u.get("phase") == "measure" else u.get("phase", "")
        groups.setdefault((u["suite"], u["subset"], u["concurrency"], phase),
                          []).append(u)
    medians = {}
    for (suite, subset, c, phase), reps in sorted(groups.items()):
        key = f"{suite}/{subset}/c{c}" + (f"/{phase}" if phase else "")
        medians[key] = median_of_per_replicate(reps)
    summary = {
        "schema": SCHEMA,
        "run_id": out.name,
        "finished_utc": now_utc(),
        "runtime_label": args.runtime,
        "base_url": args.base_url.rstrip("/"),
        "model": args.model,
        "n_units_measured": len(units),
        "n_request_errors": n_err_total,
        "medians_by_unit": medians,
        "notes": [
            "output_tok_s = total generated tokens / window duration "
            "(NVIDIA tutorial definition, includes TTFT)",
            "tpot_s = (e2e - ttft)/(completion_tokens - 1): per-request decode "
            "estimate; pure decode claimed only via this field",
            "itl_s is chunk-level (a chunk may carry several tokens)",
            "token counts from usage fields only, never SSE event counts",
        ],
    }
    (out / "summary.json").write_text(
        json.dumps(summary, indent=2, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()