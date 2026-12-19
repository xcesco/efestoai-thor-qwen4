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

### Changed
- —

### Fixed
- —