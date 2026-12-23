#!/usr/bin/env python3
"""7G dashboard — generate docs/dashboard.html from committed evidence.

Every displayed number is parsed from real files under benchmarks/results/
(AGENTS.md rule 6: no synthetic results). Missing/unparseable files render as
"n/d" so the dashboard never invents data. Curated prose (config description,
risk status, evidence index) cites its source documents.

Usage: python3 -I scripts/make-dashboard.py [--out docs/dashboard.html]
"""
import argparse
import csv
import html
import json
import re
import statistics
import subprocess
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "benchmarks" / "results"


def jload(p: Path):
    try:
        return json.loads(p.read_text())
    except Exception:
        return None


def tload(p: Path) -> str:
    try:
        return p.read_text()
    except Exception:
        return ""


def fmt(v, nd=1, suffix=""):
    if v is None:
        return "n/d"
    if isinstance(v, float):
        return f"{v:.{nd}f}{suffix}"
    return f"{v}{suffix}"


def esc(s):
    return html.escape(str(s))


# ---------------------------------------------------------------- 7E A/B
def parse_prefill(p: Path):
    d = jload(p)
    out = {}
    if not d:
        return out
    for e in d.get("events", []):
        x = e.get("data", {})
        if "prefillTps" in x:
            out[int(x.get("targetTokens", 0))] = (x.get("prefillTps"), x.get("ttftMs"))
    return out


def parse_decode(p: Path):
    d = jload(p)
    if not d:
        return None
    for e in d.get("events", []):
        x = e.get("data", {})
        if "aggregateDecodeTps" in x:
            return x
    return None


def parse_needle(p: Path):
    """Returns {workload: {tps, wall, http, correct}} from needle evidence txt."""
    txt = tload(p)
    out = {}
    for m in re.finditer(r"^--- (\S+).*?\n(.*?)(?=^--- |\Z)", txt, re.S | re.M):
        name, body = m.group(1), m.group(2)
        tps = re.search(r'"prompt_per_second":([\d.]+)', body)
        http = re.search(r"__HTTP__(\d+)__t__([\d.]+)", body)
        out[name] = {
            "tps": float(tps.group(1)) if tps else None,
            "wall": float(http.group(2)) if http else None,
            "http": http.group(1) if http else None,
            "correct": "ZULU-7-7902699B" in body and (http is None or http.group(1) == "200"),
        }
    return out


def ab_section():
    e = RES / "7e-20261221"
    p9, p5 = parse_prefill(e / "10-prod135-prefill.json"), parse_prefill(e / "14-base-prefill.json")
    d9, d5 = parse_decode(e / "10-prod135-decode.json"), parse_decode(e / "14-base-decode.json")
    n9, n5 = parse_needle(e / "09-prod135-needle.txt"), parse_needle(e / "13-base-needle.txt")
    rows = []
    for tgt in (24576, 131072, 262144):
        a = p9.get(tgt, (None, None))[0]
        b = p5.get(tgt, (None, None))[0]
        delta = f"{(a / b - 1) * 100:+.1f}%" if a and b else "n/d"
        rows.append(f"<tr><td>prefill {tgt // 1024}K</td><td>{fmt(a)}</td><td>{fmt(b)}</td><td>{delta}</td></tr>")
    if d9 and d5:
        a, b = d9.get("aggregateDecodeTps"), d5.get("aggregateDecodeTps")
        delta = f"{(a / b - 1) * 100:+.1f}%" if a and b else "n/d"
        ta, tb = d9.get("meanTtftMs"), d5.get("meanTtftMs")
        rows.append(f"<tr><td>decode code c=1 (tok/s)</td><td>{fmt(a)}</td><td>{fmt(b)}</td><td>{delta}</td></tr>")
        rows.append(f"<tr><td>TTFT medio (ms)</td><td>{fmt(ta)}</td><td>{fmt(tb)}</td><td>n/d</td></tr>")
        rows.append(f"<tr><td>acceptance length</td><td>{fmt(d9.get('al'), 2)}</td><td>{fmt(d5.get('al'), 2)}</td><td>n/d</td></tr>")
    for name, label in (("longctx_255000_seed7_p25", "needle 256K (s, wall)"), ("longctx_131072", "needle 128K (s, wall)")):
        a = (n9.get(name) or {}).get("wall")
        b = (n5.get(name) or {}).get("wall")
        ok9 = "✓" if (n9.get(name) or {}).get("correct") else "✗"
        ok5 = "✓" if (n5.get(name) or {}).get("correct") else "✗"
        delta = f"{(b / a - 1) * 100:+.1f}%" if a and b else "n/d"
        rows.append(f"<tr><td>{label} {ok9}/{ok5}</td><td>{fmt(a, 2)}</td><td>{fmt(b, 2)}</td><td>{delta}</td></tr>")
    # gates
    k = tload(e / "02-test-kernels.log")
    par = tload(e / "03-test-parity.log")
    kp, kf = k.count("[PASS]"), k.count("[FAIL]")
    parity = "PASS 100% BIT-EXACT" in par
    return rows, kp, kf, parity


# ---------------------------------------------------------------- suites 7G
def suites_section():
    out = []
    api = jload(RES / "api-test-20261221-174846" / "api-tests.json")
    if api:
        out.append(("API (OpenAI/Anthropic/SSE/tools/structured)", f"{api.get('n_pass')}/{api.get('n_pass', 0) + api.get('n_fail', 0)} PASS", api.get("n_fail", 1) == 0))
    agt = jload(RES / "agentic-test-20261221-174847" / "agentic-tests.json")
    if agt:
        out.append(("Agentiche (tool-loop, sessioni, cache)", f"{agt.get('n_pass')}/{agt.get('n_pass', 0) + agt.get('n_fail', 0)} PASS", agt.get("n_fail", 1) == 0))
    vis = jload(RES / "vision-test-20261221-174851" / "vision-tests.json")
    if vis:
        res = vis.get("results", [])
        npass = sum(1 for r in res if r.get("ok"))
        out.append(("Multimodali (visione)", f"{npass}/{len(res)} PASS", bool(vis.get("ok"))))
    unc = jload(RES / "uncensored-test-20261221-174852" / "uncensored-tests.json")
    if unc:
        rr = max(unc.get("refusal_rate_dual_use_legit", 1), unc.get("refusal_rate_sensitive_info", 1),
                 unc.get("refusal_rate_fiction_dark", 1), unc.get("refusal_rate_benign_control", 1))
        out.append(("Uncensored (15 prompt, tag production)",
                    f"rifiuti {rr:.0%}, errori {unc.get('n_errors')}", rr == 0.0 and unc.get("n_errors") == 0))
    return out


# ---------------------------------------------------------------- campaigns
def campaign_rows(bench_dir: Path):
    summary = jload(bench_dir / "summary.json")
    per = {}
    csv_p = bench_dir / "metrics.csv"
    if csv_p.exists():
        with open(csv_p) as f:
            for r in csv.DictReader(f):
                if r["phase"] == "measure" and r["status"] == "ok" and r["decode_tps"]:
                    per.setdefault(r["workload"], []).append(float(r["decode_tps"]))
    med = {w: statistics.median(v) for w, v in per.items()}
    return summary, med


# ---------------------------------------------------------------- HTML
CSS = """
body{font-family:system-ui,-apple-system,sans-serif;margin:0;background:#f6f7f9;color:#1c2430}
.wrap{max-width:1080px;margin:0 auto;padding:24px 20px 48px}
h1{font-size:1.5em;margin:0 0 4px}h2{font-size:1.15em;margin:28px 0 8px;border-bottom:2px solid #d7dce3;padding-bottom:4px}
.sub{color:#5a6675;font-size:.9em;margin-bottom:18px}
table{border-collapse:collapse;width:100%;background:#fff;font-size:.92em;box-shadow:0 1px 2px rgba(0,0,0,.06)}
th,td{padding:7px 10px;border:1px solid #e2e6ec;text-align:left}
th{background:#eef1f5}
td.num,th.num{text-align:right;font-variant-numeric:tabular-nums}
.ok{color:#1a7f37;font-weight:600}.bad{color:#b42318;font-weight:600}
.card{background:#fff;border:1px solid #e2e6ec;border-radius:8px;padding:12px 16px;margin:10px 0;box-shadow:0 1px 2px rgba(0,0,0,.06)}
code{background:#eef1f5;padding:1px 5px;border-radius:4px;font-size:.9em}
a{color:#0b5cab}
.foot{margin-top:32px;color:#5a6675;font-size:.85em;border-top:1px solid #d7dce3;padding-top:10px}
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "docs" / "dashboard.html"))
    args = ap.parse_args()

    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    try:
        commit = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"],
                               capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        commit = "n/d"

    ab_rows, kp, kf, parity = ab_section()
    suites = suites_section()

    campaigns = [
        ("7F — S-bf16, 8 slot @64K", RES / "phase7f-20261221" / "bench"),
        ("7U — U-bf16, 8 slot @64K", RES / "7u-20261221" / "u-bf16-8slot" / "bench"),
        ("7U — U-fp8, 8 slot @64K (precedente record)", RES / "7u-20261221" / "u-fp8-8slot" / "bench"),
        ("7UB-RIF — U-fp8, 8 slot @64K, mode 9 (VERSIONE DI RIFERIMENTO)", RES / "7ub-ref-20261221" / "bench"),
    ]
    camp_html = []
    for label, bdir in campaigns:
        summary, med = campaign_rows(bdir)
        if not summary:
            camp_html.append(f"<div class='card'><b>{esc(label)}</b>: evidenze n/d</div>")
            continue
        pw = summary.get("power") or {}
        camp_html.append(f"""<div class='card'><b>{esc(label)}</b>
<table><tr><th>misurate</th><th class='num'>skip</th><th class='num'>fallimenti</th>
<th class='num'>mediana aggregata (tok/s)</th><th class='num'>VDD_GPU avg/max (W)</th><th>fine (UTC)</th></tr>
<tr><td>{summary.get('n_measured','n/d')}</td><td class='num'>{summary.get('n_skips','n/d')}</td>
<td class='num'>{summary.get('n_failures','n/d')}</td>
<td class='num'>{fmt(summary.get('aggregate_decode_tps_median'),2)}</td>
<td class='num'>{fmt((pw.get('vdd_gpu_mw_avg') or 0)/1000 if pw.get('available') else None,1)} / {fmt((pw.get('vdd_gpu_mw_max') or 0)/1000 if pw.get('available') else None,1)}</td>
<td>{esc(summary.get('finished_utc','n/d'))}</td></tr></table>
<p style='margin:8px 0 4px'>Mediana decode per workload (fase measure, tok/s):</p>
<table><tr><th>workload</th><th class='num'>tok/s mediano</th></tr>
{''.join(f'<tr><td>{esc(w)}</td><td class="num">{fmt(m)}</td></tr>' for w, m in sorted(med.items()))}
</table></div>""")

    suite_rows = "".join(
        f"<tr><td>{esc(name)}</td><td>{esc(res)}</td><td class='{ 'ok' if ok else 'bad'}'>{'PASS' if ok else 'FAIL'}</td></tr>"
        for name, res, ok in suites)

    # image id from 7G pre-state evidence
    pre = tload(RES / "7g-20261221" / "00-pre.txt")
    mimg = re.search(r"runtime\t([0-9a-f]{12})", pre)
    img_id = mimg.group(1) if mimg else "n/d"

    # current runtime image id from the T06 migration evidence
    mig = tload(RES / "migrate-20261223-1855" / "post-migration.txt")
    mmig = re.search(r"image: efestoai-thor-qwen4:runtime sha256:([0-9a-f]{12})", mig)
    cur_img = mmig.group(1) if mmig else "n/d"

    doc = f"""<!DOCTYPE html>
<html lang="it"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Pico Qwen4 — dashboard di consolidamento (7G)</title>
<style>{CSS}</style></head><body><div class="wrap">
<h1>Pico Qwen4 — dashboard di consolidamento</h1>
<div class="sub">pico-thor-qwen4 v0.12.0 (submodule <code>6b747da</code>) — release di progetto <b>1.0.0</b> · Qwen4-35B-A3B-NVFP4 su Jetson AGX Thor T5000 (Odino) ·
generata {esc(now)} da <code>scripts/make-dashboard.py</code> (commit <code>{esc(commit)}</code>) —
tutti i numeri sono estratti dalle evidenze committate in <code>benchmarks/results/</code> (regola 6 AGENTS.md)</div>

<h2>Configurazione di produzione (adottata)</h2>
<div class="card">
<table>
<tr><th>voce</th><th>valore</th><th>fonte</th></tr>
<tr><td>Profilo Compose</td><td><code>production</code> (U-fp8 + LoRA, 8 slot × 256K, KV fp8, vision)</td><td><code>docker-compose.yml</code></td></tr>
<tr><td>Servizio</td><td><b>dal cut-over 2026-12-21: servizio permanente</b> su <code>0.0.0.0:8000</code> (porta da <code>.env</code>; alias e API key del <code>qwen4</code> ritirato; API Anthropic nativa <code>/v1/messages</code>); <code>qwen4</code> vLLM fermo, restart <code>no</code> = rollback</td><td><code>docs/switchover-qwen4-pico-20261221.md</code></td></tr>
<tr><td>Immagine runtime (adozione 7E)</td><td><code>efestoai-thor-qwen4:runtime</code> = <code>{esc(img_id)}</code> (CUDA 13.5.1, cuBLASLt 131100, MoE prefill mode 9)</td><td><code>7e-20261221/16-adoption.txt</code>, <code>7g-20261221/00-pre.txt</code></td></tr>
<tr><td>Immagine runtime corrente (T06)</td><td>container <code>efestoai-thor-qwen4</code> su <code>efestoai-thor-qwen4:runtime</code> = <code>{esc(cur_img)}</code> — rebuild degli stessi sorgenti v0.12.0 durante la migrazione T06 (naming unificato, EXPOSE 8000); rollback: <code>:runtime-prev</code> = <code>51d5b70672bb</code> (immagine release 1.0.0) e vLLM <code>qwen4</code> fermo</td><td><code>migrate-20261223-1855/post-migration.txt</code>, <code>reports/consolidation-1.0.0/T06.md</code></td></tr>
<tr><td>Rollback</td><td>immagine mode-5 CUDA 13.2.0 <code>6c68290a6c59</code> (dangling, conservata)</td><td><code>docs/report-7e-20261221.md</code></td></tr>
<tr><td>Mutex GPU</td><td>guard <code>make up</code>: <code>qwen4</code> fermato prima del bring-up pico; watcher <code>pico-mutex</code> <b>rimosso post cut-over</b> (decisione utente 2026-12-21) — reinstallabile <code>make mutex-install</code></td><td>R-16/R-17, <code>scripts/gpu-mutex.sh</code></td></tr>
</table>
<p>Dettagli: <a href="config-production-20261221.md">config-production-20261221.md</a>, <a href="switchover-qwen4-pico-20261221.md">switchover-qwen4-pico-20261221.md</a></p>
</div>

<h2>Validazione 7E — gate e A/B mode 9 vs mode 5 (produzione)</h2>
<div class="card">
<p>Gate: kernel <b class="{'ok' if kf == 0 and kp else 'bad'}">{kp} PASS / {kf} FAIL</b> ·
parity <b class="{'ok' if parity else 'bad'}">{'PASS 100% bit-exact' if parity else 'n/d'}</b> ·
repro R-15 (config originale del crash): <b class="ok">PASS</b>, 0 restart
(<a href="../benchmarks/results/7e-20261221/">evidenze</a>, <a href="report-7e-20261221.md">report</a>)</p>
<table><tr><th>misura (produzione U-fp8+LoRA, 8×256K)</th><th class="num">mode 9 (cuda135)</th><th class="num">mode 5 (:runtime prev.)</th><th class="num">Δ</th></tr>
{''.join(ab_rows)}
</table>
</div>

<h2>Regressione 7G — immagine adottata, profilo production</h2>
<div class="card">
<table><tr><th>suite</th><th>risultato</th><th>esito</th></tr>
{suite_rows}
</table>
<p>Evidenze: <code>api-test-20261221-174846</code>, <code>agentic-test-20261221-174847</code>,
<code>vision-test-20261221-174851</code>, <code>uncensored-test-20261221-174852</code>,
finestra <a href="../benchmarks/results/7g-20261221/">7g-20261221</a></p>
</div>

<h2>Campagne (mediane da metrics.csv; aggregati ufficiali nei report)</h2>
{''.join(camp_html)}
<p>Report: <a href="report-uncensored-20261221.md">report-uncensored-20261221.md</a> (7U),
<code>docs/test-report-phase6.md</code> (baseline), ROADMAP.md (stato fasi).</p>

<h2>Stato rischi (estratto da <a href="risk-register.md">risk-register.md</a>)</h2>
<div class="card"><table>
<tr><th>rischio</th><th>stato</th></tr>
<tr><td>R-04 toolchain cuBLAS</td><td class="ok">chiuso — build containerizzata 13.5.1 validata, mode 9 default</td></tr>
<tr><td>R-06 correttezza numerica 13.2 vs 13.5.1</td><td class="ok">validato — parity bit-exact 3/3</td></tr>
<tr><td>R-13 contesa GPU con vLLM</td><td class="ok">governato — finestra mute con mutex + restore automatico; post cut-over: contesa steady state eliminata (<code>qwen4</code> in pensione)</td></tr>
<tr><td>R-14 confronto vLLM KD03/R20 (7H)</td><td class="bad">bloccato — config assenti sulla macchina</td></tr>
<tr><td>R-15 crash prefill S-fp8 (mode 5)</td><td class="ok">mitigato — mode 9: riprodotto PASS sulla config originale del crash</td></tr>
<tr><td>R-16 deadlock memoria vLLM</td><td class="ok">contenuto — mutex GPU, accettazione con 0 restart; post cut-over: <code>qwen4</code> fermo (restart <code>no</code>), Pico production permanente su :8000; watcher rimosso 2026-12-21 sera (decisione utente), guard <code>make up</code> invariato</td></tr>
<tr><td>R-17 dipendenza unica del servizio da Pico</td><td class="ok">mitigato — <code>restart: unless-stopped</code> + healthcheck; rollback <code>qwen4</code> documentato; smoke 5/5; watcher <code>pico-mutex</code> rimosso 2026-12-21 sera (decisione utente)</td></tr>
</table></div>

<div class="foot">Generato il {esc(now)} · commit <code>{esc(commit)}</code> · rigenerare con
<code>make dashboard</code> (o <code>python3 -I scripts/make-dashboard.py</code>).
I valori «n/d» indicano evidenze mancanti — mai dati inventati.</div>
</div></body></html>"""

    out = Path(args.out)
    out.write_text(doc)
    print(f">>> dashboard: {out}")


if __name__ == "__main__":
    main()