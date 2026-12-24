# T05 — Verifica indipendente (Epic #1, issue #6)

Verificatore: agente differente dall'implementatore `impl-t05` (agente
`ver-t05`, nessun codice implementato in questa sessione). Data: 2026-12-23.
Worktree `/home/odino/git/wt-consolidation/t05`, branch `consolidation/t05`,
HEAD verificato `06563b4` (base main `eb817b6`, 6 commit: `dfe73e9`,
`cac513c`, `30be37d`, `ce6b9f0`, `14b19f3`, `06563b4`). Repo
`xcesco/efestoai-thor-qwen4`. Servizio attivo `pico-qwen4` su
`0.0.0.0:8000` **non toccato** (nessun up/down/restart; solo probe read-only
e i run di `update.sh`, che non toccano il container).

## Criteri di accettazione (issue #6) — uno per uno

| Criterio | Esito | Evidenza |
|---|---|---|
| (a) Simulazione build/test falliti e rollback verificato | **OK** | Entrambi i percorsi **riprodotti** dal verificatore: `UPDATE_FAIL_BUILD=1` → rc=1 con `Rollback: submodule back at 6b747da… — VERIFIED`, `.update-state` `OUTCOME=rolled-back FAILED_STAGE=build`, `:runtime` intatta su `51d5b70672bb`; `UPDATE_FAIL_TESTS=1` → gate **reale** eseguito (79 PASS/0 FAIL nel log) poi `[SIMULATED] regression failure` → rc=1, nessuna promozione, rollback VERIFIED, tag candidata rimosso. I demo committed `04-build-fail-rollback.log` / `05-tests-fail-rollback.log` sono coerenti. |
| (b) Test/comandi riproducibili documentati | **OK** | Report implementatore §«Evidenze (demo riproducibili)»: tabella 0–6 con comando, rc atteso, rc, esito e log per caso. Tutti i casi chiave **riprodotti** dal verificatore (§ sotto) con esiti coincidenti; i log esistono nel branch (`benchmarks/results/t05-evidence/` + `run-update-*/`, commit `14b19f3`). |
| (c) Report `reports/consolidation-1.0.0/T05.md` con SHA, esito, evidenze, rischi, blocker | **OK** | File presente (commit `06563b4`, 191 righe): tabella SHA (base `eb817b6` + 6 commit), stato iniziale del vecchio script, modifiche per file, strategia build nel worktree (T04 R-T04-1), evidenze demo 0–6, rischi R-T05-1..6, blocker (nessuno), note operative. In **italiano** (come da AGENTS.md). |

Vincoli Epic/AGENTS.md verificati sul diff `eb817b6..consolidation/t05`:
nessun segreto introdotto (`update.sh` non legge `.env`; l'unico match nel
diff è la riga gitignore preesistente `hf_token*` e la nota del report);
file di altri task intatti — `git diff --name-only` elenca **solo**
`Makefile`, `README.md`, `.gitignore`, `scripts/update.sh`,
`reports/consolidation-1.0.0/T05.md`, `benchmarks/results/t05-evidence/`,
`benchmarks/results/update-*/` (nuovi dir) e il gitlink `upstream/pico-thor-qwen4`
(campi demo 3–4, effetto netto nullo: `git diff eb817b6 HEAD --
upstream/pico-thor-qwen4` vuoto, gitlink `6b747da` = base); README sezione
nuova "Transactional update" in **inglese**; `.gitignore` aggiunge
`.update-state` accanto a `.gpu-mutex/` (runtime state, sensato); `Makefile`
aggiorna l'help del target `update` e aggiunge `update-dry` + `.PHONY`.

## Test riprodotti dal verificatore (esiti reali)

```bash
# 1. Sintassi e diff
bash -n scripts/update.sh                          # -> SYNTAX-OK
git diff eb817b6..consolidation/t05 | grep -iE 'sk-|api_key|token|secret|password'
#   -> solo 2 match innocui (gitignore preesistente hf_token*, nota report);
#      nessun segreto.
git diff eb817b6..consolidation/t05 --name-only | \
    grep -vE '^(Makefile|README.md|.gitignore|scripts/update.sh|reports/|benchmarks/results/|upstream/)'
#   -> vuoto: nessun altro file toccato.
```

```bash
# 2. Dry-run (criterio b, demo 1)
UPDATE_REF=v0.11.0 ./scripts/update.sh --dry-run   # -> RC=0
# Piano stampato (previous ref 6b747da, new ref v0.11.0 -> 6e32cf7, candidate,
# gate=engine, promotion, commit bump=print only); gitlink, HEAD del submodule
# e git status invariati dopo il run: nessuna modifica di stato.
```

```bash
# 3. Rollback — ciclo economico con UPDATE_SKIP_BUILD=1 (criterio a)
UPDATE_REF=v0.12.0 UPDATE_FAIL_BUILD=1 ./scripts/update.sh
#   -> RC=1; checkout v0.12.0 verificato; [SIMULATED] candidate build
#      failure; Rollback VERIFIED a 6b747da (ref registrata);
#      docker images: runtime + runtime-prev = 51d5b70672bb, nessun
#      candidate; .update-state: OUTCOME=rolled-back FAILED_STAGE=build
UPDATE_REF=v0.11.0 UPDATE_FAIL_TESTS=1 UPDATE_SKIP_BUILD=1 ./scripts/update.sh
#   -> RC=1; gate REALE test-engine.sh --docker sulla candidata: 79 PASS/0
#      FAIL nel log, poi [SIMULATED] regression failure; nessuna promozione;
#      Rollback VERIFIED a 6b747da; "Candidate tag ... removed";
#      .update-state: OUTCOME=rolled-back FAILED_STAGE=gate
# (Il gate completo costa ~4 s: nessun shortcut necessario.)
```

```bash
# 4. Percorso felice + idempotenza (demo 2-3-6, senza UPDATE_COMMIT per non
#    aggiungere commit al branch — il bump viene solo stampato)
UPDATE_REF=v0.11.0 UPDATE_SKIP_BUILD=1 ./scripts/update.sh   # -> RC=0
#   checkout verificato a 6e32cf7, candidate tag da 51d5b70672bb, gate 79/0,
#   promotion: runtime-prev preservata, candidate rimossa, :runtime ritoccata,
#   digest in .update-state (OUTCOME=promoted, NEW_REF=v0.11.0), configurazione
#   (docker-compose.yml + .env) mai toccata.
UPDATE_REF=v0.11.0 UPDATE_SKIP_BUILD=1 ./scripts/update.sh   # -> RC=0 (rerun)
#   checkout no-op verificato (HEAD = 6e32cf7), gate rieseguito 79/0,
#   re-promotion stesso ID: idempotente.
UPDATE_REF=v0.12.0 UPDATE_SKIP_BUILD=1 ./scripts/update.sh   # -> RC=0 (restore)
#   gitlink e HEAD submodule di nuovo 6b747da = base; tree pulito.
```

```bash
# 5. Stato host finale (verificato prima e dopo i retest)
git ls-tree HEAD upstream/pico-thor-qwen4    # -> 6b747da... == HEAD submodule
docker images | grep efestoai-thor-qwen4
#   -> runtime 51d5b70672bb, runtime-prev 51d5b70672bb, nessun candidate
docker ps --format '{{.Names}} {{.Status}}'  # -> pico-qwen4 Up 3 hours (healthy)
curl -s http://127.0.0.1:8000/health
#   -> {"status":"ok","version":"0.12.0-cpp","model":"qwen4",...}
```

```bash
# 6. Evidenze committed (commit 14b19f3)
ls benchmarks/results/t05-evidence/
#   -> 00-precheck, 01-dry-run, 02-happy-v011, 03-idempotenza-rerun,
#      04-build-fail-rollback, 05-tests-fail-rollback, 06-final-v012 +
#      5 dir run-update-*/ con update.log, gate.log e kernel-tests.log.
grep -c '\[PASS\]' benchmarks/results/t05-evidence/**/kernel-tests.log
#   -> 79 in ogni file (5 occorrenze); 8 righe "summary: PASS=79 FAIL=0"
#      nei log evidenzia/run; RC=0/RC=1 nei log coerenti con la tabella del
#      report; trailer Co-Authored-By presente in 30be37d e ce6b9f0.
```

```bash
# 7. Suite protocollo
make test-github-workflow                     # -> PASS=96 FAIL=0
```

## Divergenze rispetto al report implementatore

Nessuna sostanziale. Note del verificatore:

- I retest del percorso felice usano `UPDATE_COMMIT=0` (default: il comando
  di bump è solo stampato) per non aggiungere commit demo al branch;
  l'idempotenza è comunque verificata (rerun RC=0, checkout no-op, gate
  rieseguito, re-promotion). I bump committed `30be37d`/`ce6b9f0` restano
  gli artefatti dei demo dell'implementatore (R-T05-6, effetto netto nullo).
- I dir `benchmarks/results/update-<TS>/` generati dai retest del
  verificatore sono stati rimossi dopo l'esecuzione (rigenerabili; le
  evidenze incluse in un commit restano intatte) per lasciare il tree pulito.
- Il demo 1 committed (dry-run) mostra `candidate: docker build` perché
  eseguito senza `UPDATE_SKIP_BUILD=1`: coerente col default documentato;
  la riproducizione del verificatore è identica.

## Rischi

Condivisi i rischi R-T05-1..6 del report implementatore (candidata ==
immagine precedente nei demo — build reale demandata a T06/repo principale;
`runtime-prev` è stato host; gate di default engine-only; fetch di rete;
finestra tag legacy `pico-qwen4-jetson-thor:runtime`; bump gitlink = artefatti
demo). Osservazione aggiuntiva del verificatore: lo stato `.update-state`
sovrascrive a ogni run (un solo stato conservato) — adeguato a un update
per-run, da tenere presente se mai servisse lo storico completo (i dir
`update-<TS>/` coprono già i log per run).

## Blocker

Nessuno.

## Esito

**PASS** — criteri (a), (b), (c) soddisfatti; tutti i retest indipendenti
(dry-run, due cicli di rollback, percorso felice, idempotenza, stato host,
evidenze incluse in un commit, `make test-github-workflow` PASS=96/FAIL=0) con esiti
coincidenti con i claim del report implementatore.