# T01 — Baseline congelata e inventario (Epic #21)

Issue: #22 (`[T01] Baseline, pin v0.14.0 e build Qwen-only`, Epic #21) —
repo `xcesco/efestoai-thor-qwen4`. Branch `epic21/t01-pico-v014`, checkout
principale `/home/odino/git/pico-qwen4` (models/ montato `:ro` da lì).
Agente implementatore: claude-main. Data: 2026-12-26.

Scopo del documento: congelare **prima** delle modifiche lo stato operativo
di Odino (servizio live, numeri, pin, asset) e fissare il piano A/B per
T04. Il manifest machine-readable è
`benchmarks/results/20261226-t01-baseline-freeze/AB-MANIFEST.json`.

## 1. Arm A — baseline operativa (EfestoAI 1.0.1 / Pico v0.12.0)

| Voce | Valore |
|---|---|
| Container | `efestoai-thor-qwen4`, up 44 h, restarts=0, healthy, started 2026-12-24T22:54:48Z |
| Immagine | `efestoai-thor-qwen4:1.0.1` = `sha256:438b0a054e876d32422fcf120bbc0affe338c8a039d1d8e180993379b06ee293` |
| Motore | engine 0.12.0-cpp, upstream `tu95/pico-thor` @ v0.12.0 (`6b747da37d307580f82c409b106fa0ce4ee23f9a`) |
| Checkpoint | `models/Qwen4-35B-A3B-NVFP4` (bind-mount `:ro`, revisione pinnata in `models/MANIFEST.json`) |
| Drafter | `models/Qwen4-35B-A3B-DFlash2-Agent` (agentic-fp8, defaultEfestoAI) |
| Abliteration | LoRA rank-2 `models/Qwen4-35B-A3B-Uncensored-LoRA` (132 MiB, via `--lora`) |
| Slot / contesto | 8 slot × 262144; dense fp8, kv fp8; PLE 512 MB |
| Rete | porta 8000, bind 0.0.0.0 (autorizzato 2026-12-20), auth API key ON |
| `/metrics` | max_slots=8, max_context=262144, AL cumulativo 3.601449, uptime 157472 s |
| Rollback storico | container `qwen4` (vLLM `xcesco/vllm-qwen4-thor:2026.12`) FERMO, restart=no, intatto; tag `:runtime` = 1.0.0 (`edfc1d67`) intatto |

Host **Odino** (Jetson AGX Thor T5000): L4T R39 rev 2.2, kernel 6.8.12-1029-tegra,
driver 595.113, 14 core, 122.7 GiB RAM unificata, swap 31 GiB, disco 936G
(225G liberi), HugePages=0.

## 2. Campagna baseline congelata (run `20261226-t01-baseline-freeze`)

Comando: `BENCH_FULL=1 ./scripts/run-benchmark.sh
benchmarks/results/20261226-t01-baseline-freeze
20261226-t01-baseline-freeze` — servizio live 1.0.1, replicate=3, warmup=1,
matrice completa (sequenziale + concurrency 1..8), tegrastats per la potenza.
Eseguita **prima** della build candidata per evitare contesa sui 14 core.
Risultato: **13 workload, 33 misure, 2 skip motivati, 0 failure**, durata
~5 min 49 s (18:34:06Z → 18:39:55Z).

Skip (come da runner, copertura funzionale in `tests/agentic`):
`agentic-multiturn-01`, `tool-calling-single-01`.

### Mediane decode (fase measure, n=3 per workload)

| Workload | decode tok/s (mediana) | wall s (mediana) |
|---|---|---|
| code-edit-python-01 | 246.25 | 0.53 |
| code-programming-cpp-01 | 107.26 | 9.55 |
| json-structured-01 | 102.02 | 2.39 |
| reasoning-puzzle-01 | 101.66 | 0.64 |
| text-prose-it-01 | 61.46 | 8.33 |
| longctx-8k-seed7 | 52.33 | 0.69 |
| longctx-32k-seed7 | 45.29 | 0.79 |
| longctx-128k-seed7 | 41.33 | 0.87 |
| longctx-249k-seed7 | 38.69 | 0.93 |
| longctx-253k-seed7 | 43.49 | 0.83 |
| longctx-256k-seed7 | 39.34 | 0.92 |

`aggregate_decode_tps_median` (riassunto runner): **52.333**. AL mediano per
ogni misura: 3.60 (accettazione dratter DFlash2-Agent).

### TTFT mediano (fase ttft, 1 misura caricata per workload)

| Workload | TTFT s |
|---|---|
| code-edit-python-01 | 0.078 |
| code-programming-cpp-01 | 0.092 |
| json-structured-01 | 0.111 |
| reasoning-puzzle-01 | 0.110 |
| text-prose-it-01 | 0.105 |
| longctx-8k-seed7 | 0.426 |
| longctx-32k-seed7 | 0.519 |
| longctx-256k-seed7 | 0.516 |
| longctx-253k-seed7 | 0.529 |
| longctx-128k-seed7 | 0.570 |
| longctx-249k-seed7 | 0.825 |

### Curva concurrency (text-prose-it-01, decode tok/s mediano)

| c | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| tok/s | 62.31 | 54.46 | 46.77 | 50.03 | 44.83 | 41.53 | 38.01 | 25.60 |

### Potenza (tegrastats, 347 campioni)

- vdd_gpu: media 32.67 W, max 53.03 W
- VIN (sistema): media 77.22 W, max 102.64 W
- GPU: media 54.9 °C, max 60.2 °C

## 3. Arm B — candidato (EfestoAI 1.1.0-rc1 / Pico v0.14.0)

| Voce | Valore |
|---|---|
| Submodule URL | `https://github.com/tu95/pico-thor.git` (canonical; path locale invariato) — commit `4a7c2e7` |
| Gitlink | v0.14.0 = `5a127b9ffb2101dd37402215681098c31b3d40ab` (tag anotato; `v0.14.0^{commit}`) — commit `04fa2a5` |
| Pin Dockerfile/compose | `PICO_REF=v0.14.0`, `PICO_SHA=5a127b9…`, `IMAGE_VERSION=1.1.0-rc1` — commit `04fa2a5` |
| Entrypoint | contratto v0.14: `--subspace`/`--subspace-alpha` (auto-detect `abliteration_edit.safetensors`), `--api-key-file`, `--cors-origin`, warning `PICO_LORA_DIR` rimosso — commit `df289d7` |
| Asset subspace | `models/Qwen4-35B-A3B-NVFP4/abliteration_edit.safetensors`, 430552 B (421 KiB), SHA-256 `0c8bee07c3b941e46b3753a43eaf9fa176d2911f044cdff8e45c41022a0dffc3` (asset ufficiale release v0.14.0, verificato; models/ è gitignored) |
| Tag immagine proposta | `efestoai-thor-qwen4:1.1.0-rc1` via `EFESTOAI_IMAGE` (non tocca `:runtime`=1.0.0 / `:1.0.1`) |
| Verifica pin | `scripts/verify-pins.sh` (online): **PASS=9 FAIL=0 SKIP=0 WARN=1** — WARN: tag `python:3.12-slim` moved (re-pin facoltativo, pin digest invariato) |

Novità v0.13/v0.14 rilevanti per Qwen4 (dal diff upstream, verificate sui
sorgenti): `--lora` rimosso → `--subspace FILE` rank-2 ortogonale (26 layer
L8–L33, 416 KiB VRAM); `--api-key-file` (0600, hot-reload 250 ms su rename
atomico, file preferito alla env); `--cors-origin`; console web 7 tab
(`web/api-hub.js`, i18n); hardening `src/http/security.hpp` (CSP, X-Frame,
CSRF, auth constant-time, O_NOFOLLOW, SSRF, guard image-bomb); test
`tests/test_security_and_webui.cpp` + target `make test-security`; OBJS
invariati v0.12→v0.14 (14 .cu + 6 .cpp — lista esplicita del Dockerfile
ancora valida).

## 4. Criteri A/B fissati (prima dei test — Epic #21)

- **Parità**: stesso checkpoint, stesso drafter (DFlash2-Agent), stessi
  parametri engine (dense/kv fp8, PLE 512 MB, splits), stesso contesto
  262144, stesse temperatura/seed/workload, replicate=3, warmup=1, stesso
  campionamento tegrastats.
- **Finestre**: B1 subspace ON a 4 slot (default candidato) e a 8 slot
  (parità stretta con A); B2 subspace OFF a 4 slot (standard originale).
  LoRA-vs-subspace resta su A come riferimento storico (`--lora` non esiste
  più nel motore 0.14).
- **Soglie**: regressione mediana ≤ 5% per workload comparabile; 0 regressioni
  funzionali critiche; p95/varianza investigati se superate. Su failure: non
  promuovere, ripristinare baseline, documentare.
- **Serializzazione**: finestre GPU con mutex, baseline ripristinata dopo
  ogni finestra; procedura arresto/ripristino detached (watchdog + trap),
  indipendente dalla sessione Claude Code.

## 5. Stato al momento del commit

- Branch `epic21/t01-pico-v014` (base main `680c2a7`): 3 commit
  (`4a7c2e7`, `04fa2a5`, `df289d7`) + questo documento e i risultati.
- GHW: #22 `ai:in-progress` (lock claude-main); epic #21 resta `ai:ready`
  fino al completamento di T04 (il gate epica richiede tutte le subtask).
- Build candidata `1.1.0-rc1`: avviata dopo il freeze (numerazione pulita).
- Scritture residue non tracciate su main: `t3`, `t3.cpp` (scratch del
  2026-12-23, test `floor()`; da rimuovere o spostare in T04/docs).