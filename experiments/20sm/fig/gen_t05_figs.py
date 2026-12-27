#!/usr/bin/env python3
"""Figure T05 (Epic #30) — report comparativo.

fig-t05-candidates.png : delta mediano candidato vs baseline per fase
                         (decode / verify / prefill), microbench per-kernel.
fig-t05-amdahl.png     : scenario Amdahl teorico — guadagno candidato sul
                         decode step (quota kernel x delta, B=1).

Palette = reference diverging pair del dataviz skill (blue <-> red, midpoint
grigio) + slot 1 sequenziale per il mono-series. Gate portati in python
(node assente su Odino): normal-vision DeltaE 34.2 (>=15), protan 23.1 /
deutan 28.6 (>=8), contrasto mark vs surface 4.13 / 3.79 (>=3), testo
17.6 / 5.7. Source dati: experiments/20sm/results/ (dir canonici, vedi
note a pie' di figura) e docs/kernel-inventory.md §3.1-3.6.

Riuso: python3 experiments/20sm/fig/gen_t05_figs.py
"""
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import os

BLUE = "#257de0"    # miglioramento (reference slot 1 / sequential 450)
RED = "#ec4647"     # regressione (reference slot 8)
GRAY = "#9c9c9c"    # parita' (testo secondario dark; relief: label diretta)
TEXT = "#191919"
TEXT2 = "#666666"
GRID = "#efefef"
ZERO = "#999999"
SURFACE = "#ffffff"

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "assets")

# ---------------------------------------------------------------- figure 1
# (label, delta %) — verdetti canonici (mediane A/B ordine alternato).
DECODE = [
    ("MoE DN P=400 · T=16", -8.9),
    ("MoE DN P=400 · T=64", -10.2),
    ("MoE pair GU336+DN400 w1 · T=64", -4.1),
    ("MoE pair GU336+DN400 w2 · T=64", -6.2),
    ("QSA t1 · S=10 · B=8 pos0=4097", -9.4),
    ("QSA t1 · S=10 · B=8 pos0=511", +2.9),
    ("DFlash2 · S=10 · B=1 pa=2047", -22.6),
    ("DFlash2 · S=10 · B=8 pa=2047", -3.8),
    ("DFlash2 · S=10 · B=8 pa=511", +10.0),
    ("DFlash2 · S=10 · B=4 pa=2047", -0.1),
]
VERIFY = [
    ("QSA shkv · S=10 · U=512", -1.9),
    ("QSA tree · S=10 · U=512", -2.6),
    ("LM head · epi1 M=56 (80 CTA)", -18.7),
    ("LM head · epi2 M=64 (80 CTA)", -14.8),
    ("LM head · epi3 M=32 (80 CTA)", -17.1),
    ("LM head · epi3 M=64 (80 CTA)", -17.1),
    ("LM head · epi0 M=64 (80 CTA)", -15.9),
    ("LM head · epi0 M=16 (80 CTA)", +3.9),
]
PREFILL = [
    ("MoE M9 · 20 CTA ov · T=1024", -6.4),
    ("MoE M9 · 20 CTA ov · T=2048", -16.6),
    ("GDN · V2 32 CTA · nc=4 (kernel)", -4.7),
    ("GDN · V2 32 CTA · nc=10 (kernel)", -6.8),
    ("GDN · path chunk64 · T=8K", -2.6),
    ("GDN · path chunk64 · T=32K", -0.9),
]
PANELS = [
    ("Decode — B=1/B=8 sintetici, clock warm", DECODE),
    ("Verify / logit batch — LM head 80 CTA (M≥24 vince; EPI0-M16 regressione)",
     VERIFY),
    ("Prefill — T token, contesto 8K–32K", PREFILL),
]
FOOT1 = ("Canonici: moe decode 120537Z/120916Z + w2 123353Z · prefill "
         "122330Z/122503Z · gdn 114942Z + 115205Z/115217Z · lm 125830Z/"
         "125946Z/125950Z/130226Z · qsa 134953Z/134955Z/134535Z + A/B "
         "134611Z-134614Z/135751Z · df2 131015Z/131026Z/131044Z/131045Z + "
         "A/B 131125Z-131127Z + regressione 131241Z/131251Z (prefisso "
         "20261227T).")
FOOT2 = ("Microbench per-kernel (non end-to-end) · A/B ordine alternato, reps 7–31 · "
         "servizio live attivo (contesa documentata; righe cv! marcate contaminate) · "
         "clock warm (gpu_warmup post-ref). Sinistra = candidato più veloce; "
         "grigio = parità (|Δ| < 0.5%).")


def color_for(d):
    if d < -0.5:
        return BLUE
    if d > 0.5:
        return RED
    return GRAY


def fig_candidates():
    heights = [len(rows) for _, rows in PANELS]
    total = sum(heights)
    fig_h = 1.35 + total * 0.345 + 1.15
    fig = plt.figure(figsize=(11.6, fig_h), dpi=160)
    fig.patch.set_facecolor(SURFACE)
    gs = fig.add_gridspec(3, 1, height_ratios=heights, hspace=0.16,
                          left=0.315, right=0.965, top=0.905, bottom=0.145)
    fig.suptitle("Epic #30 — Candidati 20 SM: delta mediano vs baseline "
                 "(microbench per-kernel)",
                 x=0.02, y=0.977, ha="left", fontsize=14.5, weight="bold",
                 color=TEXT)
    fig.text(0.02, 0.947,
             "A/B ordine alternato · mediana reps 7–31 · dir canonici in "
             "results/ · servizio live attivo: contesa documentata",
             fontsize=9.3, color=TEXT2, ha="left")
    axes = [fig.add_subplot(gs[i]) for i in range(3)]
    for (title, rows), ax in zip(PANELS, axes):
        n = len(rows)
        ys = list(range(n))[::-1]  # prima riga in alto
        for y, (label, d) in zip(ys, rows):
            ax.barh(y, d, height=0.62, color=color_for(d), zorder=3,
                    edgecolor="none")
            off = 0.7 if d >= 0 else -0.7
            ha = "left" if d >= 0 else "right"
            ax.text(d + off, y, f"{d:+.1f}%", va="center", ha=ha,
                    fontsize=8.6, color=TEXT, zorder=4)
            ax.text(-26.6, y, label, va="center", ha="right",
                    fontsize=8.7, color=TEXT, zorder=4, clip_on=False)
        ax.set_xlim(-26, 14)
        ax.set_ylim(-0.75, n - 0.25)
        ax.set_yticks([])
        ax.xaxis.set_major_locator(plt.MultipleLocator(5))
        ax.xaxis.set_minor_locator(plt.MultipleLocator(1))
        ax.tick_params(axis="x", labelsize=8, colors=TEXT2, length=2)
        ax.grid(axis="x", color=GRID, lw=0.8, zorder=1)
        ax.grid(axis="x", which="minor", color=GRID, lw=0.35, zorder=1)
        ax.axvline(0, color=ZERO, lw=1.2, zorder=2)
        for s in ("top", "right", "left", "bottom"):
            ax.spines[s].set_visible(False)
        ax.set_title(title, loc="left", fontsize=11.3, weight="bold",
                     color=TEXT, pad=7)
    # etichetta asse x sull'ultimo pannello
    axes[-1].set_xlabel("Delta mediano candidato vs baseline (%) — sinistra "
                        "= candidato più veloce", fontsize=9, color=TEXT2,
                        labelpad=5)
    fig.text(0.02, 0.092, FOOT1, fontsize=7.3, color=TEXT2, ha="left",
             va="top", wrap=True)
    fig.text(0.02, 0.040, FOOT2, fontsize=7.3, color=TEXT2, ha="left",
             va="top")
    path = os.path.join(OUT, "fig-t05-candidates.png")
    fig.savefig(path, facecolor=SURFACE)
    plt.close(fig)
    print("scritto:", path)


# ---------------------------------------------------------------- figure 2
AMD = [
    ("MoE DN · P=400 / w2", 1.5, "≈1.0–2.0%", BLUE),
    ("DFlash2 · S=10 · B=1", 0.7, "≈0.7%", BLUE),
    ("QSA t1 · S=10 / S=28", 0.35, "≈0.2–0.5%", BLUE),
    ("LM head · 80 CTA (decode M≤16)", 0.0, "≈0% (parità M≤16)", GRAY),
]
FOOT3 = ("Teorico, ordine di grandezza — quota kernel (medie lab × layer) × "
         "delta mediano · B=1 · TPOT 6.2–7.3 ms (#26, C1 warm). "
         "MoE: 40 layer × 30–60 µs (T=1 contaminato; scaling da T=16/64 non "
         "verificato) = 1.2–2.4 ms/step (20–35%); DN −8.4…−10.9% a T=16/64. "
         "DFlash2: 5 layer × ~0.043 ms ≈ 0.22 ms (~3%) × −22.6%. "
         "QSA t1: 10 layer × 0.016–0.026 ms = 0.16–0.26 ms (~3%). "
         "LM head full-plan M=7 ≈ 2.6–2.9 ms (35–45%, cv 37–50%) ma parità "
         "M≤16; reduced-plan (34 tile) a 56 CTA = 0.154 ms — piano alternativo "
         "da validare end-to-end. GDN ricorrenza decode + HC4 + sampler + "
         "altro ≈ 2–3 ms non misurati in questa campagna. "
         "Totale ≈ 1–3% → coerente con Fase 6 (knob 7→14 end-to-end null). "
         "Prefill/TTFT: quota non profilata end-to-end.")


def fig_amdahl():
    fig, ax = plt.subplots(figsize=(9.4, 3.9), dpi=160)
    fig.patch.set_facecolor(SURFACE)
    ax.set_facecolor(SURFACE)
    n = len(AMD)
    ys = list(range(n))[::-1]
    for y, (label, gain, rng, col) in zip(ys, AMD):
        if gain > 0:
            ax.barh(y, gain, height=0.56, color=col, zorder=3)
        else:
            ax.plot([0], [y], marker="o", ms=7, color=col, zorder=3,
                    markeredgecolor=SURFACE, markeredgewidth=1.4)
        ax.text(gain + 0.06 if gain > 0 else 0.06, y, rng, va="center",
                ha="left", fontsize=8.8, color=TEXT, zorder=4)
        ax.text(-0.02, y, label, va="center", ha="right", fontsize=9.0,
                color=TEXT, zorder=4, clip_on=False,
                transform=ax.get_yaxis_transform())
    ax.set_xlim(-0.12, 2.35)
    ax.set_ylim(-0.7, n - 0.3)
    ax.set_yticks([])
    ax.xaxis.set_major_locator(plt.MultipleLocator(0.5))
    ax.tick_params(axis="x", labelsize=8, colors=TEXT2, length=2)
    ax.grid(axis="x", color=GRID, lw=0.8, zorder=1)
    ax.axvline(0, color=ZERO, lw=1.2, zorder=2)
    for s in ("top", "right", "left", "bottom"):
        ax.spines[s].set_visible(False)
    ax.set_xlabel("Guadagno teorico sul decode step (% di TPOT)", fontsize=9,
                  color=TEXT2, labelpad=5)
    ax.set_title("Scenario Amdahl teorico — guadagno candidato sul decode "
                 "step (B=1)", loc="left", fontsize=12.5, weight="bold",
                 color=TEXT, pad=26)
    ax.text(0, 1.05, "quota kernel × delta mediano · barre al midpoint, "
                     "range annotato · grigio = parità",
            transform=ax.transAxes, fontsize=8.6, color=TEXT2, ha="left",
            va="bottom")
    fig.text(0.02, 0.24, FOOT3, fontsize=7.2, color=TEXT2, ha="left",
             va="top", wrap=True)
    fig.subplots_adjust(left=0.30, right=0.97, top=0.84, bottom=0.30)
    path = os.path.join(OUT, "fig-t05-amdahl.png")
    fig.savefig(path, facecolor=SURFACE)
    plt.close(fig)
    print("scritto:", path)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    fig_candidates()
    fig_amdahl()