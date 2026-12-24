# Report Fase 6 — Calibrazione 20 SM: risultato negativo documentato (2026-12-20)

## Obiettivo

Verificare se la differenza di numero SM tra DRIVE Thor (14, target upstream) e Jetson AGX Thor T5000 (20, "Odino") introduca penalità prestazionali misurabili (quantizzazione a onde dei kernel split-KV) e se ricalibrare i numeri di split produca guadagni. Rischio R-01.

## Metodologia

Matrice A/B su knob runtime (nessun rebuild), servizio identico al baseline (2 slot × 32768, dense=bf16, kv=fp8, DFlash2-Agent, PLE 512 MiB), campagna benchmark completa per config (~2.5 min):

| Config | Overrides |
|---|---|
| A-default | nessuno (default upstream) |
| B-df14 | `PICO_DF_SPLITS=14` |
| C-ver14 | `PICO_QSA_VER_SPLITS=14` |
| D-df14-ver14 | entrambi |

**Gating finestra senza contesa** (v2): ogni config eseguita solo con vLLM `qwen4` (:8000) idle ≥ 240 s; stato di contesa marcato in `vllm-contention.txt` (start/end). Tutte e 4 le config v2: quiet (ultima attività vLLM 271–901 s prima del campaign).

Evidenze: `benchmarks/results/calib-20261220/` (v1, invalidata) e `benchmarks/results/calib-20261220-v2/` (v2, autoritativa). Analisi: `scripts/compare_calib.py`.

## Prima esecuzione (v1) — invalidata

La timeline dei log vLLM mostra busy 23:00–23:30 (copre Fase 5 e config A) e idle 23:31–23:38 (copre B/C/D): i confronti v1 mescolano finestre contese e pulite → i "guadagni" ~2.2× di B/C/D vs A sono artefatto. Dettaglio in `docs/phase6-calibration.md` e R-13.

## Risultati v2 (finestra senza contesa, mediane su 3 repliche)

| Workload (decode tok/s) | A-default | B-df14 | C-ver14 | D-df14-ver14 |
|---|---|---|---|---|
| text-prose-it-01 | 55.4 | 57.4 | 55.9 | 56.4 |
| code-edit-python-01 | **129.7** | 134.4 | 136.3 | 133.5 |
| code-programming-cpp-01 | **92.5** | 78.8 | 87.6 | 86.9 |
| json-structured-01 | **94.1** | 89.0 | 91.3 | 91.8 |
| longctx-8k-seed7 | 39.9 | 39.9 | 39.8 | 39.9 |

- AL mediano e TTFT identici tra config (TTFT ≤ 0.09 s tranne longctx 0.62 s — invariato).
- Nessuna config dominante: A-default è la migliore o entro il rumore su 3 profili su 5; l'unica differenza oltre il rumore è **code-programming: B-df14 −15%** (78.8 vs 92.5) — direzione opposta a un guadagno.
- Potenza: VDD_GPU 21.4–22.0 W med, VIN 68.1–69.0 W med su tutte le config (nessuna differenza energetica rilevante).

## Analisi: perché i knob non hanno effetto

1. **Copertura hot-path verificata nel sorgente**: `PICO_DF_SPLITS` agisce su `launch_df_sliding_attn_batch` (draft attention, `dflash2.cu:1054-1068`) e `PICO_QSA_VER_SPLITS` sui percorsi tree/sharedkv verify (`qsa.cu:20868,21002`) — entrambi i lanci batch servono anche B=1, cioè il servizio single-stream. Il test C ha quindi coperto il percorso verify reale.
2. **Quantizzazione a onde non è il collo di bottiglia**: i kernel t1 usano ~10.9 KiB SMEM → "6+ CTAs/SM" (commento `qsa.cu:7699-7701`); grid di 14–56 CTA su 20 SM sono ben sotto la capacità concorrente (~120 CTA). I commenti upstream "exact N waves" assumono 1 CTA/SM, ma l'occupazione reale rende la grid irrilevante per il scheduling.
3. Coerentemente: raddoppiare gli split (7→14 CTA/slot → 14→28) non cambia nulla su nessun profilo.

## Decisione

- **Fase 6b (patch costanti `kQsaSplits`/`kDfSplits`/`kQsaSplitsT1` 14→10/20, rebuild) NON eseguita**: nessuna motivazione dai dati — il range testato (7–14 CTA/slot) è insensibile e l'analisi di occupancy esclude la quantizzazione a onde come vincolo. Mantenersi ai default upstream.
- **R-01 chiuso** come "non collo di bottiglia su T5000" (evidenze: matrice v2 + analisi sorgente).
- Estensioni optional (non eseguite, nessuna evidenza che servano): varianti kernel `PICO_QSA_T32`/`PICO_QSA_2W`, grid persistenti.

## Baseline pulita (sostituisce i valori assoluti Fase 5)

Config A-default v2 (`calib-20261220-v2/A-default/`), finestra senza contesa, stessa config servizio del baseline Fase 5:

- **Decode aggregato mediano: 91.0 tok/s** (vs 40.2 della campagna Fase 5 misurata sotto contesa vLLM);
- Per profilo: text 55.4, code-edit 129.7, code-prog 92.5, json 94.1, longctx-8k 39.9 tok/s;
- Concorrenza 1: 57.1 tok/s → 2: **96.8 tok/s aggregati (1.69×)** — lo speedup è identico a quello della finestra contesa;
- AL ~3.5–6.5 per profilo; TTFT < 0.2 s (0.62 s a 8K);
- Potenza: VDD_GPU 21.4 W med (max 40.9), VIN 68.1 W med (max 105.9), GPU 49.2 °C med.

La campagna Fase 5 resta valida come "baseline in finestra contesa" (comparazioni interne) e i suoi valori assoluti sono corretti dalla nota in `docs/test-report-phase5.md`.