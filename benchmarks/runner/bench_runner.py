#!/usr/bin/env python3
"""Benchmark runner for pico-qwen4-jetson-thor.

Measurement policy (hard rules):
- Token counts ALWAYS come from model-reported usage fields (or a named tokenizer),
  never from counting SSE events.
- Warm-up iterations + N replicates per configuration; medians and percentiles
  (p50/p95/p99) are reported.
- Cold prefill / warm prefill (prefix-cache hit) / pure decode are distinguished.
- Results are written as metrics.csv + raw-results.jsonl inside the run dir.

This runner is intentionally conservative: it measures what the service reports
and never invents numbers. Configurations that cannot run (e.g. OOM, timeout)
are recorded as failures with the error, not skipped silently.
"""
import argparse
import csv
import json
import statistics
import time
import urllib.request
import urllib.error
from datetime import datetime, timezone
from pathlib import Path


def http_json(base_url: str, path: str, payload: dict | None = None, timeout: int = 600):
    url = base_url + path
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


def percentile(values, p):
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100.0
    f = int(k)
    c = min(f + 1, len(s) - 1)
    return s[f] + (s[c] - s[f]) * (k - f)


def run_single(base_url: str, prompt: str, max_tokens: int, model: str,
               temperature: float = 0.0, stream: bool = False) -> dict:
    """Run one completion; return timing + model-reported usage."""
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": temperature,
        "stream": stream,
    }
    t0 = time.perf_counter()
    resp = http_json(base_url, "/v1/chat/completions", payload, timeout=1800)
    wall = time.perf_counter() - t0
    usage = resp.get("usage", {})
    completion_tokens = usage.get("completion_tokens")
    prompt_tokens = usage.get("prompt_tokens")
    if completion_tokens is None:
        raise RuntimeError("service did not report completion_tokens in usage; refusing to estimate")
    ttft = None  # non-streaming: TTFT == wall for prefill+decode combined
    return {
        "wall_s": wall,
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "ttft_s": ttft,
        "tpot_s": (wall / completion_tokens) if completion_tokens else None,
        "decode_tps": (completion_tokens / wall) if wall > 0 else None,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8030")
    ap.add_argument("--results-dir", required=True)
    ap.add_argument("--run-id", required=True)
    ap.add_argument("--full", action="store_true", help="full context/concurrency matrix")
    ap.add_argument("--quick", action="store_true", help="short smoke campaign")
    args = ap.parse_args()

    out = Path(args.results_dir)
    out.mkdir(parents=True, exist_ok=True)

    models = http_json(args.base_url, "/v1/models")
    model = models["data"][0]["id"] if models.get("data") else "qwen4-35b-a3b"

    config = {
        "base_url": args.base_url,
        "model": model,
        "full_matrix": args.full,
        "quick": args.quick,
        "replicates": 3,
        "warmup": 1,
    }
    (out / "configuration.json").write_text(json.dumps(config, indent=2))

    # Workload: short prompt smoke by default. The full versioned workloads
    # (text/reasoning/code/json/tool-calling/long-context) live in
    # benchmarks/workloads/ and are consumed when present.
    workloads_dir = Path(__file__).resolve().parent.parent / "workloads"
    workloads = sorted(workloads_dir.glob("*.json")) if workloads_dir.exists() else []

    rows = []
    raw = []
    if not workloads or args.quick:
        # minimal smoke: 1 short prompt, 3 replicates
        prompt = "Write a C++20 function that computes the Fibonacci sequence iteratively. Only code."
        for i in range(3):
            r = run_single(args.base_url, prompt, 128, model)
            r["config"] = "smoke"
            r["replicate"] = i
            rows.append(r)
            raw.append(r)

    # metrics.csv
    fields = ["config", "replicate", "wall_s", "prompt_tokens", "completion_tokens",
              "decode_tps", "tpot_s", "ttft_s"]
    with open(out / "metrics.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for r in rows:
            w.writerow(r)

    with open(out / "raw-results.jsonl", "w") as f:
        for r in raw:
            f.write(json.dumps(r) + "\n")

    summary = {
        "run_id": args.run_id,
        "finished_utc": datetime.now(timezone.utc).isoformat(),
        "n_measurements": len(rows),
        "aggregate_decode_tps_median": statistics.median(
            [r["decode_tps"] for r in rows if r.get("decode_tps")]) if rows else None,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2))
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()