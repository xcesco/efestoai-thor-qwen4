#!/usr/bin/env python3
"""Generate a self-contained HTML report from a benchmark run directory."""
import argparse
import csv
import html
import json
from pathlib import Path


def load(p: Path):
    if not p.exists():
        return None
    try:
        return json.loads(p.read_text())
    except Exception:
        return {"_raw": p.read_text()[:2000]}


def load_csv(p: Path):
    if not p.exists():
        return []
    with open(p) as f:
        return list(csv.DictReader(f))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--results-dir", required=True)
    args = ap.parse_args()
    rd = Path(args.results_dir)

    manifest = load(rd / "manifest.json") or {}
    env = load(rd / "environment.json") or {}
    config = load(rd / "configuration.json") or {}
    summary = load(rd / "summary.json") or {}
    ckpt = load(rd / "checkpoints.json") or {}
    metrics = load_csv(rd / "metrics.csv")

    def table(d, title):
        if not d:
            return f"<h2>{title}</h2><p><em>non disponibile</em></p>"
        rows = "".join(f"<tr><td>{html.escape(str(k))}</td><td>{html.escape(str(v))}</td></tr>"
                       for k, v in d.items())
        return f"<h2>{title}</h2><table>{rows}</table>"

    metrics_html = "<p><em>nessuna misurazione</em></p>"
    if metrics:
        cols = list(metrics[0].keys())
        head = "".join(f"<th>{html.escape(c)}</th>" for c in cols)
        body = "".join("<tr>" + "".join(f"<td>{html.escape(str(r.get(c, '')))}</td>" for c in cols) + "</tr>"
                      for r in metrics[:500])
        metrics_html = f"<table><tr>{head}</tr>{body}</table>"

    html_doc = f"""<!DOCTYPE html>
<html lang="it"><head><meta charset="utf-8">
<title>Report benchmark {html.escape(str(manifest.get('run_id', rd.name)))}</title>
<style>
body{{font-family:system-ui,sans-serif;margin:2em;max-width:1100px}}
table{{border-collapse:collapse;width:100%;margin:1em 0}}
td,th{{border:1px solid #ccc;padding:4px 8px;text-align:left;font-size:14px}}
th{{background:#f0f0f0}}
h1{{border-bottom:2px solid #333}}
</style></head><body>
<h1>Report benchmark — {html.escape(str(manifest.get('run_id', rd.name)))}</h1>
<p>Generato: {html.escape(str(manifest.get('started_utc', '')))} · Run dir: <code>{html.escape(str(rd))}</code></p>
{table(manifest, 'Manifest')}
{table(env, 'Ambiente')}
{table(config, 'Configurazione')}
{table(ckpt, 'Checkpoint (revisioni)')}
{table(summary, 'Sintesi')}
<h2>Metriche (metrics.csv)</h2>
{metrics_html}
<h2>Note</h2>
<ul>
<li>I conteggi dei token provengono dai campi <code>usage</code> restituiti dal servizio, non dagli eventi SSE.</li>
<li>Questa fase della campagna è <strong>parziale</strong>: la matrice completa (contesto 8K–256K, concorrenza 1–4, profili eterogenei) è pianificata in ROADMAP.md.</li>
<li>Nessun risultato sintetico: tutti i valori derivano da esecuzioni reali loggate in <code>runner.log</code>.</li>
</ul>
</body></html>"""
    (rd / "report.html").write_text(html_doc)
    print(f"Report written: {rd / 'report.html'}")


if __name__ == "__main__":
    main()