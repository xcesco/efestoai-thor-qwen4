#!/usr/bin/env python3
"""T02 campaign aggregator: collects every run's summary.json under the
campaign directory into one campaign-summary.json + outcomes matrix CSV.

Usage: python3 aggregate_campaign.py <campaign-dir>
Reads: <campaign-dir>/*/summary.json (runner outputs)
Writes: campaign-summary.json, outcomes-matrix.csv
"""
import csv, json, sys
from pathlib import Path


def main():
    camp = Path(sys.argv[1]).resolve()
    runs = {}
    matrix = []
    for sj in sorted(camp.glob("*/summary.json")):
        run_id = sj.parent.name
        s = json.loads(sj.read_text())
        runs[run_id] = {
            "runtime_label": s.get("runtime_label"),
            "model": s.get("model"),
            "n_units_measured": s.get("n_units_measured"),
            "n_request_errors": s.get("n_request_errors"),
            "finished_utc": s.get("finished_utc"),
        }
        for key, med in (s.get("medians_by_unit") or {}).items():
            parts = key.split("/")
            suite, subset = parts[0], parts[1]
            conc = parts[2] if len(parts) > 2 else ""
            phase = parts[3] if len(parts) > 3 else "measure"
            matrix.append({
                "run_id": run_id, "runtime": s.get("runtime_label"),
                "suite": suite, "subset": subset, "concurrency": conc,
                "phase": phase,
                "n_replicates": med.get("n_replicates"),
                "output_tok_s_median": med.get("output_tok_s_median"),
                "ttft_s_p50_median": med.get("ttft_s_p50_median"),
                "ttft_s_p99_median": med.get("ttft_s_p99_median"),
                "tpot_s_p50_median": med.get("tpot_s_p50_median"),
                "itl_s_p50_median": med.get("itl_s_p50_median"),
                "e2e_s_p50_median": med.get("e2e_s_p50_median"),
                "n_error_total": med.get("n_error_total"),
            })
    out_json = camp / "campaign-summary.json"
    out_json.write_text(json.dumps(
        {"campaign": camp.name, "runs": runs, "matrix": matrix},
        indent=2, ensure_ascii=False) + "\n")
    out_csv = camp / "outcomes-matrix.csv"
    with open(out_csv, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(matrix[0].keys()) if matrix
                           else ["empty"])
        w.writeheader()
        w.writerows(matrix)
    print(f"aggregated {len(runs)} runs, {len(matrix)} matrix rows -> "
          f"{out_json.name}, {out_csv.name}")


if __name__ == "__main__":
    main()