# T04 — Verifica indipendente (Epic #1, issue #5)

Verificatore: agente differente dall'implementatore `impl-t04` (nessun codice
implementato in questa sessione). Data: 2026-12-23. Worktree
`/home/odino/git/wt-consolidation/t04`, branch `consolidation/t04`,
HEAD verificato `e6eff6a` (base main `b56063c`). Repo
`xcesco/efestoai-thor-qwen4`. Servizio attivo `pico-qwen4` su
`0.0.0.0:8000` **non toccato** (solo probe read-only, benchmark e test
modello alongside; nessun up/down/restart).

## Criteri di accettazione (issue #5) — uno per uno

| Criterio | Esito | Evidenza |
|---|---|---|
| (a) Iniezione errori dimostra exit diverso da zero; test positivi passano | **OK** | 5 casi negativi **riprodotti** dal verificatore su 4 script (rc atteso = rc ottenuto): endpoint irraggiungibile rc=1, docker run diverso da zero senza marker rc=1, docker run rc=0 zero-marker rc=1, gate memoria rc=2, report dir mancante rc=1 (§ test 3). Positivi riprodotti: test-engine host rc=0 (82 PASS/0 FAIL), run-benchmark `BENCH_FULL=0` rc=0 (`n_failures=0`, `full_matrix=0`), make-report rc=0 con `report.html` generato, test-model `PARITY_EXIT=0` bit-exact 3/3 → rc=4 dedicato (§ test 4-5). I 9 casi di `negative-cases.log` (commit `e57bc39`) sono tutti `MATCH` e coerenti con la logica dei 4 script letta riga per riga. |
| (b) Test/comandi riproducibili documentati | **OK** | Report implementatore §«Evidenze (test riproducibili)»: setup worktree (submodule, build, symlink, `docker tag`) + comandi con esiti per ogni caso. Tutti i comandi chiave **riprodotti** dal verificatore (§ sotto) con esiti coincidenti; i log citati esistono nel branch (`t04-evidence/`, `engine-test-*/`, `model-test-*/`, inclusi i log storici `20261222-084917` e `20261219-235737`). |
| (c) Report `reports/consolidation-1.0.0/T04.md` con SHA, esito, evidenze, rischi, blocker | **OK** | File presente (commit `e6eff6a`, 225 righe): tabella SHA (base `b56063c` + 6 commit), bug identificati per script, modifiche per file, evidenze (9 negativi + 6 positivi), rischi R-T04-1..5, blocker (nessuno), note operative. In **italiano** (come da AGENTS.md). |

Vincoli Epic/AGENTS.md verificati sul diff `b56063c..e6eff6a`:
nessun segreto introdotto (solo riferimenti a `PICO_API_KEY`, mai il valore);
nessun nome obsoleto reintrodotto in valori operativi (i match
`pico-qwen4`/`qwen4-35b-a3b` nel diff sono output dei log di test committed,
non codice); ottimizzazioni Pico intatte (`upstream/`, `patches/`,
`Makefile`, `docker-compose.yml`, `Dockerfile`, `configs/` **non toccati** —
`git diff --stat` vuoto su tali path; l'unica modifica Python è
`bench_runner.py` = header Bearer + `import os`); submodule intatto a
`6b747da` (v0.12.0); chiamanti invariati (`scripts/update.sh`,
`scripts/validate.sh` usano `test-engine.sh` con esito 0/1; `calib-*.sh` e
`Makefile` usano `BENCH_FULL=1` → `--full` invariato; `calib-7f.sh`/
`phase7bc.sh` senza `BENCH_FULL` → modalità veloce come prima, dove
`${BENCH_FULL:+--full}` non espande nulla (variabile assente).

## Test riprodotti dal verificatore (esiti reali)

```bash
# 1. Sintassi dei file toccati
for f in scripts/run-benchmark.sh scripts/make-report.sh \
         scripts/test-model.sh scripts/test-engine.sh; do bash -n "$f"; done
#   -> bash -n OK per tutti e 4
python3 -I -m py_compile benchmarks/runner/bench_runner.py \
    benchmarks/runner/make_report.py
#   -> OK (bench_runner.py toccato da T04; make_report.py invariato ma
#      invocato da make-report.sh)
```

```bash
# 2. Diff: segreti, nomi obsoleti, aree intatte
git diff main..consolidation/t04 | grep -E '^\+' | grep -iE 'api_key|secret|password'
#   -> solo riferimenti a PICO_API_KEY (auto-load da <repo>/.env, Bearer);
#      nessun valore segreto nel repo/worktree.
git diff main..consolidation/t04 | grep -E '^\+' | grep -E 'pico-qwen4|8030|qwen4-35b-a3b'
#   -> tutti i match dentro i log di test committed (output engine), non
#      valori operativi.
git diff --stat main..consolidation/t04 -- upstream/ patches/ Makefile \
    docker-compose.yml Dockerfile configs/
#   -> vuoto: submodule/ottimizzazioni/compose non toccati.
```

```bash
# 3. Casi negativi RIPRODOTTI (rc atteso = rc ottenuto)
PICO_PORT=9999 PICO_READY_TRIES=2 ./scripts/run-benchmark.sh \
    /tmp/t04v-rb-deadport t04v-deadport        # -> rc=1 (service not ready)
PICO_TEST_IMAGE=alpine PICO_TEST_ENTRYPOINT=/bin/false \
    ./scripts/test-engine.sh --docker          # -> rc=1; log contiene
#      "[FAIL] docker run exited 1 (no [FAIL] marker required)" (marker del fix)
PICO_TEST_IMAGE=alpine PICO_TEST_ENTRYPOINT=/bin/true \
    ./scripts/test-engine.sh --docker          # -> rc=1; guard zero-marker
#      (PASS=0 => failure) benché docker run esca 0
PICO_MIN_AVAIL_GIB=999 ./scripts/test-model.sh # -> rc=2 (gate R-03)
./scripts/make-report.sh /tmp/t04v-missing-dir # -> rc=1 ("no results dir")
#   Coperti 4 script su 4 (minimo richiesto: 2 su 3). Il caso "generatore in
#   crash" dell'implementatore (dir non scrivibile, PermissionError) è la
#   stessa propagate-path verificata qui col dir mancante + log committed.
```

```bash
# 4. Positivi RIPRODOTTI
./scripts/test-engine.sh                       # -> rc=0, 82 PASS / 0 FAIL
#      (worktree: submodule buildato, symlink upstream/qwen4-weights presente)
export PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' \
    /home/odino/git/pico-qwen4/.env | head -1)"   # chiave mai nel worktree
BENCH_FULL=0 \
  BENCH_WORKLOADS_DIR=$PWD/benchmarks/results/t04-evidence/workloads-fast \
  BENCH_REPLICATES=1 ./scripts/run-benchmark.sh /tmp/t04v-bench-fast \
  t04v-bench-fast                              # -> rc=0, n_failures=0,
#      67.2 tok/s median, manifest.json "full_matrix": 0
./scripts/make-report.sh /tmp/t04v-bench-fast  # -> rc=0, report.html 4030 B
```

```bash
# 5. test-model — semantica PARITY_EXIT/PREFIX_EXIT (lettura codice + run)
#    Codice (commit 2d8ae54): i check escono dal blocco { } | tee; rc di
#    timeout catturati per comando; parity è il gate primario (rc=3 anche se
#    il prefix fallisce pure), prefix-only rc=4, prerequisiti rc=1, gate rc=2.
#    Run del verificatore (modello reale, ctx=32768):
PICO_MODEL_DIR=/home/odino/git/pico-qwen4/models/Qwen4-35B-A3B-NVFP4 \
PICO_DFLASH2_DIR=/home/odino/git/pico-qwen4/models/Qwen4-35B-A3B-DFlash2-Agent \
PICO_MIN_AVAIL_GIB=1 ./scripts/test-model.sh
#   -> "[parity] PASS 100% BIT-EXACT (3/3 exact greedy tokens matched)"
#      PARITY_EXIT: 0 · PREFIX_EXIT: 2 ([FAIL] Aligned Tip continuation:
#      cached=22528 want 22528) -> script rc=4. Identico all'esito
#      implementatore (model-test-20261223-175811) e alla history
#      20261219-235737 (stessa classe di fallimento engine preesistente).
```

```bash
# 6. Servizio attivo intatto (read-only)
docker ps    # -> pico-qwen4  Up (healthy)  0.0.0.0:8000->8000/tcp, 8030/tcp
curl -s http://127.0.0.1:8000/health
#   -> {"status":"ok","version":"0.12.0-cpp","model":"qwen4","api_key":true}
```

```bash
# 7. Evidenze committed nel branch (git ls-tree)
#    benchmarks/results/t04-evidence/: negative-cases.log (9 MATCH),
#    fake_server.py, workloads-fast/, bench-fast/ (manifest, summary,
#    metrics.csv, report.html, runner.log), rb-deadport/, rb-fullflag/
#    (manifest full_matrix 1), rb-runnerfail/, engine-host/docker-positive.out,
#    model-positive.out (EXIT=4), t04-build.log
#    engine-test-20261223-175810 (pre-fix: [FAIL] test-loader) / -175820 /
#    -175830 / -180025 (82 PASS) / -180118 (79 PASS) ·
#    model-test-20261223-175811/inference-tests.log
#    Log storici citati dal report verificati:
#    engine-test-20261222-084917: "Error response from daemon ... invalid
#      characters for a local volume name" con 0 marker [FAIL] (incidente
#      reale pre-T04); model-test-20261219-235737: PREFIX_EXIT: 2.
```

```bash
# 8. Regressioni
make test-github-workflow   # -> github-workflow tests: PASS=96 FAIL=0
git status --short          # -> pulito (artefatti dei retest rimossi)
```

## Divergenze dal report implementatore

Nessuna divergenza sostanziale. Osservazioni minori (non fail):

1. **Variabilità run-to-run**: il benchmark veloce del verificatore misura
   67.2 tok/s median contro 68.4 tok/s dell'implementatore; il run prefix
   del verificatore riporta `max_logit_diff=4.37614 cos=0.9185` contro
   `3.07277 cos=0.9379` dell'implementatore — stessa classe di fallimento
   (`cached=22528 want 22528`), coerente con un self-test engine
   probabilistico preesistente (R-T04-3). Entrambi rc=4.
2. **Ordine check in test-model.sh**: nel caso negativo "binario engine
   mancante" (`PICO_BIN=/nonexistent`, gate abbassato) il log committed
   mostra `ERROR: model dir missing` perché il check model-dir precede il
   check binario (ordine preesistente); rc=1 in entrambi i rami, quindi
   l'esito del caso resta corretto.
3. **Gate R-03 in finestra condivisa**: il run positivo del verificatore
   ha richiesto `PICO_MIN_AVAIL_GIB=1` (RAM libera 47-69 GiB durante il
   giorno, sotto il default 60). L'implementatore disponeva di 68 GiB e passava il
   default. Il gate resta la guardia principale (R-T04-4 confermato).
4. `negative-cases.log` conserva volutamente 2 righe `MISMATCH` iniziali
   (già spiegate nel report implementatore: gate di default + run in
   background); le ricontate con gate abbassato sono `MATCH`.

## Rischi (conferma indipendente)

- **R-T04-1 confermato**: `patches/jetson-thor` esiste solo nel repo
  principale (untracked); assente nel worktree → `docker build` dal
  worktree fallisce; i test containerizzati riusano l'immagine
  (`PICO_TEST_IMAGE`). Verificato con `ls` su entrambi i repo.
- **R-T04-2 confermato**: `docker images` mostra
  `efestoai-thor-qwen4:runtime 51d5b70672bb` (alias creato da T04, stato
  host non nel repo); stesso ID di `pico-qwen4-jetson-thor:runtime` e
  `xcesco/efestoai-thor:qwen4-v1.0.0`.
- **R-T04-3 confermato**: fallimento prefix-cache riprodotto dal
  verificatore (stessa classe dell'history 20261219); comportamento engine
  v0.12.0 preesistente, non regressione T04.
- **R-T04-4 confermato**: gate memoria sensibile alla finestra (vedi
  divergenza 3); in finestra dedicata il default 60 resta adeguato.
- **R-T04-5 confermato**: grep dei chiamanti (`update.sh`, `validate.sh`,
  `calib-*.sh`, `phase7bc.sh`, `Makefile`) — semantica 0/1 di test-engine e
  `BENCH_FULL=1 → --full` invariati per tutti i chiamanti.

## Esito complessivo

**PASS** — tutti e 3 i criteri di accettazione verificati con test
riprodotti (esiti reali coincidenti con il report implementatore):
propagazione exit code nei 4 script (PIPESTATUS/guard dedicati),
`BENCH_FULL=0` = modalità veloce (`full_matrix=0`), `PARITY_EXIT`/
`PREFIX_EXIT` come exit code dedicati (parity gate vince: rc=3/4),
codice di uscita di `docker run` diverso da zero rilevato anche senza marker `[FAIL]` + guard
zero-marker; nessun segreto, nessun nome obsoleto operativo,
ottimizzazioni Pico e submodule intatti; servizio attivo `pico-qwen4`
running+healthy su `0.0.0.0:8000` non toccato;
`make test-github-workflow` PASS=96 FAIL=0; worktree pulito.
Issue #5 non chiusa (passo separato autorizzato); label non toccate;
nessun push.