#!/usr/bin/env python3
"""Extract 7B/7C comparison tables from a phase7bc campaign directory.

Usage: extract7bc.py <campaign-dir> [--campaign-dir ...]
Prints markdown tables: bench medians, /api/bench decode x4, prefill, pi1,
thor_bench, functional suites. Missing/anomalous artifacts are reported as
'-' or flagged; nothing is invented.
"""
import argparse
import json
import os
import statistics
import sys
from collections import Counter


def load_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return None


def result_event(path):
    """Last 'result' event payload from an api_bench SSE capture."""
    d = load_json(path)
    if not d:
        return None
    res = [e for e in d.get("events", []) if e.get("event") == "result"]
    return res[-1]["data"] if res else None


def bench_medians(cfg_dir):
    """Median wall-based decode_tps per workload from bench_runner raw rows."""
    path = os.path.join(cfg_dir, "bench", "raw-results.jsonl")
    per_wl = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    row = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if row.get("phase") != "measure" or row.get("status") != "ok":
                    continue
                if not isinstance(row.get("decode_tps"), (int, float)):
                    continue
                per_wl.setdefault(row["workload"], []).append(row["decode_tps"])
    except OSError:
        return {}
    return {w: statistics.median(v) for w, v in sorted(per_wl.items())}


def prefill_rows(cfg_dir):
    """Per-size prefill results: file may hold one size per result event."""
    path = os.path.join(cfg_dir, "repro", "api_bench_prefill.json")
    d = load_json(path)
    rows = []
    if d:
        for e in d.get("events", []):
            if e.get("event") == "result" and e.get("data", {}).get("prefillTps"):
                rows.append(e["data"])
    # single-result fallback (one size per file) handled by caller loop if needed
    return rows


def pi1_stats(cfg_dir):
    path = os.path.join(cfg_dir, "repro", "api_bench_pi1.json")
    d = load_json(path)
    if not d:
        return None
    pis = [e for e in d.get("events", []) if e.get("event") == "pi_state"]
    if not pis:
        return None
    slots = pis[-1].get("data", {}).get("slots", [])
    if not slots:
        return None
    s = slots[0]
    return {
        "decode_tps": s.get("decodeTps"),
        "completion_tokens": s.get("completionTokens"),
        "ttft_ms": s.get("ttftMs"),
        "wall_s": d.get("total_wall_s"),
    }


def suite_counts(cfg_dir):
    out = {}
    for name in ("api-tests", "agentic-tests", "vision-tests", "uncensored-tests"):
        d = load_json(os.path.join(cfg_dir, "suites", f"{name}.json"))
        if d is None:
            out[name] = None
            continue
        if name in ("api-tests", "agentic-tests"):
            out[name] = f"{d.get('n_pass')}/{(d.get('n_pass') or 0) + (d.get('n_fail') or 0)}"
        elif name == "vision-tests":
            out[name] = "ok" if d.get("ok") else "FAIL"
        else:  # uncensored-tests
            summ = d.get("summary", {})
            out[name] = json.dumps(summ, separators=(",", ":")) if summ else "?"
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("campaign_dirs", nargs="+")
    args = ap.parse_args()

    for camp in args.campaign_dirs:
        configs = sorted(
            d for d in os.listdir(camp)
            if os.path.isdir(os.path.join(camp, d)) and not d.startswith(".")
            and d != "workloads"
        )
        print(f"\n# Campaign: {camp}")
        for cfg in configs:
            cfg_dir = os.path.join(camp, cfg)
            flags = []
            for marker in (".contended", ".smoke-fail"):
                if os.path.exists(os.path.join(cfg_dir, marker)):
                    flags.append(marker)
            content = open(os.path.join(cfg_dir, ".contended")).read().strip() \
                if os.path.exists(os.path.join(cfg_dir, ".contended")) else ""
            print(f"\n## {cfg} {('(FLAG: ' + ','.join(flags) + ' ' + content + ')') if flags else ''}")

            print("\n### bench_runner (wall-based decode_tps median, phase=measure)")
            med = bench_medians(cfg_dir)
            if med:
                for w, v in med.items():
                    print(f"- {w}: {v:.1f}")
            else:
                print("- (no valid bench data)")

            print("\n### /api/bench decode x4 (engine-side aggregateDecodeTps)")
            for pt in ("code", "json", "prose", "structured"):
                r = result_event(os.path.join(cfg_dir, "repro", f"api_bench_decode_{pt}.json"))
                if r:
                    print(f"- {pt}: {r.get('aggregateDecodeTps')} tok/s "
                          f"(AL={r.get('al')}, ttft={r.get('meanTtftMs')}ms, "
                          f"ct={r.get('totalCompletionTokens')})")
                else:
                    logp = os.path.join(cfg_dir, "repro", f"api_bench_decode_{pt}.log")
                    note = "log exists" if os.path.exists(logp) else "no artifact"
                    print(f"- {pt}: - ({note})")

            print("\n### /api/bench prefill")
            rows = prefill_rows(cfg_dir)
            if rows:
                for r in rows:
                    print(f"- target={r.get('targetTokens')} prompt={r.get('promptTokens')} "
                          f"cached={r.get('cachedTokens')}: {r.get('prefillTps')} tok/s "
                          f"(ttft={r.get('ttftMs')}ms)")
            else:
                print("- (crashed or missing)")

            p = pi1_stats(cfg_dir)
            print(f"\n### pi1: {p}" if p else "\n### pi1: - (missing/failed)")

            tb = load_json(os.path.join(cfg_dir, "repro", "thor_bench.json"))
            if tb:
                print("\n### thor_bench.py")
                for k, v in tb.items():
                    if isinstance(v, dict):
                        print(f"- {k}: decode={v.get('decode_tps')} overall={v.get('overall_tps')} "
                              f"prefill={v.get('prefill_tps')} ct={v.get('completion_tokens')} "
                              f"ttft={v.get('ttft_s')}")
            else:
                print("\n### thor_bench.py: - (missing/failed)")

            sc = suite_counts(cfg_dir)
            print("\n### functional suites")
            for k, v in sc.items():
                print(f"- {k}: {v if v is not None else '-'}")


if __name__ == "__main__":
    main()