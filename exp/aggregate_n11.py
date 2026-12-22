#!/usr/bin/env python3
"""aggregate_n11.py — sintesi n=11 della suite agentica deterministica.

Per (candidato, api, C): e2e per sessione (mediana/min/max/CV), token
generati (mediana), tasso rerun_ok (tools_ok del turno 'rerun' = azione
decisiva), tasso json_ok (turno 'json'), classificazione del testo
terminale (turno 'confirm': «Done/passed» vs stall). Rapporti D01/D00
e D02/D00 su e2e mediano e token mediano per cella.

La replica 0 è il primo request post-boot (cold start: ~5× l'e2e warm)
→ metrica primaria sul pool WARM (rep ≥ 1, n = 10×C sessioni); le stats
su tutte le 11 repliche restano in summary.json ("all").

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


def pool(rows):
    e2e = [s.get("e2e_s") or 0.0 for _, s in rows]
    toks = [s.get("output_tokens") or 0 for _, s in rows]
    rerun_ok = sum(1 for _, s in rows if turn_of(s, "rerun").get("tools_ok"))
    json_ok = sum(1 for _, s in rows if s.get("json_ok"))
    done = sum(1 for _, s in rows
               if classify_done(turn_of(s, "confirm").get("text")) == "done")
    return {"e2e": stats(e2e), "tok": stats(toks),
            "rerun_ok": [rerun_ok, len(rows)],
            "json_ok": [json_ok, len(rows)],
            "done": done, "stall": len(rows) - done}


rows_by_cell = {}
for cand in CANDS:
    data = json.load(open(RES / cand / "agentic.json"))
    for rec in data.get("sessions", []):
        key = (cand, rec["api"], rec["concurrency"])
        cell = rows_by_cell.setdefault(
            key, {"errors": 0, "warm": [], "all": []})
        for sess in rec.get("sessions", []):
            if not isinstance(sess, dict) or "error" in sess:
                cell["errors"] += 1
                continue
            cell["all"].append((rec.get("rep", 0), sess))
            if rec.get("rep", 0) >= 1:
                cell["warm"].append((rec.get("rep", 0), sess))

cells = {k: {"errors": v["errors"], "warm": pool(v["warm"]),
             "all": pool(v["all"])} for k, v in rows_by_cell.items()}

# rapporti per cella: D01/D00 e D02/D00 su e2e mediano e token mediano (warm)
ratios = {}
for api in ("anthropic", "openai"):
    for c in (1, 2, 4):
        base = cells.get(("D00", api, c), {}).get("warm", {})
        for other in ("D01", "D02"):
            o = cells.get((other, api, c), {}).get("warm", {})
            r = {}
            for metric in ("e2e", "tok"):
                bm = (base.get(metric) or {}).get("median")
                om = (o.get(metric) or {}).get("median")
                r[metric] = round(om / bm, 3) if bm and om else None
            ratios[f"{other}/D00|{api}|C{c}"] = r

summary = {"cells": {f"{k[0]}|{k[1]}|{k[2]}": v for k, v in cells.items()},
           "ratios": ratios}
(RES / "summary.json").write_text(json.dumps(summary, indent=1) + "\n")

L = ["# Suite agentica deterministica — n=11 per cella (warm rep 1–10)",
     "",
     "*Scenario scripted 5 turni (summary→fix→json→rerun→confirm). Unità = "
     "sessione (un task): a C>1 le c sessioni girano in parallelo per "
     "replica. Metrica primaria sul pool WARM (replica ≥ 1: la rep 0 è "
     "cold-start post-boot, ~5× l'e2e) → n = 10×C sessioni per cella; "
     "stats complete (11 rep) in `summary.json`. `rerun_ok` = tools_ok "
     "del turno `rerun` (azione decisiva: `run_tests`); `done` = testo "
     "terminale «Done/passed»; `json_ok` = il turno `json` emette testo "
     "JSON parsabile (sul path openai il modello risponde spesso con una "
     "tool-call `write_file` → testo vuoto → False: artefatto del check, "
     "identico per tutti i candidati). Fonti: `D0x/agentic.json` (grezzi).*",
     ""]
rows = []
for api in ("anthropic", "openai"):
    for c in (1, 2, 4):
        for cand in CANDS:
            v = cells.get((cand, api, c), {}).get("warm", {})
            e, t = v.get("e2e", {}), v.get("tok", {})
            if not e.get("n"):
                continue
            rows.append([api, f"C{c}", SHORT[cand], e["n"],
                         f"{e['median']} s", f"{e['min']}–{e['max']} s",
                         e["cv_pct"], t.get("median", "n/d"),
                         f"{v['rerun_ok'][0]}/{v['rerun_ok'][1]}",
                         f"{v['json_ok'][0]}/{v['json_ok'][1]}",
                         f"{v['done']}/{e['n']}"])
L += md_table(["API", "C", "Cand.", "n sess", "e2e mediana",
               "e2e min–max", "CV%", "tok mediano", "rerun_ok",
               "json_ok", "done"], rows)
L += ["", "## Rapporti mediani warm (D0x / D00)", ""]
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