# Campagna sperimentale DFlash2 drafters (`experiment/df2-drafters`)

Worktree sperimentale (`/home/odino/git/pico-qwen4-exp`) del progetto
`pico-qwen4`: confronto dei drafter DFlash2 per Qwen4-35B-A3B su Jetson AGX
Thor, con orchestratore autonomo che sopravvive a disconnessioni SSH,
terminazione di Claude Code e arresto del container Pico.

## Candidati

| ID | Drafter | Revisione |
|----|---------|-----------|
| D00 | `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` (baseline: già in produzione) | `3c4b6387b3e9…` |
| D01 | `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` (stessi pesi di D00: controllo del rumore) | `3c4b6387b3e9…` |
| D02 | `omkardamame/Qwen4-35B-A3B-DFlash2-v1` | `f5d4c4809f8d…` |
| REF-NOSPEC | speculative OFF (`--no-dflash`): riferimento qualitativo greedy | — |

Il modello target (NVFP4 `b5e5f103…`), la quantizzazione, i kernel, il
profilo energetico e tutti gli altri parametri restano invarianti: cambia
solo la directory del drafter via `PICO_DFLASH2_NAME`.

## Comandi

Dalla directory del worktree (`/home/odino/git/pico-qwen4-exp`):

```bash
# avvio campagna (autonomo: setsid+nohup, orchestratore + watchdog)
RUN_ID=df2-exp-20261222 LAUNCH_DELAY=120 bash exp/launch.sh

# stato (fase corrente, candidata, history step)
cat exp/state/state.json | python3 -m json.tool

# log
tail -f exp/logs/orchestrator.log        # orchestratore
tail -f exp/logs/watchdog.log            # watchdog

# interrompere manualmente (SIGTERM + ripristino configurazione originale)
bash exp/stop.sh

# ripristino manuale della produzione (idempotente)
bash exp/restore.sh

# report (rigenerabile in qualsiasi momento)
python3 -I exp/make_report.py --results-dir benchmarks/results/<run-id> --run-id <run-id>
```

## Architettura

- `exp/orchestrator.py` — macchina a stati: preflight → D00 → D01 → D02 →
  REF-NOSPEC → restore → verifica restore → report. Timeout per fase,
  timeout campagna (10 h), lock contro esecuzioni concorrenti, handle
  SIGTERM/SIGINT, restore nel `finally`, `--dry-run`, `--quick`,
  `--simulate-error STEP`, `--resume`.
- `exp/bench_suite.py` — suite per candidata: smoke, single-stream (7
  workload × greedy/stocastico/TTFT/profilo Claude Code), concorrenza
  C1..C8 (omogenea/eterogenea/arrivi), long context 8K..256K + needle +
  headroom, workload agentico deterministico (API Anthropic e OpenAI,
  C1/C2/C4, riuso prefix cache), multimodale, qualità vs riferimento.
- `exp/make_report.py` — report Markdown italiano (16 sezioni) + chart PNG
  + HTML autonomo; degrada gentile sui dati mancanti.
- `exp/restore.sh` — ripristino produzione: `make up PROFILE=production`
  dal repo principale (porta 8000, bind 0.0.0.0), attesa health ≤ 15 min.
- `exp/watchdog.sh` — processo indipendente: se l'orchestratore muore o si
  blocca (> 2 h senza aggiornamenti) ripristina il servizio originale.
- `exp/stop.sh` — interruzione manuale con restore.
- `exp/launch.sh` — avvio distaccato (pidfile in `exp/state/`).
- `exp/workloads/` — workload aggiuntivi (`longctx_65536.json`,
  `reasoning_it.json`); gli altri vengono dai workload versionati del repo.

## Risultati

`benchmarks/results/<run-id>/` contiene: `preflight/` (snapshot), una
directory per candidata (`metrics.csv`, `raw-results.jsonl`,
`summary.json`, JSON di sezione, `power.jsonl`), `REF-NOSPEC/`,
`RESTORE-VERIFY/`, `restore-verify.txt`, `charts/`, `report.md`,
`report.html`.

Nessuna promozione automatica in produzione: il winner va promosso
manualmente (`PICO_DFLASH2_NAME` nel `.env` o nel compose).