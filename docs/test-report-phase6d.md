# Report Fase 6d — knob GDN/L2 (persisting-L2 pin, out-FP8, defer-M)

**Data**: 2026-12-20 · **Piattaforma**: Jetson AGX Thor T5000 (20 SM, L2 24 MiB), L4T R39.2.2 · **Servizio**: `pico-qwen4` 127.0.0.1:8030, 2 slot × 32K, memoria condivisa vLLM `:8000` (R-03/R-13) · **Evidenze**: `benchmarks/results/calib3d-20261220/` (v3d), `calib3e-20261220/` (v3e)

> **Nota 2026-12-21 (cut-over, posteriori)**: misure nell'assetto di allora (:8030, 2 slot × 32K, GPU condivisa con vLLM `qwen4`). Assetto corrente: Pico `production` 8 slot × 256K su :8000, vLLM ritirato (`docs/switchover-qwen4-pico-20261221.md`, `docs/config-riferimento-7ub-20261221.md`). Verdetti validi per il regime misurato; il retest dei knob GDN/L2 nel regime production (più pressione KV/L2 a 8 slot) è elencato fra le leve residue.

## Obiettivo

Testare gli ultimi knob runtime non ancora valutati nei sorgenti upstream, legati alla memoria L2 e al blocco GDN (linear attention):

- `PICO_L2_PIN_GDN`: pin dello stato GDN (`slot.gdn_S`) nel L2 *persisting* via `cudaDeviceSetLimit` + `cudaStreamAttrValue` access policy window (engine.cu:635-647). Default off; valore upstream Wave-6 = 18 MiB; max di dispositivo su T5000 = **24 MiB** (probe diretto: log `[init] Persistent L2 pinned 18.0 MiB ... max=24.0 MiB`).
- `PICO_GDN_L2_OUTFP8`: output per-token FP8 "L2-hot" nel path GDN chunk-64 (default **on**, gdn.cu:12003; effettivo su chunk T≥1536).
- `PICO_GDN_DEFER_M`: writeback differito dello stato GDN (default 4, "optimal for both B=1 & B=4"; testato 8).

## Metodologia

Due pass con harness identico a v3c: 9 repliche/workload, gating quiet **stretto** (abort senza una finestra priva di contesa), tag di contesa inizio/fine. v3d = prima passata (5 config); v3e = replica dei segnali promettenti/ambigui in finestre quiet nuove (4 config). Semantica empty-vs-unset verificata nei sorgenti e gestita in `docker-compose.yml` (per `GDN_L2_OUTFP8` e `DEFER_M` il valore vuoto **non** equivale al default: passthrough con default espliciti `1` e `4`).

## Risultati

Decode tok/s mediano (9 repliche), v3e (tutte quiet both-ends):

| Workload | A5-default | B5-l2pin18 | C5-l2pin24 | E5-defer-m8 |
|---|---|---|---|---|
| code-edit-python-01 | **136.7** | 136.0 | 131.5 | 136.3 |
| code-programming-cpp-01 | **89.9** | 87.9 | 86.8 | 87.1 |
| json-structured-01 | **90.6** | 85.5 | 86.7 | 85.4 |
| longctx-8k-seed7 | **39.9** | 39.7 | 39.8 | 40.0 |
| text-prose-it-01 | 58.2 | **58.6** | 55.2 | 57.3 |

Nessuna differenza oltre la banda di rumore (±5%, quantizzata in Fase 6c) su alcun profilo.

### L'anomalia C4 e perché è stata respinta

In v3d, la config C4-l2pin24 mostrò longctx-8k a **52.2 tok/s (+31.5%)** vs controllo 39.7, con tutti e 9 i campioni (48.3–52.3) ben sopra la banda di controllo e TTFT invariato (guadagno solo su decode, meccanicamente plausibile). Il tag di contesa riportava quiet both-ends (883 s/1201 s).

La replica v3e (C5-l2pin24, stessa config, stessa metodologia, finestra senza contesa nuova 899 s/319 s) dà **39.8 tok/s = controllo**. Il segnale **non si è riprodotto**: per la metodologia Fase 6 (≥2 run in quiet, lezione v1 "+27% VER_SPLITS") viene **respinto** come artefatto/transiente non riproducibile. C5 mostra anzi una lieve regressione sui profili a contesto breve (−3…−5%), coerente con il carve-out di 24 MiB di L2 sottratto agli altri kernel. L'origine dell'anomalia C4 resta non spiegata (ipotesi: transiente di stato L2/GPU in quella specifica finestra); nessun'altra evidenza disponibile per indagarla — documentata come esperimento fallito, dati conservati (policy: nessuna cancellazione).

### Altre config

- **B (l2pin18, valore upstream)**: piatto vs controllo in entrambi i pass (v3d ±2%, v3e 39.7 vs 39.9). Il valore Wave-6 upstream non offre guadagno su T5000 a 2×32K.
- **D (GDN_L2_OUTFP8=0)**: nessun effetto (longctx 39.9 = controllo) → il knob default-on è già neutro su questo profilo; respinto.
- **E (defer-M8)**: v3d mostrò json +7% ma campagna terminata contesa; v3e (quiet) dà json −5.7% → non riprodotto, direzione opposta. Respinto; il default upstream M=4 resta.

## Verdetto

**Nessun guadagno adottabile**: `PICO_L2_PIN_GDN`, `PICO_GDN_L2_OUTFP8`, `PICO_GDN_DEFER_M` non producono miglioramenti riproducibili su T5000. Default upstream confermati anche per questa famiglia di knob. Chiude la superficie di knob runtime identificata nei sorgenti (split QSA/DFlash2 in v2; drafter/DDTree/MoE/PLE in v3; GDN/L2 in v3d/e).

Le leve residue per i tok/s restano solo strutturali (finestra GPU dedicata, concorrenza 3–4 slot, profilo energetico — quest'ultimo lasciato a 120W su indicazione utente).

## Riproducibilità

```bash
./scripts/calib-v3d.sh   # prima passata GDN/L2 (5 config)
./scripts/calib-v3e.sh   # replica segnali (4 config, quiet stretto)
python3 -I scripts/compare_calib.py benchmarks/results/calib3e-20261220
```