# ROADMAP — pico-qwen4-jetson-thor

Porting di [pico-thor-qwen4](https://github.com/tu95/pico-thor-qwen4) v0.10.0 (commit `8368e68`) su NVIDIA Jetson AGX Thor T5000 ("Odino").

## Stato

| Fase | Descrizione | Stato |
|------|-------------|-------|
| 0 | Analisi preliminare, inventario piattaforma, piano di porting | ✅ Completata (2026-12-19) — `docs/` |
| 1 | Containerizzazione multi-stage (builder/runtime/benchmark) | ✅ Completata (2026-12-19) — build OK, **runtime 1.34 GB** (obiettivo <1–2 GB), platform test **9/9 PASS** in container (GPU, driver 595.113, ldd senza compat DRIVE, 79/79 kernel selftest, web UI) |
| 2 | Validazione motore senza modello | ✅ Completa tranne CUDA graph/leak (verificabili solo con modello → Fase 3): build host OK, **79/79 kernel PASS** su host e in container, antiloop 38/38, spec-tree PASS, loader PASS con checkpoint reali |
| 3 | Validazione inferenza Qwen4-35B-A3B-NVFP4 + DFlash2 | 🔄 Quasi completa (2026-12-20) — `--test-parity` PASS 100% bit-exact; prefix-cache e batch4 FAIL sui criteri bit-exact upstream per rumore atomico QSA su 20 SM (root-causato, top1 stabile, non un bug di cache/batching); residuo: CUDA graph/leak e DFlash2-Agent in finestra dedicata. Vedi `docs/test-report-phase3.md` |
| 4 | Validazione servizio HTTP (porta 8030, API OpenAI/Anthropic, multimodale, agentico) | ✅ Completata (2026-12-20) — API 7/7, agentiche 4/4, multimodali 3/3, cancellazione e concorrenza OK. Limiti finestra condivisa: 2 slot × 32K (vedi `docs/test-report-phase4.md`) |
| 5 | Benchmark prestazionali (contesto 8K–256K, 1–4 agenti, profili eterogenei) | 🔄 Runner completo e baseline misurata (2026-12-20): run `20261220-phase5-campaign` — 15 misurazioni, 0 fallimenti, decode 17–78 tok/s per profilo, AL ~4, TTFT <0.2 s, energia da tegrastats. **Nota**: campagna misurata sotto contesa vLLM → valori assoluti sottostimati; baseline pulita = `calib-20261220-v2/A-default` (91.0 tok/s agg. mediano, concorrenza 2 = 96.8 tok/s, 1.69×; vedi `docs/test-report-phase6.md`). Long-context 32K–256K misurati in finestra quiet (2026-12-20, `docs/test-report-longctx.md`); restano concorrenza 3–4 e profili multi-turno per finestra dedicata (R-03). Vedi `docs/test-report-phase5.md` |
| 6 | Ottimizzazione specifica T5000 (calibrazione 20 SM, L2 24 MiB, grid persistenti) | ✅ Completata con esito negativo documentato (2026-12-20) — matrice A/B knob split in finestra quiet (`calib-20261220-v2/`): nessun effetto su alcun profilo; analisi sorgente esclude la quantizzazione a onde come collo di bottiglia (6+ CTA/SM); 6b (patch costanti) non motivata dai dati → default upstream confermati. **Fase 6c** (stesso giorno): knob runtime drafter NVFP4 / DDTree 16 / MoE fuse / PLE verificati in 3 pass (v3/v3b/v3c high-N 9 repliche) — nessun guadagno tok/s riproducibile; ddtree16 alza l'AL ma peggiora code-edit/cpp (verify cliff); combo nvfp4+ddtree16 rigettata (−53% code-edit). **Fase 6d** (stesso giorno): knob GDN/L2 (persisting-L2 pin 18/24 MiB, GDN out-FP8 off, defer-M 8) in v3d+v3e (9 repliche, quiet stretto) — nessun guadagno; anomalia +31.5% longctx di v3d non riproducibile in v3e e respinta come artefatto. Superficie knob runtime esaurita. Vedi `docs/test-report-phase6.md`, `docs/test-report-phase6c.md`, `docs/test-report-phase6d.md`. **Baseline pulita: 91.0 tok/s agg. mediano, concorrenza 2 = 96.8 tok/s (1.69×)** |
| 7 | Fase 7 — Uncensored, divario prestazionale, ottimizzazione T5000, multi-agente, confronto vLLM | 🔄 In corso (2026-12-20): **7A** ✅ integrazione LoRA abliteration nativa + profili `pico-standard`/`pico-uncensored` (`docs/phase7a-uncensored.md`); correzione §3 (commit `99673f1`): edit completo 78/78 coperto — proiezione sull'output MoE aggregato equivale per linearità a quella per-esperto, candidato patch 7E ritirato; **7B/7C** ✅ r2+r3 completate, report `docs/report-phase7bc.md` finalizzato (§5–§6): r3 = primo dataset pulito (finestra dedicata con vLLM fermato, tutte le config quiet) — code-edit S-bf16 135.8 / U-bf16 162.5 / S-fp8 239.4 tok/s, decode fp8 ×1.64–1.94 vs bf16, misura accoppiata contesa r2/r3 ×2.0–2.2 (R-13 confermato), anomalia U-bf16 r1 respinta (r2/r3 riproducono ~162); divario spiegato: metodologia (1.6× interno upstream) + dtype + clock −9.4% ≈ gap prefill + fattore strutturale mode-5-vs-mode-9 con perdita fusione HC4 in S-fp8 (§4.7); dati r2 conservati con tag contesa (traffico ripreso a metà run — limite strutturale del gating quiet); crash S-fp8 ora **deterministico: 3 occorrenze** (r1/r2/r3, nonce diversi); **7D** ⏳ (matrice A/B `scripts/calib-7d.sh` + profiling one-shot `scripts/calib-7d-prof.sh` pronti; in attesa finestra dedicata — coordinare lo stop di vLLM (~2 h) con l'utente, che ha già chiarito come suoi i due riavvii serali del 2026-12-20; dirimere anche ipotesi kernel persistenti tcgen05 `<<<14>>>` su 20 SM); **7E** ⏳ (candidato principale: rebuild immagine runtime con `--build-arg CUDA_VERSION=13.5.1`, tag distinto `runtime-cuda135` — immagine `nvcr.io/nvidia/cuda:13.5.1-devel-ubuntu24.04` linux/arm64 confermata nel registry, upstream dichiara benchmark con cuBLAS 13.11 → mode 9 MoE + fusione HC4; **nota operativa**: la rebuild ricompila con nvcc (ore, tutti i core) → non lanciarla con vLLM sotto traffico; variante leggera da valutare: swap delle sole librerie libcublasLt 13.5.1 nel runtime esistente, stesso gate parity; residuo: A/B grid persistenti 14→20 solo se 7D motiva); **7F** multi-agente 1–8 ⏳ (finestra dedicata richiesta — R-03, stessa finestra di 7D; campagna pronta: `scripts/calib-7f.sh` con gate triplo; colma il gap `code_4x=None` da max_slots=1); **7G** consolidamento ⏳; **7H** confronto vLLM KD03/R20 ⛔ bloccato (R-14: config assenti sulla macchina) |

## Prossimi passi concreti

1. [x] Inventario piattaforma → `docs/platform-inventory.md`
2. [x] Clone upstream + fix tag v0.10.0 → `docs/upstream-analysis.md`
3. [x] Piano di porting + registro rischi → `docs/porting-plan.md`, `docs/risk-register.md`
4. [x] Build engine con CUDA 13.2 host — binario `build/pico-qwen4` + `--test-kernels` 79/79 PASS (2026-12-19)
5. [x] Download checkpoint RadixArk NVFP4 (46.9 GB, 11 shard verificati) + DFlash2/DFlash2-Agent (2026-12-19)
6. [x] Dockerfile multi-stage + docker-compose (porta 8030, localhost) — build OK, runtime 1.34 GB
7. [x] Fase 2: test kernel/loader/spec-tree/antiloop su host e in container (9/9 platform test)
8. [x] R-03: autorizzazione utente a procedere in memoria condivisa (ctx 8K, slot 1)
9. [x] Fase 3: parity PASS; prefix-cache/batch4 FAIL sui criteri bit-exact (rumore QSA 20 SM, analizzato) — `docs/test-report-phase3.md`
10. [x] Workload long-context 8K–256K generati (seed fisso + needle) — `benchmarks/workloads/longctx_*.json`
11. [x] Fase 5 baseline: campagna completa `20261220-phase5-campaign` — runner, report HTML, telemetria energetica — `docs/test-report-phase5.md`
12. [~] Fase 5 residuo (finestra dedicata): long-context 32K–256K ✅ **fatto 2026-12-20** (`docs/test-report-longctx.md`: prefill ~7–8.5K tok/s quasi lineare, TTFT cold 256K ≈ 35 s / warm 1.27 s, decode ~85 tok/s, needle recall 7/7); restano concorrenza 3–4 e profili multi-turno/eterogenei
13. [x] Fase 6: calibrazione 20 SM — esito negativo documentato, default upstream confermati; R-01 chiuso (`docs/test-report-phase6.md`)
14. [~] Investigazione determinismo QSA (rumore atomicAdd su 20 SM) e baseline pulita: long-context ✅ (2026-12-20, `benchmarks/results/longctx*` in finestra quiet); resta concorrenza 3–4 in finestra dedicata
15. [x] Suite di stabilità/soak (`tests/stability/` + `make test-stability`): 150 richieste sequenziali, 0 fallimenti, drift latenza 1.03×, nessun leak di memoria — `docs/test-report-stability.md` (2026-12-20)

## Criteri di completamento v1

- Motore compilato dentro Docker, eseguibile su Jetson AGX Thor.
- Test motore upstream eseguiti e superati (documentati).
- Qwen4-35B-A3B-NVFP4 funzionante; DFlash2-Agent verificato; parity greedy verificata.
- API validate (OpenAI, Anthropic, streaming, tool calling, structured output, immagini).
- Contesto lungo (256K) e profili di concorrenza (1–4 agenti) misurati.
- Configurazione riproducibile (Makefile + compose), immagine runtime separata dal builder.
- Report HTML completo con ambienti, revisioni checkpoint, metriche, conclusioni.
- Limitazioni residue documentate.