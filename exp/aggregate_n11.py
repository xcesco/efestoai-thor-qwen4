#!/usr/bin/env python3
"""aggregate_n11.py — sintesi n=11 della suite agentica deterministica.

Per (candidato, api, C): e2e per sessione (mediana/min/max/CV), token
generati (mediana), tasso rerun_ok (tools_ok del turno 'rerun' = azione
decisiva), tasso json_ok (turno 'json'), classificazione del testo
terminale (turno 'confirm': "Done"/passed vs stall). Rapporti D01/D00
e D02/D00 su e2e mediano e token mediano per cella.

Output: summary.json + summary.md (italiano) nella results dir.
Uso: python3 -I exp/aggregate_n11.py [results-dir]
"""
import json
import statistics
import sys
from pathlib import Path

RES = Path(sys.argv[1] if len(sys.argv) > 1
           else "benchmarks/results/df2-agentic-n11")
CANDS = ["D00", "D01", "D02"]
SHORT = {"D00": "D00 (prod)", "D01": "D01 (rumore)", "D02": "D02 (v1)"}


def turn_of(sess, check):
    for t in sess.get("turns") or []:
        if t.get("check") == check:
            return t
    return {}


def classify_done(text):
    t = (text or "").lower()
    if t.startswith("done") or "passed" in t:
        return "done"
    return "stall"


def stats(vals):
    if not vals:
        return {"n": 0}
    med = statistics.median(vals)
    cv = (statistics.pstdev(vals) / med * 100.0) if med and len(vals) > 1 else 0.0
    return {"n": len(vals), "median": round(med, 2), "min": round(min(vals), 2),
            "max": round(max(vals), 2), "cv_pct": round(cv, 1)}


def md_table(header, rows):
    out = ["| " + " | ".join(header) + " |",
           "|" + "|".join("---" for _ in header) + "|"]
    out += ["| " + " | ".join(str(c) for c in r) + " |" for r in rows]
    return out


cells = {}
for cand in CANDS:
    data = json.load(open(RES / cand / "agentic.json"))
    for rec in data.get("sessions", []):
        api, c = rec["api"], rec["concurrency"]
        e2e, toks = [], []
        rerun_ok = json_ok = done = stall = errs = 0
        for sess in rec.get("sessions", []):
            if not isinstance(sess, dict) or "error" in sess:
                errs += 1
                continue
            e2e.append(sess.get("e2e_s") or 0.0)
            toks.append(sess.get("output_tokens") or 0)
            if turn_of(sess, "rerun").get("tools_ok"):
                rerun_ok += 1
            if sess.get("json_ok"):
                json_ok += 1
            if classify_done(turn_of(sess, "confirm").get("text")) == "done":
                done += 1
            else:
                stall += 1
        n = len(e2e)
        cells[(cand, api, c)] = {
            "n_sess": n, "errors": errs,
            "e2e": stats(e2e), "tok": stats(toks),
            "rerun_ok": [rerun_ok, n], "json_ok": [json_ok, n],
            "done": done, "stall": stall,
        }

# rapporti per cella: D01/D00 e D02/D00 su e2e mediano e token mediano
ratios = {}
for api in ("anthropic", "openai"):
    for c in (1, 2, 4):
        base = cells.get(("D00", api, c), {})
        for other in ("D01", "D02"):
            o = cells.get((other, api, c), {})
            r = {}
            for metric in ("e2e", "tok"):
                bm = (base.get(metric) or {}).get("median")
                om = (o.get(metric) or {}).get("median")
                r[metric] = round(om / bm, 3) if bm and om else None
            ratios[f"{other}/D00|{api}|C{c}"] = r

summary = {"cells": {f"{k[0]}|{k[1]}|{k[2]}": v for k, v in cells.items()},
           "ratios": ratios}
(RES / "summary.json").write_text(json.dumps(summary, indent=1) + "\n")

L = ["# Suite agentica deterministica — n=11 per cella",
     "",
     "*Scenario scripted 5 turni (summary→fix→json→rerun→confirm). Unità = "
     "sessione (un task): a C>1 le c sessioni girano in parallelo per "
     "replica, pool su 11 repliche → n = 11×C. `rerun_ok` = tools_ok del "
     "turno `rerun` (azione decisiva: `run_tests`); `done` = testo "
     "terminale «Done/passed». Fonti: `D0x/agentic.json` (grezzi).*",
     ""]
rows = []
for api in ("anthropic", "openai"):
    for c in (1, 2, 4):
        for cand in CANDS:
            v = cells.get((cand, api, c))
            if not v:
                continue
            e, t = v["e2e"], v["tok"]
            rows.append([api, f"C{c}", SHORT[cand], v["n_sess"],
                         f"{e.get('median')} s" if e.get("n") else "n/d",
                         f"{e.get('min')}–{e.get('max')} s" if e.get("n") else "n/d",
                         e.get("cv_pct", "n/d"),
                         t.get("median", "n/d"),
                         f"{v['rerun_ok'][0]}/{v['rerun_ok'][1]}",
                         f"{v['json_ok'][0]}/{v['json_ok'][1]}",
                         f"{v['done']}/{v['n_sess']}"])
L += md_table(["API", "C", "Cand.", "n sess", "e2e mediana",
               "e2e min–max", "CV%", "tok mediano", "rerun_ok",
               "json_ok", "done"], rows)
L += ["", "## Rapporti mediani (D0x / D00)", ""]
rows = []
for api in ("anthropic", "openai"):
    for c in (1, 2, 4):
        for other in ("D01", "D02"):
            r = ratios.get(f"{other}/D00|{api}|C{c}", {})
            rows.append([api, f"C{c}", f"{other}/D00",
                         f"×{r['e2e']}" if r.get("e2e") else "n/d",
                         f"×{r['tok']}" if r.get("tok") else "n/d"])
L += md_table(["API", "C", "Confronto", "e2e mediano", "tok mediano"], rows)
L += ["", "*`×>1` = più lento / più token di D00. D01/D00 = soglia di "
       "rumore (stessi pesi).*", ""]
(RES / "summary.md").write_text("\n".join(L))
print(f"scritti {RES/'summary.json'} e {RES/'summary.md'}")