#!/usr/bin/env python3
"""T03 (Epic #26, issue #29) — render the figures quoted by README.md,
docs/benchmarks-jetson-ai-lab.md and reports/jetson-ai-lab-benchmark/REPORT.md.

Every figure is driven by the CSVs exported by
`scripts/jetson-bench-report-data.py`, so no number is retyped here either:
run the data generator first, then this one.

    python3 -I scripts/jetson-bench-report-data.py
    python3 -I scripts/jetson-bench-report-figures.py

Palette: the dataviz reference categorical slots 1-3 (blue / orange / aqua),
validated on the white chart surface — worst adjacent CVD Delta E 26.6 and
normal-vision Delta E 35.2 for the two-series set; the three-series set
validates all-pairs (worst CVD Delta E 12.6). Orange (2.88:1) and aqua
(2.54:1) sit below 3:1 on white, so the contrast WARN is discharged by the
relief rule: every mark is direct-labelled and the exported CSVs are the
table view. One y-axis per panel, never a dual axis. One legend per figure,
placed in the title band so it can never collide with a mark.
"""
from __future__ import annotations

import argparse
import ast
import csv
import sys
import textwrap
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Patch

REPO = Path(__file__).resolve().parent.parent

# --- palette (dataviz reference instance, light mode) -------------------------
SERIES_EFESTOAI = "#257de0"   # categorical slot 1 (blue)
SERIES_NVIDIA = "#f47230"     # categorical slot 2 (orange)
SERIES_THIRD = "#00b894"      # categorical slot 3 (aqua)
INK = "#191919"               # text primary (17.58:1 on white)
INK_MUTED = "#666666"         # text secondary (5.74:1 on white)
GRID = "#e8e8e8"              # recessive hairline, one shade off the surface
AXIS = "#cccccc"
SURFACE = "#ffffff"
FOOT_FONT = 7.3

plt.rcParams.update({
    "font.family": "DejaVu Sans",
    "text.color": INK,
    "axes.labelcolor": INK,
    "axes.edgecolor": AXIS,
    "axes.titlecolor": INK,
    "xtick.color": INK_MUTED,
    "ytick.color": INK_MUTED,
    "xtick.labelsize": 8.5,
    "ytick.labelsize": 8.5,
    "axes.labelsize": 9.5,
    "axes.titlesize": 10.5,
    "figure.facecolor": SURFACE,
    "axes.facecolor": SURFACE,
    "savefig.facecolor": SURFACE,
})

# Conditions block: identical on every figure, so a cropped PNG still carries
# them (issue #29: figures are always accompanied by numbers and conditions).
CONDITIONS = (
    "Campaign 20261227-t02-campaign, 2026-12-27 00:26-03:51 UTC. Jetson AGX "
    "Thor T5000, JetPack R39.2.1, nvpmodel 120 W, same board and same host. "
    "EfestoAI Pico Thor v0.14.0 (release 1.1.0, digest e2592c0813f6) vs "
    "official NVIDIA vLLM Qwen4-35B-A3B recipe (max-num-seqs 4, "
    "gpu-memory-utilization 0.70, fp8 KV cache, MTP 3 draft tokens). Frozen "
    "protocol, temperature 0, seed 42, 3 replicates; medians of replicates "
    "shown (replicate 0 is the cold sample)."
)

SUITES = [("throughput", "table-throughput.csv"),
          ("speedbench/writing", "table-speedbench-writing.csv"),
          ("speedbench/summarization", "table-speedbench-summarization.csv")]
CONCURRENCY = ["c1", "c4", "c8"]
LC_SIZES = [("32768", "32K"), ("131072", "128K"), ("255000", "255K")]


def read_csv(path: Path) -> list[dict]:
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def fnum(v):
    if v is None or v == "" or v == "None":
        return None
    return float(v)


def style_axes(ax, log_axis: str | None = None):
    for s in ("top", "right"):
        ax.spines[s].set_visible(False)
    for s in ("left", "bottom"):
        ax.spines[s].set_color(AXIS)
        ax.spines[s].set_linewidth(0.8)
    ax.grid(axis="y" if log_axis == "x" else "x", color=GRID, linewidth=0.6)
    ax.set_axisbelow(True)
    if log_axis:
        (ax.set_xscale if log_axis == "x" else ax.set_yscale)("log")


def fmt(v):
    """Precision follows magnitude: 0 decimals at >= 1000, 1 at >= 10, else 2.
    Keeps the exported precision visible without trailing noise."""
    if v is None:
        return ""
    if abs(v) >= 1000:
        return f"{v:,.0f}"
    if abs(v) >= 10:
        return f"{v:,.1f}"
    return f"{v:,.2f}"


def footer(fig, note: str, fig_w_in: float, fig_h_in: float) -> float:
    """Wrap note + conditions into lines stacked under the panels and return
    the figure-fraction height the subplot area must keep clear."""
    cpl = max(80, int(fig_w_in / 0.0505))
    lines = textwrap.wrap(note, cpl) + textwrap.wrap(CONDITIONS, cpl)
    step = (FOOT_FONT * 1.42) / (fig_h_in * 72.0)
    block = len(lines) * step
    top = 0.018 + block
    for i, ln in enumerate(lines):
        fig.text(0.005, top - i * step, ln, ha="left", va="top",
                 color=INK_MUTED, fontsize=FOOT_FONT)
    return top + step * 0.9


def title_legend(fig, title: str, labels, colors, ncol: int):
    """Suptitle on the left, one figure-level legend on the right of the same
    band: the legend can never overlap a mark."""
    fig.text(0.005, 1.012, title, ha="left", va="bottom", fontsize=12,
             color=INK)
    fig.legend(handles=[Patch(facecolor=c, edgecolor=SURFACE, linewidth=0.9,
                              label=l) for l, c in zip(labels, colors)],
               loc="upper right", bbox_to_anchor=(0.999, 1.048), ncol=ncol,
               frameon=False, fontsize=8.6, handlelength=1.6,
               columnspacing=1.4, handletextpad=0.7)


def grouped_hbars(ax, rows, series_specs, row_labels, unit, better="higher",
                  log=False, deltas=None):
    """Horizontal grouped bars.

    `series_specs` is a list of (values, label, color); `rows` and
    `row_labels` carry one entry per comparison row. The axis is fully
    configured here.
    """
    n = len(rows)
    m = len(series_specs)
    bar_h = 0.34
    gap = 0.07
    pitch = m * bar_h + (m - 1) * gap + 0.62
    tops = [(n - 1 - i) * pitch for i in range(n)]
    ypos = [[t - j * (bar_h + gap) for t in tops] for j in range(m)]

    all_vals = [v for vals, _l, _c in series_specs for v in vals if v is not None]
    vmax = max(all_vals)
    vmin = min(all_vals)

    for j, (vals, _label, color) in enumerate(series_specs):
        ax.barh(ypos[j], vals, height=bar_h, color=color, edgecolor=SURFACE,
                linewidth=0.9, zorder=3)
        for y_, v in zip(ypos[j], vals):
            if v is None:
                continue
            if log:
                ax.text(v * 1.07, y_, fmt(v), va="center", ha="left",
                        color=INK, fontsize=7.4, zorder=4)
            else:
                ax.text(v + vmax * 0.014, y_, fmt(v), va="center", ha="left",
                        color=INK, fontsize=7.4, zorder=4)

    if deltas:
        for i, t in enumerate(tops[:len(deltas)]):
            if deltas[i] in (None, ""):
                continue
            ax.text(0.0, t + 0.36, f"delta {float(deltas[i]):+.1f}%",
                    va="bottom", ha="left", color=INK_MUTED, fontsize=7.8)

    ticks = sorted({y for col in ypos for y in col}, reverse=True)
    labels = []
    for t in ticks:
        for j in range(m):
            if t in ypos[j]:
                labels.append(row_labels[ypos[j].index(t)] if j == 0 else "")
                break
    ax.set_yticks(ticks)
    ax.set_yticklabels(labels, color=INK, fontsize=8.3)

    if log:
        ax.set_xscale("log")
        ax.set_xlim(vmin * 0.55, vmax * 4.0)
    else:
        ax.set_xlim(0, vmax * 1.24)
    ax.set_xlabel(f"{unit} — {better} is better")


def _load_rows(data: Path, csv_name: str) -> list[dict]:
    rows = read_csv(data / csv_name)
    order = {c: i for i, c in enumerate(CONCURRENCY)}
    return sorted(rows, key=lambda r: order[r["concurrency"]])


def _row_labels(rows: list[dict]) -> list[str]:
    return [f"{r['group'].split('/')[-1]}  {r['concurrency'].upper()}"
            for r in rows]


def _pair_specs(rows, fe_field, fn_field):
    return [([fnum(r[fe_field]) for r in rows], "EfestoAI Pico", SERIES_EFESTOAI),
            ([fnum(r[fn_field]) for r in rows], "NVIDIA vLLM recipe",
             SERIES_NVIDIA)]


# ------------------------------------------------------------------ figure 1

def fig_throughput_speedbench(data: Path, out: Path) -> Path:
    titles = {
        "throughput": "Synthetic throughput — 2048-in target / 128-out, ignore_eos",
        "speedbench/writing": "SPEED-Bench writing — frozen 80 samples, cap 256",
        "speedbench/summarization": "SPEED-Bench summarization — frozen 80 samples, cap 256",
    }
    W, H = 16.0, 5.1
    fig, axes = plt.subplots(1, 3, figsize=(W, H))
    for ax, (suite, csv_name) in zip(axes, SUITES):
        rows = _load_rows(data, csv_name)
        grouped_hbars(
            ax, rows, _pair_specs(rows, "efestoai_output_tok_s_median",
                                  "nvidia_output_tok_s_median"),
            _row_labels(rows),
            "aggregate output tok/s (end-to-end window, includes TTFT)",
            better="higher", deltas=[r["delta_pct_throughput"] for r in rows])
        style_axes(ax)
        ax.set_title(titles[suite], loc="left", pad=10)

    title_legend(fig, "Aggregate output throughput — EfestoAI Pico vs official NVIDIA vLLM recipe",
                 ["EfestoAI Pico (C1/C8: 8 slots, C4: 4)", "NVIDIA vLLM recipe"],
                 [SERIES_EFESTOAI, SERIES_NVIDIA], 2)
    rect_bottom = footer(
        fig,
        "delta % = (EfestoAI / NVIDIA - 1) x 100. C4 and C8 are labelled "
        "configuration-different in the CSV: NVIDIA max-num-seqs 4 admits at "
        "most 4 sequences (C8 queues rather than running 8 in parallel), while "
        "EfestoAI allocates 4 or 8 per-session slots. C1 is like-for-like. "
        "Aggregate throughput is not single-user speed: C8 is an 8-session "
        "aggregate.", W, H)
    fig.tight_layout(rect=(0, rect_bottom, 1, 1))
    p = out / "fig-throughput-speedbench.png"
    fig.savefig(p, dpi=150, bbox_inches="tight")
    plt.close(fig)
    return p


# ------------------------------------------------------------------ figure 2

def fig_latency(data: Path, out: Path) -> Path:
    rows = []
    for i, (_suite, csv_name) in enumerate(SUITES):
        for r in _load_rows(data, csv_name):
            r["_suite_order"] = i
            # E2E is exported in seconds; redraw it in ms so that all three
            # panels share one unit family (ms).
            r["_efestoai_e2e_p50_ms"] = (fnum(r["efestoai_e2e_p50_s"]) or 0.0) * 1000.0
            r["_nvidia_e2e_p50_ms"] = (fnum(r["nvidia_e2e_p50_s"]) or 0.0) * 1000.0
            rows.append(r)
    conc_order = {c: i for i, c in enumerate(CONCURRENCY)}
    rows = sorted(rows, key=lambda r: (r["_suite_order"],
                                       conc_order[r["concurrency"]]))
    row_labels = _row_labels(rows)

    specs = [
        ("efestoai_ttft_p50_ms", "nvidia_ttft_p50_ms", "TTFT p50 (ms)", True,
         "Time to first token — log scale"),
        ("efestoai_tpot_p50_ms", "nvidia_tpot_p50_ms", "TPOT p50 (ms)", False,
         "Time per output token (pure decode)"),
        ("_efestoai_e2e_p50_ms", "_nvidia_e2e_p50_ms", "E2E p50 (ms)", False,
         "End-to-end request latency"),
    ]
    W, H = 16.0, 6.6
    fig, axes = plt.subplots(1, 3, figsize=(W, H))
    for ax, (fe, fn, unit, log, title) in zip(axes, specs):
        grouped_hbars(ax, rows, _pair_specs(rows, fe, fn), row_labels, unit,
                      better="lower", log=log)
        style_axes(ax, log_axis="x" if log else None)
        ax.set_title(title, loc="left", pad=10)

    title_legend(fig, "Latency breakdown — EfestoAI Pico vs official NVIDIA vLLM recipe",
                 ["EfestoAI Pico (C1/C8: 8 slots, C4: 4)", "NVIDIA vLLM recipe"],
                 [SERIES_EFESTOAI, SERIES_NVIDIA], 2)
    rect_bottom = footer(
        fig,
        "Three panels, one y-axis each (never a dual axis): TTFT spans two "
        "orders of magnitude and is drawn on a log scale. Ratios are "
        "EfestoAI / NVIDIA, so below 1 means EfestoAI faster. NVIDIA TTFT at "
        "C8 reflects queuing (C8 exceeds max-num-seqs 4). TPOT, not ITL, is "
        "the decode estimate: Pico emits multi-token chunks, so its "
        "inter-chunk ITL degenerates to 0. E2E = TTFT + generation, not pure "
        "decode; it is redrawn in ms so that all three panels share one unit "
        "family.", W, H)
    fig.tight_layout(rect=(0, rect_bottom, 1, 1))
    p = out / "fig-latency.png"
    fig.savefig(p, dpi=150, bbox_inches="tight")
    plt.close(fig)
    return p


# ------------------------------------------------------------------ figure 3

def fig_longcontext(data: Path, out: Path) -> Path:
    rows = read_csv(data / "table-longcontext.csv")
    regimes = ["cold", "warm"]
    runs = [("pico-8slot", "EfestoAI Pico 8 slots", SERIES_EFESTOAI),
            ("vllm-recipe-r3", "NVIDIA vLLM recipe", SERIES_NVIDIA)]
    positions = [(sz, reg) for sz, _lab in LC_SIZES for reg in regimes]
    tick_labels = [f"{lab} {reg}" for _sz, lab in LC_SIZES for reg in regimes]

    def lookup(run_id, sz, reg, field):
        for r in rows:
            if (r["run"] == run_id and r["size_tokens"] == sz
                    and r["regime"] == reg):
                return fnum(r[field])
        return None

    W, H = 13.0, 5.1
    fig, axes = plt.subplots(1, 2, figsize=(W, H))
    specs = [("ttft_p50_s", 1.0, "TTFT p50 (s)", True,
              "Time to first token by context size and cache regime"),
             ("tpot_p50_s", 1000.0, "TPOT p50 (ms)", False,
              "Time per output token (decode) by context size")]
    for ax, (field, scale, unit, log, title) in zip(axes, specs):
        n = len(positions)
        xs = list(range(n))
        w = 0.36
        vals_by_series = [
            [(lookup(run_id, sz, reg, field) or 0.0) * scale
             for sz, reg in positions]
            for run_id, _lab, _c in runs]
        vmax = max(max(v) for v in vals_by_series)
        vmin = min(min(v) for v in vals_by_series)
        for k, (_run_id, _lab, color) in enumerate(runs):
            vals = vals_by_series[k]
            off = (k - 0.5) * w
            ax.bar([i + off for i in xs], vals, width=w, color=color,
                   edgecolor=SURFACE, linewidth=0.9, zorder=3)
            for i, v in zip(xs, vals):
                ypos_ = v * 1.14 if log else v + vmax * 0.022
                ax.text(i + off, ypos_, fmt(v), va="bottom",
                        ha="center", color=INK, fontsize=7.3, zorder=4)
        ax.set_xticks(xs)
        ax.set_xticklabels(tick_labels, color=INK_MUTED, fontsize=8.3)
        style_axes(ax, log_axis="y" if log else None)
        if log:
            ax.set_ylim(vmin * 0.6, vmax * 3.2)
        else:
            ax.set_ylim(0, vmax * 1.2)
        ax.set_ylabel(f"{unit} — lower is better")
        ax.set_title(title, loc="left", pad=10)

    title_legend(fig, "Long context — 32K / 128K / 255K prompt tokens, cap 64 output tokens, concurrency 1",
                 [lab for _, lab, _ in runs], [c for _, _, c in runs], 2)
    rect_bottom = footer(
        fig,
        "cold = probe-1 replicate 0, a single sample on both sides. warm = "
        "probe-1 rep1..rep2 + probe-2 rep0..rep2, 5 samples. NVIDIA exposes "
        "no per-request cached_tokens, so its warm rows are inferred from the "
        "TTFT collapse, not observed. The 8-slot EfestoAI profile is plotted: "
        "warm throughput with 4 slots differs by less than 1% at each size "
        "(table-longcontext.csv). Concurrency 1 only.", W, H)
    fig.tight_layout(rect=(0, rect_bottom, 1, 1))
    p = out / "fig-longcontext.png"
    fig.savefig(p, dpi=150, bbox_inches="tight")
    plt.close(fig)
    return p


# ------------------------------------------------------------------ figure 4

def fig_stress_c4(data: Path, out: Path) -> Path:
    rows = read_csv(data / "table-stress-c4.csv")
    series = [
        ("vllm-recipe-r3 (warm)", "NVIDIA vLLM warm cache", SERIES_NVIDIA, "o"),
        ("vllm-recipe-r3 (cold, post-restart)", "NVIDIA vLLM cold (post-restart)",
         SERIES_THIRD, "s"),
        ("pico-4slot", "EfestoAI Pico 4 slots", SERIES_EFESTOAI, "^"),
    ]
    sizes = ["32768", "131072"]
    W, H = 13.0, 5.1
    fig, axes = plt.subplots(1, 2, figsize=(W, H))
    for ax, sz in zip(axes, sizes):
        ymax = 0.0
        for label, _lab, color, marker in series:
            row = next((r for r in rows if r["label"] == label
                        and r["size_tokens"] == sz), None)
            if row is None:
                continue
            per = ast.literal_eval(row["ttft_per_session_s"])
            xs = list(range(1, len(per) + 1))
            ax.plot(xs, per, marker=marker, color=color, linewidth=2,
                    markersize=7.5, markeredgecolor=SURFACE, markeredgewidth=1.3,
                    zorder=3)
            ymax = max(ymax, max(per))
            for x_, y_ in zip(xs, per):
                ax.annotate(f"{y_:.2f}", (x_, y_), textcoords="offset points",
                            xytext=(0, 9), ha="center", color=INK, fontsize=7.3)
        ax.set_xticks([1, 2, 3, 4])
        ax.set_xlim(0.7, 4.3)
        ax.set_ylim(0, ymax * 1.22)
        ax.set_xlabel("concurrent session index — 4 sessions, cap 64 output tokens")
        ax.set_ylabel("TTFT per session (s) — lower is better")
        style_axes(ax)
        ax.set_title(f"Prompt {int(sz) // 1024}K tokens", loc="left", pad=10)

    title_legend(fig, "C4 multi-session stress — overlapped prefill vs serialised prefill",
                 [lab for _, lab, _c, _m in series],
                 [c for _, _l, c, _m in series], 3)
    rect_bottom = footer(
        fig,
        "Different protocol from the tables above (adapter "
        "longctx_c4_stress.py, not the frozen runner): labelled "
        "configuration-different, no speedup claimed. EfestoAI 128K TTFT grows "
        "about 12 s per session (serialised prefill, no chunked-prefill "
        "overlap, prefix-cache hit 0%) while NVIDIA stays flat (overlapped "
        "prefill). Pico does not expose admission_rejections, so that count is "
        "NVIDIA-only.", W, H)
    fig.tight_layout(rect=(0, rect_bottom, 1, 1))
    p = out / "fig-stress-c4.png"
    fig.savefig(p, dpi=150, bbox_inches="tight")
    plt.close(fig)
    return p


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="reports/jetson-ai-lab-benchmark/data")
    ap.add_argument("--out", default="reports/jetson-ai-lab-benchmark/figures")
    args = ap.parse_args()
    data = Path(args.data) if Path(args.data).is_absolute() else REPO / args.data
    out = Path(args.out) if Path(args.out).is_absolute() else REPO / args.out
    out.mkdir(parents=True, exist_ok=True)
    for fn in (fig_throughput_speedbench, fig_latency, fig_longcontext,
               fig_stress_c4):
        p = fn(data, out)
        print(f"wrote {p}")
    return 0


if __name__ == "__main__":
    sys.exit(main())