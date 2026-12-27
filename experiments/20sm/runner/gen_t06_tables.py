#!/usr/bin/env python3
"""T06 A/B full-model — join baseline x candidate summary.json, emit markdown.

Usage:
    python3 -I experiments/20sm/runner/gen_t06_tables.py \
        benchmarks/results/20261227-t06-ab \
        benchmarks/results/20261227-t06-ab-cand \
        [--c4-base benchmarks/results/20261227-t06-ab-c4 \
         --c4-cand benchmarks/results/20261227-t06-ab-cand-c4]

Output: markdown tables for report-t06.md §3 — per unit key
(<suite>/<subset>/<conc>/<probe>): TTFT p50, TPOT p50, output tok/s con
delta candidate-vs-baseline e cv% (pstdev/mean) per replica list.
Units present in only one side are flagged MISSING.
Exit 0 always (data-shape diagnostics go to stdout).
"""
from __future__ import annotations

import argparse
import json
import statistics
import sys
from pathlib import Path


def load_summary(path: str) -> dict:
    p = Path(path) / "summary.json"
    if not p.exists():
        raise SystemExit(f"missing summary.json: {p}")
    return json.loads(p.read_text())


def cv_pct(vals: list[float]) -> float:
    vals = [v for v in vals if v is not None]
    if len(vals) < 2:
        return float("nan")
    m = statistics.mean(vals)
    if m == 0:
        return float("nan")
    return 100.0 * statistics.pstdev(vals) / m


def delta_pct(base: float, cand: float) -> float:
    if base == 0:
        return float("nan")
    return 100.0 * (cand - base) / base


def fnum(v: float, nd: int = 2) -> str:
    return "—" if v is None or v != v else f"{v:.{nd}f}"


def fdelta(v: float, nd: int = 2) -> str:
    if v is None or v != v:
        return "—"
    sign = "+" if v >= 0 else ""
    return f"{sign}{v:.{nd}f}%"


def override_longctx(c: dict, lc: dict) -> dict:
    """Sostituisce le chiavi longctx/* (len(parts)>=4) di c con i valori di lc.

    Usato quando il run candidate primario ha i longctx contaminati (es. decode
    della compaction o l'agent loop sovrapposti): le righe longctx vengono
    prese dal dir indicato (as-run pulito o re-run mirato), le altre dal run
    primario.
    """
    out = dict(c)
    mu = dict(c.get("medians_by_unit", {}))
    for unit, m in lc.get("medians_by_unit", {}).items():
        if len(unit.split("/")) >= 4:
            mu[unit] = m
    out["medians_by_unit"] = mu
    return out


def unit_rows(b: dict, c: dict) -> list[tuple[str, dict | None, dict | None]]:
    bu = b.get("medians_by_unit", {})
    cu = c.get("medians_by_unit", {})
    keys = sorted(set(bu) | set(cu))
    return [(k, bu.get(k), cu.get(k)) for k in keys]


def meta_line(name: str, d: dict) -> str:
    return (
        f"- **{name}**: run_id `{d.get('run_id')}` finished `{d.get('finished_utc')}` "
        f"base `{d.get('base_url')}` units `{d.get('n_units_measured')}` "
        f"errors `{d.get('n_request_errors')}`"
    )


def emit_table(title: str, rows) -> None:
    print(f"\n### {title}\n")
    print(
        "| unit | n_rep b/c | TTFT p50 s (b→c, Δ) | TPOT p50 s (b→c, Δ) "
        "| tok/s (b→c, Δ; cv b/c) | err b/c |"
    )
    print("|---|---|---|---|---|---|")
    for unit, bu, cu in rows:
        if bu is None or cu is None:
            side = "cand" if bu is None else "base"
            print(f"| `{unit}` | — | MISSING {side} | | | |")
            continue
        nb, nc = bu.get("n_replicates"), cu.get("n_replicates")
        tb, tc = bu.get("ttft_s_p50_median"), cu.get("ttft_s_p50_median")
        pb, pc = bu.get("tpot_s_p50_median"), cu.get("tpot_s_p50_median")
        ob, oc = bu.get("output_tok_s_median"), cu.get("output_tok_s_median")
        cvb = cv_pct(bu.get("output_tok_s_per_replicate") or [])
        cvc = cv_pct(cu.get("output_tok_s_per_replicate") or [])
        print(
            f"| `{unit}` | {nb}/{nc} "
            f"| {fnum(tb, 3)}→{fnum(tc, 3)} ({fdelta(delta_pct(tb, tc))}) "
            f"| {fnum(pb * 1000 if pb else pb, 2)}→{fnum(pc * 1000 if pc else pc, 2)} ms "
            f"({fdelta(delta_pct(pb, pc))}) "
            f"| {fnum(ob, 1)}→{fnum(oc, 1)} ({fdelta(delta_pct(ob, oc))}; "
            f"{fnum(cvb, 1)}/{fnum(cvc, 1)}%) "
            f"| {bu.get('n_error_total')}/{cu.get('n_error_total')} |"
        )


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("base_dir")
    ap.add_argument("cand_dir")
    ap.add_argument("--c4-base")
    ap.add_argument("--c4-cand")
    ap.add_argument("--longctx-from", help="dir il cui summary sovrascrive le righe longctx del candidate primario (as-run pulito o re-run mirato)")
    args = ap.parse_args()

    b, c = load_summary(args.base_dir), load_summary(args.cand_dir)
    if args.longctx_from:
        lc = load_summary(args.longctx_from)
        c = override_longctx(c, lc)
        print(f"<!-- longctx rows sourced from {args.longctx_from} (run {lc.get('run_id')}) -->")
    print("## Metadata\n")
    print(meta_line("baseline", b))
    print(meta_line("candidate", c))
    print("\n## Join baseline x candidate (full protocol)\n")
    emit_table("Full protocol (C1/C8)", unit_rows(b, c))

    if args.c4_base and args.c4_cand:
        b4, c4 = load_summary(args.c4_base), load_summary(args.c4_cand)
        print("\n## Join baseline x candidate (C4 extension)\n")
        print(meta_line("c4-baseline", b4))
        print(meta_line("c4-candidate", c4))
        emit_table("C4 extension", unit_rows(b4, c4))

    # schema diagnostics
    for name, d in (("baseline", b), ("candidate", c)):
        units = sorted(d.get("medians_by_unit", {}))
        print(f"\n<!-- units {name}: {len(units)} -->")


if __name__ == "__main__":
    main()