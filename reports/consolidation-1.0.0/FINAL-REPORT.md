# Final report — Epic #1 «Consolidamento EfestoAI Thor Qwen4 — sostituzione release 1.0.0»

Repo: `xcesco/efestoai-thor-qwen4` (GitHub) — Hub: `xcesco/efestoai-thor-qwen4`
(pubblicazione in sospeso) — piattaforma: Jetson AGX Thor "Odino", L4T R39,
CUDA 13.2, Docker 29.1.3. Compilato il 2026-12-23 a chiusura di T12
(issue #13, ultimo task dell'epic); dettaglio per task nei report
`T01.md`…`T12.md` (+ `*-verifica.md`) della stessa directory, baseline in
`baseline.md`.

## Sintesi

L'epic ha trasformato il progetto da `pico-qwen4` (naming storico, servizio
vLLM `qwen4` in rollback, configurazione sparse) a **`efestoai-thor-qwen4`**:
repo, container, compose e immagine uniformati, configurazione production
validata di default (8 slot × 262144, fp8 dense/KV, LoRA uncensored,
DFlash2-Agent, vision), migrazione del servizio senza doppio motore,
sicurezza API, modelli pinnati, harness di test affidabile, aggiornamento
upstream transazionale, validazione 256K/multimodalità/agentica, benchmark
di riferimento, documentazione allineata, build riproducibile con CI. La
**release di progetto è 1.0.0** (motore upstream v0.12.0, citato separatamente
in ogni documento); **nessuna 1.0.1** è stata introdotta.

## Cosa è stato consolidato (T01–T12)

| Task | Esito | Contenuto (dal report correspondente) |
|---|---|---|
| T01 (#2) | PASS + verificato | Uniformazione naming: repo/container/compose/immagine `efestoai-thor-qwen4`, immagine locale `efestoai-thor-qwen4:runtime`, tag release `1.0.0`; preservati env `PICO_*`, servizi compose, binario `pico-qwen4`, watcher `pico-mutex`, alias `qwen4`, porta 8000, docs/benchmarks/changelog storici |
| T02 (#3) | PASS + verificato | Configurazione production di default: profilo `production` predefinito in Makefile/compose, porta 8000, 8 slot, 262144 ctx, fp8 dense/KV, LoRA `Qwen4-35B-A3B-Uncensored-LoRA`, DFlash2-Agent, PLE cache; `docker compose config` coerente sui 3 profili |
| T03 (#4) | PASS + verificato | `download-models.sh`: base NVFP4 + LoRA + drafter, pin revisioni + sha256, download idempotente, manifest verificato, reinstallabile da cache vuota |
| T04 (#5) | PASS + verificato | Affidabilità harness: propagazione exit code via `tee`/`tail`, `BENCH_FULL=0` = modalità veloce, `PARITY_EXIT`/`PREFIX_EXIT` dedicati, `docker run` nonzero rilevato anche senza marker FAIL |
| T05 (#6) | PASS + verificato | `update.sh` transazionale: fetch/checkout verificati, build candidata, gate regressione (engine 79 PASS), promozione solo dopo PASS, immagine/commit/configurazione precedente preservati per rollback |
| T06 (#7) | PASS + verificato | `gpu-mutex.sh` (esclusive pico/qwen4) + migrazione container `pico-qwen4` → `efestoai-thor-qwen4` su `:8000` senza doppio motore: script distaccato con watchdog e trap, auto-restore (`LEGACY_HTTP200_RESTORE`), restart `unless-stopped`; vLLM `qwen4` fermo come rollback |
| T07 (#8) | PASS + verificato | Sicurezza API: bind esplicito (`PICO_BIND=0.0.0.0` + `PICO_API_KEY` solo nel `.env` locale), matrice auth 43 PASS (Bearer/x-api-key/no-key/wrong-key su `/v1/models`, `/v1/chat/completions`, `/v1/messages`, admin), chiave assente dai log, compatibilità Claude Code verificata |
| T08 (#9) | PASS + verificato | Validazione 256K reale (workload 260786 token, needle HIT), configurazioni 1/2/4 slot (cycle distaccato) + 8 slot production, memoria/swap, prefix cache, multimodalità (vision qa + longctx); capacità configurata vs demonstrata distinte |
| T09 (#10) | PASS + verificato | Campagna benchmark 8 dimensioni su 7U storico (`t09-20261223-200206`): bench 21 misurazioni/0 failure, agentic 4/4, needle-260k 2/2, vision ok, toolquality ok, claudecode ok; qualità 4/6 workload ok — C++/JSON `finish=length` a budget manifest con thinking-on, diagnosed da `probe-budget` (raggiungibili con thinking-off o budget ×4); nessun peggioramento materiale non approvato |
| T10 (#11) | PASS + verificato | Documentazione e UI: README inglese allineato alla configurazione effettiva (claim verificati con probe), `.env.example` corretto, CHANGELOG, dashboard |
| T11 (#12) | PASS + verificato | Build riproducibile + CI: pin digest base image, `ARG PICO_REF` consumato, label OCI, `scripts/verify-pins.sh`, `scripts/test-ci.sh` (`make test-ci`: verify-pins + `bash -n` + shellcheck error-level + compose config ×3 + ghw 96 PASS), `patches/jetson-thor/` tracked |
| T12 (#13) | PASS (pubblicazione in sospeso) | Validazione finale: regressione completa su Odino (test-ci 7/7, ghw 96, verify-pins 9+1 WARN, security 43/0/1, engine 79/0 ×2 immagini), smoke live (quality/budget/claudecode), gauge 8×262144, verifica rollback senza esecuzione, immagine candidata 1.0.0 costruita e verificata, publish plan |

## Stato release: prima / dopo T12

| Voce | PRIMA (baseline + inventario T12) | DOPO (T12, pubblicazione pendente) |
|---|---|---|
| Immagine release Hub | `xcesco/efestoai-thor:qwen4-v1.0.0` = `sha256:51d5b70672bb…` (index; arm64 `32eb41bc…`) | invariata (conservata); nuovo riferimento `xcesco/efestoai-thor-qwen4:1.0.0` da pubblicare |
| Immagine candidato 1.0.0 | — | `efestoai-thor-qwen4:runtime` = `sha256:edfc1d670a40a99fae7afa3465787c3b76fba2d8677dc834ca18c03f86c9e811`, label OCI `version=1.0.0`, `revision=2b0d0cf…`, `upstream-ref=v0.12.0`/`upstream-revision=6b747da…`; engine self-test PASS=79 sull'immagine stessa |
| Container vivo | `efestoai-thor-qwen4` su `d87d8b4b39ba` (build T06), healthy, 0.0.0.0:8000, restart `unless-stopped` | invariato (nessun restart durante T12); converge a `:runtime` (= candidata) al prossimo recreate |
| Rollback locale | `efestoai-thor-qwen4:runtime-prev` = `51d5b70672bb…` | intatto |
| Rollback vLLM | container `qwen4` (`xcesco/vllm-qwen4-thor:2026.12`) exited (0), restart `no` | intatto |
| Tag git / GitHub release | nessuno; `origin/main` = `4067cd5` (dietro il main locale `0f233ef`) | invariati (push = autorizzazione utente; piano in `T12-publish-plan.md`) |
| Versione | progetto 1.0.0 / engine v0.12.0 | invariata — **nessuna 1.0.1** |

## SHA/digest conservati (vincolo epic)

- Release precedente: image ID/digest `sha256:51d5b70672bb13486b59469078b3edfd59d057fa82fd2051ec2cd14234febec8`,
  tag `xcesco/efestoai-thor:qwen4-v1.0.0` su Hub, copia locale
  `efestoai-thor-qwen4:runtime-prev` (+ `pico-qwen4-jetson-thor:runtime`,
  `:runtime-cuda135-v12`). Digest Hub riverificati a T12 con
  `docker manifest inspect` (evidenza `rollback-check.txt`).
- SHA della release precedente nel repo: `4067cd5` (baseline epic) e
  `6b747da` (gitlink submodule = tag v0.12.0, invariato per tutto l'epic:
  `verify-pins.sh` lo verifica a ogni build).
- SHA del candidate: branch `consolidation/t12`, label OCI revision
  `2b0d0cf` (commit evidenze); main locale `0f233ef`.

## Regressioni e verifiche (T12, tutto su output reali)

`make test-ci` PASS=7/0; `make test-github-workflow` 96 PASS;
`make verify-pins` PASS=9 FAIL=0 WARN=1 (WARN informativo: tag registry
`python:3.12-slim` driftato, digest pinnato nel `FROM` comanda);
`scripts/test-security.sh` 43/0/1 (warn atteso `/v1/unload`);
`scripts/test-engine.sh --docker` PASS=79/0 sia su `931aa9bfa151` sia
sull'immagine candidata `edfc1d67…`; smoke live: quality 4/6 (2 FAIL =
nota budget T09, confermati raggiungibili da `budget` ok=True),
claudecode ok (ttft 0.064 s, 106 tok/s med), gauge `max_slots=8`,
`max_context_tokens=262144`, `api_key:true`. Evidenze:
`benchmarks/results/t12-20261223-213339/`.

## Rischi residui

- **R-T12-1** — tag `:runtime` (candidata `edfc1d67…`) avanzato rispetto al
  container vivo (`d87d8b4b39ba`, immagine assente dall'image store):
  convergenza al prossimo recreate;rollback completo = `runtime-prev`.
- **R-T12-2** — chiave API in argv di PID1 nel container vivo (entrypoint
  pre-T07 dentro `d87d8b4b39ba`): si chiude al recreate (entrypoint T07+
  passa la chiave solo via env). Il container vLLM di rollback ha la chiave
  in argv (design storico vLLM, preservato volutamente).
- **R-T12-3** — pubblicazione in sospeso: Hub unificato 404, `origin/main`
  dietro, nessun tag/release git. Richiede autorizzazione (piano dedicato).
- **R-T12-4** — criteri qualità C++/JSON non raggiungibili a budget manifest
  con thinking-on (nota T09): workarounds documentati e verificati
  (thinking-off, budget eskalato).
- **R-T12-5** — 32 warning shellcheck baseline (gate CI error-level pulito).
- **R-T11-5** — digest pin per tag: il re-tag remoto sposta la risoluzione
  (mitigazione: digest nel `FROM`).

## Limitazioni note

- Chiave in argv del container vivo fino al recreate (R-T12-2).
- Drift tag `:runtime` vs container vivo (R-T12-1).
- Hub repo `xcesco/efestoai-thor-qwen4` 404 fino al push autorizzato.
- `origin/main` fermo alla baseline `4067cd5`: i merge T01–T11 vivono solo
  nel main locale fino al push.
- Il watcher persistente `pico-mutex` non è installato (mutex ad-hoc via
  `make up`, come a baseline): `make mutex-install` esiste se serve.
- Misure live compartite con la sessione Claude Code dell'utente (rumore di
  fondo annotato; loadavg ~3.8).

## Blocker

Nessuno. L'unica operazione pendente è la pubblicazione (git push + tag +
gh release + docker push), subordinata ad autorizzazione utente: comandi
esatti in `T12-publish-plan.md`. In caso di blocco della pubblicazione, la
release precedente (`xcesco/efestoai-thor:qwen4-v1.0.0` / `runtime-prev` /
vLLM `qwen4`) resta la release viva — vincolo epic soddisfatto.

## Comandi di sintesi

```bash
cd /home/odino/git/wt-consolidation/t12
make test-ci && make test-github-workflow && make verify-pins
./scripts/test-security.sh && ./scripts/test-engine.sh --docker
curl -s http://127.0.0.1:8000/health
docker image inspect efestoai-thor-qwen4:runtime --format '{{.Id}}'
docker image inspect efestoai-thor-qwen4:runtime-prev --format '{{.Id}}'
docker manifest inspect xcesco/efestoai-thor:qwen4-v1.0.0
```