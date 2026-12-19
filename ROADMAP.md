# ROADMAP — pico-qwen4-jetson-thor

Porting di [pico-thor-qwen4](https://github.com/tu95/pico-thor-qwen4) v0.10.0 (commit `8368e68`) su NVIDIA Jetson AGX Thor T5000 ("Odino").

## Stato

| Fase | Descrizione | Stato |
|------|-------------|-------|
| 0 | Analisi preliminare, inventario piattaforma, piano di porting | ✅ Completata (2026-12-19) — `docs/` |
| 1 | Containerizzazione multi-stage (builder/runtime/benchmark) | 🔄 Build Docker in corso (Dockerfile corretto, rebuild avviato) |
| 2 | Validazione motore senza modello | ✅ Parziale: build host OK, **79/79 test kernel PASS**, antiloop 38/38, spec-tree PASS, loader PASS con checkpoint reali. Resta: test in container, CUDA graph, memory leak |
| 3 | Validazione inferenza Qwen4-35B-A3B-NVFP4 + DFlash2 | 🔒 Bloccata da R-03 (pesi ✅ downloadati e verificati: 11 shard, 124267 tensor, header OK; serve finestra memoria dedicata) |
| 4 | Validazione servizio HTTP (porta 8030, API OpenAI/Anthropic, multimodale, agentico) | ⏳ Dipende da Fase 3 |
| 5 | Benchmark prestazionali (contesto 8K–256K, 1–4 agenti, profili eterogenei) | ⏳ Dipende da Fase 3/4 |
| 6 | Ottimizzazione specifica T5000 (calibrazione 20 SM, L2 24 MiB, grid persistenti) | ⏳ Dopo baseline riproducibile |
| 7 | Confronto con vLLM (baseline KD03/R20 del progetto Agentic LLM on Thor) | ⏳ Richiede finestra dedicata |

## Prossimi passi concreti

1. [x] Inventario piattaforma → `docs/platform-inventory.md`
2. [x] Clone upstream + fix tag v0.10.0 → `docs/upstream-analysis.md`
3. [x] Piano di porting + registro rischi → `docs/porting-plan.md`, `docs/risk-register.md`
4. [x] Build engine con CUDA 13.2 host — binario `build/pico-qwen4` + `--test-kernels` 79/79 PASS (2026-12-19)
5. [x] Download checkpoint RadixArk NVFP4 (46.9 GB, 11 shard verificati) + DFlash2/DFlash2-Agent (2026-12-19)
6. [x] Dockerfile multi-stage + docker-compose (porta 8030, localhost) — build in corso
7. [ ] Fase 2: test kernel/loader/spec-tree/antiloop in container + CUDA graph + leak check
8. [ ] Richiesta finestra memoria per Fase 3 (R-03)

## Criteri di completamento v1

- Motore compilato dentro Docker, eseguibile su Jetson AGX Thor.
- Test motore upstream eseguiti e superati (documentati).
- Qwen4-35B-A3B-NVFP4 funzionante; DFlash2-Agent verificato; parity greedy verificata.
- API validate (OpenAI, Anthropic, streaming, tool calling, structured output, immagini).
- Contesto lungo (256K) e profili di concorrenza (1–4 agenti) misurati.
- Configurazione riproducibile (Makefile + compose), immagine runtime separata dal builder.
- Report HTML completo con ambienti, revisioni checkpoint, metriche, conclusioni.
- Limitazioni residue documentate.