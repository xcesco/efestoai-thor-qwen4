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

### Fixed
- Dockerfile: stage delle librerie CUDA runtime con `cp -L` nel builder (BuildKit risolveva symlink obsoleti `libcudart.so.13.2.86` nei layer in cache).
- `tests/platform/test_platform.sh`: espansione `$$` (PID) al posto dell'ancora regex nel test `kernel_selftests`.

### Changed
- —

### Fixed
- —