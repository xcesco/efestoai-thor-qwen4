#!/usr/bin/env python3
"""Render compact bilingual C1 figures for the project READMEs.

Uses the frozen Jetson AI Lab report exports, without re-running benchmarks:
    python3 scripts/jetson-bench-readme-figures.py
"""
from __future__ import annotations

import csv
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Patch

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "reports" / "jetson-ai-lab-benchmark" / "data"
OUT = ROOT / "docs" / "assets"
SUITES = (
    "table-throughput.csv",
    "table-speedbench-writing.csv",
    "table-speedbench-summarization.csv",
)
EFESTOAI = "#257de0"
NVIDIA = "#b74b20"
INK = "#17212b"
MUTED = "#536370"
GRID = "#dce3e9"

TEXT = {
    "en": {
        "title": "Single-request concurrency (C1)",
        "labels": ["Synthetic throughput", "SPEED-Bench writing", "SPEED-Bench summarization"],
        "nvidia": "NVIDIA vLLM recipe",
        "unit": "Output tokens/s (end-to-end, including TTFT)",
        "note": "Jetson AGX Thor T5000 · 2026-12-27 · 120 W · median of 3 runs",
    },
    "it": {
        "title": "Una richiesta alla volta (C1)",
        "labels": ["Throughput sintetico", "SPEED-Bench scrittura", "SPEED-Bench sintesi"],
        "nvidia": "Ricetta NVIDIA vLLM",
        "unit": "Token di output/s (end-to-end, TTFT incluso)",
        "note": "Jetson AGX Thor T5000 · 2026-12-27 · 120 W · mediana di 3 prove",
    },
}


def read_c1(filename):
    with (DATA / filename).open(encoding="utf-8", newline="") as stream:
        rows = [r for r in csv.DictReader(stream) if r["concurrency"] == "c1"]
    if len(rows) != 1:
        raise ValueError(f"{filename}: expected exactly one C1 row")
    row = rows[0]
    if (row["efestoai_n_error"], row["nvidia_n_error"]) != ("0", "0"):
        raise ValueError(f"{filename}: unexpected failed measured requests")
    return (
        float(row["efestoai_output_tok_s_median"]),
        float(row["nvidia_output_tok_s_median"]),
        float(row["delta_pct_throughput"]),
    )


def fmt(value, lang, signed=False):
    string = f"{value:+.1f}" if signed else f"{value:.1f}"
    return string.replace(".", ",") if lang == "it" else string


def render(rows, lang):
    labels = TEXT[lang]
    fig, ax = plt.subplots(figsize=(8, 4.0), dpi=180, facecolor="white")
    ax.set_facecolor("white")
    fig.subplots_adjust(left=0.34, right=0.82, bottom=0.22, top=0.76)
    fig.text(0.035, 0.94, labels["title"], fontsize=18, fontweight="bold", color=INK)
    fig.legend(
        handles=[Patch(color=EFESTOAI, label="EfestoAI Pico"),
                 Patch(color=NVIDIA, label=labels["nvidia"])],
        loc="upper left", bbox_to_anchor=(0.027, 0.875), ncol=2,
        frameon=False, fontsize=11, handlelength=1.3, labelcolor=INK,
    )
    fig.text(0.845, 0.79, "Δ", fontsize=11, color=MUTED, fontweight="bold")
    for idx, (efesto, nvidia, delta) in enumerate(rows):
        y = 2 - idx
        ax.barh(y + 0.18, efesto, height=0.31, color=EFESTOAI, zorder=3)
        ax.barh(y - 0.18, nvidia, height=0.31, color=NVIDIA, zorder=3)
        for val, pos in ((efesto, y + 0.18), (nvidia, y - 0.18)):
            ax.text(val + 2.0, pos, fmt(val, lang), va="center", color=INK,
                    fontsize=10, fontweight="semibold")
        ax.text(1.055, y, fmt(delta, lang, signed=True) + "%", va="center",
                ha="left", transform=ax.get_yaxis_transform(), clip_on=False,
                fontsize=12, color="#164d82", fontweight="bold")
    ax.set_yticks([2, 1, 0], labels=labels["labels"])
    ax.tick_params(axis="y", length=0, labelsize=10, pad=8, colors=INK)
    ax.set_xlim(0, 170)
    ax.set_ylim(-0.49, 2.49)
    ax.set_xticks([0, 40, 80, 120, 160])
    ax.tick_params(axis="x", colors=MUTED, length=0, labelsize=9)
    ax.xaxis.grid(True, color=GRID, linewidth=0.7)
    ax.set_axisbelow(True)
    for spine in ax.spines.values():
        spine.set_visible(False)
    ax.set_xlabel(labels["unit"], fontsize=10, color=INK, labelpad=8)
    fig.text(0.035, 0.045, labels["note"], fontsize=9, color=MUTED)
    OUT.mkdir(parents=True, exist_ok=True)
    fig.savefig(OUT / f"benchmark-c1.{lang}.png", dpi=180, facecolor="white",
                metadata={"Title": labels["title"], "Description": "20261227-t02-campaign"})
    plt.close(fig)


def main():
    rows = [read_c1(filename) for filename in SUITES]
    for language in TEXT:
        render(rows, language)


if __name__ == "__main__":
    main()
