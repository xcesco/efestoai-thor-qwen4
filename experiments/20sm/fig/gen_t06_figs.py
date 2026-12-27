#!/usr/bin/env python3
"""T06 A/B full-model — figura delta candidate-vs-baseline (small multiples).

Usage:
    python3 -I experiments/20sm/fig/gen_t06_figs.py \
        benchmarks/results/20261227-t06-ab \
        benchmarks/results/20261227-t06-ab-cand \
        [--c4-base benchmarks/results/20261227-t06-ab-c4 \
         --c4-cand benchmarks/results/20261227-t06-ab-cand-c4] \
        [--out experiments/20sm/docs/assets/fig-t06-ab-delta.png]

Pannelli: TTFT p50 Δ%, TPOT p50 Δ%, output tok/s Δ% (candidate vs baseline).
Righe: throughput / speedbench writing / speedbench summarization per
concorrenza + longctx per lunghezza (mediana tra probe). C4 dalle estensioni
se i dir sono passati. Singola tonalità validata (#257de0, palette T05); il
segno porta la polarità; annotation per pannello della direzione buona.
Deterministico: righe ordinate, nessun random, font default.
"""
from __future__ import annotations

import argparse
import json
import statistics
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

BLUE = "#257de0"   # palette T05 (CVD-validated)
INK = "#1a1a1a"
GRID = "#e6e6e6"
GRAY = "#9c9c9c"

# order of rows: (group label, metric source)
ROW_ORDER = [
    ("throughput/-/c1", "throughput"),
    ("speedbench/writing/c1", "speedbench/writing"),
    ("speedbench/summarization/c1", "speedbench/summarization"),
    ("throughput/-/c4", "throughput-c4"),
    ("speedbench/writing/c8", "speedbench/writing"),
    ("speedbench/summarization/c8", "speedbench/summarization"),
    ("throughput/-/c8", "throughput"),
    ("longctx/8192/c1", "longctx"),
    ("longctx/32768/c1", "longctx"),
    ("longctx/131072/c1", "longctx"),
    ("longctx/255000/c1", "longctx"),
]


def load_summary(path: str) -> dict:
    p = Path(path) / "summary.json"
    if not p.exists():
        raise SystemExit(f"missing summary.json: {p}")
    return json.loads(p.read_text())


def aggregate_units(d: dict) -> dict:
    """unit key -> {ttft, tpot, tok_s}; longctx probes -> median across probes."""
    out: dict[str, dict[str, float]] = {}
    longctx_acc: dict[str, list] = {}
    for unit, m in d.get("medians_by_unit", {}).items():
        parts = unit.split("/")
        # <suite>/<subset>/<conc>[/<probe>]
        if len(parts) >= 4:  # longctx probe
            key = f"{parts[0]}/{parts[1]}/{parts[2]}"
            longctx_acc.setdefault(key, []).append(m)
            continue
        key = unit
        out[key] = {
            "ttft": m.get("ttft_s_p50_median"),
            "tpot": m.get("tpot_s_p50_median"),
            "tok_s": m.get("output_tok_s_median"),
        }
    for key, ms in longctx_acc.items():
        out[key] = {
            "ttft": statistics.median([m.get("ttft_s_p50_median") for m in ms if m.get("ttft_s_p50_median") is not None] or [float("nan")]),
            "tpot": statistics.median([m.get("tpot_s_p50_median") for m in ms if m.get("tpot_s_p50_median") is not None] or [float("nan")]),
            "tok_s": statistics.median([m.get("output_tok_s_median") for m in ms if m.get("output_tok_s_median") is not None] or [float("nan")]),
        }
    return out


def delta_pct(base, cand):
    if base in (None, 0) or cand is None:
        return float("nan")
    return 100.0 * (cand - base) / base


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("base_dir")
    ap.add_argument("cand_dir")
    ap.add_argument("--c4-base")
    ap.add_argument("--c4-cand")
    ap.add_argument("--longctx-from", help="dir il cui summary sovrascrive le righe longctx del candidate primario (as-run pulito o re-run mirato)")
    ap.add_argument("--out", default="experiments/20sm/docs/assets/fig-t06-ab-delta.png")
    args = ap.parse_args()

    b = aggregate_units(load_summary(args.base_dir))
    c = aggregate_units(load_summary(args.cand_dir))
    if args.longctx_from:
        lc = aggregate_units(load_summary(args.longctx_from))
        for k, v in lc.items():
            if k.startswith("longctx/"):
                c[k] = v
    b4 = aggregate_units(load_summary(args.c4_base)) if args.c4_base else {}
    c4 = aggregate_units(load_summary(args.c4_cand)) if args.c4_cand else {}

    panels = [
        ("ttft", "TTFT p50 Δ%  (− = candidate più veloce)", "s"),
        ("tpot", "TPOT p50 Δ%  (− = candidate più veloce)", "s"),
        ("tok_s", "output tok/s Δ%  (+ = candidate più veloce)", "tok/s"),
    ]

    rows = [(key, lab) for key, lab in ROW_ORDER if key in b or key in c]
    # C4 rows come from the extension dirs
    c4_rows = [(k, "throughput-c4") for k in b4 if k.endswith("/c4")]

    fig, axes = plt.subplots(1, 3, figsize=(13.5, 1.15 * max(len(rows) + len(c4_rows), 4) + 1.4))
    fig.suptitle("T06 A/B full-model — candidate 20 SM vs live (:8001 vs :8000)",
                 color=INK, fontsize=12, fontweight="bold")

    CAP = {"ttft": 50.0, "tpot": 70.0, "tok_s": 50.0}
    clipped_any = False
    for ax, (metric, title, _unit) in zip(axes, panels):
        labels, vals = [], []
        for key, _lab in rows + c4_rows:
            src_b = b4 if key in b4 else b
            src_c = c4 if key in c4 else c
            bb = src_b.get(key, {}).get(metric)
            cc = src_c.get(key, {}).get(metric)
            d = delta_pct(bb, cc)
            if d != d:
                continue
            labels.append(key.replace("/", " / "))
            vals.append(d)
        cap = CAP[metric]
        cvs = [max(-cap, min(cap, v)) for v in vals]
        clipped = any(abs(v) > cap for v in vals)
        clipped_any = clipped_any or clipped
        y = range(len(labels))
        colors = [BLUE if (v <= 0 if metric != "tok_s" else v >= 0) else GRAY for v in vals]
        ax.barh(list(y), cvs, color=colors, height=0.62, edgecolor="none")
        ax.set_yticks(list(y))
        ax.set_yticklabels(labels, fontsize=8, color=INK)
        ax.invert_yaxis()
        ax.axvline(0, color=GRAY, lw=1)
        ax.grid(axis="x", color=GRID, lw=0.8)
        ax.set_axisbelow(True)
        for spine in ("top", "right", "left"):
            ax.spines[spine].set_visible(False)
        ax.spines["bottom"].set_color(GRID)
        ax.tick_params(colors=INK, labelsize=8)
        ax.set_title(title, fontsize=9.5, color=INK, pad=8)
        for yi, v, cv in zip(y, vals, cvs):
            lab = f"{v:+.2f}%" if abs(v) <= cap else f"{v:+.0f}% ▸"
            ax.text(cv + (0.6 if cv >= 0 else -0.6), yi, lab,
                    va="center", ha="left" if cv >= 0 else "right",
                    fontsize=7.5, color=INK)
        if clipped:
            ax.set_xlim(-cap - 8, cap + 8)
        else:
            lo = min(cvs + [0])
            hi = max(cvs + [0])
            pad = (hi - lo) * 0.18 + 2.0
            ax.set_xlim(lo - pad, hi + pad)

    if clipped_any:
        fig.text(0.5, 0.02,
                 "Barre oltre il cap del pannello troncate (▸); il valore reale è etichettato.",
                 ha="center", fontsize=7.5, color=GRAY)
    fig.tight_layout(rect=(0, 0.07, 1, 0.94))
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out, dpi=150, facecolor="white")
    print(f"wrote {out} ({out.stat().st_size} bytes, {len(rows) + len(c4_rows)} row-groups)")


if __name__ == "__main__":
    main()