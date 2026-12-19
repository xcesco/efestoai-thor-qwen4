#!/usr/bin/env python3
"""Phase 6a A/B comparison: aggregate per-config campaign results.

Reads benchmarks/results/calib-<date>/<config>/{summary.json,metrics.csv}
and prints a comparison table (median decode tok/s per workload, AL, TTFT,
power). Analysis only — never writes to results dirs.
"""
import csv
import json
import statistics
import sys
from pathlib import Path


def load_run(d: Path):
    summary = json.loads((d / "summary.json").read_text()) if (d / "summary.json").exists() else None
    rows = []
    csv_path = d / "metrics.csv"
    if csv_path.exists():
        with csv_path.open() as f:
            rows = list(csv.DictReader(f))
    return summary, rows


def main():
    base = Path(sys.argv[1] if len(sys.argv) > 1 else "benchmarks/results/calib-20261220")
    configs = sorted(p.name for p in base.iterdir() if p.is_dir())
    if not configs:
        print(f"no config dirs under {base}")
        return 1

    # config -> workload -> median decode_tps over 'measure' rows
    table = {}
    al_table = {}
    ttft_table = {}
    power_table = {}
    for cfg in configs:
        summary, rows = load_run(base / cfg)
        meas = [r for r in rows if r.get("phase") == "measure" and r.get("status") == "ok"]
        by_wl = {}
        for r in meas:
            try:
                by_wl.setdefault(r["workload"], []).append((float(r["decode_tps"]), float(r["al"]) if r.get("al") else None, float(r["ttft_s"]) if r.get("ttft_s") else None))
            except ValueError:
                pass
        # TTFT rows
        ttfts = {}
        for r in rows:
            if r.get("phase") == "ttft" and r.get("status") == "ok" and r.get("ttft_s"):
                ttfts[r["workload"]] = float(r["ttft_s"])
        power_table[cfg] = (summary or {}).get("power")
        al_table[cfg] = {
            wl: statistics.median([v[1] for v in vs if v[1] is not None])
            for wl, vs in by_wl.items()
        } if by_wl else {}
        ttft_table[cfg] = ttfts
        table[cfg] = {
            wl: statistics.median([v[0] for v in vs])
            for wl, vs in by_wl.items()
        }

    workloads = sorted({w for c in table for w in table[c]})
    w = max([len(x) for x in workloads] + [10])
    header = "workload".ljust(w) + "".join(c[:18].rjust(20) for c in configs)
    print(header)
    print("-" * len(header))
    for wl in workloads:
        row = wl.ljust(w)
        for cfg in configs:
            v = table[cfg].get(wl)
            row += (f"{v:.1f}" if v is not None else "-").rjust(20)
        print(row)
    print()
    print("AL mediano:")
    for cfg in configs:
        als = [f"{k}={v:.2f}" for k, v in sorted(al_table[cfg].items())]
        print(f"  {cfg}: " + ", ".join(als))
    print()
    print("TTFT (s):")
    for cfg in configs:
        ts = ", ".join(f"{k}={v:.3f}" for k, v in sorted(ttft_table[cfg].items()))
        print(f"  {cfg}: {ts}")
    print()
    print("Potenza (medie campagna):")
    for cfg in configs:
        p = power_table[cfg]
        if p and p.get("available"):
            print(f"  {cfg}: VDD_GPU {p['vdd_gpu_mw_avg']/1000:.1f} W (max {p['vdd_gpu_mw_max']/1000:.1f}), "
                  f"VIN {p['vin_mw_avg']/1000:.1f} W (max {p['vin_mw_max']/1000:.1f}), "
                  f"GPU {p['gpu_c_avg']:.1f} C, n={p['n_samples']}")
        else:
            print(f"  {cfg}: non disponibile")
    return 0


if __name__ == "__main__":
    sys.exit(main())