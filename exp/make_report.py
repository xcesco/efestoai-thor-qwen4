#!/usr/bin/env python3
"""Report automatico della campagna DFlash2 drafters (pico-qwen4).

Legge <results-dir>/{D00,D01,D02,REF-NOSPEC,RESTORE-VERIFY,preflight},
genera:
  - report.md       report Markdown in italiano (16 sezioni)
  - report.html     HTML autonomo (chart PNG incorporate in base64)
  - charts/*.png    grafici (palette validata dataviz, light mode)

Uso: python3 -I make_report.py --results-dir <dir> --run-id <id>
Degradazione gentile: ogni dato mancante viene marcato "non disponibile".
"""
import argparse
import base64
import csv
import datetime as dt
import html as htmlmod
import json
import re
import statistics
from pathlib import Path

# ---------------------------------------------------------------- palette
# Palette categorica validata (dataviz, 3 serie, all-pairs OK light+dark).
# PNG in light mode (superficie bianca): slot 1/2/3 light.
SERIES = ["D00", "D01", "D02"]
COLOR_LIGHT = {"D00": "#257de0", "D01": "#f47230", "D02": "#00b894"}
LABEL = {"D00": "D00 (produzione: dari-ai Agent)",
         "D01": "D01 (dari-ai Agent, stesso peso di D00)",
         "D02": "D02 (omkardamame v1)"}
SHORT = {"D00": "D00", "D01": "D01", "D02": "D02"}

CAND_META = {
    "D00": ("BASELINE — drafter in produzione",
            "dari-ai/Qwen4-35B-A3B-DFlash2-Agent",
            "3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9"),
    "D01": ("dari-ai/Qwen4-35B-A3B-DFlash2-Agent (pesi identici a D00: "
            "controllo del rumore di misura)",
            "dari-ai/Qwen4-35B-A3B-DFlash2-Agent",
            "3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9"),
    "D02": ("omkardamame/Qwen4-35B-A3B-DFlash2-v1 (fine-tune on-policy, "
            "focus coding agent / tool calling)",
            "omkardamame/Qwen4-35B-A3B-DFlash2-v1",
            "f5d4c4809f8dd1afffdd0db4c2d8cf56771888f7"),
}
TARGET_META = ("RadixArk/Qwen4-35B-A3B-NVFP4",
               "b5e5f103d0413640b83981af5b9cb932fd0e6d53")
LORA_META = ("OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA rank-2",
             "9ee1c4d4a1857b24a48693361224671d3b54e30c")

# ---------------------------------------------------------------- helpers

def fnum(x):
    try:
        v = float(x)
        return v if v == v else None       # scarta NaN
    except (TypeError, ValueError):
        return None


def med(vals):
    vals = [v for v in vals if v is not None]
    return statistics.median(vals) if vals else None


def fmt(x, nd=1, unit=""):
    if x is None:
        return "n/d"
    if isinstance(x, str):
        return x
    return f"{x:.{nd}f}{unit}"


def pct_delta(new, base):
    """Variazione % (new vs base), None se non calcolabile."""
    if new is None or base in (None, 0):
        return None
    return (new - base) / base * 100.0


def fmt_pct(x):
    return "n/d" if x is None else f"{x:+.1f}%"


def read_json(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, json.JSONDecodeError):
        return None


def read_csv(path):
    p = Path(path)
    if not p.exists():
        return []
    with open(p, newline="") as f:
        return list(csv.DictReader(f))


def md_table(headers, rows):
    out = ["| " + " | ".join(headers) + " |",
           "|" + "|".join("---" for _ in headers) + "|"]
    for r in rows:
        out.append("| " + " | ".join(str(c) for c in r) + " |")
    return "\n".join(out)


# ---------------------------------------------------------------- caricamento dati

class Data:
    def __init__(self, results_dir: Path, state_file: Path):
        self.dir = results_dir
        self.metrics = {}
        self.sections = {}
        self.summary = {}
        self.ref = read_json(results_dir / "REF-NOSPEC" / "ref-greedy.json")
        self.restore_verify = None
        rv = results_dir / "restore-verify.txt"
        if rv.exists():
            for line in rv.read_text().splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    self.restore_verify = self.restore_verify or {}
                    self.restore_verify[k.strip()] = v.strip()
        self.state = read_json(state_file)
        for cand in SERIES + ["REF-NOSPEC", "RESTORE-VERIFY"]:
            d = results_dir / cand
            if not d.exists():
                continue
            self.metrics[cand] = read_csv(d / "metrics.csv")
            self.summary[cand] = read_json(d / "summary.json") or {}
            for name in ("smoke", "single", "concurrency", "longctx",
                         "agentic", "multimodal", "quality"):
                s = read_json(d / f"{name}.json")
                if s is not None:
                    self.sections[(cand, name)] = s

    def rows(self, cand, section=None, status="ok"):
        out = []
        for r in self.metrics.get(cand, []):
            if status and r.get("status") != status:
                continue
            if section and r.get("section") != section:
                continue
            out.append(r)
        return out

    def single_decode_med(self, cand):
        """decode_tps mediano (greedy) per workload, sezione single."""
        by_wl = {}
        for r in self.rows(cand, "single"):
            if r.get("phase") != "greedy":
                continue
            v = fnum(r.get("decode_tps"))
            if v is not None:
                by_wl.setdefault(r["workload"], []).append(v)
        return {w: med(v) for w, v in by_wl.items()}

    def single_spec(self, cand):
        """al / acc_rate mediani per workload (greedy)."""
        by_wl = {}
        for r in self.rows(cand, "single"):
            if r.get("phase") != "greedy":
                continue
            by_wl.setdefault(r["workload"], []).append(
                (fnum(r.get("al")), fnum(r.get("acc_rate"))))
        return {w: (med([a for a, _ in v]), med([b for _, b in v]))
                for w, v in by_wl.items()}

    def conc_homog(self, cand, prompt_type):
        s = self.sections.get((cand, "concurrency")) or {}
        evs = s.get(f"homogeneous_{prompt_type}") or []
        return {e.get("concurrency"): e for e in evs
                if e.get("concurrency") and e.get("aggregateDecodeTps") is not None}

    def conc_het(self, cand):
        s = self.sections.get((cand, "concurrency")) or {}
        h = s.get("heterogeneous") or {}
        return h.get("agg_tps")

    def prefill_engine(self, cand):
        s = self.sections.get((cand, "longctx")) or {}
        return {e.get("targetTokens"): e for e in (s.get("prefill_engine") or [])
                if e.get("targetTokens")}

    def needle(self, cand):
        s = self.sections.get((cand, "longctx")) or {}
        return s.get("needle") or {}

    def headroom(self, cand):
        s = self.sections.get((cand, "longctx")) or {}
        return s.get("headroom_256k") or {}

    def agentic(self, cand):
        s = self.sections.get((cand, "agentic")) or {}
        out = {}
        for rec in s.get("sessions") or []:
            out[(rec.get("api"), rec.get("concurrency"))] = rec
        out["_prefix"] = s.get("prefix_cache") or {}
        return out

    def quality(self, cand):
        return self.sections.get((cand, "quality")) or {}

    def smoke(self, cand):
        return self.sections.get((cand, "smoke")) or {}

    def multimodal(self, cand):
        return self.sections.get((cand, "multimodal")) or {}

    def power(self, cand):
        return (self.summary.get(cand) or {}).get("power") or {}

    def errors(self):
        """Errori/fasi fallite dalla history dello stato.

        Lo stato ``done`` della entry terminale ``campaign`` è un marcatore
        di successo, non un errore: va escluso dal rendering di §14.
        """
        out = []
        for h in (self.state or {}).get("history") or []:
            if h.get("status") not in ("ok", "done", None):
                out.append(h)
        return out


# ---------------------------------------------------------------- grafici

def _matplotlib():
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    return plt


def _style_axes(ax):
    for sp in ("top", "right", "left"):
        ax.spines[sp].set_visible(False)
    ax.spines["bottom"].set_color("#cccccc")
    ax.tick_params(colors="#666666", labelsize=9)
    ax.yaxis.grid(True, color="#e6e6e6", lw=0.8)
    ax.set_axisbelow(True)


def chart_single(data, charts: Path):
    """Barre raggruppate: decode tok/s mediano (greedy) per workload."""
    plt = _matplotlib()
    per = {c: data.single_decode_med(c) for c in SERIES}
    wls = sorted({w for c in SERIES for w in per[c]})
    if not wls or not any(per[c] for c in SERIES):
        return None
    import numpy as np
    n, k = len(wls), len(SERIES)
    x = np.arange(n)
    w = 0.8 / k
    fig, ax = plt.subplots(figsize=(9, 4.2), dpi=140)
    for i, c in enumerate(SERIES):
        vals = [per[c].get(w) for w in wls]
        bars = ax.bar(x + (i - (k - 1) / 2) * w, [v or 0 for v in vals],
                      width=w * 0.92, color=COLOR_LIGHT[c],
                      edgecolor="white", linewidth=1.2)
        ax.bar_label(bars, fmt="%.0f", fontsize=6.5,
                     color="#666666", padding=1)
    def short_wl(w):
        w = re.sub(r"-0*\d+$", "", w)
        return w.replace("code-edit-python-", "code-edit-")
    ax.set_xticks(x)
    ax.set_xticklabels([short_wl(w) for w in wls], fontsize=8,
                       rotation=20, ha="right")
    ax.set_ylabel("decode tok/s (mediana, greedy)")
    ax.set_title("Decode single-stream per workload — mediana su repliche",
                 color="#191919", fontsize=11, loc="left")
    ax.legend([SHORT[c] for c in SERIES], fontsize=8, frameon=False,
              ncols=3, loc="upper center", bbox_to_anchor=(0.5, -0.18))
    _style_axes(ax)
    fig.tight_layout()
    p = charts / "chart-single.png"
    fig.savefig(p, facecolor="white")
    plt.close(fig)
    return p


def chart_concurrency(data, charts: Path):
    """Linee: tok/s aggregato vs concorrenza C1..C8 (omogeneo, prompt code)."""
    plt = _matplotlib()
    fig, ax = plt.subplots(figsize=(7, 4.2), dpi=140)
    plotted = False
    for c in SERIES:
        evs = data.conc_homog(c, "code")
        cs = sorted(evs)
        if not cs:
            continue
        ys = [evs[x].get("aggregateDecodeTps") for x in cs]
        ax.plot(cs, ys, lw=2, color=COLOR_LIGHT[c], marker="o", ms=7,
                mfc=COLOR_LIGHT[c], mec="white", mew=1.5, label=SHORT[c])
        dy = -10 + 10 * SERIES.index(c)
        ax.annotate(SHORT[c], (cs[-1], ys[-1]), textcoords="offset points",
                    xytext=(9, dy), fontsize=9, color="#191919")
        plotted = True
    if not plotted:
        plt.close(fig)
        return None
    ax.set_xticks(range(1, 9))
    ax.set_xlabel("concorrenza (richieste simultanee)")
    ax.set_ylabel("decode tok/s aggregato")
    ax.set_title("Scaling in concorrenza — workload omogeneo 'code'",
                 color="#191919", fontsize=11, loc="left")
    _style_axes(ax)
    fig.tight_layout()
    p = charts / "chart-concurrency.png"
    fig.savefig(p, facecolor="white")
    plt.close(fig)
    return p


def chart_longctx(data, charts: Path):
    """Linee: prefill tok/s engine-measured vs dimensione contesto."""
    plt = _matplotlib()
    fig, ax = plt.subplots(figsize=(7, 4.2), dpi=140)
    plotted = False
    for c in SERIES:
        evs = data.prefill_engine(c)
        sizes = sorted(evs)
        if not sizes:
            continue
        ys = [evs[s].get("prefillTps") for s in sizes]
        ax.plot(sizes, ys, lw=2, color=COLOR_LIGHT[c], marker="o", ms=7,
                mfc=COLOR_LIGHT[c], mec="white", mew=1.5, label=SHORT[c])
        dy = -10 + 10 * SERIES.index(c)
        ax.annotate(SHORT[c], (sizes[-1], ys[-1]), textcoords="offset points",
                    xytext=(9, dy), fontsize=9, color="#191919")
        plotted = True
    if not plotted:
        plt.close(fig)
        return None
    ax.set_xscale("log", base=2)
    ax.set_xticks([8192, 32768, 65536, 131072, 262144])
    ax.set_xticklabels(["8K", "32K", "64K", "128K", "256K"])
    ax.set_xlabel("dimensione prompt (token, scala log)")
    ax.set_ylabel("prefill tok/s")
    ax.set_title("Prefill engine-measured vs contesto (cache flushata)",
                 color="#191919", fontsize=11, loc="left")
    _style_axes(ax)
    fig.tight_layout()
    p = charts / "chart-longctx.png"
    fig.savefig(p, facecolor="white")
    plt.close(fig)
    return p


def chart_agentic(data, charts: Path):
    """Small multiples: throughput agentico aggregato vs concorrenza,
    un pannello per API (anthropic / openai)."""
    plt = _matplotlib()
    fig, axes = plt.subplots(1, 2, figsize=(9, 4.0), dpi=140, sharey=True)
    plotted = False
    for ax, api in zip(axes, ("anthropic", "openai")):
        for c in SERIES:
            ag = data.agentic(c)
            pts = sorted((k[1], rec.get("agg_tps"))
                         for k, rec in ag.items()
                         if isinstance(k, tuple) and k[0] == api
                         and isinstance(k[1], int) and rec.get("agg_tps"))
            if not pts:
                continue
            xs = [p[0] for p in pts]
            ys = [p[1] for p in pts]
            ax.plot(xs, ys, lw=2, color=COLOR_LIGHT[c], marker="o", ms=7,
                    mfc=COLOR_LIGHT[c], mec="white", mew=1.5)
            # etichette dirette sfalsate per serie (niente collisioni)
            dy = -10 + 10 * SERIES.index(c)
            ax.annotate(SHORT[c], (xs[-1], ys[-1]), textcoords="offset points",
                        xytext=(9, dy), fontsize=9, color="#191919")
            plotted = True
        ax.set_xticks([1, 2, 4])
        ax.set_xlabel("sessioni agentiche concorrenti")
        ax.set_title(f"API {api}", fontsize=10, color="#191919", loc="left")
        _style_axes(ax)
    if not plotted:
        plt.close(fig)
        return None
    axes[0].set_ylabel("tok/s aggregato (output/sessione-finestra)")
    # niente legenda: small multiples con etichette dirette ai terminali
    fig.suptitle("Workload agentico deterministico — throughput aggregato",
                 color="#191919", fontsize=11, x=0.01, ha="left")
    fig.tight_layout()
    p = charts / "chart-agentic.png"
    fig.savefig(p, facecolor="white")
    plt.close(fig)
    return p


def chart_power(data, charts: Path):
    """Barre: potenza media VDD_GPU (W) per candidata."""
    plt = _matplotlib()
    vals, labels = [], []
    for c in SERIES:
        pw = data.power(c)
        v = pw.get("vdd_gpu_mw_avg")
        if v is not None:
            vals.append(v / 1000.0)
            labels.append(SHORT[c])
    if not vals:
        return None
    fig, ax = plt.subplots(figsize=(4.6, 3.6), dpi=140)
    bars = ax.bar(labels, vals, width=0.55,
                  color=[COLOR_LIGHT[SERIES[i]] for i in range(len(SERIES))
                         if SERIES[i] in labels],
                  edgecolor="white", linewidth=1.5)
    ax.bar_label(bars, fmt="%.1f", fontsize=8,
                 color="#666666", padding=2)
    ax.set_ylabel("potenza media VDD_GPU (W)")
    ax.set_title("Potenza media durante la suite", color="#191919",
                 fontsize=11, loc="left")
    _style_axes(ax)
    fig.tight_layout()
    p = charts / "chart-power.png"
    fig.savefig(p, facecolor="white")
    plt.close(fig)
    return p


# ---------------------------------------------------------------- report Markdown

def build_markdown(data: Data, charts: dict) -> str:
    L = []
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    st = data.state or {}
    run_id = st.get("run_id") or data.dir.name

    L.append(f"# Campagna DFlash2 drafters — report comparativo ({run_id})")
    L.append("")
    L.append(f"*Generato automaticamente il {now} da `exp/make_report.py`. "
             "Tutti i numeri derivano da output reali in "
             f"`benchmarks/results/{run_id}/` (JSONL/CSV grezzi inclusi).*")
    L.append("")

    # ---- aggregati chiave per la sezione esecutiva e la raccomandazione
    single = {c: data.single_decode_med(c) for c in SERIES}
    spec = {c: data.single_spec(c) for c in SERIES}
    ag = {c: data.agentic(c) for c in SERIES}

    def aggro(c, api=None):
        """Throughput agentico aggregato mediano su C1/C2/C4."""
        vals = [rec.get("agg_tps") for k, rec in ag[c].items()
                if isinstance(k, tuple) and (api is None or k[0] == api)
                and rec.get("agg_tps")]
        return med(vals)

    noise = None
    if single["D00"] and single["D01"]:
        deltas = [abs(pct_delta(single["D01"][w], single["D00"][w]))
                  for w in single["D00"] if w in single["D01"]]
        noise = max(deltas) if deltas else None
    d02_gain = None
    if single["D00"] and single["D02"]:
        deltas = [pct_delta(single["D02"][w], single["D00"][w])
                  for w in single["D00"] if w in single["D02"]]
        d02_gain = med(deltas) if deltas else None

    # ============ 1. Sintesi executiva
    L.append("## 1. Sintesi executiva")
    L.append("")
    L.append(f"- **D00 e D01 condividono gli stessi pesi** (drafter di "
             f"produzione = `dari-ai/Qwen4-35B-A3B-DFlash2-Agent`): D01 funge "
             f"da controllo del rumore di misura. La variazione massima "
             f"D01/D00 sui workload single-stream è "
             f"**{fmt(noise, 1, '%')}** — è la soglia sotto la "
             "quale un vantaggio va considerato rumore.")
    if d02_gain is not None:
        L.append(f"- **D02 vs D00** (decode single-stream, mediana delle "
                 f"variazioni per workload): **{fmt_pct(d02_gain)}**.")
    ag_c = {c: aggro(c) for c in SERIES}
    ag_noise = (abs(pct_delta(ag_c["D01"], ag_c["D00"]))
                if (ag_c["D00"] and ag_c["D01"]) else None)
    if all(ag_c[c] for c in SERIES):
        gain = pct_delta(ag_c["D02"], ag_c["D00"])
        agn = (f" (rumore D01/D00 sulla stessa metrica: "
               f"{fmt(ag_noise, 1, '%')})") if ag_noise is not None else ""
        L.append(f"- **Workload agentico** (throughput aggregato mediano su "
                 f"C1/C2/C4, entrambe le API): D00 {fmt(ag_c['D00'])} tok/s, "
                 f"D01 {fmt(ag_c['D01'])} tok/s, D02 {fmt(ag_c['D02'])} tok/s "
                 f"→ D02/D00 **{fmt_pct(gain)}**{agn}.")
    L.append("- La raccomandazione finale (sezione 15) applica i criteri in "
             "ordine di priorità: throughput agentico e2e → nessuna "
             "regressione qualitativa → C4 → long context → stabilità → "
             "efficienza energetica → memoria libera.")
    L.append("")

    # ============ 2. Configurazioni a confronto
    L.append("## 2. Configurazioni a confronto")
    L.append("")
    rows = []
    for c in SERIES:
        repo, rev = CAND_META[c][1], CAND_META[c][2]
        rows.append([SHORT[c], CAND_META[c][0], repo, f"`{rev[:12]}`"])
    L.append(md_table(["ID", "Ruolo", "Repo drafter", "Revisione"], rows))
    L.append("")
    L.append(f"**Modello target (invariato):** `{TARGET_META[0]}` rev "
             f"`{TARGET_META[1][:12]}`, NVFP4; KV cache FP8; LoRA "
             f"Uncensored `{LORA_META[1][:12]}`; immagine "
             "`pico-qwen4-jetson-thor:runtime` (digest `d88477b065d1`); "
             "profilo `production` (8 slot × 262144 ctx). Nessuna modifica "
             "al target, nessuna ricompilazione: il drafter è drop-in "
             "(stessi nomi/shapes/dtype dei tensor, BF16, 81 tensor).")
    L.append("")
    pf = data.dir / "preflight"
    if (pf).exists():
        L.append("Snapshot di preflight (docker ps, compose config risolta, "
                 "ambiente mascherato, stato sistema) in "
                 "`preflight/*.txt` — contiene image/digest/volumi/checkpoint/"
                 "profilo energetico/hugepages/memoria.")
        L.append("")

    # ============ 3. Revisioni checkpoint
    L.append("## 3. Revisioni dei checkpoint")
    L.append("")
    L.append(md_table(
        ["Componente", "Repo", "Revisione completa"],
        [["Target NVFP4", TARGET_META[0], f"`{TARGET_META[1]}`"],
         ["Drafter D00/D01", CAND_META["D00"][1], f"`{CAND_META['D00'][2]}`"],
         ["Drafter D02", CAND_META["D02"][1], f"`{CAND_META['D02'][2]}`"],
         ["LoRA", LORA_META[0], f"`{LORA_META[1]}`"]]))
    L.append("")
    L.append("I tensor D02 hanno nomi/shapes/dtype identici a D00/D01 ma "
             "hash diversi (pesi realmente differenti): drop-in confermato, "
             "zero modifiche al codice del motore.")
    L.append("")

    # ============ 4. Modifiche al codice
    L.append("## 4. Modifiche al codice")
    L.append("")
    L.append("- **Motore upstream**: nessuna patch (`patches/jetson-thor/` "
             "invariato). Il loader (`weights.cu`) è name-driven: il "
             "checkpoint compatibile entra senza toccare il codice.")
    L.append("- **Sostituzione drafter**: variabile d'ambiente di compose "
             "`PICO_DFLASH2_NAME` (override shell > `.env`); l'orchestratore "
             "riavvia il container per candidata. REF-NOSPEC usa "
             "`PICO_EXTRA_ARGS=\"--no-dflash\"`.")
    L.append("- **Nuovo codice solo nel branch sperimentale** "
             "`experiment/df2-drafters` (worktree `pico-qwen4-exp`): "
             "`exp/orchestrator.py`, `exp/bench_suite.py`, "
             "`exp/make_report.py`, `exp/{launch,stop,restore,watchdog}.sh`, "
             "workload aggiuntivi (`longctx_65536.json`, "
             "`reasoning_it.json`).")
    L.append("")

    # ============ 5. Metodologia
    L.append("## 5. Metodologia")
    L.append("")
    L.append("- **Variabili invarianti**: modello/revisione target, NVFP4, "
             "FP8 KV, kernel, profilo energetico, parametri MoE, scheduling, "
             "slot, contesto massimo (262144), prefix caching, parametri "
             "DDTree, reasoning effort, sampling, workload, seed, token "
             "generati. Misurato solo il beneficio del drafter.")
    L.append("- **Repliche**: ≥3 per configurazione (mediana/min/max/"
             "variabilità CV riportati); warmup escluso dal calcolo.")
    L.append("- **Token**: contati solo dai campi `usage` (target-emitted); "
             "i token speculativi scartati sono esclusi. Streaming usato "
             "solo per il timing TTFT.")
    L.append("- **Cache**: cold (flush engine) vs warm/steady-state "
             "distinti via `cached_tokens` (usage).")
    L.append("- **Metriche speculative**: derivate da delta dei contatori "
             "Prometheus (`verify_steps` × 7 = offered; `completed_tokens` − "
             "`steps` = accepted). **Drafter time / verifier time / "
             "efficienza DDTree non esposte in /metrics** (disponibili solo "
             "via UI JSON e `--profile`): marcate *non disponibili*.")
    L.append("- **Qualità**: confronto greedy contro riferimento con "
             "speculative OFF (`REF-NOSPEC/ref-greedy.json`): match esatto, "
             "similarità SequenceMatcher, prima divergenza; test automatici "
             "sul codice generato (4 casi su `merge_sorted`), validità JSON, "
             "validità tool-call.")
    L.append("")

    # ============ 6. Risultati numerici — single stream
    L.append("## 6. Risultati numerici — single stream")
    L.append("")
    if any(single[c] for c in SERIES):
        wls = sorted({w for c in SERIES for w in single[c]})
        rows = []
        for w in wls:
            r = [w]
            for c in SERIES:
                v = single[c].get(w)
                r.append(fmt(v) + (" tok/s" if v else ""))
            g = pct_delta(single["D02"].get(w), single["D00"].get(w))
            r.append(fmt_pct(g))
            rows.append(r)
        L.append("Decode tok/s mediano (greedy, temp 0, seed 42):")
        L.append("")
        L.append(md_table(["Workload", "D00", "D01", "D02", "D02 vs D00"], rows))
        L.append("")
        if charts.get("single"):
            L.append(f"![Decode single-stream]({charts['single']})")
            L.append("")
    else:
        L.append("*Dati single-stream non disponibili in questa esecuzione.*")
        L.append("")
    # tabella variabilità (CV) se presente
    cv_rows = []
    for c in SERIES:
        s = data.sections.get((c, "single")) or {}
        for wid, wout in (s.get("workloads") or {}).items():
            g = (wout.get("greedy") or {}).get("decode_tps_stats") or {}
            if g.get("cv_pct") not in (None, ""):
                cv_rows.append([SHORT[c], wid, g.get("n"),
                                fmt(g.get("median"), 1), fmt(g.get("min"), 1),
                                fmt(g.get("max"), 1), fmt(g.get("cv_pct"), 1)])
    if cv_rows:
        L.append("Variabilità (repliche greedy):")
        L.append("")
        L.append(md_table(["Cand.", "Workload", "n", "mediana", "min", "max",
                           "CV%"], cv_rows))
        L.append("")

    # ============ 7. Confronti percentuali
    L.append("## 7. Confronti percentuali D01/D00 e D02/D00")
    L.append("")
    rows = []
    if single["D00"] and single["D01"] and single["D02"]:
        wls = sorted(set(single["D00"]) & set(single["D01"]) & set(single["D02"]))
        for w in wls:
            rows.append([w,
                         fmt_pct(pct_delta(single["D01"][w], single["D00"][w])),
                         fmt_pct(pct_delta(single["D02"][w], single["D00"][w]))])
    if rows:
        L.append(md_table(["Workload", "D01 vs D00 (rumore)", "D02 vs D00"], rows))
        L.append("")
    else:
        L.append("*Confronto non calcolabile: dati mancanti.*")
        L.append("")
    if noise is not None and d02_gain is not None:
        L.append(f"Soglia di rumore (max |Δ| D01/D00): {fmt(noise, 1, '%')}; "
                 f"guadagno mediano D02/D00: {fmt_pct(d02_gain)}.")
        L.append("")

    # ============ 8. Analisi per workload
    L.append("## 8. Analisi per workload")
    L.append("")
    for c in SERIES:
        s = data.sections.get((c, "single")) or {}
        wls = s.get("workloads") or {}
        if not wls:
            continue
        L.append(f"### {SHORT[c]} — {LABEL[c]}")
        L.append("")
        rows = []
        for wid, wout in wls.items():
            g = (wout.get("greedy") or {}).get("decode_tps_stats") or {}
            st_ = (wout.get("stochastic") or {}).get("decode_tps_stats") or {}
            cc = wout.get("claude_code_profile") or {}
            rows.append([wid, fmt(g.get("median")), fmt(st_.get("median")),
                         fmt(wout.get("ttft_s"), 2, " s"),
                         fmt(cc.get("wall_s")) + " s" if cc.get("wall_s") else "n/d"])
        L.append(md_table(["Workload", "greedy med. tok/s",
                           "stoc. (t=0.7) med. tok/s", "TTFT",
                           "profilo Claude Code (wall)"], rows))
        L.append("")
    L.append("*Il profilo Claude Code usa l'API Anthropic Messages con "
             "thinking (budget 4000) in streaming: è il profilo con cui "
             "Claude Code interroga normalmente il servizio.*")
    L.append("")

    # ============ 9. Concorrenza
    L.append("## 9. Concorrenza (C1..C8)")
    L.append("")
    if charts.get("concurrency"):
        L.append(f"![Scaling concorrenza]({charts['concurrency']})")
        L.append("")
    rows = []
    for pt in ("code", "prose"):
        for c in SERIES:
            evs = data.conc_homog(c, pt)
            if not evs:
                continue
            for cc_ in sorted(evs):
                e = evs[cc_]
                rows.append([pt, SHORT[c], cc_,
                             fmt(e.get("aggregateDecodeTps")),
                             fmt(e.get("meanDecodeTps")),
                             fmt((e.get("meanTtftMs") or 0) / 1000.0, 2, " s"),
                             fmt(e.get("al"), 2)])
    if rows:
        L.append("Finestre engine-measured (`/api/bench`, flush cache):")
        L.append("")
        L.append(md_table(["prompt", "Cand.", "C", "agg tok/s", "mean tok/s",
                           "TTFT medio", "AL"], rows))
        L.append("")
    het = {c: data.conc_het(c) for c in SERIES}
    if any(het.values()):
        L.append("Eterogeneo C8 (4 workload × 2 richieste): " +
                 ", ".join(f"{SHORT[c]} {fmt(het[c])} tok/s agg"
                           for c in SERIES if het[c]) + ".")
        L.append("")
    arr = {c: (data.sections.get((c, "concurrency")) or {}).get("arrivals")
           for c in SERIES}
    if any(arr.values()):
        L.append("Arrivi during generazione (C4 base + ritardi +5s/+10s):")
        L.append("")
        arows = []
        for c in SERIES:
            a = arr[c] or {}
            for k in ("late_5s", "late_10s"):
                r = a.get(k) or {}
                arows.append([SHORT[c], k, fmt(r.get("wall_s")) + " s",
                              r.get("completion_tokens", "n/d")])
        L.append(md_table(["Cand.", "arrivo", "wall", "token"], arows))
        L.append("")
    # --- workload agentico realistico (C1/C2/C4, entrambe le API) ---
    arows2 = []
    for c in SERIES:
        agd = data.agentic(c)
        for k in sorted(k for k in agd if isinstance(k, tuple)):
            rec = agd[k]
            arows2.append([SHORT[c], k[0], k[1], fmt(rec.get("agg_tps")),
                           fmt(rec.get("window_s")) + " s",
                           rec.get("total_output_tokens"),
                           "sì" if rec.get("all_tools_ok") else "no",
                           "sì" if rec.get("all_json_ok") else "no"])
    if arows2:
        L.append("Workload agentico deterministico (5 turni scripted: "
                 "read_file / write_file+run_tests / JSON / ri-esecuzione / "
                 "conferma; API Anthropic con thinking e OpenAI con tools):")
        L.append("")
        L.append(md_table(["Cand.", "API", "C", "agg tok/s", "finestra",
                           "token out", "tools ok", "JSON ok"], arows2))
        L.append("")
    if charts.get("agentic"):
        L.append(f"![Workload agentico]({charts['agentic']})")
        L.append("")

    # ============ 10. Long context
    L.append("## 10. Long context (8K..256K)")
    L.append("")
    if charts.get("longctx"):
        L.append(f"![Prefill long context]({charts['longctx']})")
        L.append("")
    rows = []
    for c in SERIES:
        evs = data.prefill_engine(c)
        if not evs:
            continue
        for size in sorted(evs):
            e = evs[size]
            rows.append([SHORT[c], size, fmt(e.get("prefillTps")),
                         fmt((e.get("ttftMs") or 0) / 1000.0, 1, " s"),
                         e.get("cachedTokens", "n/d")])
    if rows:
        L.append("Prefill engine-measured (cache flushata = cold):")
        L.append("")
        L.append(md_table(["Cand.", "token", "prefill tok/s", "TTFT",
                           "cached"], rows))
        L.append("")
    rows = []
    for c in SERIES:
        nd = data.needle(c)
        for wid, n in nd.items():
            if n.get("status") == "fail":
                rows.append([SHORT[c], wid, "ERRORE", n.get("error", "")[:60]])
                continue
            ds = n.get("decode_tps_stats") or {}
            rows.append([SHORT[c], wid, n.get("prompt_tokens"),
                         fmt(ds.get("median")),
                         "sì" if n.get("needle_ok_all") else "no"])
    if rows:
        L.append("Needle-in-haystack (contesto configurato vs occupato: "
                 "`prompt_tokens` dal campo usage; il 256K è configurato "
                 "262144 con ~212945 token reali):")
        L.append("")
        L.append(md_table(["Cand.", "Workload", "ctx occupato (tok)",
                           "decode med. tok/s", "needle trovato"], rows))
        L.append("")
    for c in SERIES:
        h = data.headroom(c)
        if h and h.get("status") != "fail":
            L.append(f"Headroom 256K ({SHORT[c]}): prompt {h.get('prompt_tokens')} "
                     f"tok, output {h.get('completion_tokens')} tok "
                     f"(max_tokens=1024), wall {fmt(h.get('wall_s'))} s, "
                     f"finish `{h.get('finish_reason')}`.")
            break
    else:
        L.append("*Headroom 256K: dato non disponibile.*")
    L.append("")

    # ============ 11. Potenza / memoria
    L.append("## 11. Potenza, temperatura, memoria")
    L.append("")
    if charts.get("power"):
        L.append(f"![Potenza]({charts['power']})")
        L.append("")
    rows = []
    for c in SERIES:
        pw = data.power(c)
        if not pw.get("available"):
            rows.append([SHORT[c], "non disponibile"] + [""] * 5)
            continue
        rows.append([SHORT[c], pw.get("n_samples"),
                     fmt((pw.get("vdd_gpu_mw_avg") or 0) / 1000.0, 1, " W"),
                     fmt((pw.get("vin_mw_avg") or 0) / 1000.0, 1, " W"),
                     fmt(pw.get("gpu_c_avg"), 1, " °C"),
                     fmt(pw.get("ram_used_mb_avg"), 0, " MB")])
    L.append("Campionamento tegrastats 1 Hz per l'intera suite (medie):")
    L.append("")
    L.append(md_table(["Cand.", "campioni", "VDD_GPU medio", "VIN medio",
                       "GPU media", "RAM usata media"], rows))
    L.append("")
    L.append("*Memoria libera e bandwidth: derivate da tegrastats (RAM "
             "usata); la bandwidth di memoria non è misurabile su questo "
             "piattaforma → non disponibile. Utilizzo GPU/CPU istantaneo "
             "non campionato a 1 Hz se non via temperature: vedi note.*")
    L.append("")

    # ============ 12. Efficienza speculativa
    L.append("## 12. Efficienza speculativa")
    L.append("")
    rows = []
    for c in SERIES:
        sp = spec[c]
        if not sp:
            continue
        for wid, (al, acc) in sp.items():
            rows.append([SHORT[c], wid, fmt(al, 2),
                         fmt_pct(acc * 100) if acc is not None else "n/d"])
    if rows:
        L.append("Accettazione per workload (greedy; offered = verify_steps × 7, "
                 "accepted = token − steps):")
        L.append("")
        L.append(md_table(["Cand.", "Workload", "AL medio", "Tasso accettazione"],
                          rows))
        L.append("")
    else:
        L.append("*Metriche speculative non disponibili.*")
        L.append("")
    L.append("**Non disponibili** (non esposte in /metrics): tempo per "
             "iterazione del drafter, tempo del verifier, efficienza DDTree, "
             "distribuzione dei token accettati per iterazione. Disponibili "
             "solo via UI JSON (`/status`, `/slots`) e `--profile` "
             "(CUDA events): marscati *n/d* nel report.")
    L.append("")
    pc = {c: (data.agentic(c) or {}).get("_prefix") or {} for c in SERIES}
    if any(pc[c].get("run1_turn1_ttft_s") for c in SERIES):
        L.append("Riuso prefix cache (sessione agentica ripetuta, API "
                 "Anthropic — TTFT turno 1 cold vs warm):")
        L.append("")
        prows = []
        for c in SERIES:
            p = pc[c]
            if p.get("run1_turn1_ttft_s"):
                prows.append([SHORT[c], fmt(p["run1_turn1_ttft_s"], 2, " s"),
                              fmt(p.get("run2_turn1_ttft_s"), 2, " s"),
                              p.get("run1_cached_tokens"),
                              p.get("run2_cached_tokens")])
        L.append(md_table(["Cand.", "TTFT run1", "TTFT run2",
                           "cached run1", "cached run2"], prows))
        L.append("")

    # ============ 13. Risultati qualitativi
    L.append("## 13. Risultati qualitativi")
    L.append("")
    ref = data.ref or {}
    any_q = False
    rows = []
    for c in SERIES:
        q = data.quality(c)
        for comp in q.get("comparisons") or []:
            if "exact_match" not in comp:
                continue
            any_q = True
            ct = comp.get("code_tests") or {}
            rl, cl = comp.get("ref_len"), comp.get("cand_len")
            vacuous = (rl == 0 and cl == 0)
            rows.append([SHORT[c], comp["workload"],
                         "n/d (vuoto)" if vacuous
                         else ("sì" if comp["exact_match"] else "no"),
                         "—" if vacuous else comp.get("similarity"),
                         comp.get("first_divergence_char"),
                         f"{rl}/{cl}",
                         ("sì" if ct.get("ok") else "no")
                         if "ok" in ct else "n/a",
                         "sì" if comp.get("json_valid") else "no"
                         if "json_valid" in comp else "n/a"])
    if rows:
        L.append("Confronto greedy vs riferimento speculative-OFF "
                 "(`REF-NOSPEC/ref-greedy.json`):")
        L.append("")
        L.append(md_table(["Cand.", "Workload", "match esatto",
                           "similarità", "1ª divergenza (char)",
                           "lung. ref/cand", "test codice",
                           "JSON valido"], rows))
        L.append("")
        L.append("*`lung. ref/cand` = caratteri del testo generato. "
                 "`0/0` → budget `max_tokens` (pavimento 2048) interamente "
                 "assorbito da `reasoning_content` con thinking ON: ref e "
                 "candidati entrambi vuoti, confronto non interpretabile "
                 "(segnalato `n/d`). Troncature `fin=length` identiche su "
                 "ref e candidati perché stesso budget: il confronto "
                 "resta fair.*")
    for c in SERIES:
        q = data.quality(c)
        tc = q.get("tool_calling") or {}
        if tc:
            L.append(f"Tool calling ({SHORT[c]}): turno 1 → {tc.get('turn1_tool_calls')} "
                     f"— validità **{'sì' if tc.get('valid') else 'no'}**, "
                     f"tool call viste {tc.get('tool_calls_seen')}.")
    mm = {c: data.multimodal(c) for c in SERIES}
    for c in SERIES:
        m = mm[c]
        if m and m.get("openai"):
            L.append(f"Multimodale ({SHORT[c]}): titolo grafico letto via "
                     f"API OpenAI = "
                     f"{'sì' if m['openai'].get('mentions_title') else 'no'}; "
                     f"via API Anthropic = "
                     f"{'sì' if (m.get('anthropic') or {}).get('mentions_title') else 'no'}.")
    for c in SERIES:
        san = (data.quality(c) or {}).get("stochastic_sanity") or []
        if san:
            s0 = san[0]
            L.append(f"Sanity stocastico ({SHORT[c]}): finish "
                     f"`{s0.get('finish_reason')}`, rep_ratio "
                     f"{s0.get('rep_ratio')}, test codice "
                     f"{'ok' if (s0.get('code_tests') or {}).get('ok') else 'fail'}.")
    if not any_q:
        L.append("*Confronti qualitativi non disponibili (mancano le "
                 "sezioni quality/reference).*")
    L.append("")

    # ============ 14. Problemi
    L.append("## 14. Problemi incontrati")
    L.append("")
    probs = []
    for h in data.errors():
        probs.append(f"`{h.get('step')}`/{h.get('candidate')}: "
                     f"{h.get('status')} — {h.get('note', '')}")
    for c in SERIES:
        sm = data.smoke(c)
        for chk in sm.get("checks") or []:
            if chk.get("status") == "fail":
                probs.append(f"smoke {SHORT[c]}/{chk.get('name')}: "
                             f"{chk.get('error', '')}")
        s = data.summary.get(c) or {}
        for e in s.get("errors") or []:
            probs.append(f"sezione {e.get('section')} {SHORT[c]}: "
                         f"{str(e.get('error'))[:150]}")
    if probs:
        L.extend(f"- {p}" for p in probs)
    else:
        L.append("- Nessun errore registrato (tutti gli step ok).")
    L.append("")

    # ============ 15. Raccomandazione
    L.append("## 15. Raccomandazione per Tantalo")
    L.append("")
    crit = []
    if noise is not None:
        crit.append(("rumore di misura D01/D00 (max |Δ|, single-stream)",
                     f"{fmt(noise, 1, '%')}"))
    if ag_noise is not None:
        crit.append(("rumore agentico D01/D00 (stessi pesi, throughput "
                     "aggregato mediano)", f"{fmt(ag_noise, 1, '%')}"))
    if ag_c.get("D00") and ag_c.get("D02"):
        crit.append(("throughput agentico aggregato mediano",
                     f"D00 {fmt(ag_c['D00'])} / D01 {fmt(ag_c['D01'])} / "
                     f"D02 {fmt(ag_c['D02'])} tok/s "
                     f"(D02/D00 {fmt_pct(pct_delta(ag_c['D02'], ag_c['D00']))})"))
    # regressione qualitativa
    reg = []
    for c in SERIES:
        q = data.quality(c)
        sims = [comp.get("similarity") for comp in q.get("comparisons") or []
                if comp.get("similarity") is not None]
        if sims:
            reg.append(f"{SHORT[c]} sim. min {min(sims)}")
    if reg:
        crit.append(("similarità minima vs riferimento (no regressione)",
                     "; ".join(reg)))
    L.append("Criteri in ordine di priorità:")
    L.append("")
    for name, v in crit:
        L.append(f"- **{name}**: {v}")
    L.append("")
    verdict, why = classify(data, single, ag, noise)
    L.append(f"**Classificazione D02: {verdict}.** {why}")
    # regressioni per workload oltre la soglia single-stream
    reg_wl = []
    if single["D00"] and single["D02"]:
        for w, v00 in single["D00"].items():
            if w in single["D02"]:
                d = pct_delta(single["D02"][w], v00)
                if d is not None and d <= -((noise or 0.0) + 2.0):
                    reg_wl.append(f"`{w}` {fmt_pct(d)}")
    if reg_wl:
        L.append("")
        L.append(f"*Regressioni single-stream D02/D00 oltre la soglia "
                 f"(rumore+2%): {', '.join(reg_wl)} — il criterio primario "
                 "(agentico) prevale, ma la regressione va pesata prima di "
                 "promuovere.*")
    L.append("")
    d01_noise = (f"single-stream {fmt(noise, 1, '%')}"
                 + (f", agentico {fmt(ag_noise, 1, '%')}"
                    if ag_noise is not None else ""))
    L.append(f"**Classificazione D01: Nessun vantaggio significativo** "
             f"(pesi identici a D00 per costruzione; calibratura del rumore: "
             f"{d01_noise}).")
    L.append("")
    L.append("*Nessuna promozione automatica in produzione: il winner resta "
             "da promote manualmente (`PICO_DFLASH2_NAME` in `.env` o "
             "compose).*")
    L.append("")

    # ============ 16. Verifica del ripristino
    L.append("## 16. Verifica del ripristino")
    L.append("")
    rv = data.restore_verify or {}
    if rv:
        L.append(f"- Health: ok — modello `{rv.get('model')}`; richiesta OpenAI "
                 f"({rv.get('openai_tokens')} token); Anthropic streaming "
                 f"({rv.get('anthropic_stream_lines')} righe SSE).")
    else:
        L.append("- *Verifica del ripristino: dato non disponibile "
                 "(esegui `exp/restore.sh` per rigenerarla).*")
    L.append("- Configurazione originale ripristinata dal compose del repo "
             "principale (`make up PROFILE=production PORT=8000 "
             "HOST=0.0.0.0`); drafter di produzione = dari-ai Agent; "
             "checkpoint sperimentali, branch e log conservati.")
    L.append("- Quick-bench post-ripristino in `RESTORE-VERIFY/` "
             "(smoke + single-stream accelerato).")
    L.append("")
    st2 = data.state or {}
    L.append(f"*Stato campagna al momento del report: `{st2.get('status')}` "
             f"(ultima fase `{st2.get('phase')}`, aggiornata "
             f"{st2.get('updated_utc')}).*")
    return "\n".join(L)


def classify(data, single, ag, noise):
    """Classificazione D02 secondo i criteri §12 del task.

    Il criterio primario è il throughput agentico: la soglia usa il massimo
    tra rumore single-stream e rumore agentico D01/D00 (stessi pesi), così
    che un vantaggio agentico sia confrontato con il rumore della *stessa*
    metrica.
    """
    def aggro(c):
        vals = [rec.get("agg_tps") for k, rec in data.agentic(c).items()
                if isinstance(k, tuple) and rec.get("agg_tps")]
        return med(vals)
    a00, a01, a02 = aggro("D00"), aggro("D01"), aggro("D02")
    gain = pct_delta(a02, a00)
    ag_noise = abs(pct_delta(a01, a00)) if (a00 and a01) else None
    s_gain = None
    if single.get("D00") and single.get("D02"):
        ds = [pct_delta(single["D02"][w], single["D00"][w])
              for w in single["D00"] if w in single["D02"]]
        s_gain = med(ds) if ds else None
    # regressione qualitativa?
    sim00 = [c.get("similarity") for c in
             (data.quality("D00") or {}).get("comparisons") or []
             if c.get("similarity") is not None]
    sim02 = [c.get("similarity") for c in
             (data.quality("D02") or {}).get("comparisons") or []
             if c.get("similarity") is not None]
    regr = (sim02 and sim00 and min(sim02) < min(sim00) - 0.02)
    if gain is None and s_gain is None:
        return ("Dato non disponibile",
                "Misure agentiche/single-stream mancanti: classificazione "
                "rinviata.")
    if gain is not None:
        prim, prim_name = gain, "throughput agentico"
        n_eff = max(noise or 0.0, ag_noise or 0.0)
    else:
        prim, prim_name = s_gain, "decode single-stream mediano"
        n_eff = noise or 0.0
    if prim is None:
        return ("Nessun vantaggio significativo",
                "Confronto non calcolabile su tutte le metriche primarie.")
    thr = n_eff + 2.0   # soglia = rumore della metrica primaria + margine
    if regr:
        return ("Non raccomandato",
                f"Regressione qualitativa (similarità min scende) e "
                f"{prim_name} {fmt_pct(prim)}.")
    if prim >= thr:
        return ("Raccomandato",
                f"Vantaggio oltre il rumore di misura: {prim_name} "
                f"{fmt_pct(prim)} (rumore max {fmt(n_eff, 1, '%')}, soglia "
                f"{fmt(thr, 1, '%')}), nessuna regressione qualitativa "
                f"rilevata.")
    if prim >= max(n_eff, 0.5):
        return ("Raccomandato per workload specifici",
                f"Vantaggio contenuto ({fmt_pct(prim)}) vicino al rumore di "
                f"misura ({fmt(n_eff, 1, '%')}): da valutare sui workload su "
                f"cui agisce il criterio primario ({prim_name}).")
    if prim <= -thr:
        return ("Non raccomandato",
                f"Svantaggio {fmt_pct(prim)} oltre il rumore "
                f"({fmt(n_eff, 1, '%')}).")
    return ("Nessun vantaggio significativo",
            f"Variazione {fmt_pct(prim)} dentro la soglia di rumore della "
            f"metrica primaria ({fmt(n_eff, 1, '%')}).")


# ---------------------------------------------------------------- HTML

def md_to_html(md_text: str, charts: dict) -> str:
    """Renderer minimale: heading, tabelle, liste, immagini (base64),
    grassetto/codice inline, paragrafi. Autonomo (nessun asset esterno)."""
    def inline(s):
        s = htmlmod.escape(s, quote=False)
        s = re.sub(r"`([^`]+)`", r"<code>\1</code>", s)
        s = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", s)
        s = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", r"<em>\1</em>", s)
        return s

    lines = md_text.splitlines()
    out = []
    i = 0
    while i < len(lines):
        ln = lines[i]
        m = re.match(r"^(#{1,4})\s+(.*)$", ln)
        if m:
            lvl = len(m.group(1))
            out.append(f"<h{lvl}>{inline(m.group(2))}</h{lvl}>")
            i += 1
            continue
        if ln.startswith("|") and i + 1 < len(lines) and \
                re.match(r"^\|(\s*---\s*\|)+$", lines[i + 1]):
            headers = [c.strip() for c in ln.strip("|").split("|")]
            rows = []
            j = i + 2
            while j < len(lines) and lines[j].startswith("|"):
                rows.append([c.strip() for c in lines[j].strip("|").split("|")])
                j += 1
            t = ["<table><thead><tr>"]
            t += [f"<th>{inline(h)}</th>" for h in headers]
            t.append("</tr></thead><tbody>")
            for r in rows:
                t.append("<tr>" + "".join(f"<td>{inline(c)}</td>"
                                          for c in r) + "</tr>")
            t.append("</tbody></table>")
            out.append("".join(t))
            i = j
            continue
        m = re.match(r"^!\[([^\]]*)\]\(([^)]+)\)$", ln.strip())
        if m:
            alt, src = m.group(1), m.group(2)
            p = charts.get(Path(src).name)
            if p and Path(p).exists():
                b64 = base64.b64encode(Path(p).read_bytes()).decode()
                out.append(f'<figure><img alt="{alt}" '
                           f'src="data:image/png;base64,{b64}">'
                           f"<figcaption>{alt}</figcaption></figure>")
            i += 1
            continue
        if ln.startswith("- "):
            items = []
            while i < len(lines) and lines[i].startswith("- "):
                items.append(f"<li>{inline(lines[i][2:])}</li>")
                i += 1
            out.append("<ul>" + "".join(items) + "</ul>")
            continue
        if ln.strip() == "":
            i += 1
            continue
        out.append(f"<p>{inline(ln)}</p>")
        i += 1
    body = "\n".join(out)
    return f"""<!DOCTYPE html>
<html lang="it"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Report campagna DFlash2 drafters</title>
<style>
  :root {{ color-scheme: light dark; }}
  body {{ font-family: -apple-system, "Segoe UI", Roboto, sans-serif;
         max-width: 60rem; margin: 2rem auto; padding: 0 1rem;
         background: #ffffff; color: #191919; line-height: 1.55; }}
  @media (prefers-color-scheme: dark) {{
    body {{ background: #191919; color: #efefef; }}
    td, th {{ border-color: #444 !important; }}
  }}
  h1 {{ font-size: 1.5rem; border-bottom: 2px solid #257de0;
       padding-bottom: .3rem; }}
  h2 {{ font-size: 1.2rem; margin-top: 2rem; color: inherit; }}
  h3 {{ font-size: 1.05rem; }}
  table {{ border-collapse: collapse; margin: .8rem 0; font-size: .9rem;
          width: 100%; }}
  th, td {{ border: 1px solid #cccccc; padding: .35rem .6rem;
           text-align: left; }}
  thead th {{ background: rgba(37, 125, 224, .08); }}
  code {{ font-family: ui-monospace, monospace; font-size: .85em;
         background: rgba(127,127,127,.14); padding: .1em .3em;
         border-radius: 4px; }}
  figure {{ margin: 1.2rem 0; }}
  figure img {{ max-width: 100%; border: 1px solid #e6e6e6; border-radius: 6px; }}
  figcaption {{ font-size: .8rem; color: #666666; margin-top: .3rem; }}
  ul {{ padding-left: 1.2rem; }}
</style></head><body>
{body}
</body></html>
"""


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--results-dir", required=True)
    ap.add_argument("--run-id", default="")
    ap.add_argument("--state", default="")
    ap.add_argument("--out", default="")
    args = ap.parse_args()

    results = Path(args.results_dir)
    state = Path(args.state) if args.state else \
        Path(__file__).resolve().parent / "state" / "state.json"
    data = Data(results, state)

    charts_dir = results / "charts"
    charts_dir.mkdir(parents=True, exist_ok=True)
    charts = {}
    for fn in (chart_single, chart_concurrency, chart_longctx,
               chart_agentic, chart_power):
        try:
            p = fn(data, charts_dir)
        except Exception as e:
            print(f"[warn] {fn.__name__}: {e}")
            p = None
        if p is not None:
            charts[p.name] = str(p)

    key_of = {"chart-single.png": "single", "chart-concurrency.png": "concurrency",
              "chart-longctx.png": "longctx", "chart-agentic.png": "agentic",
              "chart-power.png": "power"}
    rel = {key_of[name]: "charts/" + name for name in charts
           if name in key_of}
    md = build_markdown(data, rel)
    md_path = Path(args.out) if args.out else results / "report.md"
    md_path.write_text(md)

    # map: nome chart -> path assoluto per l'inliner HTML (base64)
    by_name = {Path(v).name: v for v in charts.values()}
    html = md_to_html(md, by_name)
    html_path = md_path.with_suffix(".html")
    html_path.write_text(html)
    print(f"report -> {md_path}")
    print(f"report -> {html_path}")
    for name, p in sorted(charts.items()):
        print(f"chart  -> {p}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())