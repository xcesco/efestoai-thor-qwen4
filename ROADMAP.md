# ROADMAP — pico-qwen4-jetson-thor

Porting di [pico-thor-qwen4](https://github.com/tu95/pico-thor-qwen4) v0.10.0 (commit `8368e68`) su NVIDIA Jetson AGX Thor T5000 ("Odino").

## Stato

| Fase | Descrizione | Stato |
|------|-------------|-------|
| 0 | Analisi preliminare, inventario piattaforma, piano di porting | ✅ Completata (2026-12-19) — `docs/` |
| 1 | Containerizzazione multi-stage (builder/runtime/benchmark) | ✅ Completata (2026-12-19) — build OK, **runtime 1.34 GB** (obiettivo <1–2 GB), platform test **9/9 PASS** in container (GPU, driver 595.113, ldd senza compat DRIVE, 79/79 kernel selftest, web UI) |
| 2 | Validazione motore senza modello | ✅ Completa tranne CUDA graph/leak (verificabili solo con modello → Fase 3): build host OK, **79/79 kernel PASS** su host e in container, antiloop 38/38, spec-tree PASS, loader PASS con checkpoint reali |
| 3 | Validazione inferenza Qwen4-35B-A3B-NVFP4 + DFlash2 | 🔄 In corso (2026-12-19) — autorizzazione utente: esecuzione in memoria condivisa con vLLM :8000 (59–60 GiB disp.), contesto limitato 8K, slot 1; test parity + prefix-cache in esecuzione |
| 4 | Validazione servizio HTTP (porta 8030, API OpenAI/Anthropic, multimodale, agentico) | ✅ Completata (2026-12-20) — API 7/7, agentiche 4/4, multimodali 3/3, cancellazione e concorrenza OK. Limiti finestra condivisa: 2 slot × 32K (vedi `docs/test-report-phase4.md`) |
| 5 | Benchmark prestazionali (contesto 8K–256K, 1–4 agenti, profili eterogenei) | ⏳ Dipende da Fase 3/4 |
| 6 | Ottimizzazione specifica T5000 (calibrazione 20 SM, L2 24 MiB, grid persistenti) | ⏳ Dopo baseline riproducibile |
| 7 | Confronto con vLLM (baseline KD03/R20 del progetto Agentic LLM on Thor) | ⏳ Richiede finestra dedicata |

## Prossimi passi concreti

1. [x] Inventario piattaforma → `docs/platform-inventory.md`
2. [x] Clone upstream + fix tag v0.10.0 → `docs/upstream-analysis.md`
3. [x] Piano di porting + registro rischi → `docs/porting-plan.md`, `docs/risk-register.md`
4. [x] Build engine con CUDA 13.2 host — binario `build/pico-qwen4` + `--test-kernels` 79/79 PASS (2026-12-19)
5. [x] Download checkpoint RadixArk NVFP4 (46.9 GB, 11 shard verificati) + DFlash2/DFlash2-Agent (2026-12-19)
6. [x] Dockerfile multi-stage + docker-compose (porta 8030, localhost) — build OK, runtime 1.34 GB
7. [x] Fase 2: test kernel/loader/spec-tree/antiloop su host e in container (9/9 platform test)
8. [x] R-03: autorizzazione utente a procedere in memoria condivisa (ctx 8K, slot 1)
9. [ ] Fase 3: parity + prefix-cache in esecuzione; poi CUDA graph, DFlash2-Agent, batch, contesto crescente
10. [ ] Workload long-context 8K–256K generati (seed fisso + needle) — `benchmarks/workloads/longctx_*.json`

## Criteri di completamento v1

- Motore compilato dentro Docker, eseguibile su Jetson AGX Thor.
- Test motore upstream eseguiti e superati (documentati).
- Qwen4-35B-A3B-NVFP4 funzionante; DFlash2-Agent verificato; parity greedy verificata.
- API validate (OpenAI, Anthropic, streaming, tool calling, structured output, immagini).
- Contesto lungo (256K) e profili di concorrenza (1–4 agenti) misurati.
- Configurazione riproducibile (Makefile + compose), immagine runtime separata dal builder.
- Report HTML completo con ambienti, revisioni checkpoint, metriche, conclusioni.
- Limitazioni residue documentate.