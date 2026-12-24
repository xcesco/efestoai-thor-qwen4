# Baseline — Consolidamento EfestoAI Thor Qwen4 (Epic #1)

Acquisita il **2026-12-23** dall'agente orchestratore, **senza interrompere il
servizio attivo** (requisito Epic, istruzione 1). Tutti i valori derivano da
output reali dei comandi indicati in fondo.

## Repository

| Voce | Valore |
|---|---|
| Branch | `main` |
| SHA HEAD | `4067cd5369aeac17988edff5adb639eb55f5ad69` |
| Remote | `origin` (github.com, repo del progetto) |
| Submodule `upstream/pico-thor-qwen4` | `6b747da37d307580f82c409b106fa0ce4ee23f9a` — **v0.12.0** |
| Untracked (fuori epic) | `t3`, `t3.cpp` (esperimento floating-point locale, non incluso in un commit) |
| Worktree attivi | solo `/home/odino/git/pico-qwen4` (main); worktree `experiment/df2-drafters` in `/home/odino/git/pico-qwen4-exp` |

## Immagini e digest

| Tag | Image ID / digest |
|---|---|
| `pico-qwen4-jetson-thor:runtime` | `sha256:51d5b70672bb13486b59469078b3edfd59d057fa82fd2051ec2cd14234febec8` |
| `xcesco/efestoai-thor:qwen4-v1.0.0` | stesso digest `sha256:51d5b70672bb…` (RepoDigests su Docker Hub) |
| Rollback locali | `runtime-cuda135-v12` (stesso ID), `runtime-cuda135-v11` (`93057cac067e`), `runtime-cuda135` (`d88477b065d1`) |

La release corrente **1.0.0** (= image `qwen4-v1.0.0`) corrisponde al runtime
v0.12.0: la sostituzione richiederà tag `1.0.0` nuovo **senza** 1.0.1 (vincolo
Epic).

## Servizio attivo (a baseline, intoccato)

| Voce | Valore |
|---|---|
| Container | `pico-qwen4` — profile Compose `pico-production`, project `pico-qwen4` |
| Restart policy | `unless-stopped` |
| Porta | `0.0.0.0:8000->8000/tcp` (+ `8030/tcp` esposta) |
| Stato | Up ~2 h, **healthy** |
| `/health` | `{"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}` |
| `/v1/models` | risponde `invalid_api_key` senza Bearer → chiave attiva (attesa) |
| Alias | `PICO_ALIAS=qwen4` (da preservare) |

## Configurazione (.env locale, mai incluso in un commit)

- `PICO_PORT=8000`, `PICO_ALIAS=qwen4`
- Preset production: `PICO_MAX_SLOTS=8`, `PICO_MAX_CONTEXT=262144`,
  `PICO_DENSE_DTYPE=fp8`, `PICO_KV_DTYPE=fp8`, `PICO_KV_RAM_CACHE_GB=0`
- `PICO_API_KEY` presente (redatta); bind `0.0.0.0` autorizzato 2026-12-20.
- `docker-compose.yml`: tre profili mutuamente esclusi
  (standard / uncensored / production); production fissato a 8 slot × 262144,
  fp8 dense/KV, LoRA `Qwen4-35B-A3B-Uncensored-LoRA`, DFlash2-Agent.

## Modelli (`models/`, non inclusi in un commit)

- `Qwen4-35B-A3B-NVFP4` — 11 shard, 44 G
- `Qwen4-35B-A3B-DFlash2-Agent` — 1 shard, 754 M (drafter production)
- `Qwen4-35B-A3B-DFlash2-v1`, `Qwen4-35B-A3B-Dflash2` — 754 M ciascuno
- `Qwen4-35B-A3B-Uncensored-LoRA` — presente (profile production/uncensored)
- `MANIFEST.json` presente.

## GPU mutex / servizi estranei

- vLLM `qwen4`: **exited** (rollback conservato, restart=no); Pico `pico-qwen4`: **running**.
- Watcher `pico-mutex`: **missing** (mutex installato ad-hoc via
  `make up`, non come watcher persistente) — rilevante per T06.
- Estranei da non toccare: `portainer`, due `buildx_buildkit_*`, `neon-*`.

## Piattaforma (make doctor)

- Jetson AGX Thor Developer Kit, L4T R39 (2.2), driver NVIDIA **595.113**,
  toolchain CUDA **13.2**, g++ 13.3, Docker **29.1.3**, Compose **2.40.3**,
  nvidia-ctk 1.19.1. RAM 122 Gi (69 disponibili), disco 936 G (182 G liberi).
- Esito doctor: 5 ok, 0 warning, **1 fail** — `port 8000 is busy`: è il
  servizio stesso del progetto che occupa la porta (atteso a servizio attivo);
  non è una regressione.

## Benchmark storici (per confronto T09)

- 74 directory in `benchmarks/results/`; più recente
  `vision-test-20261223-143833`.
- Campagna di riferimento production: **7U** (`benchmarks/results/7u-20261221/u-fp8-8slot/`,
  322.0 tok/s aggregato @8 sessioni, 234.7 tok/s single-session code-edit,
  cfr. `docs/config-production-20261221.md`).
- Storico 64 K da non confondere con 256 K (vincolo Epic, T09).

## Stato GitHub Agentic Workflow

- Epic **#1**: `ai:ready`, 12 subtask checklist (#2–#13).
- Subtask #2–#13: tutte `ai:planned`; nessun lock in `.ghw/locks/`.
- Motore `scripts/github-workflow/ghw.sh` + test `make test-github-workflow`
  (19 casi, 96 asserzioni — ultimo commit `26e431b`).

## Comandi di riproduzione della baseline

```bash
git rev-parse HEAD && git submodule status
docker inspect pico-qwen4 --format '...'
docker image inspect 51d5b70672bb --format 'ID={{.Id}} RepoDigests={{.RepoDigests}}'
curl -s http://127.0.0.1:8000/health
./scripts/doctor.sh
./scripts/gpu-mutex.sh status
./scripts/github-workflow/ghw.sh status && ./scripts/github-workflow/ghw.sh subtasks 1
```