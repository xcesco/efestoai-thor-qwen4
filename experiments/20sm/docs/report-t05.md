# Report comparativo T05 — Epic #30 «Native 20-SM optimization for Jetson AGX Thor T5000»

Data: 2026-12-27. Ramo: `epic30/lab`. Issue #35 (T05), dipendenze #31–#34
(`ai:verified`). Implementatore: `epic30-main`. Servizio live
`efestoai-qwen4` (image `efestoai-thor-qwen4:1.1.0`) **attivo e invariato**
per tutta la campagna (11:46–14:05 UTC): `Up` dal 2026-12-27T03:39:01Z,
`RestartCount=0`, `healthy`. Sintesi inglese: `report-t05.en.md`.

## 0. Verdetto in una riga

Cinque famiglie di kernel riclassificate da 14 SM a 20 SM: i candidati
vincono al microbenchmark (GDN −4.7…−7.3%, MoE DN −8.4…−10.9%, LM head
−14.8…−18.9% su M≥24, QSA t1 −9.4%, DFlash2 −22.6…−24.9% su B=1) ma lo
scenario Amdahl teorico sul decode step (B=1, TPOT 6.2–7.3 ms da #26) dà
**~1–3%**: coerente col risultato negativo end-to-end di Fase 6. I levers
più promettori sono **prefill/TTFT** (MoE −5.7…−16.6% a T≥1024, GDN path
−2.6/−0.9%). Raccomandazioni: sei candidati sotto feature flag con
rilevamento hardware a runtime e fallback upstream; nessun default promosso
senza finestra A/B full-model autorizzata.

## 1. Riconciliazione (criterio a)

### 1.1 Pin, manifest, provenance

| Voce | Valore | Verifica |
|---|---|---|
| Submodule `upstream/pico-thor-qwen4` | `5a127b9` = tag **v0.14.0** (pin nei manifest di tutti i run) | `manifest.json` → `pico_pin` |
| Patch di campagna (submodule, working tree durante i run, committate in campagna) | `ddf3b59` MoE (knob mode 9 + decode) → `ae5ad76` LM head (knob CTA + regola 4×SM) → `fcb4430` DFlash2 (S=10 whitelist) → `638188b` QSA (S=10 whitelist + trap BSPLITS) | `git log` submodule; pin finale `638188b` |
| Lab (repo padre) | `git_sha` per run nei manifest (es. `3248969` gdn, `235b338` moe, `ea7f9db` lm, `14f297f` qsa); HEAD report = commit T05 | `manifest.json` → `git_sha` |
| Build | `nvcc -O3 -std=c++20 -gencode arch=compute_110a,code=sm_110a --use_fast_math` (identiche upstream); CUDA 13.2 | `build.log`, Makefile lab |
| Shapes/inputs | seed 42, `mt19937`; unions QSA/DFlash2 riempite direttamente dal banco (nessun builder hist/topk) | `manifest.json` → `extra.seed` |
| Precisione/tolleranze | ref host fp32 per famiglia (`tol_ref`), A/B `tol_ab` (es. lm 0/0 bit-exact; qsa 0.016/0.010; df2 0.016/0.010; moe 0.020/0.020) | `manifest.json` → `extra.tol*` |
| Env/timing | clock **1048.58 MHz** warm (`gpu_warmup` post-rif); memoria unificata 122.74 GiB, `cudaFree` ~5.5 GiB (gate MinAvail≥8 GiB / SwapFree≥4 GiB) | `manifest.json` → `device`, `runner.log` |

Ogni `results/<RUN_ID>-<famiglia>/` contiene: **CSV** (`*.csv`),
**manifest.json**, **activity.log** (health pre/post + sampler gauge
`pico_qwen4_requests_*` ogni 4 s), **tegrastats.log**, **runner.log**,
**stdout.log**, **build.log**, **git-sha**, **git-branch**, **runner.env**.
Dati grezzi preservati per ogni run (protocollo harness §3).

### 1.2 Run esclusi / contaminati / abortiti

| Dir | Causa | Effetto |
|---|---|---|
| `…115211Z-gdn`, `…130827Z-df2` | lock GPU occupata (exit 4) | rinviati, ri-eseguiti |
| `…115603Z-moe` | BUILD FAIL (2 errori `lab_moe.cu`, iterazione T03) | nessun dato; superseded da `…120537Z` |
| `…130725Z-df2`, `…130826Z-df2` | harness pre-fix (`hmeta[0]` BatchStepMeta; stats corrotte in 130826Z) | superseded da `…131015Z`/`…131026Z` |
| `…114606Z/…114636Z/…114813Z-df2` | smoke T01 (114813Z = parità B=8 −0.8%, citata in README) | atti T01 |
| `…115451Z/…115504Z/…115612Z-gdn` | iterazioni GDN a varianza alta | superseded da `…114942Z` |
| `…133951Z/…134221Z/…134231Z-qsa` | smoke QSA | atti T04 |
| `…134240Z/…134529Z/…134530Z-qsa` | clock-drop (lesson harness §3.7) | superseded (warm-clock canonici) |
| `…134715Z/…134716Z-qsa` | isolamento clock (direttori pair) | diagnosi §3.7 harness |

**Righe contaminate escluse dai verdetti** (`contaminated=1`, cv>10%):
LM `epi1-M7-full` (cv 41/44% a 9 rep; 50/41% e 37/41% a 15 rep) e banda
`epi2-M16` (cv 6.7–8.2%); QSA `134612Z` t1 B=8/511 (cv 22.1/11.9%);
MoE T=8 e T=1 (cv! su quasi tutti i P); DFlash2 `131045Z` S=14 (cv 12.9%).
**Confronti non equivalenti esclusi**: mediane assolute a drift ~8% tra run
(stato clock/servizio) → il delta % mediano A/B (ordine alternato) è la
statistica robusta; full-plan e reduced-plan LM head mai mixati nella
stessa conclusione.

### 1.3 Contesa e servizio

- `activity.log` del run moe canonico `…120537Z` (12:05Z):
  `requests_in_flight=1 … decoding=1` per tutta la finestra → il servizio
  live serviva una richiesta durante il bench decode. È la causa delle righe
  `cv!` a T≤8 e della inutilizzabilità di T=1 (kernel 30–60 µs).
- Servizio: nessuna stop/restart/reconfig/seconda istanza del modello;
  `RestartCount=0` e `StartedAt` invariati tra health-check pre e post
  campagna (runner lo verifica a ogni run).
- **Potenza** (rail unico, 1–5 campioni per run → non attribuibile
  per-kernel): `VDD_GPU` 22.8–24.4 W nel run moe decode (il più lungo);
  8.3–13.8 W sui run brevi (1 campione, ramp); `VIN` 61.6–69.7 W (moe
  decode). Metrica mancante: potenza per fase/kernel.

## 2. Tabelle baseline vs candidato (criterio b)

Legenda: Δ = (candidato−baseline)/baseline, mediana A/B ordine alternato;
cv = coefficient of variation dei rep validi. Memoria extra = allocazioni
nuove rispetto a v0.14.0. Figure:
[fig-t05-candidates.png](assets/fig-t05-candidates.png) (delta per fase) e
[fig-t05-amdahl.png](assets/fig-t05-amdahl.png) (Amdahl teorico).

### 2.1 GDN — Gated DeltaNet (30 layer) · T02

Candidato: `PICO_GDN_OPT_MASK=240150335` (clear bit 524288 → fallback V2
32 CTA invece di wave1_2p5 14 CTA). **Zero modifiche al codice.**

| Misura | Baseline (wave1_2p5, 14 CTA) | Candidato (V2, 32 CTA) | Δ | cv | Dir canonico |
|---|---|---|---|---|---|
| micro nc=4 (5 rep) | 0.050016 ms | 0.047680 ms | **−4.67%** | — | `results/20261227T114942Z-gdn` |
| micro nc=10 (5 rep) | 0.105952 ms | 0.098720 ms | **−6.83%** (iterazioni fino a −7.3%) | — | idem |
| path T=8K (5 rep) | 5.271680 ms | 5.132480 ms | **−2.64%** | 2.4 / 3.1% | `…115205Z` / `…115217Z` |
| path T=32K (5 rep) | 19.940512 ms | 19.755968 ms | **−0.93%** | 0.35 / 0.31% | idem |
| residency diag | grid14 0.052096 / grid20 0.053632 ms | grid32 0.097472 ms | t32/t20 = **1.82** ≈ 2 | — | `…115247Z` |

Equivalenza: `cmp_ok` micro (bit-exact), fingerprint `out_v` identici a
livello path. Memoria extra: **0** nuove allocazioni; SMEM dinamica per CTA
216.1→80.06 KiB (totale 2.95→2.51 MiB), TMEM 512→256 col/CTA. Potenza: 1
campione (9.4 W VDD_GPU), non attribuibile.

### 2.2 MoE NVFP4 persistente (40 layer) · T03

Baseline decode: GU/DN persistent **P=336** (`PICO_MOE_PCTAS_GU/DN`,
336 = 24×14). Candidati: DN `P=400` (20×20, env nativo v0.14.0) e/o DN a
**2 warp** (`PICO_MOE_WARPS_DN`, patch `ddf3b59`). Prefill mode 9:
`PICO_MOE_M9_TC_CTAS=20` (patch).

**Decode** (reps 31, warm-up 8; baseline mediano per coppia A/B):

| T | baseline P=336 (run1/run2) | DN P=400 (run1/run2) | Δ run1 | Δ run2 | Dir |
|---|---|---|---|---|---|
| 16 | 0.344256 / 0.318496 ms | 0.313632 / 0.291616 ms | **−8.90%** | **−8.44%** | `…120537Z` / `…120916Z` |
| 64 | 0.705376 / 0.702048 ms | 0.633248 / 0.625856 ms | **−10.23%** | **−10.85%** | idem |
| 8 | 0.210912 / 0.211296 ms | 0.193184 / 0.190464 ms | −8.41% (cv!) | −9.86% (cv!) | idem |

P=280 debole (−2.0…−3.6% / −2.6…−5.0% cv!), P=480 misto (−6.3…−7.6% /
−3.6…−8.3% cv!). **GU neutro** (±1.5% su tutti i P e T: −0.12…+1.02%) →
resta 336. Drift mediano baseline ~8% tra run (clock/servizio) → i delta
sono la statistica robusta (riprodotti su 2 run × 31 rep).

**Coppia reale** (GU 336 w1 + DN):

| Configurazione | T=64 | T=16 | Dir |
|---|---|---|---|
| pairx GU336+DN400 **w1** | −4.15 / −4.14% | −2.53 / −3.55% | `…120537Z` / `…120916Z` |
| pairx-w2 GU336 w1 + DN **w2** (P=400) | **−6.09 / −6.24 / −6.29%** | −4.09…−5.84% (borderline) | `…120537Z` / `…120916Z` / `…123353Z` |
| pairx-noq (senza dynQ) | −0.39 / +0.24% | −2.37% | dynQ confermata |

L'overlap GU/DN erode il guadagno del solo DN (−8.4…−10.9% → −4.1% in
coppia w1); **w2 recupera −6.1…−6.7% a T=64 (≥5% riproducibile)**. Tutte le
varianti bit-exact (`dn-w2-cmp` PASS).

**Prefill mode 9** (reps 15; routing sintetico n_small=256, n_large=0 a
tutti i T; baseline = default 12 CTA early-overlap; `pf-cmp` PASS ovunque):

| T | baseline mediana | P=14 | P=16 | P=18 | **P=20** | Dir |
|---|---|---|---|---|---|---|
| 1024 | 2.256–2.286 ms | −4.58% | −1.48% | −5.70% | **−6.41 / −8.87%** | `…122330Z` / `…122503Z` |
| 2048 | 3.150–3.175 ms | −6.51% | −10.24% | −13.73% | **−16.58 / −15.99%** | idem |
| 256 | 1.956–2.036 ms | −2.96…−6.71% | segno non riproducibile | | +1.06 / −5.52% | idem |

Mediane candidato P=20: 2.111040/2.113280 ms (T=1024), 2.643840/2.645856 ms
(T=2048). Monotono in P e riproducibile a T≥1024; T=256 neutro (banda
±5–9%, segno non riproducibile). La **seriale auto (14 CTA) è già −4…−6%**
vs default e a T=2048 20-ov ≈ seriale (≈2.64 ms): **conta il numero di CTA
tcgen05, non l'overlap**. Subprof T=2048 (burst 20 call): auto-ov 3.25 →
16-ov 2.92 → 20-ov **2.85 ms/call**. Memoria extra: grid knob ~0; prefill
SMEM dinamica 12→20 CTA × 113 KiB = 1.36→2.26 MiB (+0.9 MiB, irrilevante).

### 2.3 LM Head (`dense.cu`) · T04

Baseline `kLmPersistBlocks=56` (4×14, "0 tail wave" su 14 SM); candidato
**80 = 4×20** (regola runtime 4×SM, patch `ae5ad76`). A = 56, B = 80.

| Config | A mediana (cv) | B mediana (cv) | Δ | Dir |
|---|---|---|---|---|
| epi1-M7-full (9 rep) | 2.939360 (41.1%) | 2.677984 (44.3%) | **esclusa** (contaminate) | `…125830Z` |
| epi1-M7-full (15 rep ×2) | 2.786976 / 2.700384 | 2.641568 / 2.790272 | **escluse** (cv 37–50%) | `…125946Z` / `…125950Z` |
| epi1-M56-full (9 rep) | 4.230720 (4.6%) | 3.441088 (0.6%) | **−18.66%** | `…125830Z` |
| epi1-M56-full (15 rep) | 4.307296 (0.6%) | 3.491712 (1.5%) | **−18.94%** | `…125946Z` |
| epi2-M16-full (9 rep) | 2.655296 (7.2%) | 2.592000 (7.9%) | −2.39% (banda parità) | `…125830Z` |
| epi2-M16-full (15 rep) | 2.809184 (6.7%) | 2.611776 (8.2%) | −7.03% (banda parità) | `…125946Z` |
| epi2-M64-full (9 rep) | 3.129856 (1.4%) | 2.665760 (3.2%) | **−14.83%** | `…125830Z` |
| epi3-M32-full (9 rep) | 3.417504 (3.4%) | 2.832640 (2.6%) | **−17.11%** | `…125830Z` |
| epi3-M64-full (9 rep) | 4.737216 (0.5%) | 3.929472 (0.9%) | **−17.05%** | `…125830Z` |
| epi0-M16-full (9 rep) | 2.723904 (3.1%) | 2.829248 (2.3%) | **+3.87% (regressione)** | `…125830Z` |
| epi0-M64-full (15 rep) | 3.613888 (2.9%) | 3.039072 (1.4%) | **−15.91%** | `…125946Z` |

Bit-exact cross-blks (tol 0/0) + reference host fp32 PASS su tutti i casi.
**Reduced-plan** (righe top-k ristrette, 34 tile < 56 CTA — `…130226Z`,
7 rep): epi1-M7-reduced blks56 0.153920 (cv 0.92%) vs blks80 0.161152
(0.55%) → **56 migliore di +4.70%**; epi1-M56-reduced 0.413632 (0.49%) vs
0.419296 (0.44%) → **56 migliore di +1.37%**. La regola 4×SM vale per il
full-plan; il reduced-plan (meno partial da mergeare) favorisce 56.

**Piano live**: `PICO_LMHEAD_TOP16_MINM` default 1 → `FUSED_TOP16` (EPI1)
sul draft M=B·7 → **M=7 a B=1** → banda parità (mediane contaminate cv
37–50%) → **~0% end-to-end sul decode live**. Guadagno reale su verify/logit
batch M≥24 (−14.8…−18.9%) e EPI0-M64 (−15.9%); regressione EPI0-M16 +3.9%.
Memoria extra: buffer partial `part_v/part_i` = M×blks → +43% (M=64:
~28.7→41 KiB, irrilevante). Potenza: 1 campione (8.3 W), non attribuibile.

### 2.4 QSA — Qwen Sparse Attention (10 layer) · T04

Sweep canonici warm-clock reps 7: t1 `…134953Z`, shkv `…134955Z`, tree
`…134535Z` (mediane complete in `kernel-inventory.md` §3.4). A/B reps 9
(ordine alternato, equivalenza PASS: max|d| ≤ 0.001953 ≤ tol, top1 100%):

| Superficie | A mediana (cv) | B mediana (cv) | Δ | Dir |
|---|---|---|---|---|
| t1 B=8 pos0=4097 | S=7: 0.106240 (1.7%) | S=10: 0.096224 (1.7%) | **−9.43%** | `…134611Z` |
| t1 B=8 pos0=511 | S=7: 0.040288 (22.1%⚠) | S=10: 0.041472 (11.9%⚠) | +2.94% (contaminate) | `…134612Z` |
| t1 B=1 pos0=511 | S=10: 0.017408 (6.1%) | S=28: 0.018816 (4.8%) | +8.09% | `…135751Z` |
| shkv U=512 B=8 | S=7: 0.318816 (1.0%) | S=10: 0.312896 (0.8%) | **−1.86%** | `…134613Z` |
| tree U=512 B=8 | S=7: 0.330624 (0.6%) | S=10: 0.321984 (0.9%) | **−2.61%** | `…134614Z` |

Verdetto (inventory §3.4): **S=10 = candidato stabile** (verify −1.9…−2.6%
<5%; t1 B≥2 sparse −9.4% ≥5%); S=14 = peggior fallback ovunque; S=28 =
default B=1 long-context confermato (−14% vs S=10 a pos0=4097); S=7 = best
B=8 dense; S=1 = 2–3× peggiore. Knob: `PICO_QSA_VER_SPLITS=10`,
`PICO_QSA_BSPLITS=10` (patch `638188b`: whitelist {1,2,3,4,7,10,14},
`case 10`, correzione trap `BSPLITS=10`→14 silenzioso, pdl + carveout;
**default invariati** 7/14/28). Memoria extra: **0** (scratch `split_o`
dimensionato `kQsaSplits=14`, stride SPLITS → S=10 usa meno). Potenza:
1 campione (13.8 W), non attribuibile.

### 2.5 DFlash2 drafter (5 layer) · T01/T04

Percorso batch `pick_df_batch_splits(B)` default **7**; candidato S=10
(whitelist estesa, patch `fcb4430`, default invariato). Sweep reps 7 +
A/B reps 9 + regressione reps 7:

| B / pa | S=7 (cv) | S=10 (cv) | S=14 (cv) | Δ sweep S10/S7 | Δ A/B | Dir |
|---|---|---|---|---|---|---|
| 1 / 2047 | 0.044800 (2.0%) | 0.033632 (4.0%) | 0.040064 (1.1%) | **−24.93%** | **−22.63%** | `…131015Z` + `…131125Z` |
| 4 / 2047 | 0.084192 (0.7%) | 0.084064 (1.3%) | 0.093920 (1.6%) | −0.15% | −0.73% | `…131026Z` + `…131251Z` |
| 8 / 2047 | 0.163360 (0.3%) | 0.155808 (1.5%) | 0.181344 (0.4%) | **−4.62%** | −3.81% (reg. −5.00%) | `…131044Z` + `…131126Z` + `…131241Z` |
| 8 / 511 | 0.057952 (1.5%) | 0.064128 (3.5%) | 0.075200 (12.9%⚠) | +10.66% | **+9.96%** | `…131045Z` + `…131127Z` |

Equivalenza: `ref-cmp`/`ab-cmp` PASS; A/B B=1 con B contaminata (cv 11.7%,
un rep outlier 0.045536) → mediana comunque −22.6%. Smoke T01
(`results/smoke-t01`, `…114813Z`): S=14 −13.5% B=1 / −10.1% B=4 / parità
B=8 (−0.8%). Occupancy misurata: split1_batch 3 CTA/SM (256t), split2 12
CTA/SM. Memoria extra: **0** (workspace `split_o` dimensionato
`kDfSplits=14`). Raccomandazione nel codice
(`dflash2.cu:1044-1073`): `PICO_DF_SPLITS=10** per single-slot/low-B a
finestra piena (pa≥2047); mantenere 7 a B=8/511. Potenza: 1 campione
(8.3 W), non attribuibile.

### 2.6 Metriche mancanti (esplicite)

Cache/banda (L2 32 MiB, banda DRAM) non misurate per kernel (no `ncu` sui
banco: profilazione solo processo lab, `ncu` disponibile ma non usato per
i verdetti); **TTFT share** del prefill non profilata end-to-end; potenza
per fase; `max_ctx` banco 4608 vs 256K servizio (superficie sparse
pos0=4097 ≈ regime kIdxBudget=2048); GDN ricorrenza decode + HC4 + sampler
+ glue engine (~2–3 ms/step) non misurati; T=1 MoE inutilizzabile.
**Nessuna stima qui è presentata come velocità end-to-end.**

## 3. Causa dominante per kernel (criterio c)

| Famiglia | Causa dominante | Evidenza |
|---|---|---|
| GDN | **bilanciamento d'onda / geometria** (non occupancy): wave1_2p5 = 14 CTA × 2–2.5 head su 14 SM (chain lunga); V2 = 32 CTA × 1 head → 2 wave su 20 SM pipelinizzate | ipotesi 2 CTA/SM **SMENTITA** (occupanza API = 1 block/SM, limite registri 206×128); residency t32/t20 = 1.82 ≈ 2; output bit-exact |
| MoE decode | **load balance**: 336 = 24×14 → 336/20 = 16.8 → coda ~+1.2% attesa; 400 = 20×20 = onde esatte | DN P=400 −8.4…−10.9% riproducibile 2 run; P=280 (14×20) debole; GU (stessa grid) neutro → il costo è la coda, non la capacity |
| MoE prefill | **numero di CTA tcgen05** (1 CTA/SM, TMEM-saturanti 480 col), non l'overlap | 20-ov ≈ seriale a T=2048 (≈2.64 ms); monotono in P; subprof 3.25→2.85 ms/call |
| LM head | **quantizzazione a onde**: 56 = 4×14 → 2.8 wave su 20 SM (coda 0.8); 80 = 4×20 esatte | −15…−19% su M≥24; parità M≤16 (griglie piccole non wave-bound); reduced-plan (34 tile) favorisce 56 = costo di merge |
| QSA t1 | **quantizzazione a onde** a B≥2: griglia 2·S·B CTA, `launch_bounds(128,4)` → onda 80 CTA; S=7 → 112 CTA = 1.4 onde (coda sprecona), S=10 → 160 = 2.0 esatte | −9.4% A/B B=8/4097; S=14 = 2.8 onde peggiore; a B=1 (2·S ≪ 80) vale merge-vs-parallelismo → S=28 vince a contesto lungo |
| QSA verify | **merge vs parallelismo** (griglie 28–56 CTA, ~10.9 KiB SMEM → 6+ CTA/SM, non wave-bound) | shkv/tree −1.9/−2.6% <5%; Fase 6 (knob end-to-end 7→14) null |
| DFlash2 | **wave/merge B-dipendente**: split1_batch 3 CTA/SM → a B=1 la griglia 2·S CTA è under-filled (più split = più parallelismo); a B=8/511 il merge domina | B=1 −22.6/−24.9%; B=4 parità; B=8/2047 −3.8…−5.0%; B=8/511 +10.0% |

Classificazione completa delle geometrie residue (shape-derived, block-layout,
morti, sotto-soglia): `kernel-inventory.md` §3.6 (10 righe, verdetto #33:
le uniche geometrie wave-bound residue erano coperte dai patch T04).

## 4. Scenario Amdahl teorico sul decode step (criterio c)

Denominatore rappresentativo: **TPOT 6.2–7.3 ms** (#26, C1 warm; longctx
warm 4.90–7.30 ms). Budget B=1 per step (medie lab × layer):

| Componente | Quota/step | % TPOT | Delta candidato | Guadagno step |
|---|---|---|---|---|
| LM head EPI1 M=7 (full plan) | ~2.6–2.9 ms (cv 37–50%) | 35–45% | parità M≤16 | **~0%** |
| MoE decode (40 layer × 30–60 µs) | 1.2–2.4 ms | 20–35% | −8.4…−10.9% a T=16/64 (T=1 non misurabile) | **~1.0–2.0%** |
| QSA t1 (10 layer × 0.016–0.026 ms) | 0.16–0.26 ms | ~3% | −9.4% (B≥2 sparse) / −14% (B=1 long-ctx) | **~0.2–0.5%** |
| DFlash2 (5 layer × ~0.043 ms) | ~0.22 ms | ~3% | −22.6% (B=1) | **~0.7%** |
| GDN ricorrenza + HC4 + sampler + altro | ~2–3 ms | ~30–40% | non misurati in questa campagna | n/d |

**Totale teorico ~1–3%** → coerente con Fase 6 (knob QSA/DF 7→14
end-to-end null). Assunzioni e limiti in nota a
[fig-t05-amdahl.png](assets/fig-t05-amdahl.png). Il **prefill/TTFT** ha
levers maggiori (MoE −5.7…−16.6% a T≥1024; GDN path −2.6/−0.9%) ma la sua
quota end-to-end non è profilata (#26: TTFT C1 109.8–296.6 ms; longctx warm
0.372–1.101 s a 32K–255K).

## 5. Candidati e raccomandazioni (criterio d)

Schema comune per la **variante T5000**: rilevamento hardware a runtime
(`cudaDeviceGetAttribute` → `multiProcessorCount`) + **fallback upstream**
(percorso bit-a-bit v0.14.0 se il rilevamento fallisce) + **feature flag**
(env/patch, default = v0.14.0 salvo indicazione). Integrazione solo su
`epic30/lab`; nessun merge/deploy senza autorizzazione; regressioni
microbench rieseguibili con i comandi di §7.

| # | Candidato | Flag / knob | Δ microbench | ≥5%? | Raccomandazione |
|---|---|---|---|---|---|
| 1 | GDN V2 32 CTA | `PICO_GDN_OPT_MASK=240150335` (env nativo, zero codice) | kernel −4.7…−7.3%; path −2.6/−0.9% | sì (kernel) / no (path) | **PROPOSTO** con flag; attesa end-to-end modesta (path <5%); rischio basso (bit-exact) |
| 2 | MoE DN P=400 | `PICO_MOE_PCTAS_DN=400` (env nativo) | −8.4…−10.9% (T≥8) | sì | **PROPOSTO**; in coppia w1 solo −4.1% (overlap erode) → usare con #3 |
| 3 | MoE DN w2 | `PICO_MOE_WARPS_DN=2` (patch `ddf3b59`) | pair −6.1…−6.7% (T=64) | sì | **PROPOSTO**; DN400+w2 insieme non testato → da validare in A/B |
| 4 | MoE prefill 20 CTA | `PICO_MOE_M9_TC_CTAS=20` (patch `ddf3b59`) | −5.7…−16.6% (T≥1024); T=256 neutro | sì | **PROPOSTO**; agisce su TTFT |
| 5 | LM head 4×SM (80 CTA) | regola runtime `ae5ad76` (precedenza: knob lab > env `PICO_LM_PERSIST_BLOCKS` > 4×SM > fallback 56) | −14.8…−18.9% (M≥24); parità M≤16; +3.9% EPI0-M16 | sì (M≥24) | **PROPOSTO** per verify/prefill batch; decode live (M=7) invariato; caveat reduced-plan (favorisce 56); monitorare EPI0-M16 |
| 6 | QSA S=10 | `PICO_QSA_VER_SPLITS=10` / `PICO_QSA_BSPLITS=10` (patch `638188b`, default invariati) | t1 B≥2 sparse −9.4%; verify −1.9/−2.6%; t1 B=8 dense +2.9% | sì (t1 sparse) / no (verify) | **PROPOSTO condizionale**: flag per t1 sparse; verify <5% → default invariato in attesa A/B |
| 7 | DFlash2 S=10 | `PICO_DF_SPLITS=10` (patch `fcb4430`, default 7) | B=1 −22.6/−24.9%; B=8/2047 −3.8…−5.0%; B=8/511 +10.0% | sì (B=1) | **PROPOSTO** per single-slot/low-B finestra piena; mantenere 7 a B=8/511 |

**Casi "nessun guadagno → default tenuto"**: LM head decode M≤16 (parità
misurata, banda cv 37–50%); QSA verify (−1.9/−2.6% <5%); DFlash2 B=8/511
(+10.0% regressione); MoE GU (neutro ±1.5% → resta 336); MoE T=256 prefill
(neutro). In tutti i casi il default v0.14.0 resta il percorso di fallback.

## 6. Piano di validazione A/B full-model (criterio e)

Finestra di manutenzione **separatamente autorizzata** (riavvio servizio
con build candidata; niente auto-promote):

- **Workload**: C1/C4/C8 (throughput/writing/summarization di #26) +
  longctx 32K/128K/255K warm + vision + quality/tool calling.
- **Metriche**: TTFT p50/p95, TPOT p50, decode tok/s, acceptance DFlash2,
  qualita'/tool-call regression vs #26.
- **Baseline riferimento**: #26 (`reports/jetson-ai-lab-benchmark/REPORT.md`):
  C1 TPOT p50 EfestoAI 6.2–7.3 ms, TTFT 109.8–296.6 ms; longctx warm TPOT
  4.90–7.30 ms, warm TTFT 0.372–1.101 s.
- **Soglie**: promuovere se TPOT/TTFT migliorano ≥2% senza regressione di
  qualita' (attesa onesta: decode ~1–3% per Amdahl → TTFT/prefill e
  acceptance sono i levers reali); rollback = image `1.0.1` (baseline ferma).
- **Ordine consigliato**: (1) MoE prefill 20 CTA + DN P=400/w2 (TTFT e
  decode), (2) DFlash2 S=10 single-slot (acceptance), (3) LM head 4×SM
  (verify batch), (4) QSA S=10 + GDN mask (ultima, effetti.kernel <5%
  end-to-end attesi).

## 7. Riproduzione

```bash
cd experiments/20sm
./runner/run_lab.sh gdn --chunks 10 --reps 5                          # T02
./runner/run_lab.sh moe --t 1,8,16,64 --pctas 336,280,400,480 \
    --reps 31 --warmup 8                                              # T03 decode
./runner/run_lab.sh moe --prefill --pt 256,1024,2048 --pfctas 12,14,16,18,20 \
    --reps 15 --warmup 4                                              # T03 prefill
./runner/run_lab.sh lm && ./runner/run_lab.sh lm --ab 56,80 --reps 9  # T04 LM
./runner/run_lab.sh lm --blks 0 --occupancy && ./runner/run_lab.sh lm --plan reduced
./runner/run_lab.sh qsa --surface t1 --b 1,8 --pos0 511,4097 \
    --splits 1,7,10,14,20,28                                          # T04 QSA
./runner/run_lab.sh qsa --surface shkv --u 512,0 --splits 1,7,10,20
./runner/run_lab.sh qsa --surface tree --splits 1,7,10,14
./runner/run_lab.sh df2 --b 1,4,8 --blk 8 --pa 2047,511 --splits 1,7,10,14 --reps 7
```

Figure: `fig/gen_t05_figs.py` → `docs/assets/fig-t05-candidates.png` +
`fig-t05-amdahl.png` (palette validata: dataviz reference pair blue/red,
gate CVD/contrasto in python — node assente su Odino).

## 8. Limitazioni

1. Microbenchmark per-kernel (non end-to-end); unions riempite dal banco
   (nessun builder hist/topk) → rumore residuo = ordine di accumulo fp32 ai
   confini di split (assorbito da tol; kernel attn split atomic-free →
   deterministici a parita' di S).
2. T=1 MoE inutilizzabile (30–60 µs + contesa servizio); scaling dei delta
   da T=16/64 a T=1 non verificato.
3. LM `epi1-M7`/`epi2-M16` cv 37–50% → banda parità, non zero misurato.
4. `max_ctx` banco 4608 vs 256K servizio; superficie sparse pos0=4097 ≈
   regime kIdxBudget=2048.
5. GDN ricorrenza decode + HC4 + sampler + glue engine (~2–3 ms/step) non
   misurati; quota prefill/TTFT non profilata end-to-end.
6. Potenza: rail unico, 1–5 campioni per run → non attribuibile per-kernel;
   cache/banda non misurate.
7. Clock: protocollo warm (`gpu_warmup`) ma drift mediano ~8% tra run →
   delta % A/B = statistica robusta; mediane assolute citate solo intra-run.
8. Candidati QSA/DFlash2/LM head validati solo a livello kernel: la
   tensione con Fase 6 (end-to-end null) resta da sciogliere in A/B
   full-model (§6).

## 9. Atti e riferimenti

- Dir canonici: GDN `…114942Z` + `…115205Z`/`…115217Z` + `…115247Z`;
  MoE `…120537Z`/`…120916Z` + `…122330Z`/`…122503Z` + `…123353Z`;
  LM `…125744Z`/`…125830Z`/`…125946Z`/`…125950Z`/`…130226Z`;
  QSA `…134953Z`/`…134955Z`/`…134535Z` + A/B `…134611Z`–`…134614Z` +
  `…135751Z`; DF2 `…131015Z`/`…131026Z`/`…131044Z`/`…131045Z` +
  A/B `…131125Z`–`…131127Z` + regressione `…131241Z`/`…131251Z`
  (tutti prefisso `20261227T`, in `results/`).
- Documenti: `docs/kernel-inventory.md` (assunzioni + esiti T01–T04),
  `docs/harness.md` (protocollo di misura), `README.md` (riproduzione).
- Issue: #31–#34 `ai:verified`; #35 questo report; epic #30.
- Ramo/commit: `epic30/lab`; submodule pin `638188b` (patch
  `ddf3b59`/`ae5ad76`/`fcb4430`/`638188b` su v0.14.0 `5a127b9`).
- Storico: Fase 6 (`docs/test-report-phase6.md`, 2026-12-20, risultato
  negativo end-to-end), #21 (baseline v0.14.0), #26 (Jetson AI Lab
  benchmark, denominatori TPOT/TTFT).