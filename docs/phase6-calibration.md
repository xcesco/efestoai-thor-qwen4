# Fase 6 — Calibrazione specifica T5000 (20 SM): piano e superficie

## Contesto

Il motore upstream (v0.10.0, `8368e68`) è tarato per Thor DRIVE a **14 SM**; Jetson AGX Thor T5000 ("Odino") ha **20 SM** (`multiProcessorCount` stampato da `engine.cu:8163`). La quantizzazione a onde (wave quantization) dei kernel split-KV cambia: es. 28 CTA su 14 SM = 2.0 onde esatte, su 20 SM = 1.4 onde (coda a 40%).

## Superficie di calibrazione (verificata dal sorgente)

### Knob runtime (via env, nessun rebuild) — Fase 6a

| Knob | Default | Valori | Effetto |
|---|---|---|---|
| `PICO_DF_SPLITS` | 7 | 1,2,3,4,7,14 (whitelist `pick_df_batch_splits`, `kernels/dflash2.cu:1044`) | grid `dim3(S, kDfKVHeads=2)` del draft attention DFlash2 batch → S=7: 14 CTA/slot (0.7 onde su 20 SM — sottoutilizzato!) |
| `PICO_QSA_VER_SPLITS` | 7 | 1,2,3,4,7,14 (`kernels/qsa.cu:20868,21002`) | grid `dim3(S, kQsaKVHeads*n_qblk, B)` dei percorsi tree/sharedkv verify (DDTree) |
| `PICO_QSA_BSPLITS` | 7 | effettivo 7 o `kQsaSplits`=14 (`kernels/qsa.cu:20930`) | percorsi t1 batch B≥2 |
| `PICO_QSA_2W` | 1 | 0/1 | variante kernel 2-wave |
| `PICO_QSA_T32` | 0 | 0/1 | variante 4w32 |

I buffer `split_o`/`split_ml` sono dimensionati con le costanti di compile-time (`kQsaSplits`/`kDfSplits`=14, `kQsaSplitsT1`=28): launch con S>14 sfonderebbe i buffer → la whitelist a 14 è il tetto sicuro senza patch.

### Costanti di compile-time (richiedono patch quilt) — Fase 6b

- `kQsaSplits = 14`, `kDfSplits = 14` (`src/common.cuh:137-138`) — "Exact 2.0 waves on 14-SM Thor for dim3(14, 2) = 28 CTAs!"
- `kQsaSplitsT1 = 28` (`src/kernels/qsa.cu:7697`) — "Exact 4.0 waves on 14-SM Thor … (0 extra VRAM vs B*8*14)": il vincolo 8×28 = 16×14 lega i tre valori; candidates coerenti su 20 SM: `kQsaSplits=20`, `kDfSplits=20`, `kQsaSplitsT1=40` (8×40=16×20=320) oppure 10/10/20.
- Estensione whitelist a {10, 20} in `pick_df_batch_splits` e nei due siti `PICO_QSA_VER_SPLITS`.

Fase 6b Solo se 6a mostra un guadagno misurabile (o se la teoria delle onde suggerisce 10/20): patch minima in `patches/jetson-thor/`, rebuild, re-test parity/top1.

## Matrice degli esperimenti 6a (stessa configurazione del servizio della baseline di Fase 5)

Config servizio fissata: 2 slot × 32768, dense=bf16, kv=fp8, DFlash2-Agent attivo, `PICO_EXTRA_ARGS=` — identica a `20261220-phase5-campaign`.

| Config | DF_SPLITS | VER_SPLITS | BSPLITS | Ipotesi |
|---|---|---|---|---|
| A (default) | 7 | 7 | 7 | baseline (14 CTA/slot = 0.7 onde su 20 SM) |
| B | 14 | 7 | 7 | 28 CTA/slot = 1.4 onde; meno chunk per CTA |
| C | 7 | 14 | 7 | verify tree con 28 CTA |
| D | 14 | 14 | 7 | entrambi |

Metriche di confronto (da `metrics.csv`/`summary.json`, stesso runner): decode tok/s mediano per workload, AL, TTFT, potenza VIN/VDD_GPU medie.

## Metodologia e cautelle

1. Un restart servizio per config (`docker compose up -d --force-recreate` con override env shell, `.env` invariato); attese health, poi campagna completa (~6 min).
2. Evidenze in `benchmarks/results/calib-20261220/<config>/` (manifest con commit e env overrides).
3. Rumore QSA non deterministico (Fase 3): la varianza intra-config esiste; confronto su mediane di campagna, e il candidato finale va ripetuto (2 run) prima dell'adozione.
4. Ogni config adottata deve passare: `--test-parity` (top1), suite API, e nessun regressione di salute servizio.
5. Nessun risultato inventato: solo output reali nelle directories di run.

## Prima esecuzione (2026-12-20 23:27–23:40) — invalidata dalla contesa vLLM

Matrix A–D eseguita (`benchmarks/results/calib-20261220/`, v1 script senza gating). La timeline dei log vLLM (`qwen4`, :8000) mostra:

- vLLM **busy** 23:00–23:30 → copre la campagna Fase 5 (23:15–23:21) e la config **A-default** (23:28–23:31);
- vLLM **idle** 23:31–23:38 → copre **B, C, D** (23:32–23:40);
- vLLM busy di nuovo da 23:39.

Conseguenze:

1. Il "guadagno" apparente B/C/D vs A (~2.2× su code-edit/text-prose) è in larga parte **artefatto di contesa**, non effetto dei knob: A e la Fase 5 sono state misurate sotto load vLLM.
2. Confronto pulito B vs C vs D (stessa finestra idle): differenze nell'noise tranne **longctx-8k decode: C (VER_SPLITS=14) 50.5 vs B/D 39.9 tok/s (+27%)** — candidato reale da confermare con ripetizioni in finestra quiet.
3. La Fase 5 baseline è stata misurata sotto contesa: annotato in `docs/test-report-phase5.md`.

**Azione**: `scripts/calib-ab.sh` v2 con (a) gating finestra senza contesa (vLLM idle ≥ 240 s prima di ogni config, wait max 90 min), (b) tagging contesa start/end (`vllm-contention.txt`), (c) ri-esecuzione completa A–D.

## Esito (da compilare)

- [ ] 6a v2: matrice A–D in finestra senza contesa, tabella comparativa in `docs/test-report-phase6.md`
- [ ] Conferma ripetuta (≥2 run) dell'effetto VER_SPLITS=14 su longctx-8k
- [ ] 6b: decisione patch costanti (10/20) — motivata dai dati 6a
- [ ] Config finale documentata in `.env.example` e CHANGELOG