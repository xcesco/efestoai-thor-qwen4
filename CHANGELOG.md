# Changelog — pico-qwen4-jetson-thor

Tutte le modifiche significative a questo progetto sono documentate in questo file.

## [Unreleased]

### Added
- Inizializzazione repository e struttura del progetto (Fase 0).
- `docs/platform-inventory.md`: inventario misurato della piattaforma Odino (Jetson AGX Thor T5000, L4T 39.2.2, CUDA 13.2, cuBLAS 13.4.1, driver 595.113, 20 SM, 122.7 GiB unificati).
- `docs/upstream-analysis.md`: analisi architetturale di pico-thor-qwen4 v0.10.0 (commit `8368e68`), dipendenze, elementi DRIVE-specifici, parametri hardcoded.
- `docs/porting-plan.md`: strategia di porting (build da sorgenti, no compat libcuda DRIVE, no hugepages, calibrazione SM in Fase 6).
- `docs/risk-register.md`: registro rischi R-01…R-12.
- `ROADMAP.md`, `AGENTS.md`, `.gitignore`, `.env.example`.
- Clone upstream in `upstream/pico-thor-qwen4` (tag v0.10.0).
- Download checkpoint in corso: RadixArk/Qwen4-35B-A3B-NVFP4 (rev `b5e5f10`), RadixArk/Qwen4-35B-A3B-Dflash2 (rev `162f0a5`), dari-ai/Qwen4-35B-A3B-DFlash2-Agent (rev `3c4b638`).
- Build host del motore con CUDA 13.2: binario `build/pico-qwen4` prodotto con esito positivo (2026-12-19).
- Test engine su host: 79/79 kernel selftest PASS, antiloop 38/38, spec-tree PASS, loader con checkpoint reali (11 shard / 124267 tensor) (2026-12-19).
- Build Docker multi-stage completata: immagine runtime **1.34 GB** senza Python/PyTorch (obiettivo <1–2 GB); platform test in container **9/9 PASS** (2026-12-19, evidenze in `benchmarks/results/20261219-phase1-container/`).
- Generatore long-context deterministico (`benchmarks/runner/gen_long_context.py`) e workload versionati 8K/32K/128K/256K con needle (2026-12-19).
- `scripts/test-model.sh`: soglia memoria configurabile (`PICO_MIN_AVAIL_GIB`) per esecuzione autorizzata in memoria condivisa.
- Fase 3 (parziale, 2026-12-19/20): `--test-parity` PASS 100% bit-exact (DFlash2 AL=2.00, 27.5 vs 17.5 tok/s su campione minimo); `--test-prefix-cache` e `--test-batch4` FAIL sui criteri bit-exact per rumore atomico QSA non deterministico su 20 SM (analisi in `docs/test-report-phase3.md`).
- Fase 4 (2026-12-20): servizio HTTP validato su 127.0.0.1:8030 — suite API 7/7, agentiche 4/4, multimodali 3/3, cancellazione SSE e concorrenza 2-slot OK (`docs/test-report-phase4.md`).
- Suite multimodale (`tests/multimodal/test_vision_suite.py` + `scripts/test-multimodal.sh` + `make test-multimodal`): immagini di test generate con PIL, QA forma/colore, persistenza multi-turno, gestione input malformato.
- `benchmarks/runner/bench_runner.py` completo: workload versionati, warmup+repliche, percentili, TTFT da streaming (solo timing), cold/warm da `usage.cached_tokens`, acceptance length e cache-hit da `/metrics` Prometheus, matrice di concorrenza con skip motivati.
- PowerSampler in `bench_runner.py`: telemetria energetica via `tegrastats` (VDD_GPU, VIN, temperature, RAM) a 1 Hz senza root; `power.jsonl` + statistiche in `summary.json`; mai valori inventati se non disponibile.
- Fase 5 baseline (2026-12-20): campagna `benchmarks/results/20261220-phase5-campaign/` — 15 misurazioni su 10 workload, 0 fallimenti, 7 skip motivati (contesto 32K–256K e concorrenza 3–4 rinviati a finestra dedicata R-03); decode 17–78 tok/s per profilo, AL ~4, TTFT <0.2 s, concorrenza 2 = 42.1 tok/s aggregati (1.69×); report `docs/test-report-phase5.md` + `report.html`. **Nota**: misurata sotto contesa vLLM (R-13) → valori assoluti sottostimati ~2.2×.
- Fase 6 calibrazione 20 SM (2026-12-20): matrice A/B knob split v2 con gating finestra quiet (`scripts/calib-ab.sh`, `benchmarks/results/calib-20261220-v2/`) — **esito negativo**: nessun effetto di `PICO_DF_SPLITS`/`PICO_QSA_VER_SPLITS` su alcun profilo; quantizzazione a onde esclusa come collo di bottiglia (6+ CTA/SM); R-01 chiuso, default upstream confermati, nessuna patch 6b. Baseline pulita: 91.0 tok/s aggregato mediano, concorrenza 2 = 96.8 tok/s (1.69×). Report `docs/test-report-phase6.md`.
- Suite di stabilità/soak (`tests/stability/test_stability_suite.py` + `scripts/test-stability.sh` + `make test-stability`): soak 150 richieste round-robin con health-polling (abort dopo 3 fallimenti consecutivi), sessione multi-turno crescente, micro-burst di concorrenza opzionali, analisi drift latenza (primo vs ultimo quartile) ed euristica memory-leak su `MemAvailable`. Prima esecuzione (2026-12-20, `benchmarks/results/stability-test-20261220-010700/`): **6/6 PASS** — 0 fallimenti su 150 richieste (587 s, ~3.9 s/richiesta sotto contesa vLLM), drift 1.03×, dropMemAvailable −0.01 GiB (nessun leak), multi-turno 8/8. Report `docs/test-report-stability.md`.
- Fase 6c calibrazione knob runtime (2026-12-20): tre pass (`scripts/calib-v3.sh` v3, `calib-v3b.sh` conferma quiet stretto, `calib-v3c.sh` high-N 9 repliche) su `PICO_DF2_NVFP4`, `PICO_DDTREE=16/0`, `PICO_MOE_FUSE_HC4`, `PICO_PLE_CACHE_MB` — **esito negativo**: nessun guadagno tok/s riproducibile (banda di rumore ±5% decode quantizzata con controllo A-vs-F); ddtree16 alza l'AL (+4.5…14%, 3 run) ma peggiora code-edit/cpp (−6…−7%, verify cliff); combo nvfp4+ddtree16 rigettata (−53% code-edit, 2 run); C-ddtree0 quantifica il valore dell'albero auto (−19…−29% senza). `docker-compose.yml`: passthrough knob (empty-safe). Default upstream confermati. Report `docs/test-report-phase6c.md`, evidenze `calib3-*/`.
- Fase 6d calibrazione knob GDN/L2 (2026-12-20): `scripts/calib-v3d.sh` (prima passata: A-default/B-l2pin18/C-l2pin24/D-gdnoutfp8-off/E-defer-m8) + `scripts/calib-v3e.sh` (replica segnali, quiet stretto); `docker-compose.yml`: passthrough `PICO_L2_PIN_GDN`, `PICO_GDN_L2_OUTFP8` (default 1), `PICO_GDN_DEFER_M` (default 4) con semantica empty-vs-unset verificata nei sorgenti. Probe L2 pin riuscito su T5000 (max persisting 24 MiB). Esito: **negativo** — anomalia longctx +31.5% di v3d (C4-l2pin24) non riproducibile in v3e (C5: 39.8 = controllo) e respinta come artefatto; defer-M8 non riprodotto (v3e: −5.7% json); l2pin18 (valore upstream) piatto; out-FP8 off neutro. Default upstream confermati, superficie knob runtime esaurita. Report `docs/test-report-phase6d.md`, evidenze `calib3d-20261220/`, `calib3e-20261220/`.
- `scripts/run-benchmark.sh`: passthrough `BENCH_REPLICATES` → `bench_runner.py --replicates` (default invariato: 3).
- Regressione post-Fase 6d (2026-12-20): stato di produzione verificato (env container ai default) e ri-validato sotto **traffico vLLM reale**: funzionale 14/14 PASS (API 7/7, agentiche 4/4, multimodali 3/3) + secondo soak 150 richieste 6/6 PASS (0 fallimenti in 600 s, drift 1.03×, nessun leak). Evidenze `benchmarks/results/{api,agentic,vision,stability}-test-20261220-16*`.

### Fixed
- Dockerfile: stage delle librerie CUDA runtime con `cp -L` nel builder (BuildKit risolveva symlink obsoleti `libcudart.so.13.2.86` nei layer in cache).
- `tests/platform/test_platform.sh`: espansione `$$` (PID) al posto dell'ancora regex nel test `kernel_selftests`.
- Suite API/agentiche: budget `max_tokens` alzati (il modello reasoning esauriva il budget in `reasoning_content` lasciando il content vuoto).
- Suite multimodale: `GET /v1/models` e `GET /health` (era POST → 404).

### Changed
- `.env.example`: dense-dtype default `bf16` (configurazione validata), knob memoria condivisa `PICO_PLE_CACHE_MB`/`PICO_EXTRA_ARGS`.
- `docker-compose.yml`: pass-through `PICO_PLE_CACHE_MB` e `PICO_EXTRA_ARGS`; curl aggiunto all'immagine runtime per l'healthcheck.
- **Esposizione servizio su 0.0.0.0** (2026-12-20, su esplicita richiesta utente — override della regola 2 di AGENTS.md "solo 127.0.0.1"): `docker-compose.yml` usa `PICO_BIND` (default `127.0.0.1`) per il bind host; `.env` locale impostato a `PICO_BIND=0.0.0.0`. Verificato: `0.0.0.0:8030->8030/tcp`, `/health` e web console rispondono su 192.168.1.65:8030 e su localhost; container vLLM `qwen4` non toccato. **Rischi accettati**: `PICO_API_KEY` vuota → servizio senza autenticazione, chiunque raggiunga la porta 8030 può usare la GPU e il pulsante "Unload" della console. Rollback: `PICO_BIND=127.0.0.1` in `.env` + `docker compose up -d --force-recreate pico`.