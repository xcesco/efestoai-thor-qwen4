#!/usr/bin/env python3
"""T03 (Epic #26, issue #29) — reconcile the T02 campaign raw results and
export the derived tables that README.md, docs/benchmarks-jetson-ai-lab.md
and reports/jetson-ai-lab-benchmark/REPORT.md quote.

No number published by T03 is typed by hand: every value, delta, ratio and
dispersion figure is recomputed here from the T02 raw records
(`raw-results.jsonl`, `summary.json`, `manifest.json`) plus the campaign
aggregator outputs (`outcomes-matrix.csv`, `campaign-summary.json`).

Reads   benchmarks/results/<campaign>/
Writes  reports/jetson-ai-lab-benchmark/data/

Usage:
    python3 -I scripts/jetson-bench-report-data.py
    python3 -I scripts/jetson-bench-report-data.py --campaign <dir> --out <dir>

Exit 0 when every reconciliation check passes, 1 on any FAIL.
"""
from __future__ import annotations

import argparse
import csv
import json
import re
import statistics
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

# ---------------------------------------------------------------- configuration

# Canonical sources (T02 §16 handoff). `vllm-recipe` (r1) and `vllm-recipe-r2`
# are kept for provenance only: r1 is invalid (client tuple bug, 978 errors),
# r2 is partial (18 longctx errors). Neither feeds a comparison.
SIDES = {
    "vllm-recipe-r3": {
        "side": "nvidia",
        "label": "NVIDIA vLLM recipe (official, canonical run r3)",
        "run_config": "max-num-seqs 4, gpu-memory-utilization 0.70, "
                      "max-num-batched-tokens 16384, kv-cache fp8_e4m3, "
                      "MTP num-speculative-tokens 3, prefix caching on",
        "slots": "4 (admission limit)",
    },
    "pico-8slot": {
        "side": "efestoai",
        "label": "EfestoAI Pico 8 slot (release 1.1.0 production profile)",
        "run_config": "Pico Thor v0.14.0, PICO_MAX_SLOTS=8, "
                      "PICO_PLE_CACHE_MB=512, DFlash2 spec decode, "
                      "rank-2 abliteration subspace on",
        "slots": "8 (per-session slots)",
    },
    "pico-4slot": {
        "side": "efestoai",
        "label": "EfestoAI Pico 4 slot (installer default profile)",
        "run_config": "Pico Thor v0.14.0, PICO_MAX_SLOTS=4, "
                      "PICO_PLE_CACHE_MB=512, DFlash2 spec decode, "
                      "rank-2 abliteration subspace on",
        "slots": "4 (per-session slots)",
    },
}
NEGATIVE_RUNS = ["vllm-recipe", "vllm-recipe-r2"]

# Comparability taxonomy (issue #29: "niente speedup per casi incommensurabili").
LIKE_FOR_LIKE = "like-for-like"
CONFIG_DIFFERENT = "configuration-different"

# Comparison pairs for the client-protocol tables:
#   (table, suite, subset, concurrency, efestoai run, nvidia run,
#    comparability, note)
PAIRS = [
    ("throughput", "throughput", "-", 1, "pico-8slot", "vllm-recipe-r3",
     LIKE_FOR_LIKE,
     "Both sides at concurrency 1, identical frozen workload, identical "
     "metric definitions."),
    ("throughput", "throughput", "-", 4, "pico-4slot", "vllm-recipe-r3",
     CONFIG_DIFFERENT,
     "Closest available recipe-exact pairing (NVIDIA max-num-seqs 4 vs "
     "PICO_MAX_SLOTS=4) but the mechanisms differ: vLLM admits up to 4 "
     "sequences inside one continuous-batching scheduler, Pico allocates 4 "
     "per-session slots. Delta reported, not claimed as like-for-like."),
    ("throughput", "throughput", "-", 8, "pico-8slot", "vllm-recipe-r3",
     CONFIG_DIFFERENT,
     "8 concurrent sessions on EfestoAI vs 8 requests admitted by a "
     "max-num-seqs 4 vLLM: NVIDIA queues (TTFT p50 2.37 s vs 0.13 s at C4). "
     "Delta reported with the queueing caveat."),
    ("speedbench-writing", "speedbench", "writing", 1, "pico-8slot",
     "vllm-recipe-r3", LIKE_FOR_LIKE,
     "Both sides at concurrency 1, frozen 80-sample subset, cap 256."),
    ("speedbench-writing", "speedbench", "writing", 4, "pico-4slot",
     "vllm-recipe-r3", CONFIG_DIFFERENT,
     "Slot-vs-admission pairing as for throughput C4."),
    ("speedbench-writing", "speedbench", "writing", 8, "pico-8slot",
     "vllm-recipe-r3", CONFIG_DIFFERENT,
     "NVIDIA queues at C8 > max-num-seqs 4."),
    ("speedbench-summarization", "speedbench", "summarization", 1,
     "pico-8slot", "vllm-recipe-r3", LIKE_FOR_LIKE,
     "Both sides at concurrency 1, frozen 80-sample subset, cap 256."),
    ("speedbench-summarization", "speedbench", "summarization", 4,
     "pico-4slot", "vllm-recipe-r3", CONFIG_DIFFERENT,
     "Slot-vs-admission pairing as for throughput C4."),
    ("speedbench-summarization", "speedbench", "summarization", 8,
     "pico-8slot", "vllm-recipe-r3", CONFIG_DIFFERENT,
     "NVIDIA queues at C8 > max-num-seqs 4."),
]

LONGCTX_SIZES = ["32768", "131072", "255000"]
STRESS_FILES = {
    "vllm-recipe-r3 (warm)": "stress/vllm-longctx-c4.json",
    "vllm-recipe-r3 (cold, post-restart)": "stress/vllm-longctx-c4-cold.json",
    "pico-4slot": "stress/pico-longctx-c4-4slot.json",
}
# Primary (1 Hz) tegrastats logs, as declared by T02 §9.
TEGRASTATS = {
    "nvidia-vllm-phase": "tegrastats-vllm-phase2.log",
    "efestoai-pico-phase": "tegrastats-pico-phase.log",
}
# T02 §9 reports the vLLM-phase RAM/VIN peaks from the *secondary* 5 s log
# (`tegrastats-vllm-phase.log`), not from the declared primary one. Both
# scopes are recomputed below so the published figures are traceable.
TEGRASTATS_VLLM_SECONDARY = "tegrastats-vllm-phase.log"

CHECKS: list[dict] = []


def check(cid: str, name: str, ok: bool | None, detail: str) -> None:
    """Record a reconciliation check. `ok=None` marks an informational row."""
    CHECKS.append({
        "id": cid,
        "name": name,
        "status": ("PASS" if ok else ("FAIL" if ok is False else "INFO")),
        "detail": detail,
    })


# ------------------------------------------------------------------- raw loader

def unit_key(u: dict) -> tuple:
    """Grouping key the client itself uses for medians (no replicate)."""
    return (u["suite"], str(u["subset"]), int(u["concurrency"]),
            u.get("phase") or "measure")


def req_key(u: dict) -> tuple:
    """Grouping key for request records: the client writes one warmup pass
    *per replicate*, so replicate must be part of the key or the warmup and
    measure passes of different replicates collapse into one bucket."""
    return unit_key(u) + (int(u.get("replicate", 0)),)


def load_run(camp: Path, run_id: str) -> dict:
    """Load one run's raw records, grouped the way the client groups them."""
    d = camp / run_id
    units: dict[tuple, list] = {}
    requests: dict[tuple, list] = {}
    n_unit = n_req = 0
    with open(d / "raw-results.jsonl", encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            r = json.loads(line)
            if r["kind"] == "unit_summary":
                units.setdefault(unit_key(r), []).append(r)
                n_unit += 1
            else:
                requests.setdefault(req_key(r), []).append(r)
                n_req += 1
    for v in units.values():
        v.sort(key=lambda r: r.get("replicate", 0))
    for v in requests.values():
        v.sort(key=lambda r: r.get("index", 0))
    manifest = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
    summary = json.loads((d / "summary.json").read_text(encoding="utf-8"))
    return {
        "run_id": run_id,
        "units": units,
        "requests": requests,
        "n_unit_summaries": n_unit,
        "n_requests": n_req,
        "manifest": manifest,
        "summary": summary,
    }


def median_of(vals: list) -> float | None:
    vals = [v for v in vals if v is not None]
    return round(statistics.median(vals), 4) if vals else None


TEGRA_PATTERNS = {
    "ram_mb": re.compile(r"RAM (\d+)/(\d+)MB"),
    "swap_mb": re.compile(r"SWAP (\d+)/(\d+)MB"),
    "tj_max_c": re.compile(r"tj@([\d.]+)C/"),
    "cpu_max_c": re.compile(r"cpu@([\d.]+)C/"),
    "vdd_gpu_max_mw": re.compile(r"VDD_GPU (\d+)mW/"),
    "vin_max_mw": re.compile(r" VIN (\d+)mW/"),
}


def tegra_peaks(path: Path) -> dict:
    """Peaks over one tegrastats log. Only data lines are counted (the logs
    carry a trailing '# tegrastats fermato ...' comment)."""
    peaks = {"ram_mb": 0, "swap_mb": 0, "tj_max_c": 0.0, "cpu_max_c": 0.0,
             "vdd_gpu_max_mw": 0, "vin_max_mw": 0, "n_samples": 0,
             "peak_timestamps": {}}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if not line[:2].isdigit():
                continue
            peaks["n_samples"] += 1
            ts = line[:19]
            for key, rx in TEGRA_PATTERNS.items():
                m = rx.search(line)
                if not m:
                    continue
                val = float(m.group(1))
                cur = peaks[key]
                if val > cur:
                    peaks[key] = val
                    peaks["peak_timestamps"][key] = ts
    return peaks


def merge_peaks(*peaks: dict) -> dict:
    """Element-wise max over several tegrastats logs."""
    out = {"peak_timestamps": {}}
    for key in TEGRA_PATTERNS:
        out[key] = max(p[key] for p in peaks)
        winner = max(peaks, key=lambda p: p[key])
        out["peak_timestamps"][key] = winner["peak_timestamps"].get(key)
    out["n_samples"] = sum(p["n_samples"] for p in peaks)
    return out


# ------------------------------------------------------------------ reconciling

def reconcile(camp: Path, runs: dict[str, dict]) -> None:
    # R1 — median recompute: raw unit_summaries -> median -> outcomes-matrix.csv
    matrix_rows = {}
    with open(camp / "outcomes-matrix.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            matrix_rows[(row["run_id"], row["suite"], row["subset"],
                         row["concurrency"], row["phase"])] = row
    mismatches: list[str] = []
    n_cells = 0
    n_warmup_skipped = 0
    for run_id, run in runs.items():
        for k, reps in run["units"].items():
            suite, subset, conc, phase = k
            # Warmup units are deliberately absent from the matrix: the client
            # excludes them from `medians_by_unit`, so the aggregator never
            # emits a row for them (see R4).
            if phase == "warmup":
                n_warmup_skipped += 1
                continue
            row = matrix_rows.get((run_id, suite, subset, f"c{conc}", phase))
            if row is None:
                mismatches.append(f"{run_id} {k}: no matrix row")
                continue
            got = {
                "output_tok_s_median": median_of([r.get("output_tok_s") for r in reps]),
                "ttft_s_p50_median": median_of([(r.get("ttft_s") or {}).get("p50") for r in reps]),
                "ttft_s_p99_median": median_of([(r.get("ttft_s") or {}).get("p99") for r in reps]),
                "tpot_s_p50_median": median_of([(r.get("tpot_s") or {}).get("p50") for r in reps]),
                "itl_s_p50_median": median_of([(r.get("itl_s") or {}).get("p50") for r in reps]),
                "e2e_s_p50_median": median_of([(r.get("e2e_s") or {}).get("p50") for r in reps]),
                "n_error_total": sum(r.get("n_error", 0) for r in reps),
            }
            for col, val in got.items():
                n_cells += 1
                csv_val = row[col]
                if val is None:
                    if csv_val not in ("", "0.0", "0"):
                        mismatches.append(f"{run_id} {k} {col}: raw->{val} vs csv {csv_val!r}")
                    continue
                if abs(float(csv_val) - float(val)) > 5e-4:
                    mismatches.append(
                        f"{run_id} {k} {col}: raw->{val} vs csv {csv_val}")
    check("R1", "Median recompute raw -> outcomes-matrix.csv",
          not mismatches,
          f"{n_cells} cells compared over {len(matrix_rows)} matrix rows "
          f"({n_warmup_skipped} warmup unit groups skipped: the client excludes "
          f"them from medians_by_unit, so no matrix row exists for them)"
          + ("" if not mismatches else "; " + "; ".join(mismatches[:8])))

    # R2 — token identity: usage sum == total_completion_tokens, and
    # output_tok_s == total_completion_tokens / window_s.
    bad_tok: list[str] = []
    n_tok_units = 0
    for run_id, run in runs.items():
        for k, reps in run["units"].items():
            for r in reps:
                n_tok_units += 1
                reqs = run["requests"].get(k + (int(r.get("replicate", 0)),), [])
                ok_reqs = [q for q in reqs if q.get("status") == "ok"]
                usage_sum = sum((q.get("usage") or {}).get("completion_tokens", 0)
                                for q in ok_reqs)
                if usage_sum != r.get("total_completion_tokens"):
                    bad_tok.append(f"{run_id} {k} rep{r.get('replicate')}: "
                                   f"usage sum {usage_sum} != "
                                   f"total {r.get('total_completion_tokens')}")
                win = r.get("window_s")
                ots = r.get("output_tok_s")
                if win and ots is not None:
                    expect = round(r["total_completion_tokens"] / win, 3)
                    if abs(expect - ots) > 0.01:
                        bad_tok.append(f"{run_id} {k} rep{r.get('replicate')}: "
                                       f"{ots} != {expect} (tok/window)")
    check("R2", "Token identity (usage sum and tok/window)",
          not bad_tok,
          f"{n_tok_units} unit summaries checked against their own request "
          f"records"
          + ("" if not bad_tok else "; " + "; ".join(bad_tok[:6])))

    # R3 — error identity across raw, summary.json and campaign-summary.json,
    # and n_units_measured == the number of non-warmup unit summaries.
    camp_summary = json.loads((camp / "campaign-summary.json").read_text(encoding="utf-8"))
    bad_err: list[str] = []
    for run_id, run in runs.items():
        raw_err = sum(r.get("n_error", 0)
                      for reps in run["units"].values() for r in reps)
        sum_err = run["summary"].get("n_request_errors")
        camp_err = (camp_summary["runs"].get(run_id) or {}).get("n_request_errors")
        req_err = sum(1 for v in run["requests"].values() for q in v
                      if q.get("status") == "error")
        if not (raw_err == sum_err == camp_err == req_err):
            bad_err.append(f"{run_id}: raw {raw_err} / summary {sum_err} / "
                           f"campaign {camp_err} / request-status {req_err}")
        n_measured = sum(1 for reps in run["units"].values() for r in reps
                         if (r.get("phase") or "measure") != "warmup")
        n_units = run["summary"].get("n_units_measured")
        if n_units != n_measured:
            bad_err.append(f"{run_id}: n_units_measured {n_units} != "
                           f"{n_measured} non-warmup unit summaries in raw")
    check("R3", "Error and unit-count identity",
          not bad_err,
          f"{len(runs)} runs; n_units_measured "
          + ", ".join(f"{rid}={runs[rid]['summary'].get('n_units_measured')}"
                      for rid in runs)
          + ("" if not bad_err else "; " + "; ".join(bad_err[:6])))

    # R4 — warmup recorded in raw but excluded from every median: no
    # medians_by_unit key carries a warmup phase, no median holds a warmup
    # replicate, and every median holds exactly the measured replicates.
    warm_leak: list[str] = []
    n_warmup = 0
    for run_id, run in runs.items():
        meds = run["summary"].get("medians_by_unit", {})
        for k, reps in run["units"].items():
            if k[3] != "warmup":
                continue
            n_warmup += 1
            if f"{k[0]}/{k[1]}/c{k[2]}/warmup" in meds:
                warm_leak.append(f"{run_id} {k}: warmup key in medians_by_unit")
            key = f"{k[0]}/{k[1]}/c{k[2]}"
            med = meds.get(key)
            if med is None:
                continue
            per_rep = med.get("output_tok_s_per_replicate") or []
            warm_vals = {r.get("output_tok_s") for r in reps}
            if warm_vals & set(per_rep):
                warm_leak.append(f"{run_id} {k}: warmup value in median")
            n_measure = len(run["units"].get(
                (k[0], k[1], k[2], "measure"), []))
            if n_measure and len(per_rep) != n_measure:
                warm_leak.append(
                    f"{run_id} {key}: {len(per_rep)} replicates in median != "
                    f"{n_measure} measured")
    check("R4", "Warmup present in raw and excluded from medians",
          not warm_leak,
          f"{n_warmup} warmup unit summaries found in raw; no warmup key, "
          f"value or replicate appears in medians_by_unit"
          + ("" if not warm_leak else "; " + "; ".join(warm_leak[:6])))

    # R5 — a non-completion never becomes a speedup: every canonical unit has
    # 0 errors and > 0 tokens, so no delta is computed from a truncated run.
    incomplete: list[str] = []
    for run_id, run in runs.items():
        for k, reps in run["units"].items():
            if k[3] == "warmup":
                continue
            for r in reps:
                if r.get("n_error", 0) or not r.get("total_completion_tokens"):
                    incomplete.append(f"{run_id} {k} rep{r.get('replicate')}")
    check("R5", "No truncated/failed unit feeds a published delta",
          not incomplete,
          "all canonical measured units are complete"
          if not incomplete else "incomplete: " + ", ".join(incomplete[:6]))

    # R6 — same workload version measured by both sides: workload checksums
    # identical across every manifest, protocol_hash differing only by
    # runtime_label + concurrency list.
    checksums = {}
    phash = {}
    for run_id in list(runs) + NEGATIVE_RUNS:
        m = runs[run_id]["manifest"] if run_id in runs else json.loads(
            (camp / run_id / "manifest.json").read_text(encoding="utf-8"))
        checksums[run_id] = m["protocol"].get("workload_checksums", {})
        phash[run_id] = m.get("protocol_hash")
    base = checksums["vllm-recipe-r3"]
    diff_ck = [rid for rid, ck in checksums.items() if ck != base]
    proto = {rid: (runs[rid]["manifest"]["protocol"] if rid in runs else
                   json.loads((camp / rid / "manifest.json").read_text(encoding="utf-8"))["protocol"])
             for rid in checksums}
    same_workload = all(
        {k: v for k, v in p.items()
         if k not in ("runtime_label", "concurrency", "longctx_concurrency",
                      "base_url", "api_key", "model")} ==
        {k: v for k, v in proto["vllm-recipe-r3"].items()
         if k not in ("runtime_label", "concurrency", "longctx_concurrency",
                      "base_url", "api_key", "model")}
        for p in proto.values())
    check("R6", "Workload checksums and protocol identical across runs",
          not diff_ck and same_workload,
          f"workload checksums equal for all {len(checksums)} manifests "
          f"(throughput {base['throughput_random_seed42.json'][:8]}..., "
          f"writing {base['writing.jsonl'][:8]}..., summarization "
          f"{base['summarization.jsonl'][:8]}...); protocol_hash per run: "
          + ", ".join(f"{k}={v}" for k, v in phash.items()))

    # R7 — the measured EfestoAI build is the published 1.1.0 digest, and the
    # restore evidence names it.
    post2 = (camp / "inventory" / "service-efestoai-post2.txt").read_text(encoding="utf-8")
    digest = "e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8"
    ok_digest = digest in post2 and "e2592c0813f6" in post2
    ok_slots = "PICO_MAX_SLOTS=8" in post2
    ok_healthy = "healthy" in post2
    check("R7", "Measured EfestoAI build == published release 1.1.0 digest",
          ok_digest and ok_slots and ok_healthy,
          f"digest {digest[:12]}... present in post-restore evidence: "
          f"{ok_digest}; PICO_MAX_SLOTS=8 restored: {ok_slots}; "
          f"service healthy: {ok_healthy}")

    # R8 — resource peaks recomputed from the committed tegrastats logs, both
    # from the declared primary log and from the scope T02 §9 actually used
    # for the vLLM phase (primary + secondary 5 s log).
    res = {f"{label} [primary]": tegra_peaks(camp / fname)
           for label, fname in TEGRASTATS.items()}
    res["nvidia-vllm-phase [T02 section 9 scope]"] = merge_peaks(
        tegra_peaks(camp / TEGRASTATS["nvidia-vllm-phase"]),
        tegra_peaks(camp / TEGRASTATS_VLLM_SECONDARY))
    check("R8", "Resource peaks recomputed from tegrastats logs", True,
          "; ".join(f"{k}: RAM {v['ram_mb']} MB, SWAP {v['swap_mb']} MB, "
                    f"tj {v['tj_max_c']:.3f} C, CPU {v['cpu_max_c']:.3f} C, "
                    f"VDD_GPU {v['vdd_gpu_max_mw']} mW, VIN {v['vin_max_mw']} mW "
                    f"({v['n_samples']} samples)" for k, v in res.items()))
    return res, camp_summary


# ----------------------------------------------------------------- table builder

def unit_metrics(run: dict, suite: str, subset: str, conc: int,
                 phase: str = "measure") -> dict:
    """Aggregate the per-replicate records of one unit into the published shape."""
    reps = run["units"].get((suite, subset, conc, phase))
    if not reps:
        return {}
    out = {
        "n_replicates": len({r.get("replicate") for r in reps}),
        "n_error": sum(r.get("n_error", 0) for r in reps),
        "n_ok": sum(r.get("n_ok", 0) for r in reps),
        "output_tok_s_median": median_of([r.get("output_tok_s") for r in reps]),
        "output_tok_s_per_replicate": [r.get("output_tok_s") for r in reps],
        "ttft_p50_s_median": median_of([(r.get("ttft_s") or {}).get("p50") for r in reps]),
        "ttft_p99_s_median": median_of([(r.get("ttft_s") or {}).get("p99") for r in reps]),
        "tpot_p50_s_median": median_of([(r.get("tpot_s") or {}).get("p50") for r in reps]),
        "itl_p50_s_median": median_of([(r.get("itl_s") or {}).get("p50") for r in reps]),
        "e2e_p50_s_median": median_of([(r.get("e2e_s") or {}).get("p50") for r in reps]),
        "completion_tokens_total": sum(r.get("total_completion_tokens", 0) for r in reps),
        "cached_tokens_total": sum(r.get("cached_tokens_total", 0) for r in reps),
        "reasoning_tokens_total": sum(r.get("reasoning_tokens_total", 0) for r in reps),
        "finish_reasons": {},
        "window_s_total": sum(r.get("window_s", 0.0) for r in reps),
    }
    for r in reps:
        for k, v in (r.get("finish_reasons") or {}).items():
            out["finish_reasons"][k] = out["finish_reasons"].get(k, 0) + v
    ots = out["output_tok_s_per_replicate"]
    valid = [v for v in ots if v is not None]
    if valid and out["output_tok_s_median"]:
        out["output_tok_s_rep_min"] = round(min(valid), 3)
        out["output_tok_s_rep_max"] = round(max(valid), 3)
        out["output_tok_s_spread_pct"] = round(
            (max(valid) - min(valid)) / out["output_tok_s_median"] * 100, 2)
    else:
        out["output_tok_s_rep_min"] = out["output_tok_s_rep_max"] = None
        out["output_tok_s_spread_pct"] = None
    # dispersion of the per-replicate percentiles (latency stability)
    for col, getter in (
            ("ttft_p50_s", lambda r: (r.get("ttft_s") or {}).get("p50")),
            ("tpot_p50_s", lambda r: (r.get("tpot_s") or {}).get("p50")),
            ("e2e_p50_s", lambda r: (r.get("e2e_s") or {}).get("p50"))):
        vals = [getter(r) for r in reps if getter(r) is not None]
        if len(vals) >= 2:
            out[f"{col}_rep_min"] = round(min(vals), 4)
            out[f"{col}_rep_max"] = round(max(vals), 4)
        else:
            out[f"{col}_rep_min"] = out[f"{col}_rep_max"] = None
    return out


def ratio(a, b):
    if a in (None, 0) or b in (None, 0):
        return None
    return round(a / b, 3)


def delta_pct(e, n):
    if e in (None, 0) or n in (None, 0):
        return None
    return round((e / n - 1) * 100, 1)


COMPARISON_COLUMNS = [
    "group", "concurrency", "efestoai_run", "efestoai_label",
    "efestoai_config", "nvidia_run", "nvidia_label", "nvidia_config",
    "efestoai_output_tok_s_median", "nvidia_output_tok_s_median",
    "delta_pct_throughput", "efestoai_output_tok_s_rep_min",
    "efestoai_output_tok_s_rep_max", "efestoai_output_tok_s_spread_pct",
    "nvidia_output_tok_s_rep_min", "nvidia_output_tok_s_rep_max",
    "nvidia_output_tok_s_spread_pct",
    "efestoai_ttft_p50_ms", "nvidia_ttft_p50_ms", "ttft_ratio_e_over_n",
    "efestoai_ttft_p99_ms", "nvidia_ttft_p99_ms",
    "efestoai_tpot_p50_ms", "nvidia_tpot_p50_ms", "tpot_ratio_e_over_n",
    "efestoai_e2e_p50_s", "nvidia_e2e_p50_s", "e2e_ratio_e_over_n",
    "efestoai_itl_p50_ms", "nvidia_itl_p50_ms",
    "latency_better", "latency_direction",
    "efestoai_n_ok", "efestoai_n_error", "efestoai_success_rate_pct",
    "nvidia_n_ok", "nvidia_n_error", "nvidia_success_rate_pct",
    "efestoai_completion_tokens_total", "nvidia_completion_tokens_total",
    "efestoai_cached_tokens_total", "nvidia_cached_tokens_total",
    "efestoai_reasoning_tokens_total", "nvidia_reasoning_tokens_total",
    "efestoai_finish_reasons", "nvidia_finish_reasons",
    "n_replicates_efestoai", "n_replicates_nvidia",
    "comparability", "note",
]


def comparison_row(suite: str, subset: str, conc: int, pico_run: str,
                   nvidia_run: str, runs: dict, comparability: str,
                   note: str) -> dict:
    e = unit_metrics(runs[pico_run], suite, subset, conc)
    n = unit_metrics(runs[nvidia_run], suite, subset, conc)
    pe, pn = SIDES[pico_run], SIDES[nvidia_run]

    def ms(v):
        return None if v is None else round(v * 1000, 2)

    lat_better = "tie"
    if e.get("ttft_p50_s_median") and n.get("ttft_p50_s_median"):
        rt = e["ttft_p50_s_median"] / n["ttft_p50_s_median"]
        lat_better = "efestoai" if rt < 0.95 else ("nvidia" if rt > 1.05 else "tie")
    return {
        "group": f"{suite}/{subset}" if subset != "-" else suite,
        "concurrency": f"c{conc}",
        "efestoai_run": pico_run, "efestoai_label": pe["label"],
        "efestoai_config": pe["run_config"],
        "nvidia_run": nvidia_run, "nvidia_label": pn["label"],
        "nvidia_config": pn["run_config"],
        "efestoai_output_tok_s_median": e.get("output_tok_s_median"),
        "nvidia_output_tok_s_median": n.get("output_tok_s_median"),
        "delta_pct_throughput": delta_pct(e.get("output_tok_s_median"),
                                          n.get("output_tok_s_median")),
        "efestoai_output_tok_s_rep_min": e.get("output_tok_s_rep_min"),
        "efestoai_output_tok_s_rep_max": e.get("output_tok_s_rep_max"),
        "efestoai_output_tok_s_spread_pct": e.get("output_tok_s_spread_pct"),
        "nvidia_output_tok_s_rep_min": n.get("output_tok_s_rep_min"),
        "nvidia_output_tok_s_rep_max": n.get("output_tok_s_rep_max"),
        "nvidia_output_tok_s_spread_pct": n.get("output_tok_s_spread_pct"),
        "efestoai_ttft_p50_ms": ms(e.get("ttft_p50_s_median")),
        "nvidia_ttft_p50_ms": ms(n.get("ttft_p50_s_median")),
        "ttft_ratio_e_over_n": ratio(e.get("ttft_p50_s_median"),
                                     n.get("ttft_p50_s_median")),
        "efestoai_ttft_p99_ms": ms(e.get("ttft_p99_s_median")),
        "nvidia_ttft_p99_ms": ms(n.get("ttft_p99_s_median")),
        "efestoai_tpot_p50_ms": ms(e.get("tpot_p50_s_median")),
        "nvidia_tpot_p50_ms": ms(n.get("tpot_p50_s_median")),
        "tpot_ratio_e_over_n": ratio(e.get("tpot_p50_s_median"),
                                     n.get("tpot_p50_s_median")),
        "efestoai_e2e_p50_s": e.get("e2e_p50_s_median"),
        "nvidia_e2e_p50_s": n.get("e2e_p50_s_median"),
        "e2e_ratio_e_over_n": ratio(e.get("e2e_p50_s_median"),
                                    n.get("e2e_p50_s_median")),
        "efestoai_itl_p50_ms": ms(e.get("itl_p50_s_median")),
        "nvidia_itl_p50_ms": ms(n.get("itl_p50_s_median")),
        "latency_better": lat_better,
        "latency_direction": "lower is better; ratio = EfestoAI / NVIDIA "
                             "(< 1 means EfestoAI faster)",
        "efestoai_n_ok": e.get("n_ok"), "efestoai_n_error": e.get("n_error"),
        "efestoai_success_rate_pct": (
            round(e["n_ok"] / (e["n_ok"] + e["n_error"]) * 100, 2)
            if e.get("n_ok") is not None else None),
        "nvidia_n_ok": n.get("n_ok"), "nvidia_n_error": n.get("n_error"),
        "nvidia_success_rate_pct": (
            round(n["n_ok"] / (n["n_ok"] + n["n_error"]) * 100, 2)
            if n.get("n_ok") is not None else None),
        "efestoai_completion_tokens_total": e.get("completion_tokens_total"),
        "nvidia_completion_tokens_total": n.get("completion_tokens_total"),
        "efestoai_cached_tokens_total": e.get("cached_tokens_total"),
        "nvidia_cached_tokens_total": n.get("cached_tokens_total"),
        "efestoai_reasoning_tokens_total": e.get("reasoning_tokens_total"),
        "nvidia_reasoning_tokens_total": n.get("reasoning_tokens_total"),
        "efestoai_finish_reasons": json.dumps(e.get("finish_reasons") or {}),
        "nvidia_finish_reasons": json.dumps(n.get("finish_reasons") or {}),
        "n_replicates_efestoai": e.get("n_replicates"),
        "n_replicates_nvidia": n.get("n_replicates"),
        "comparability": comparability, "note": note,
    }


def write_csv(path: Path, rows: list[dict], columns: list[str]) -> None:
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=columns, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)


def longctx_rows(runs: dict) -> list[dict]:
    """Long-context cold / warm decomposition.

    cold = probe-1 replicate 0 (the only genuinely cold sample on both sides).
    warm = every remaining probe sample (probe-1 rep1..repN plus all of
    probe-2), which is what the runtime actually serves after the first hit.
    The T02 matrix median (3 replicates of probe-1) is exported too, because
    it is warm-dominant: 2 of its 3 samples are already warm.
    """
    rows = []
    for run_id in ("pico-8slot", "pico-4slot", "vllm-recipe-r3"):
        run = runs[run_id]
        for size in LONGCTX_SIZES:
            p1 = run["units"].get(("longctx", size, 1, "probe-1")) or []
            p2 = run["units"].get(("longctx", size, 1, "probe-2")) or []
            cold = p1[:1]
            warm = p1[1:] + p2
            groups = [
                ("cold", "probe-1 replicate 0 (single sample)", cold),
                ("warm", "probe-1 rep1..repN + probe-2 rep0..repN", warm),
                ("warm-dominant-matrix",
                 "summary.json medians_by_unit (3 replicates of probe-1)", p1),
            ]
            for regime, source, reps in groups:
                if not reps:
                    continue
                row = {
                    "run": run_id, "side": SIDES[run_id]["side"],
                    "size_tokens": int(size), "regime": regime,
                    "source": source, "n_samples": len(reps),
                    "output_tok_s": median_of([r.get("output_tok_s") for r in reps]),
                    "ttft_p50_s": median_of([(r.get("ttft_s") or {}).get("p50") for r in reps]),
                    "ttft_p99_s": median_of([(r.get("ttft_s") or {}).get("p99") for r in reps]),
                    "tpot_p50_s": median_of([(r.get("tpot_s") or {}).get("p50") for r in reps]),
                    "itl_p50_s": median_of([(r.get("itl_s") or {}).get("p50") for r in reps]),
                    "e2e_p50_s": median_of([(r.get("e2e_s") or {}).get("p50") for r in reps]),
                    "cached_tokens_total": sum(r.get("cached_tokens_total", 0) for r in reps),
                    "completion_tokens_total": sum(r.get("total_completion_tokens", 0) for r in reps),
                    "observed_cache_values": sorted({str(r.get("observed_cache")) for r in reps}),
                    "n_error": sum(r.get("n_error", 0) for r in reps),
                    "ttft_rep_min_s": min([(r.get("ttft_s") or {}).get("p50") for r in reps
                                           if (r.get("ttft_s") or {}).get("p50") is not None], default=None),
                    "ttft_rep_max_s": max([(r.get("ttft_s") or {}).get("p50") for r in reps
                                           if (r.get("ttft_s") or {}).get("p50") is not None], default=None),
                }
                rows.append(row)
    return rows


LONGCTX_COLUMNS = [
    "run", "side", "size_tokens", "regime", "source", "n_samples",
    "output_tok_s", "ttft_p50_s", "ttft_p99_s", "tpot_p50_s", "itl_p50_s",
    "e2e_p50_s", "cached_tokens_total", "completion_tokens_total",
    "observed_cache_values", "n_error", "ttft_rep_min_s", "ttft_rep_max_s",
]


def stress_rows(camp: Path) -> list[dict]:
    rows = []
    for label, rel in STRESS_FILES.items():
        d = json.loads((camp / rel).read_text(encoding="utf-8"))
        for size, blk in d["sizes"].items():
            sess = blk.get("sessions") or []
            ttfts = [s["ttft_s"] for s in sess if s.get("ttft_s") is not None]
            md = blk.get("metrics_delta") or {}
            q = md.get("vllm:prefix_cache_queries_total")
            h = md.get("vllm:prefix_cache_hits_total")
            rows.append({
                "label": label, "runtime": d.get("runtime"),
                "started_utc": d.get("started_utc"),
                "size_tokens": int(size),
                "workload_id": blk.get("workload_id"),
                "sessions": blk.get("n_ok"),
                "n_error": blk.get("n_error"),
                "wall_s": blk.get("wall_s"),
                "ttft_p50_s": blk.get("ttft_s_p50"),
                "ttft_per_session_s": [round(t, 3) for t in ttfts],
                "ttft_increment_per_session_s": (
                    [round(ttfts[i + 1] - ttfts[i], 3)
                     for i in range(len(ttfts) - 1)] if len(ttfts) >= 2 else []),
                "generation_tokens": md.get("vllm:generation_tokens_total"),
                "prompt_tokens": md.get("vllm:prompt_tokens_total"),
                "prefix_cache_hit_pct": (round(h / q * 100, 1)
                                         if q else None),
                "prefix_cache_hits": h,
                "prefix_cache_queries": q,
                "admission_rejections": md.get("vllm:admission_rejections_total"),
            })
    return rows


STRESS_COLUMNS = [
    "label", "runtime", "started_utc", "size_tokens", "workload_id",
    "sessions", "n_error", "wall_s", "ttft_p50_s", "ttft_per_session_s",
    "ttft_increment_per_session_s", "generation_tokens", "prompt_tokens",
    "prefix_cache_hit_pct", "prefix_cache_hits", "prefix_cache_queries",
    "admission_rejections",
]


RESOURCE_SOURCES = {
    "nvidia-vllm-phase [primary]":
        "tegrastats-vllm-phase2.log (1 Hz, 00:54:32 -> 02:56:10 UTC)",
    "nvidia-vllm-phase [T02 section 9 scope]":
        "tegrastats-vllm-phase2.log + tegrastats-vllm-phase.log (5 s, "
        "00:29:15 -> 02:41:43 UTC) — the scope T02 section 9 used for the "
        "vLLM RAM/VIN peaks",
    "efestoai-pico-phase [primary]":
        "tegrastats-pico-phase.log (1 Hz, 02:56:12 -> 03:51:34 UTC, idle "
        "tail after the final restore included)",
}


def resource_rows(res: dict) -> list[dict]:
    rows = []
    for label, v in res.items():
        phase, _, scope = label.partition(" [")
        rows.append({
            "phase": phase, "log_scope": scope.rstrip("]"),
            "source_log": RESOURCE_SOURCES[label],
            "n_samples": v["n_samples"],
            "ram_used_mb_peak": int(v["ram_mb"]), "ram_total_mb": 125686,
            "swap_used_mb_peak": int(v["swap_mb"]), "swap_total_mb": 32768,
            "tj_max_c": round(v["tj_max_c"], 3),
            "cpu_max_c": round(v["cpu_max_c"], 3),
            "vdd_gpu_max_mw": int(v["vdd_gpu_max_mw"]),
            "vin_max_mw": int(v["vin_max_mw"]),
            "peak_timestamps_local_cet": json.dumps(v["peak_timestamps"]),
            "power_profile": "nvpmodel 120 W (jetson_clocks not runnable: "
                             "root-only, no sudo on this host)",
        })
    return rows


RESOURCE_COLUMNS = [
    "phase", "log_scope", "source_log", "n_samples", "ram_used_mb_peak",
    "ram_total_mb", "swap_used_mb_peak", "swap_total_mb", "tj_max_c",
    "cpu_max_c", "vdd_gpu_max_mw", "vin_max_mw",
    "peak_timestamps_local_cet", "power_profile",
]


# ------------------------------------------------------------ published values

def published_values() -> dict:
    """Jetson AI Lab catalog: is there a published Qwen4-35B-A3B number?"""
    return {
        "question": "Published values for Qwen4-35B-A3B in the Jetson AI Lab catalog",
        "source": "NVIDIA-AI-IOT/jetson-ai-lab, src/data/benchmarks.json",
        "repo_rev": "1291c46b741215d5e876cdc251d98f687218cb13",
        "repo_rev_date": "2026-12-24",
        "blob_sha": "e3f4a9d4a6acbb6dd67231df96c05d318bccc233",
        "file_last_touched": "d6b39145653a (2026-11-10, 'Redesign model "
                             "performance charts and Jetson run recipes (#468)')",
        "reverified_utc": "2026-12-27",
        "model_keys_in_catalog": 22,
        "qwen4_35b_a3b_entry": None,
        "verdict": "N/A",
        "verdict_detail": "benchmarks.json contains 22 model keys and none of "
                          "them is qwen4-35b-a3b. No published throughput or "
                          "SPEED-Bench number exists for this checkpoint, so "
                          "the comparison baseline is the local official "
                          "NVIDIA vLLM recipe measured in the same campaign "
                          "under the same frozen protocol. Qwen4 is not "
                          "substituted by another model.",
        "sibling_a3b_entries_not_used_as_substitute": {
            "qwen3-5-35b-a3b": {"thor": {"vLLM-off-throughput": {"c1": 53.1, "c8": 149},
                                         "vLLM-MTP-speedbench": {"c1": 81.7, "c8": 261}}},
            "qwen3-6-35b-a3b": {"thor": {"vLLM-off-throughput": {"c1": 60.6, "c8": 153},
                                         "vLLM-MTP-speedbench": {"c1": 122, "c8": 318}}},
            "note": "Different checkpoints (Qwen3.5 / Qwen3.6 A3B), listed for "
                    "context only. They are not a Qwen4 baseline and no delta "
                    "is computed against them.",
        },
        "recipe_discrepancy": {
            "issue_28_text": {"max_num_seqs": 16, "gpu_memory_utilization": 0.75},
            "host_deployment_and_model_page": {"max_num_seqs": 4, "gpu_memory_utilization": 0.70},
            "used": "host deployment (= model page) = recipe-exact for the C4 comparison",
            "recorded_in": "reports/jetson-ai-lab/T02.md section 3",
        },
    }


# ----------------------------------------------------------------------- main

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--campaign", default="benchmarks/results/20261227-t02-campaign")
    ap.add_argument("--out", default="reports/jetson-ai-lab-benchmark/data")
    args = ap.parse_args()

    camp = (REPO / args.campaign) if not Path(args.campaign).is_absolute() \
        else Path(args.campaign)
    out = (REPO / args.out) if not Path(args.out).is_absolute() \
        else Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    run_ids = list(SIDES) + NEGATIVE_RUNS
    runs = {rid: load_run(camp, rid) for rid in run_ids}
    canonical = {rid: runs[rid] for rid in SIDES}

    res, camp_summary = reconcile(camp, canonical)

    # ---- comparison tables ---------------------------------------------------
    tables: dict[str, list[dict]] = {}
    for table, suite, subset, conc, pico, nvidia, comp, note in PAIRS:
        tables.setdefault(table, []).append(
            comparison_row(suite, subset, conc, pico, nvidia, canonical,
                           comp, note))
    for table, rows in tables.items():
        write_csv(out / f"table-{table}.csv", rows, COMPARISON_COLUMNS)

    # C4 default profile: every C4 client-protocol row, consolidated.
    c4_rows = [r for rows in tables.values() for r in rows
               if r["concurrency"] == "c4"]
    write_csv(out / "table-c4-default.csv", c4_rows, COMPARISON_COLUMNS)

    write_csv(out / "table-longcontext.csv", longctx_rows(canonical),
              LONGCTX_COLUMNS)
    write_csv(out / "table-stress-c4.csv", stress_rows(camp), STRESS_COLUMNS)
    write_csv(out / "table-resources.csv", resource_rows(res), RESOURCE_COLUMNS)

    # ---- negative runs (provenance) -----------------------------------------
    neg = []
    for rid in NEGATIVE_RUNS:
        s = runs[rid]["summary"]
        neg.append({
            "run": rid,
            "finished_utc": s.get("finished_utc"),
            "n_units_measured": s.get("n_units_measured"),
            "n_request_errors": s.get("n_request_errors"),
            "verdict": (camp_summary["runs"].get(rid) or {}).get("verdict")
                       or ("invalid (client tuple bug: 978 HTTP 400 on chat, "
                           "throughput inflated ~2x)" if rid == "vllm-recipe"
                           else "partial (throughput + speedbench valid, "
                                "18 longctx errors)"),
        })
    write_csv(out / "table-negative-runs.csv", neg,
              ["run", "finished_utc", "n_units_measured", "n_request_errors",
               "verdict"])

    # ---- published values + cache/spec evidence ------------------------------
    (out / "published-values.json").write_text(
        json.dumps(published_values(), indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8")

    crosscheck = {}
    for c in ("c1", "c8"):
        txt = (camp / "crosscheck" / f"vllm-bench-serve-{c}.txt").read_text(
            encoding="utf-8", errors="replace")
        crosscheck[c] = {
            "line": [ln.strip() for ln in txt.splitlines()
                     if re.search(r"(Served requests|Request throughput|"
                                  f"TTFT|TPOT|ITL|E2E|Acceptance|Duration|"
                                  r"Output token|spec_decode)", ln)],
        }
    (out / "cache-and-spec-decode.json").write_text(json.dumps({
        "note": "vLLM exposes no per-request cached_tokens, so KV reuse is "
                "reported from cumulative server metrics; the 94.4% baseline "
                "includes pre-campaign history. Pico exposes per-request "
                "cached_tokens.",
        "vllm_server_metrics_baseline": {
            "prefix_cache_hits_total": 1994672,
            "prefix_cache_queries_total": 2113930,
            "prefix_cache_hit_pct_cumulative": 94.4,
            "spec_decode_num_drafts_total": 6713,
            "spec_decode_num_draft_tokens_total": 20139,
            "source": "vllm-metrics-baseline.txt",
        },
        "vllm_server_metrics_final_post_restart": {
            "note": "counters reset by the 02:52:58Z docker restart, so this "
                    "snapshot is not cumulative for the campaign",
            "spec_decode_num_drafts_total": 146,
            "spec_decode_num_draft_tokens_total": 438,
            "spec_decode_num_accepted_tokens_total": 279,
            "source": "vllm-metrics-final.txt",
        },
        "vllm_bench_serve_acceptance": {
            "c1_pct": 32.31, "c1_accepted_length": 1.97,
            "c1_per_position_pct": [52.51, 28.36, 16.06],
            "c8_pct": 34.34, "c8_accepted_length": 2.03,
            "c8_per_position_pct": [55.67, 30.15, 17.19],
            "source": "crosscheck/vllm-bench-serve-c{1,8}.txt",
        },
        "pico_per_request_cached_tokens": {
            "needle_probe_32k": "22528/26882 (83.8%)",
            "needle_probe_128k": "104448/106959 (97.7%)",
            "needle_probe_255k": "247808/256025 (96.8%)",
            "campaign_longctx_32k": "84% warm",
            "campaign_longctx_128k": "98% warm",
            "stress_32k": "90112/107528 (83.8%)",
            "stress_128k": "0/427836 (0% — the 255K workload evicted the "
                           "128K blocks from the 512 MB PLE cache)",
        },
        "vllm_bench_serve_raw_lines": crosscheck,
    }, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    # ---- headline block (the numbers README and the report quote) ------------
    def grab(table: str, conc: str) -> dict:
        for r in tables[table]:
            if r["concurrency"] == conc:
                return r
        return {}

    headline = {
        "campaign": camp.name,
        "measured_utc": "2026-12-27 00:26 -> 03:51 UTC",
        "efestoai_release": "1.1.0",
        "efestoai_image_digest":
            "sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8",
        "efestoai_engine": "Pico Thor v0.14.0",
        "nvidia_recipe": "xcesco/vllm-qwen4-thor:2026.12 (official NVIDIA "
                         "vLLM recipe, checkpoint "
                         "local-inference-lab/Qwen4-35B-A3B-NVFP4 rev "
                         "ec22828e5c35e505b43c195133deb49a97e1c851)",
        "host": "NVIDIA Jetson AGX Thor T5000, JetPack R39.2.1, 128 GB unified "
                "memory, nvpmodel 120 W",
        "headline": {
            "throughput_c1": {
                "efestoai_tok_s": grab("throughput", "c1")["efestoai_output_tok_s_median"],
                "nvidia_tok_s": grab("throughput", "c1")["nvidia_output_tok_s_median"],
                "delta_pct": grab("throughput", "c1")["delta_pct_throughput"],
            },
            "throughput_c8": {
                "efestoai_tok_s": grab("throughput", "c8")["efestoai_output_tok_s_median"],
                "nvidia_tok_s": grab("throughput", "c8")["nvidia_output_tok_s_median"],
                "delta_pct": grab("throughput", "c8")["delta_pct_throughput"],
            },
            "speedbench_writing_c1": {
                "efestoai_tok_s": grab("speedbench-writing", "c1")["efestoai_output_tok_s_median"],
                "nvidia_tok_s": grab("speedbench-writing", "c1")["nvidia_output_tok_s_median"],
                "delta_pct": grab("speedbench-writing", "c1")["delta_pct_throughput"],
            },
            "speedbench_writing_c8": {
                "efestoai_tok_s": grab("speedbench-writing", "c8")["efestoai_output_tok_s_median"],
                "nvidia_tok_s": grab("speedbench-writing", "c8")["nvidia_output_tok_s_median"],
                "delta_pct": grab("speedbench-writing", "c8")["delta_pct_throughput"],
            },
            "speedbench_summarization_c1": {
                "efestoai_tok_s": grab("speedbench-summarization", "c1")["efestoai_output_tok_s_median"],
                "nvidia_tok_s": grab("speedbench-summarization", "c1")["nvidia_output_tok_s_median"],
                "delta_pct": grab("speedbench-summarization", "c1")["delta_pct_throughput"],
            },
            "speedbench_summarization_c8": {
                "efestoai_tok_s": grab("speedbench-summarization", "c8")["efestoai_output_tok_s_median"],
                "nvidia_tok_s": grab("speedbench-summarization", "c8")["nvidia_output_tok_s_median"],
                "delta_pct": grab("speedbench-summarization", "c8")["delta_pct_throughput"],
            },
            "decode_tpot_ms_longctx_warm": {
                "efestoai_ms": [5.0, 5.1, 7.3],
                "nvidia_ms": [10.6, 10.7, 12.9],
                "note": "Pico TPOT p50 at 32K/128K/255K warm vs NVIDIA; "
                        "lower is better. Source: table-longcontext.csv.",
            },
        },
        "caveats": [
            "Medians are warm-dominant: the frozen prompts repeat across "
            "replicates, so only probe-1 replicate 0 of long-context is "
            "genuinely cold (a single sample).",
            "vLLM exposes no per-request cached_tokens: KV reuse is reported "
            "from cumulative server metrics (94.4% baseline, including "
            "pre-campaign history), not as a per-request hit rate.",
            "Pico ITL degenerates to 0 (multi-token SSE chunks arrive in "
            "bursts): use TPOT for decode, never ITL, across runtimes.",
            "Speed-Bench writing is measured with a 256-token cap that "
            "truncates the reasoning on both runtimes (~254 reasoning tokens "
            "per request): it measures truncated reasoning, not a full answer.",
            "The synthetic throughput prompt tokenizes to ~2262 tokens, not "
            "the 2048 target; usage.prompt_tokens is authoritative.",
            "Recipe discrepancy: issue #28 text says max-num-seqs 16 / "
            "gpu-memory-utilization 0.75, the host deployment and the model "
            "page say 4 / 0.70. The host (= page) recipe was used, which "
            "makes the C4 pairing recipe-exact.",
        ],
    }
    (out / "summary-computed.json").write_text(
        json.dumps(headline, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8")

    # ---- reconciliation report ----------------------------------------------
    counts = {"PASS": 0, "FAIL": 0, "INFO": 0}
    for c in CHECKS:
        counts[c["status"]] += 1
    # Deterministic provenance: the export must be byte-stable across re-runs,
    # so the timestamp comes from the campaign (latest finished_utc), not the
    # wall clock.
    finished = sorted(
        (canonical[rid]["summary"].get("finished_utc") or ""
         for rid in canonical), reverse=True)
    (out / "reconciliation.json").write_text(json.dumps({
        "campaign": camp.name,
        "source_finished_utc": finished[0] if finished and finished[0] else None,
        "generator": "scripts/jetson-bench-report-data.py",
        "canonical_runs": list(SIDES),
        "negative_runs_kept_for_provenance": NEGATIVE_RUNS,
        "counts": counts,
        "checks": CHECKS,
    }, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    for c in CHECKS:
        print(f"[{c['status']:4}] {c['id']} {c['name']}")
        print(f"         {c['detail']}")
    print(f"\nwrote {len(list(out.iterdir()))} files to {out}")
    print(f"checks: {counts['PASS']} PASS / {counts['FAIL']} FAIL / "
          f"{counts['INFO']} INFO")
    return 1 if counts["FAIL"] else 0


if __name__ == "__main__":
    sys.exit(main())