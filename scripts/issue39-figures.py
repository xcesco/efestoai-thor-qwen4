#!/usr/bin/env python3
"""issue39-figures.py — figure comparative della campagna #39.

Legge $RESULTS/stats/{stats_units.csv,paired.csv,bimodal.csv,images.csv}
(e(images.json per gli ID) e scrive PNG in $RESULTS/figures/:

  fig1-unit-tokps.png   — distribuzione per replica (dot+box) di
                          output_tok_s per scenario × profilo (throughput,
                          speedbench writing/summarization, C1/C4/C8).
  fig2-paired-delta.png — differenze percentuali appaiate mediane con
                          CI95 per confronto (B−A, C−B, C−A), banda ±3%
                          (soglia di rilevanza pratica, PLAN.md).
  fig3-bimodality.png   — repliche throughput C1 per profilo con
                          individuazione dei modi DFlash2.
  fig4-size-vs-perf.png — spazio immagine (estratto) vs mediana
                          throughput C1/C8 — rapporto prestazioni/spazio.

Palette: slot categorici 1-3 della reference dataviz (blue/orange/aqua),
stessa istanza validata dei figure della campagna #26
(scripts/jetson-bench-report-figures.py): worst adjacent CVD Delta E 12.6
all-pairs. Etichette dirette sui mark; una asse per pannello; tabella
view = stats_units.csv / tables.md.

Uso: python3 -I scripts/issue39-figures.py [--results DIR]
"""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

REPOS = Path(__file__).resolve().parent.parent

SERIES = {"A": "#257de0", "B": "#f47230", "C": "#00b894"}  # categorical 1-3
TEXT = "#1f2937"
GRID = "#e5e7eb"
SURFACE = "#ffffff"
THRESH = 3.0


def _style(ax):
    for s in ("top", "right"):
        ax.spines[s].set_visible(False)
    for s in ("left", "bottom"):
        ax.spines[s].set_color(GRID)
    ax.tick_params(colors=TEXT, labelsize=8)
    ax.grid(axis="y", color=GRID, lw=0.6)
    ax.set_axisbelow(True)


def read_csv(path: Path) -> list[dict]:
    if not path.exists():
        return []
    with path.open() as f:
        return list(csv.DictReader(f))


def fnum(x, default=float("nan")):
    try:
        return float(x)
    except (TypeError, ValueError):
        return default


def fig_units(stats_dir: Path, out: Path):
    rows = [r for r in read_csv(stats_dir / "stats_units.csv")
            if r["metric"] == "output_tok_s" and r["phase"] == "measure"]
    if not rows:
        return
    scenarios = []
    seen = set()
    for r in rows:
        k = (r["suite"], r["subset"], r["concurrency"])
        if k not in seen:
            seen.add(k)
            scenarios.append(k)
    scenarios.sort(key=lambda k: (k[0], k[1], int(k[2])))
    n = len(scenarios)
    cols = min(3, n)
    rows_n = (n + cols - 1) // cols
    fig, axes = plt.subplots(rows_n, cols, figsize=(4.6 * cols, 3.6 * rows_n),
                             squeeze=False)
    fig.suptitle("Issue #39 — output tok/s per replica (mediana ± CI95 per profilo)",
                 color=TEXT, fontsize=11)
    for i, (suite, subset, conc) in enumerate(scenarios):
        ax = axes[i // cols][i % cols]
        _style(ax)
        labels = []
        for j, prof in enumerate("ABC"):
            sub = [r for r in rows if (r["suite"], r["subset"], r["concurrency"])
                   == (suite, subset, conc) and r["profile"] == prof]
            if not sub:
                labels.append(prof)
                continue
            n_tot = max((int(fnum(x["n"], 0)) for x in sub), default=0)
            labels.append(f"{prof}\n(n={n_tot})")
            med = fnum(sub[0]["median"])
            lo, hi = fnum(sub[0]["ci95_lo"]), fnum(sub[0]["ci95_hi"])
            ax.bar(j, med, width=0.55, color=SERIES[prof], zorder=3)
            if lo == lo and hi == hi:
                ax.errorbar(j, med, yerr=[[max(0.0, med - lo)], [max(0.0, hi - med)]],
                            color=TEXT, lw=1.0, capsize=3, zorder=4)
            ax.text(j, med, f"{med:.1f}", ha="center", va="bottom",
                    fontsize=7.5, color=TEXT, zorder=5)
        ax.set_xticks(range(3))
        ax.set_xticklabels(labels, color=TEXT)
        title = suite if subset == "-" else f"{suite}/{subset}"
        ax.set_title(f"{title} · C{conc}", color=TEXT, fontsize=9)
    for k in range(n, rows_n * cols):
        axes[k // cols][k % cols].axis("off")
    fig.tight_layout(rect=(0, 0, 1, 0.95))
    fig.savefig(out, dpi=150, facecolor=SURFACE)
    plt.close(fig)


def fig_paired(stats_dir: Path, out: Path):
    rows = [r for r in read_csv(stats_dir / "paired.csv")
            if r["metric"] == "output_tok_s" and r["phase"] == "measure"]
    if not rows:
        return
    scenarios = []
    seen = set()
    for r in rows:
        k = (r["suite"], r["subset"], r["concurrency"])
        if k not in seen:
            seen.add(k)
            scenarios.append(k)
    scenarios.sort(key=lambda k: (k[0], k[1], int(k[2])))
    comps = ["B-A (rimozione pruning)", "C-B (link dinamico)",
             "C-A (effetto complessivo)"]
    fig, ax = plt.subplots(figsize=(max(8, 1.1 * len(scenarios)), 4.2))
    _style(ax)
    ax.axhspan(-THRESH, THRESH, color="#f3f4f6", zorder=1)
    ax.axhline(0, color=TEXT, lw=0.8)
    ax.axhline(THRESH, color="#9ca3af", lw=0.8, ls="--")
    ax.axhline(-THRESH, color="#9ca3af", lw=0.8, ls="--")
    w = 0.25
    for si, (suite, subset, conc) in enumerate(scenarios):
        name = suite if subset == "-" else f"{suite}/{subset}"
        for ci, comp in enumerate(comps):
            r = next((x for x in rows if x["comparison"] == comp
                      and (x["suite"], x["subset"], x["concurrency"])
                      == (suite, subset, conc)), None)
            if not r:
                continue
            med = fnum(r["median_paired_pct"])
            lo, hi = fnum(r["ci95_lo"]), fnum(r["ci95_hi"])
            x = si + (ci - 1) * w
            color = {"B": SERIES["B"], "C": SERIES["C"], "A": SERIES["A"]}[comp[0]]
            ax.bar(x, med, width=w * 0.9, color=color, zorder=3)
            if lo == lo and hi == hi:
                ax.errorbar(x, med, yerr=[[max(0, med - lo)], [max(0, hi - med)]],
                            color=TEXT, lw=0.9, capsize=2, zorder=4)
            ax.text(x, med + (0.4 if med >= 0 else -0.4), f"{med:+.1f}",
                    ha="center", va="bottom" if med >= 0 else "top",
                    fontsize=6.5, color=TEXT, zorder=5)
    ax.set_xticks(range(len(scenarios)))
    ax.set_xticklabels([f"{s if sub == '-' else s + '/' + sub}\nC{c}"
                        for s, sub, c in scenarios], color=TEXT, fontsize=7.5)
    ax.set_ylabel("Δ mediano appaiato %", color=TEXT)
    handles = [plt.Rectangle((0, 0), 1, 1, color=SERIES[p]) for p in "BCA"]
    ax.legend(handles, ["B−A", "C−B", "C−A"], loc="upper left",
              title="confronto", fontsize=8, title_fontsize=8,
              frameon=False, ncol=3)
    ax.set_title("Issue #39 — differenze appaiate output tok/s (banda = soglia ±3%)",
                 color=TEXT, fontsize=11)
    fig.tight_layout()
    fig.savefig(out, dpi=150, facecolor=SURFACE)
    plt.close(fig)


def fig_bimodal(stats_dir: Path, out: Path):
    rows = read_csv(stats_dir / "bimodal.csv")
    if not rows:
        return
    fig, ax = plt.subplots(figsize=(7.5, 3.8))
    _style(ax)
    for i, r in enumerate(rows):
        prof = r["profile"]
        vals = [fnum(v) for v in r.get("values", "").split(";") if v]
        xs = [i + (j - (len(vals) - 1) / 2) * 0.09 for j in range(len(vals))]
        ax.scatter(xs, vals, color=SERIES[prof], s=26, zorder=4,
                   label=f"profilo {prof}")
        split = fnum(r.get("split_after"))
        if split == split:
            ax.axhline(split, color=TEXT, lw=0.7, ls=":", zorder=2)
            ax.text(i + 0.42, split, f"gap {r.get('max_relative_gap_pct')}%",
                    fontsize=7, color=TEXT, va="center")
    ax.set_xticks(range(len(rows)))
    ax.set_xticklabels([f"{r['profile']}\n(n={r.get('n')})" for r in rows],
                       color=TEXT)
    ax.set_ylabel("throughput C1 tok/s (repliche 01…10)", color=TEXT)
    ax.set_title("Issue #39 — bimodalità DFlash2: repliche throughput C1 per profilo "
                 "(linea tratteggiata = split dei modi)", color=TEXT, fontsize=10)
    fig.tight_layout()
    fig.savefig(out, dpi=150, facecolor=SURFACE)
    plt.close(fig)


def fig_size_perf(stats_dir: Path, out: Path, images_json: Path):
    units = read_csv(stats_dir / "stats_units.csv")
    imgs = read_csv(stats_dir / "images.csv")
    if not units or not imgs:
        return
    prof_tag = {"A": "dev-39-a", "B": "dev-39-b", "C": "dev-39-c"}
    fig, axes = plt.subplots(1, 2, figsize=(9.5, 3.8))
    for ax, conc, title in ((axes[0], "1", "C1"), (axes[1], "8", "C8")):
        _style(ax)
        xs, ys, labs = [], [], []
        for prof in "ABC":
            r = next((x for x in units if x["metric"] == "output_tok_s"
                      and x["profile"] == prof and x["suite"] == "throughput"
                      and x["concurrency"] == conc and x["phase"] == "measure"),
                     None)
            im = next((x for x in imgs if x["tag"] == prof_tag[prof]), None)
            if not r or not im:
                continue
            med = fnum(r["median"])
            size_gib = fnum(im["size_bytes"], 0) / 2**30
            if med != med or size_gib <= 0:
                continue
            xs.append(size_gib)
            ys.append(med)
            labs.append(prof)
            ax.scatter(size_gib, med, color=SERIES[prof], s=60, zorder=4)
            ax.annotate(prof, (size_gib, med), textcoords="offset points",
                        xytext=(6, 4), fontsize=9, color=TEXT)
        ax.set_xlabel("GiB immagine (compressed store)", color=TEXT)
        ax.set_ylabel("mediana tok/s", color=TEXT)
        ax.set_title(f"spazio vs prestazioni — throughput {title}",
                     color=TEXT, fontsize=10)
    fig.suptitle("Issue #39 — rapporto spazio risparmiato / prestazioni",
                 color=TEXT, fontsize=11)
    fig.tight_layout(rect=(0, 0, 1, 0.93))
    fig.savefig(out, dpi=150, facecolor=SURFACE)
    plt.close(fig)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--results", default=str(REPOS / "benchmarks" /
                                             "results" / "20261228-issue39"))
    args = ap.parse_args()
    results = Path(args.results)
    stats_dir = results / "stats"
    figs = results / "figures"
    figs.mkdir(parents=True, exist_ok=True)
    images_json = REPOS / "experiments" / "issue39" / "images.json"
    fig_units(stats_dir, figs / "fig1-unit-tokps.png")
    fig_paired(stats_dir, figs / "fig2-paired-delta.png")
    fig_bimodal(stats_dir, figs / "fig3-bimodality.png")
    fig_size_perf(stats_dir, figs / "fig4-size-vs-perf.png", images_json)
    print("figures:", sorted(p.name for p in figs.glob("*.png")))


if __name__ == "__main__":
    main()