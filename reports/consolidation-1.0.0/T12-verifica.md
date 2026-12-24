# T12 — Verifica indipendente (issue #13, Epic #1)

Verificatore: agente differente da quello implementatore (nessuna
implementazione in questo branch da parte del verificatore). Data:
2026-12-23. Worktree `/home/odino/git/wt-consolidation/t12`, branch
`consolidation/t12`, base `main` = `0f233ef`, HEAD verificato
`294ddd723907c332a2cb9008021cbb26aac94e10` (3 commit: `2b0d0cf`,
`a31fe82`, `294ddd7` — coerenti con `git log 0f233ef..HEAD`).
Servizio in esecuzione `efestoai-thor-qwen4` non toccato dalla verifica.

## Criteri di accettazione — esito

| # | Criterio (issue #13) | Esito |
|---|---|---|
| 1 | Nessuna 1.0.1; servizio operativo; report finale e digest verificati; in caso di blocco mantenere release precedente | **PASS** |
| 2 | Test e comandi riproducibili documentati | **PASS** |
| 3 | Report `reports/consolidation-1.0.0/T12.md` con SHA, esito, evidenze, rischi, blocker (+ `FINAL-REPORT.md` e publish plan coerenti) | **PASS** |

Dettaglio criterio 1: `Dockerfile` `ARG IMAGE_VERSION=1.0.0` (default), label
OCI della candidata `version=1.0.0`; nessun `1.0.1` nei report né nel build.
Servizio `/health` = `{"status":"ok","version":"0.12.0-cpp","model":"qwen4",…,"api_key":true}`,
`pico_qwen4_max_slots 8`, `pico_qwen4_max_context_tokens 262144` (production
8×262144 confermata). Digest release precedente riverificati su Hub con
`docker manifest inspect xcesco/efestoai-thor:qwen4-v1.0.0` (arm64
`32eb41bc…`, attestation `e562f4b2…` — identici a T12.md). `runtime-prev`
= `51d5b70672bb…` intatta con i 4 tag storici; vLLM `qwen4` exited (0),
restart `no`; procedura restore `scripts/migrate-container.sh`
(`restore_legacy`, `RESTORE_TIMEOUT`, `LEGACY_HTTP200_RESTORE`) presente e
documentata. Pubblicazione in sospeso = blocco di processo, non tecnico;
release precedente mantenuta per costruzione.

Dettaglio criterio 2: tutte le suite riesseguite in autonomia dal
verificatore (tabella sotto); i comandi del publish plan sono realmente
eseguibili (`make -n` su `build`, `test-ci`, `verify-pins`, `vllm-restore`,
`up PROFILE=production`: tutti OK; `docker tag`/`push` citano il tag
`efestoai-thor-qwen4:runtime` che punta davvero a `edfc1d67…`).

Dettaglio criterio 3: `T12.md` presente con SHA, esito per criterio,
evidenze (percorsi verificati), rischi R-T12-1…5, blocker; `FINAL-REPORT.md`
coerente (stato prima/dopo, SHA/digest conservati, rischi); publish plan con
razionale della scelta immagine (tabella 4 candidate), digest atteso
`sha256:edfc1d670a40a99fae7afa3465787c3b76fba2d8677dc834ca18c03f86c9e811`
**coincidente con l'immagine reale** (`docker image inspect`), rollback plan
dedicato e «SHA/digest precedente conservato» esplicitato.

## Suite riesseguite dal verificatore (output reale)

Log consolidato: `/tmp/verifica-t12-rerun.log`.

| Check | Comando | Atteso | Ottenuto |
|---|---|---|---|
| CI statica | `make test-ci` | 7 PASS / 0 FAIL | **PASS=7 FAIL=0** |
| Workflow GitHub | `make test-github-workflow` | 96 PASS | **PASS=96 FAIL=0** |
| Pin build | `bash scripts/verify-pins.sh` | 9 PASS + 1 WARN | **PASS=9 FAIL=0 SKIP=0 WARN=1** (WARN = tag registry `python:3.12-slim` driftato, by-design R-T11-5; digest fissato nel `FROM` comanda) |
| Sicurezza | `scripts/test-security.sh` | 43 PASS | **43 pass / 0 fail / 1 warn** (run senza `.env` con chiave esportata, come T12; run con `.env` presente = 42/0/1 per il ramo mutuamente esclusivo «safe defaults» vs «explicit LAN config» — confermato invariato) |
| Engine self-test | `scripts/test-engine.sh --docker` | 79 PASS sull'immagine candidata | **PASS=79 FAIL=0** (immagine `:runtime` = `edfc1d67…`; oltre alle evidenze incluse in un commit `test-engine-docker-newimage.log`, rerun autonomo del verificatore) |
| Gauge servizio | `curl /health` + `/metrics` | ok, 8×262144 | ok (vedi criterio 1) |

## Ispezioni stato release (verificatore)

- Candidata `edfc1d67…`: label OCI
  `org.opencontainers.image.version=1.0.0`,
  `org.opencontainers.image.revision=2b0d0cf03fa84b2066d13ccd13226a7fcd21b716`,
  `io.efestoai.pico.upstream-ref=v0.12.0`,
  `io.efestoai.pico.upstream-revision=6b747da37d307580f82c409b106fa0ce4ee23f9a`,
  `org.opencontainers.image.source=https://github.com/xcesco/efestoai-thor-qwen4`
  — tutte come dichiarato. Tag `:runtime` = candidata.
- `runtime-prev` = `51d5b70672bb…` con tag
  `["efestoai-thor-qwen4:runtime-prev","pico-qwen4-jetson-thor:runtime","pico-qwen4-jetson-thor:runtime-cuda135-v12","xcesco/efestoai-thor:qwen4-v1.0.0"]` — intatta.
- Container in esecuzione `efestoai-thor-qwen4`: image `d87d8b4b39ba…`, running +
  healthy, restart `unless-stopped`, StartedAt `2026-12-23T19:40:51Z`
  (invariato durante T12 e verifica).
- Container vLLM `qwen4`: `xcesco/vllm-qwen4-thor:2026.12`, exited,
  ExitCode 0, restart `no` — preservato.
- Hub: `xcesco/efestoai-thor:qwen4-v1.0.0` manifest coerente;
  `xcesco/efestoai-thor-qwen4:1.0.0` = `no such manifest` (404 atteso).
- Git: nessun tag locale/remoto, nessuna release GitHub, `origin/main`
  dietro (come da T12.md).

## Controlli trasversali

- **Diff T12 = sole aggiunte**: `git diff --diff-filter=MDR 0f233ef..HEAD`
  vuoto; 101 file nuovi (evidenze + report). Kernel Pico, upstream,
  baseline e report T01–T11 intatti.
- **Merge preview**: `git merge-tree --write-tree main consolidation/t12`
  exit 0, albero `5fc5511f…`; `main` è ancestor del branch → publish plan
  (b) `git merge --ff-only` realistico, 0 conflitti attesi.
- **Segreti**: `.env` non tracked; la chiave `PICO_API_KEY` (len 37) **non**
  è su main ma compare grezza in 3 file evidenze inclusi in un commit da T12 (vedi
  anomalie A1). Nessun altro segreto individuato.
- **Lingue**: 0 hanzi nei 3 file T12; report in italiano; README non
  toccato dal diff (inglese preservato).
- **Nessuna 1.0.1**: confermata (criterio 1).

## Anomalie (non bloccanti)

- **A1 — chiave grezza in 3 file evidenze inclusi in un commit**:
  `benchmarks/results/t07-security-20261223-213403/compose-config.txt`,
  `.../t07-security-20261223-213403/summary.log` (riga 60),
  `.../t12-20261223-213339/test-security.log` (riga 60) contengono la chiave
  `PICO_API_KEY` in chiaro: la riga «compose config (this checkout)» di
  `scripts/test-security.sh` stampa il valore non mascherato (il restante
  harness maschera correttamente: `vllm_icp...(len 37)`). Su main la chiave
  non era mai stata committata. Rimedio suggerito (follow-up piccolo):
  mascherare le 3 righe (la chiave resterebbe comunque in history nel commit
  `2b0d0cf`); in alternativa accettare, essendo chiave locale a bassa
  sensibilità già presente nel `.env`.
- **A2 — wording «layer engine contenuto-cached» nel publish plan**:
  `build.log` mostra che nella build T12 lo step COPY upstream e la
  compilazione engine sono stati **eseguiti** (non CACHED; sole 4 voci
  CACHED nei layer base). La conclusione resta valida — stessi sorgenti
  (gitlink `6b747da` = v0.12.0 verificato a inizio build.log) e stesso esito
  (PASS=79) — ma il razionale «cached» è impreciso: il layer è stato
  ricompilato da sorgenti identici, non ripreso da cache.
- **A3 — placeholder SHA in T12.md**: la tabella SHA riporta «Commit 3» e
  «HEAD finale» come «vedi `git log`». Risolto da questa verifica:
  `a31fe82` / `294ddd7`.
- **A4 — evidenze non tracciate dal rerun del verificatore**: le suite
  riesseguite hanno scritto directory untracked in `benchmarks/results/`
  (`engine-test-20261223-2144*/`, `t07-security-20261223-2144*/`,
  `engine-test-20261223-214539/`, `t07-security-20261223-214533/`); il log
  sintetico è `/tmp/verifica-t12-rerun.log`. Non incluse in un commit (il commit di
  verifica contiene solo questo report).
- **Nota minore**: l'`/health` vivo ora include il campo `pp_stage`
  (assente in `health.json` delle evidenze T12) — drift innocuo dello
  schema, non regressione.

## Verdetto

**PASS** — criteri 1–3 soddisfatti, suite tutte rieseguite con esito
identico alle evidenze incluse in un commit, digest/publish plan coerenti con lo
stato reale, merge preview pulita. Anomalie A1–A4 documentate, nessuna
bloccante; A1 (mascheratura) è l'unico rimedio consigliato prima o dopo la
pubblicazione. Blocker unico (processo): pubblicazione subordinata ad
autorizzazione utente, come da T12.md e publish plan.

## Comandi di sintesi (verificatore)

```bash
cd /home/odino/git/wt-consolidation/t12
git log --oneline 0f233ef..HEAD
git diff --diff-filter=MDR --name-only 0f233ef..HEAD   # atteso: vuoto
make test-ci && make test-github-workflow
bash scripts/verify-pins.sh
export PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' .env | head -1)"
mv .env .env.bak && ./scripts/test-security.sh; mv .env.bak .env   # 43/0/1
./scripts/test-engine.sh --docker                                  # 79/0
docker image inspect efestoai-thor-qwen4:runtime --format '{{.Id}}'
docker image inspect efestoai-thor-qwen4:runtime-prev --format '{{.Id}} {{json .RepoTags}}'
docker inspect efestoai-thor-qwen4 --format '{{.State.Status}} {{.State.Health.Status}}'
docker inspect qwen4 --format '{{.State.Status}} {{.State.ExitCode}}'
docker manifest inspect xcesco/efestoai-thor:qwen4-v1.0.0
docker manifest inspect xcesco/efestoai-thor-qwen4:1.0.0  # atteso: no such manifest
git merge-tree --write-tree main consolidation/t12
make -n build && make -n vllm-restore && make -n up PROFILE=production
```