#!/usr/bin/env python3
"""issue39-stats.py — analisi statistica della campagna A/B/C #39.

Legge $RESULTS/profiles/{A,B,C}/rep*/bench/summary.csv (+ stress, agentic,
acceptance gauges, snapshot, images) e produce, in $RESULTS/stats/:

  stats_units.csv  — per (profilo, suite, subset, concorrenza, fase) e per
                     metrica: n, mediana, media, std, min, max, p5, p95,
                     CI95 (mean ± 1.96·SEM). Nessuna misura scartata.
  paired.csv       — differenze percentuali APPAIATE per rep (B−A, C−B, C−A):
                     n_pairs, mediana appaiata, media, CI95, verdetto
                     (soglia di rilevanza pratica 3%, dichiarata in
                     experiments/issue39/PLAN.md PRIMA dell'esecuzione).
  bimodal.csv      — distribuzione throughput C1 per profilo (modi DFlash2).
  acceptance.csv   — acceptance length DFlash2 per blocco (Δ tokens/step dai
                     gauge decode_verify_steps_total / decode_tokens_per_step_avg)
                     + prefix cache hit ratio.
  stress.csv       — aggregate tps stress C4/C8 per profilo.
  agentic.csv      — esiti dei probe agentici per profilo.
  systems.csv      — RAM/swap/CPU per blocco.
  images.csv       — dimensioni immagini (da experiments/issue39/images.json
                     + measurements/).
  tables.md        — tabelle markdown pronte per il report.
  stats.json       — tutto il resto machine-readable.

Uso: python3 -I scripts/issue39-stats.py [--results DIR] [--threshold 3.0]
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import re
import statistics as st
from pathlib import Path

REPOS = Path(__file__).resolve().parent.parent
PROFILES = ["A", "B", "C"]
COMPARISONS = [("B", "A", "B-A (rimozione pruning)"),
               ("C", "B", "C-B (link dinamico)"),
               ("C", "A", "C-A (effetto complessivo)")]
METRICS = ["output_tok_s", "ttft_s_p50", "tpot_s_p50", "e2e_s_p50"]


def pctl(values: list[float], p: float) -> float:
    """Percentile con interpolazione lineare (metodo numpy 'linear')."""
    if not values:
        return float("nan")
    s = sorted(values)
    if len(s) == 1:
        return s[0]
    k = (len(s) - 1) * p / 100.0
    f, c = math.floor(k), math.ceil(k)
    if f == c:
        return s[int(k)]
    return s[f] + (s[c] - s[f]) * (k - f)


def desc(values: list[float]) -> dict:
    n = len(values)
    out = {"n": n}
    if n == 0:
        return {**out, "median": None, "mean": None, "std": None,
                "min": None, "max": None, "p5": None, "p95": None,
                "ci95_lo": None, "ci95_hi": None}
    mean = st.fmean(values)
    var = st.variance(values) if n > 1 else 0.0
    sd = math.sqrt(var)
    sem = sd / math.sqrt(n) if n else 0.0
    return {"n": n, "median": st.median(values), "mean": mean, "std": sd,
            "min": min(values), "max": max(values),
            "p5": pctl(values, 5), "p95": pctl(values, 95),
            "ci95_lo": mean - 1.96 * sem, "ci95_hi": mean + 1.96 * sem}


def read_summary_csv(path: Path) -> list[dict]:
    if not path.exists():
        return []
    rows = []
    with path.open() as f:
        for r in csv.DictReader(f):
            rows.append(r)
    return rows


def num(row: dict, key: str) -> float | None:
    v = row.get(key)
    if v in (None, "", "None"):
        return None
    try:
        return float(v)
    except ValueError:
        return None


def collect_units(results: Path) -> dict:
    """{(profile, suite, subset, conc, phase): {metric: {rep: value}}}"""
    units: dict[tuple, dict[str, dict]] = {}
    for prof in PROFILES:
        pdir = results / "profiles" / prof
        if not pdir.exists():
            continue
        for repdir in sorted(pdir.glob("rep*")):
            rep = repdir.name
            for row in read_summary_csv(repdir / "bench" / "summary.csv"):
                if row.get("phase") not in ("measure", "probe-1", "probe-2"):
                    continue
                key = (prof, row["suite"], row["subset"],
                       row["concurrency"], row["phase"])
                bucket = units.setdefault(key, {m: {} for m in METRICS})
                for m in METRICS:
                    v = num(row, m)
                    if v is not None:
                        bucket[m][rep] = v
    return units


def verdict(med: float | None, lo: float | None, hi: float | None,
            n: int, thr: float) -> str:
    """Regole dichiarate in PLAN.md (pre-esecuzione): soglia ±thr%,
    n_pairs >= 8 per dichiarare qualsiasi esito, equivalenza solo se
    l'intero CI95 è dentro ±thr."""
    if med is None or n == 0:
        return "inconcludente (nessun dato)"
    if n < 8:
        return "inconcludente (n_pairs<8)"
    if abs(med) < thr and lo is not None and hi is not None \
            and lo > -thr and hi < thr:
        return "entro la rilevanza pratica"
    if med >= thr and lo is not None and lo > 0:
        return "guadagno"
    if med <= -thr and hi is not None and hi < 0:
        return "perdita"
    return "inconcludente (CI attraversa la soglia)"


def paired_stats(units: dict, thr: float) -> list[dict]:
    rows = []
    seen = set()
    for (prof2, suite, subset, conc, phase) in units:
        if prof2 == "A":
            continue
        for p1, p2, label in COMPARISONS:
            if p2 != prof2:
                continue
            k1 = (p1, suite, subset, conc, phase)
            k2 = (prof2, suite, subset, conc, phase)
            if k1 not in units or k2 not in units:
                continue
            if (suite, subset, conc, phase, label) in seen:
                continue
            seen.add((suite, subset, conc, phase, label))
            m1, m2 = units[k1], units[k2]
            for m in METRICS:
                common = sorted(set(m1[m]) & set(m2[m]))
                d = []
                for rep in common:
                    v1, v2 = m1[m][rep], m2[m][rep]
                    if v1 and v2:
                        d.append(100.0 * (v2 - v1) / v1)
                ds = desc(d)
                rows.append({
                    "suite": suite, "subset": subset, "concurrency": conc,
                    "phase": phase, "comparison": label, "metric": m,
                    "n_pairs": ds["n"],
                    "median_paired_pct": ds["median"],
                    "mean_paired_pct": ds["mean"],
                    "ci95_lo": ds["ci95_lo"], "ci95_hi": ds["ci95_hi"],
                    "verdict": verdict(ds["median"], ds["ci95_lo"],
                                       ds["ci95_hi"], ds["n"], thr),
                })
    return rows


def bimodal_rows(units: dict) -> list[dict]:
    """Distribuzione throughput C1 per profilo: individuazione dei modi
    (gap relativo massimo fra valori ordinati) — evidenza bimodalità
    DFlash2/DDTree senza scartare le repliche lente."""
    rows = []
    for prof in PROFILES:
        key = (prof, "throughput", "-", "1", "measure")
        if key not in units:
            continue
        vals = sorted(units[key]["output_tok_s"].values())
        if len(vals) < 3:
            rows.append({"profile": prof, "n": len(vals), "modes": "",
                         "split": None, "mode_lo_median": None,
                         "mode_hi_median": None})
            continue
        best_gap, best_i = 0.0, None
        for i in range(1, len(vals)):
            gap = (vals[i] - vals[i - 1]) / max(vals[i - 1], 1e-9)
            if gap > best_gap:
                best_gap, best_i = gap, i
        split = vals[best_i - 1] if best_i else None
        lo = vals[:best_i] if best_i else vals
        hi = vals[best_i:] if best_i else []
        rows.append({
            "profile": prof, "n": len(vals),
            "values": ";".join(f"{v:.2f}" for v in vals),
            "max_relative_gap_pct": round(100 * best_gap, 1),
            "split_after": split,
            "mode_lo_n": len(lo),
            "mode_lo_median": st.median(lo) if lo else None,
            "mode_hi_n": len(hi),
            "mode_hi_median": st.median(hi) if hi else None,
        })
    return rows


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--results", default=str(REPOS / "benchmarks" /
                                             "results" / "20261228-issue39"))
    ap.add_argument("--threshold", type=float, default=3.0)
    args = ap.parse_args()
    results = Path(args.results)
    thr = args.threshold
    outdir = results / "stats"
    outdir.mkdir(parents=True, exist_ok=True)

    units = collect_units(results)

    # --- units tables --------------------------------------------------------
    unit_rows = []
    for key in sorted(units):
        prof, suite, subset, conc, phase = key
        for m in METRICS:
            d = desc(list(units[key][m].values()))
            unit_rows.append({"profile": prof, "suite": suite, "subset": subset,
                              "concurrency": conc, "phase": phase,
                              "metric": m, **d})
    with (outdir / "stats_units.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["profile", "suite", "subset",
                                          "concurrency", "phase", "metric",
                                          "n", "median", "mean", "std", "min",
                                          "max", "p5", "p95", "ci95_lo",
                                          "ci95_hi"])
        w.writeheader()
        w.writerows(unit_rows)

    # --- paired tables -------------------------------------------------------
    paired = paired_stats(units, thr)
    with (outdir / "paired.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(paired[0].keys()) if paired else
                           ["suite", "subset", "concurrency", "phase",
                            "comparison", "metric", "n_pairs",
                            "median_paired_pct", "mean_paired_pct",
                            "ci95_lo", "ci95_hi", "verdict"])
        w.writeheader()
        w.writerows(paired)

    payload = {"threshold_pct": thr, "units": unit_rows, "paired": paired}

    # --- stress / agentic / acceptance / systems / images ---------------------
    stress, agentic, acceptance, systems = [], [], [], []
    for prof in PROFILES:
        pdir = results / "profiles" / prof
        if not pdir.exists():
            continue
        for repdir in sorted(pdir.glob("rep*")):
            rep = repdir.name
            for lvl in ("c4", "c8"):
                p = repdir / "stress" / f"{lvl}.json"
                if p.exists():
                    try:
                        j = json.loads(p.read_text())
                        stress.append({"profile": prof, "rep": rep,
                                       "level": j.get("level"),
                                       "aggregate_tps": j.get("aggregate_tps"),
                                       "wall_s": j.get("wall_window_s"),
                                       "ok": j.get("ok"),
                                       "max_running": j.get("max_requests_running_observed")})
                    except Exception as e:  # noqa: BLE001
                        stress.append({"profile": prof, "rep": rep,
                                       "level": lvl, "error": str(e)})
            for name in ("quality", "claudecode", "toolquality"):
                p = repdir / "agentic" / f"{name}.json"
                if p.exists():
                    try:
                        j = json.loads(p.read_text())
                        agentic.append({"profile": prof, "rep": rep,
                                        "probe": name, "ok": j.get("ok")})
                    except Exception as e:  # noqa: BLE001
                        agentic.append({"profile": prof, "rep": rep,
                                        "probe": name, "error": str(e)})
            pre = repdir / "preflight-acceptance.txt"
            post = repdir / "after-acceptance.txt"
            al = gauge_delta(pre, post)
            if al:
                acceptance.append({"profile": prof, "rep": rep, **al})
            snap = repdir / "snapshot" / "snapshot.json"
            if snap.exists():
                try:
                    j = json.loads(snap.read_text())
                    mi = j.get("meminfo") or {}
                    systems.append({"profile": prof, "rep": rep,
                                    "mem_available_kb": mi.get("MemAvailable"),
                                    "swap_free_kb": mi.get("SwapFree"),
                                    "swap_cached_kb": mi.get("SwapCached"),
                                    "docker_stats": j.get("docker_stats")})
                except Exception:  # noqa: BLE001
                    pass

    bimodal = bimodal_rows(units)
    for name, rows in (("stress", stress), ("agentic", agentic),
                       ("acceptance", acceptance), ("systems", systems),
                       ("bimodal", bimodal)):
        if rows:
            with (outdir / f"{name}.csv").open("w", newline="") as f:
                w = csv.DictWriter(f, fieldnames=list(rows[0].keys()),
                                   extrasaction="ignore")
                w.writeheader()
                w.writerows(rows)
    payload.update({"stress": stress, "agentic": agentic,
                    "acceptance": acceptance, "systems": systems,
                    "bimodal": bimodal})

    # --- images ---------------------------------------------------------------
    img_json = REPOS / "experiments" / "issue39" / "images.json"
    images = []
    if img_json.exists():
        j = json.loads(img_json.read_text())
        for im in j.get("images", []):
            images.append({"tag": im["tag"], "image_id": im["image_id"],
                           "link_mode": im["link_mode"],
                           "prune_cublas": im["prune_cublas"],
                           "prune_lt": im["prune_lt"],
                           "size_bytes": im.get("size_bytes")})
    if images:
        with (outdir / "images.csv").open("w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(images[0].keys()))
            w.writeheader()
            w.writerows(images)
    payload["images"] = images

    (outdir / "stats.json").write_text(json.dumps(payload, indent=1))

    # --- markdown tables (output_tok_s headline) ------------------------------
    md = ["# Issue #39 — tabelle statistiche (generate da issue39-stats.py)", ""]
    md.append(f"Soglia di rilevanza pratica dichiarata: **±{thr:g}%** "
              "(PLAN.md, pre-esecuzione). Mediane su repliche appaiate; "
              "CI95 = mean ± 1.96·SEM; nessuna misura scartata.")
    md.append("")
    md.append("## Unità — mediana `output_tok_s` per profilo")
    md.append("")
    md.append("| Suite/subset | C | Fase | A mediana [n] | B mediana [n] | C mediana [n] | "
              "B−A % [pairs] | C−B % [pairs] | C−A % [pairs] |")
    md.append("|---|---|---|---|---|---|---|---|---|")
    keys = sorted({(r["suite"], r["subset"], r["concurrency"], r["phase"])
                   for r in unit_rows if r["metric"] == "output_tok_s"})
    for suite, subset, conc, phase in keys:
        cells = []
        for prof in PROFILES:
            r = next((x for x in unit_rows if x["metric"] == "output_tok_s"
                      and x["profile"] == prof and x["suite"] == suite
                      and x["subset"] == subset and x["concurrency"] == conc
                      and x["phase"] == phase), None)
            cells.append(f"{r['median']:.3f} [{r['n']}]" if r and r["median"] is not None
                         else "—")
        pcells = []
        for _, _, label in COMPARISONS:
            r = next((x for x in paired if x["metric"] == "output_tok_s"
                      and x["comparison"] == label and x["suite"] == suite
                      and x["subset"] == subset and x["concurrency"] == conc
                      and x["phase"] == phase), None)
            if r and r["median_paired_pct"] is not None:
                pcells.append(f"{r['median_paired_pct']:+.1f}% [{r['n_pairs']}] "
                              f"{r['verdict']}")
            else:
                pcells.append("—")
        name = f"{suite}/{subset}" if subset != "-" else suite
        md.append(f"| {name} | {conc} | {phase} | {cells[0]} | {cells[1]} | "
                  f"{cells[2]} | {pcells[0]} | {pcells[1]} | {pcells[2]} |")
    md.append("")
    (outdir / "tables.md").write_text("\n".join(md) + "\n")
    print(f"wrote {outdir}/ (stats_units.csv, paired.csv, tables.md, stats.json"
          + (", images.csv" if images else "") + ")")


def gauge_delta(pre: Path, post: Path) -> dict | None:
    """Δ tokens-per-step (acceptance length) del blocco dai gauge cumulativi."""
    def read(p: Path) -> tuple[float, float] | None:
        if not p.exists():
            return None
        steps = al = None
        for line in p.read_text().splitlines():
            if line.startswith("pico_qwen4_decode_verify_steps_total "):
                steps = float(line.split()[-1])
            elif line.startswith("pico_qwen4_decode_tokens_per_step_avg "):
                al = float(line.split()[-1])
        if steps is None or al is None:
            return None
        return steps, al

    a, b = read(pre), read(post)
    if not a or not b:
        return None
    s1, al1 = a
    s2, al2 = b
    out = {"steps_before": s1, "steps_after": s2,
           "al_gauge_before": al1, "al_gauge_after": al2}
    if s2 > s1:
        out["block_acceptance_length"] = (al2 * s2 - al1 * s1) / (s2 - s1)
    return out


if __name__ == "__main__":
    main()