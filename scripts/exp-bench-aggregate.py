#!/usr/bin/env python3
"""Aggrega metrics.csv di una campagna t09 in righe per benchmarks.csv.

Uso: exp-bench-aggregate.py <variant> <campaign-dir> >> benchmarks.csv

Per ogni workload x fase=measure x concurrency: mediana di wall_s, ttft_s,
tpot_s, decode_tps, al sui replicati misurati. Le righe skip/warmup sono
eskluude; la concurrency >1 è riportata per il workload della matrice.
"""
import csv
import statistics
import sys
from collections import defaultdict


def main() -> int:
    variant, cdir = sys.argv[1], sys.argv[2]
    RUN_ID = "cuda-pruning-20261223"
    path = f"{cdir}/bench/metrics.csv"
    groups: dict = defaultdict(list)
    with open(path) as f:
        for row in csv.DictReader(f):
            if row["phase"] != "measure":
                continue
            key = (row["workload"], row["category"], row["concurrency"])
            groups[key].append(row)
    out = csv.writer(sys.stdout)
    for (wl, cat, conc), rows in sorted(groups.items()):
        def med(col):
            vals = [float(r[col]) for r in rows if r.get(col)]
            return f"{statistics.median(vals):.3f}" if vals else ""
        n = len(rows)
        out.writerow([variant, RUN_ID, "t09-campaign", wl, f"decode_tps_c{conc}", med("decode_tps"), "tok/s", n, ""])
        out.writerow([variant, RUN_ID, "t09-campaign", wl, f"wall_s_c{conc}", med("wall_s"), "s", n, ""])
        out.writerow([variant, RUN_ID, "t09-campaign", wl, f"ttft_s_c{conc}", med("ttft_s"), "s", n, ""])
        out.writerow([variant, RUN_ID, "t09-campaign", wl, f"tpot_s_c{conc}", med("tpot_s"), "s", n, ""])
        out.writerow([variant, RUN_ID, "t09-campaign", wl, f"al_c{conc}", med("al"), "accept-len", n, ""])
    return 0


if __name__ == "__main__":
    sys.exit(main())