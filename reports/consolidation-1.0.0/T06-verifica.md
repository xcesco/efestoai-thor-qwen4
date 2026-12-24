# T06 — Verifica indipendente (Epic #1, issue #7)

Verificatore: agente diverso dall'implementatore (protocollo Epic:
completamento e verifica distinti). Data: 2026-12-23. Worktree
`/home/odino/git/wt-consolidation/t06`, branch `consolidation/t06`,
HEAD verificato `9e9f845` (atteso), base `49f87f8`. Nessun container
fermato/riavviato durante la verifica (sola lettura su host).

## 1. SHA e diff (controcriteri)

`git -C ... log --oneline main..HEAD` → 8 commit, da `df6be21` a `9e9f845`,
coerenti con la tabella SHA del report T06.md:

| SHA | Oggetto |
|---|---|
| `df6be21` | `scripts/gpu-mutex.sh`: ritiro fallback legacy `pico-qwen4` (+ nota `docker-compose.mutex.yml`) |
| `6a91d8c` | fallback porta 8030 → 8000 in 13 script (calib-*, doctor, longctx, phase7bc, test-uncensored) |
| `b4295cd` | `Makefile`: guard `make up` senza fallback legacy + target `migrate` |
| `23745de` | `docker-compose.yml`: `start_period` 120 s → 480 s + nota migrazione |
| `b9d410c` | `scripts/migrate-container.sh` (276 righe, nuovo) |
| `4992721` | restore-side health check vLLM-style HTTP-200 (`LEGACY_HTTP200_RESTORE=1`) |
| `218193c` | evidenze (kernel-tests.log 80 righe, 2 run migrazione, run trap) |
| `9e9f845` | report `reports/consolidation-1.0.0/T06.md` |

- **Controcriterio kernel/quantizzazione**: `git diff 49f87f8..HEAD --stat`
  tocca solo `scripts/`, `Makefile`, `docker-compose.yml`,
  `docker-compose.mutex.yml`, `benchmarks/results/`, `reports/`. Nessun file
  kernel Pico, nessuna modifica a quantizzazione/versione 1.0.0. OK.
- **Trailer**: `Co-Authored-By: Claude Code <noreply@anthropic.com>` presente
  in tutti e 8 i commit (`git show --format='%(trailers)'`). OK.
- **Nota merge**: `main` è avanzato di 2 commit (`9e93242`, `7c56923` —
  skill/CLAUDE.md) dopo la base `49f87f8`; quindi `git diff main..HEAD`
  mostra anche l'inverso di quelle modifiche (CLAUDE.md, SKILL.md). Non sono
  modifiche T06: i commit T06 non toccano quei file. Da gestire in merge
  (attesa banale).

## 2. Script `scripts/migrate-container.sh`

Lettura integrale (304 righe) nel worktree. Presidi verificati:

- **Preflight** (step 0): docker presente, immagine `efestoai-thor-qwen4:runtime`
  esistente, `.env` e `models/` nel `RUN_REPO`, compose file presente,
  container legacy presente, guard "new container already present" (no
  double-create), `docker compose config` risolve `container_name:
  efestoai-thor-qwen4`. OK.
- **Esclusione GPU** (step 1): `gpu-mutex.sh ensure-pico-exclusive` prima di
  ogni stop; il vLLM `qwen4` viene fermato solo qui (arresto pianificato). OK.
- **Downtime clock** (step 2): `T0` allo stop legacy, `T1` al /health
  verificato; unico stop pianificato documentato. OK.
- **Watchdog** (step 4/5): poll ogni 10 s, heartbeat ogni 60 s, early-exit
  detection (exited/dead), `HEALTH_TIMEOUT` default 900 s, body match
  `ok/0.12.0-cpp/qwen4`. OK.
- **Trap/restore**: `trap on_term INT TERM` + `fail()` su ogni path dopo lo
  stop; `restore_legacy` ferma il container nuovo (guard clash :8000), avvia
  il legacy, attende salute (`RESTORE_TIMEOUT` 300 s); con
  `LEGACY_HTTP200_RESTORE=1` degrada a HTTP-200 (vLLM body vuoto). Idempotente
  via flag `RESTORED`. OK.
- **Evidenze**: `migrate.log` persistente, `post-migration.txt`,
  `health.json`, `summary.txt` con downtime misurato. OK.
- **Override env documentati** nell'header: `RUN_REPO`, `COMPOSE_FILE`,
  `HEALTH_PORT`, `HEALTH_TIMEOUT`, `RESTORE_TIMEOUT`, `LEGACY_HTTP200_RESTORE`,
  `EXPECT_*`, `OUT_DIR`, `DRY_RUN` (più `LEGACY_CONTAINER`/`NEW_CONTAINER`/
  `NEW_PROJECT`/`PICO_IMAGE` come default documentati nel codice). OK.
- `set -uo pipefail`, `bash -n` OK; `sh -n scripts/gpu-mutex.sh` OK;
  `bash -n` OK su tutti i 13 script del commit porta 8030→8000;
  `make -n migrate` risolve a `./scripts/migrate-container.sh`;
  `docker compose config -q` OK.

**Dry-run rieseguito** (comando esatto del task):

```
cd /home/odino/git/wt-consolidation/t06 && DRY_RUN=1 LEGACY_CONTAINER=qwen4 \
  LEGACY_PROJECT=pico-qwen4 LEGACY_HTTP200_RESTORE=1 OUT_DIR=/tmp/verifica-t06-dry \
  ./scripts/migrate-container.sh
```

Esito: exit 0; log con `=== T06 migration start ===`, run_repo/compose/porta/
timeout corretti, pre-state `docker ps` (singolo motore `efestoai-thor-qwen4`
su :8000), e riga plan
`DRY-RUN: plan = ensure-pico-exclusive -> stop qwen4 -> compose up -d ... -> verify /health (ok/0.12.0-cpp/qwen4) -> compose down pico-qwen4`.
Nessun effetto su host. OK.

*Anomalia minore*: in `DRY_RUN=1` lo script esce **prima** del blocco preflight
(riga 218 vs 223): il dry-run registra nei log plan e pre-state ma non esegue i check di
preflight (immagine/.env/compose). Il report T06.md dice "DRY_RUN=1 per il
preflight senza effetti" — formula imprecisa; i check di preflight restano
verificabili solo in run reale (dove sono effettivamente eseguiti, vedi
evidenze 18:37/18:55 con `preflight: OK`). Non bloccante.

## 3. Evidenze su disco (worktree, commit `218193c`)

| Evidenza | Osservazione indipendente | Esito |
|---|---|---|
| `engine-test-20261223-183557/kernel-tests.log` | 80 righe: 79 righe PASS + 1 header (`Running sm_110a PTX kernel self-tests...`); zero FAIL | OK (il report dice "tutti PASS": vale per le righe di test; l'header non è un test) |
| `migrate-20261223-183748/summary.txt` | `downtime_seconds: 14`, window 17:37:49→17:38:03Z, health `ok/0.12.0-cpp/qwen4`, image `sha256:d87d8b4b...` — coincide con report | OK |
| `migrate-20261223-1855/summary.txt` | `downtime_seconds: 22`, window 18:55:12→18:55:34Z, stessa health/image — coincide con report | OK |
| `migrate-trap-20261223-1857/migrate.log` | guard "container già presente" → `FAIL` → AUTO-RESTORE: stop nuovo, start `qwen4`, `'qwen4': running + HTTP 200 on /health after 190s (vLLM-style restore)`, `AUTO-RESTORE: OK`; exit 1 atteso via `fail()` | OK |

I summary coincidono con le affermazioni del report T06.md (downtime 14 s /
22 s, health, finestra trap 190 s < 300 s). La ri-portata finale (~18:59)
è documentata come "(stato host)" e risulta verificata indipendentemente sotto.

## 4. Stato host (read-only, 19:01–19:02 UTC)

- `docker ps -a`: `efestoai-thor-qwen4` su image `efestoai-thor-qwen4:runtime`,
  **Up (healthy)**, `0.0.0.0:8000->8000/tcp`. `qwen4` (vLLM
  `xcesco/vllm-qwen4-thor:2026.12`) **Exited (0)** = rollback preservato.
  `pico-qwen4` (scaffolding) **assente**. Nessun doppio motore su :8000
  (l'unico publisher :8000 è il container Pico). OK.
- `docker inspect`: `StartedAt=2026-12-23T18:59:41Z`, `RestartCount=0`,
  `health=healthy` — coerente con la ri-portata finale dichiarata dal report
  (`docker start`, warm). `qwen4` senza healthcheck (normale per vLLM). OK.
- `curl -fsS http://127.0.0.1:8000/health` →
  `{"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}`. OK.
- Completion opzionale (1 token, API key da `/home/odino/git/pico-qwen4/.env`):
  `POST /v1/chat/completions` → HTTP 200, `completion_tokens: 1`,
  `prompt_ms 47.39` (engine warm). OK.

## 5. Report `reports/consolidation-1.0.0/T06.md`

- Esiste nel worktree (commit `9e9f845`, 162 righe), in **italiano**.
- Copre i 3 criteri con caselle spuntate e motivate; tabella SHA completa
  (verificata contro `git log`); evidenze per run con esito; sezione Rischi
  (cold load vs timeout, restore vLLM lento, rollback debole del legacy Pico,
  scaffolding senza GPU) e Blocker (nessuno, con nota sulla morte
  dell'implementatore).
- **Trasparenza divisione del lavoro tra implementatore e orchestratore**: dichiarata in sezione
  dedicata (commit 1–5 + migrazione 17:37 dell'agente `impl-t06`, morto a metà
  trap-simulation; orchestratore con commit 6–8, re-migrazione 18:55, trap
  18:57, ri-portata finale). OK.

## Esiti per criterio

| Criterio (issue #7) | Esito |
|---|---|
| (a) Esclusione GPU e ripristino verificati; nessun arresto non pianificato | **PASS** — esclusione via `ensure-pico-exclusive` (passo 1 script + log 18:55); ripristino provato dalla simulazione trap (AUTO-RESTORE OK 190 s); arresti tutti pianificati (tabella report + `RestartCount=0` + start time coerenti) |
| (b) Test e comandi riproducibili documentati | **PASS** — `make migrate` / script con env override documentati; dry-run rieseguito OK; syntax check e `make -n`/`compose config` OK; evidenze incluse in un commit e ricontrollate |
| (c) Report con SHA, esito, evidenze, rischi e blocker | **PASS** — report presente, italiano, completo, con trasparenza sulla divisione del lavoro |

**Complessivo: PASS.**

## Anomalie (tutte non bloccanti)

1. `DRY_RUN=1` esce prima dei check di preflight (pianifica e registra nei log, ma non
   verifica immagine/.env/compose); il report dice "DRY_RUN per il preflight"
   — imprecisione redazionale.
2. `kernel-tests.log`: "80 righe, tutti PASS" = 79 PASS + 1 header; nessun
   FAIL. Sostanzialmente corretto.
3. `git diff main..HEAD` include l'inverso dei 2 commit avanzati su main
   dopo la base (CLAUDE.md/SKILL.md): da gestire in merge, non è modifica T06.
4. Il dry-run con `LEGACY_CONTAINER=qwen4` stampa nel plan "stop qwen4": è
   l'override al rollback vLLM che funziona come progettato (commit
   `4992721`), non un errore.