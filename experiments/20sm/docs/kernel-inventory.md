# Inventario kernel — assunzioni a 14 SM su Jetson AGX Thor T5000 (20 SM)

Epic #30 / T01 — inventario dei kernel dipendenti dalla geometria 14 SM
(DRIVE Thor, target upstream tu95/pico-thor) misurati su Odino (T5000, 20 SM).
Data: 2026-12-27. Ramo: `epic30/lab`.

## 1. Pin, patch e build verificati

| Voce | Valore | Verifica |
|---|---|---|
| Submodule `upstream/pico-thor-qwen4` | `5a127b9` = tag **v0.14.0** | `git ls-tree HEAD upstream/` + `git describe --tags` nel submodule |
| Patch applicate | `patches/jetson-thor/efestoai-console.patch` → **solo `web/app.js`** (console, 115 righe) | ispezione hunk: nessun kernel toccato |
| Flag build upstream | `nvcc -O3 -std=c++20 -gencode arch=compute_110a,code=sm_110a --use_fast_math -Xptxas -v` | `upstream/pico-thor-qwen4/Makefile` |
| Toolchain lab | CUDA 13.2 (V13.2.86), g++ 13, ARM64 | `nvcc --version`; il Makefile del lab replica le flag upstream |
| weights | `Qwen4-35B-A3B-NVFP4` + DFlash2 (montati `:ro` nel container) | invariati da questo epic |

## 2. Hardware misurato (non assunto) — 2026-12-27

`cudaGetDeviceProperties`/`cudaDeviceGetAttribute` dal processo lab:

- **NVIDIA Thor, 20 SM** (compute capability 11.0 = SM110a), warp 32.
- Clock ~1049 MHz (max osservato); L2 **32 MiB**; SMEM/SM **228 KiB**
  (opt-in 232448 B ≈ 227 KiB); 65536 regs/SM; cooperative launch supportato.
- Memoria unificata **122.74 GiB**; il servizio live (`efestoai-thor-qwen4:1.1.0`,
  8 slot, 256K) ne occupa ~117 GiB → **cudaFree ~4.7–5.7 GiB** per il lab
  (variabile con l'attività del servizio: è il budget conservativo del banco).
- `nvidia-smi` riporta memoria N/A (piattaforma Tegra); `tegrastats` funzionante;
  `nsys` e `ncu` disponibili (profilazione solo sul processo lab).
- CPU: 14 core (nproc); swap 31 GiB (~686 MiB usati al baseline).

## 3. Mappa delle assunzioni a 14 SM (famiglia per famiglia)

Legenda: *path attivo* = percorso realmente eseguito dai default v0.14.0
(maschere/env di default). "Wave" = quante volte la grid riempie 14 SM a 1 CTA/SM
come assuming dai commenti upstream.

### 3.1 GDN — Gated DeltaNet (30 layer, `gdn.cu`, 12721 righe)

Costanti: `kGdnKHeads=16`, `kGdnVHeads=32`, `kGdnHeadDim=128`, `kGdnB=64`
(chunk), `kGdnMacroChunks=4` (tile 256 token), `kGdnQKVDim=8192`, `kGdnVDim=4096`.

| Percorso | File:riga | Geometria | Risorse | Attivo? |
|---|---|---|---|---|
| `k_gdn_inter_chunk_tcgen05_v2_wave1_2p5` | gdn.cu:5249-5290, dispatch 9666-9681 | **14 CTA** (<<<14,256>>>), 2.5 head/CTA ibrido: 6 SM×2.0 + 8 SM×2.5 head = 32/32 in una wave | 216.1 KiB SMEM (221312 B), **512/512 colonne TMEM**, `__launch_bounds__(256,1)` → 1 CTA/SM | **SÌ** (default: bit 256+524288 della maschera) |
| `k_gdn_inter_chunk_tcgen05_v2` (fallback) | gdn.cu:4851, dispatch 9676 | **32 CTA** (<<<kGdnVHeads=32,128>>>) | 80.06 KiB SMEM (81984 B), 256 col TMEM; commento: "→ 2 CTAs/SM + 64 KiB L1" | no (bit 524288 clear) |
| `k_gdn_inter_chunk_tcgen05` | dispatch 9683 | 32 CTA, 128t | 96.06 KiB SMEM (98368 B) | no (bit 64) |
| `k_gdn_inter_chunk_persistent` | dispatch 9688 | dim3(32,4)=128 CTA, 256t | — | no (bit 16) |
| WU/Unpack persistenti Wave-21A | gdn.cu:7678+ | **14 CTA** persistenti (1 CTA/SM, 1 alloc TMEM/SM) | 512 col TMEM | sì se mask & (256∧16384∧134217728) |

Maschera default `PICO_GDN_OPT_MASK` = **240674623**
= 9023|1024|16384|524288|1048576|4194304|33554432|67108864|134217728
(ricalcolo verificato: la somma dei bit torna esattamente).
Bit 524288 = variante 2.5-head 14 CTA; clear (→ **240150335**) = fallback V2 32 CTA.
Altri bit rilevanti: 256 nodq_inter, 16384 alias_u, 1048576 stacked_tk,
4194304 conv_prep_v3, 1024 macro_chunks=8, 8192 conv_prep_fused, 2048 conv_v4.
`PICO_GDN_MACRO_CHUNKS` default **10** (640 token/macro;Wave-28A).

**Esito T02** (2026-12-27, `lab_gdn.cu`): l'ipotesi 2 CTA/SM della V2 è
**SMENTITA** — occupanza API = 1 block/SM anche con smem=0 (limite registri:
206 reg × 128 thr); test empirico di residenza t32/t20 = 1.83 ≈ 2 → 32 CTA
= 2 wave. Ciononostante la V2 (32 CTA, 1 head/CTA) batte wave1_2p5
(14 CTA, 2–2.5 head/CTA) di **−4.7% (nc=4) e −6.8/−7.3% (nc=10)** con
output **bit-exact**: il pipelining delle 2 wave su 20 SM costa meno della
chain da 2.5 head su 14 SM. A livello percorso completo
(`run_gdn_chunk64_tiled`): −2.6% (T=8K), −0.9% (T=32K), fingerprint
out_v identici. Candidato: solo maschera `PICO_GDN_OPT_MASK=240150335`
(clear bit 524288), zero modifiche al codice.

### 3.2 MoE NVFP4 persistente (`moe_nvfp4.cu`, 8809 righe)

| Percorso | File:riga | Geometria | Attivo? |
|---|---|---|---|
| Decode/verify persistent v8 GateUp | moe_nvfp4.cu:2707+ (`k_moe_nvfp4_gate_up_nosmem_v8_persist`) | **default 336 CTA** (`PICO_MOE_PCTAS_GU`, min 14; commento "336 CTAs + GigaThread + dynQ optimal on 14-SM Thor") | sì (use_v8 ∧ use_persist) |
| Decode/verify persistent v8 Down | moe_nvfp4.cu:2967+ | **default 336 CTA** (`PICO_MOE_PCTAS_DN`) | sì |
| Stage-2 Exact-Wave fused | moe_nvfp4.cu:1212 | grid 140 CTA (14×10): GateUp 128 + Shared Down 12 | percorso alternativo (mode) |
| M=1 Down Split-4 | moe_nvfp4.cu:1755, 1874 | 512 CTA×64t ("36.57 CTAs/SM") | alternativo |
| Prefill tcgen05 nativo (3C) | moe_nvfp4.cu:3632+ | T≥64: gather+quant, cuBLASLt per-expert GU/DN, combine | sì in prefill |
| Small-experts tcgen05 | moe_nvfp4.cu:4831, 5028 | **14 CTA** (1 CTA/SM, 512 col TMEM = 2×192+96=480, 113 KiB SMEM) | prefill mode small experts |

336 = 24×14. Su 20 SM: 336/20 = 16.8 → coda di sbilanciamento ~+1.2% atteso
(20×17=340). **Ipotesi T03**: candidati 280 (14×20), 400 (20×20), 480 (24×20);
calibrare GU e DN separatamente poi combinare; 1 vs 2 warp/CTA via
`PICO_MOE_WARPS`; queue dinamica via `PICO_MOE_DYNQ`; `PICO_MOE_PERSIST`,
`PICO_MOE_CS`, `PICO_MOE_DECODE_V8`, `PICO_MOE_FORCE_MT`, `PICO_MOE_GRP_HEUR*`.

**Esito T03** (2026-12-27, `lab_moe.cu`; decode reps=31 — canonici
`results/20261227T120537Z-moe` + `…120916Z-moe`; prefill reps=15 — canonici
`…122330Z-moe` + `…122503Z-moe`, zero righe cv!):
- **Decode**: DN **P=400** (20×20) vs default 336: −8.4…−8.9% (T=16),
  −10.2…−10.9% (T=64), riproducibile su entrambi i run; T=8 −8.4…−9.9%
  (cv! in un run). GU neutro (±1.5% su tutti i P) → resta 336; P=280 debole
  (−2.6…−3.6%), P=480 −4.4…−7.6%. In coppia GU336+DN400 (w1) solo
  −1.9…−4.1% (l'overlap GU/DN erode il guadagno del solo DN); **DN a 2 warp**
  (nuovo `PICO_MOE_WARPS_DN` del patch isolato) con GU 336 w1: T=64
  −6.1…−6.7% riproducibile (≥5%), T=16 −4.1…−5.8% borderline, T=8 ~−2%.
  Tutte le varianti bit-exact; no-dynq peggiore (dynQ confermata); T=1
  inutilizzabile (kernel 30–60 µs, contaminazione del servizio live).
- **Prefill mode 9** (modo effettivo: cublasLt 130401 ≥ 130400): routing
  sintetico → **n_small=256, n_large=0** a tutti i T (soglia ibrida 96 righe
  mai superata; il grouped cuBLASLt resta inattivo, l'overlap è con lo
  shared expert). tc05 small experts 12/14/16/18/20 CTA × overlap (timing 0)
  vs seriale (timing 2): **18–20 CTA in overlap** battono il default
  (12 CTA early-overlap) di −5.7…−8.9% (T=1024) e −13.7…−16.6% (T=2048),
  monotono in P e riproducibile; T=256 neutro (banda ±5–9%, segno non
  riproducibile). La seriale auto (14 CTA) è già −4…−6% vs il default ma a
  20 CTA overlap e seriale convergono (≈2.64 ms, T=2048): conta il numero di
  CTA tc05, non l'overlap. Subprof T=2048 (burst 20 call, shared; il print
  upstream moltiplica ×40): auto-ov 3.25 → 16-ov 2.92 → 20-ov 2.85 ms/call.
- **Candidati**: decode `PICO_MOE_PCTAS_DN=400` (env v0.14.0) e/o
  `PICO_MOE_WARPS_DN=2` (patch); prefill `PICO_MOE_M9_TC_CTAS=20` (nuovo env
  del patch isolato; precedenza global lab > env > auto, default = auto
  v0.14.0). Il patch espone inoltre `g_moe_m9_n_small/n_large/large_rows`
  (cattura per il report) e il contatore subprof `% 20` per i burst del banco.

### 3.3 LM Head (`dense.cu`)

- `kLmPersistBlocks = 56` (dense.cu:1727) — commento: "4.0 exact waves on
  14-SM Thor (0 tail wave!)". 56 = 4×14. Su 20 SM → 2.8 wave (coda 0.8).
- Superficie d'impatto della costante (NON solo la grid):
  - grid `<<<kLmPersistBlocks, 256>>>` nei 6 rami M≤8/16/32/40/48/alt
    (dense.cu:2290-2295, kernel `k_fp8_lmhead_mma_n128<MT,EPILOGUE>`);
  - `kRowStride = kLmPersistBlocks * 8` (1801);
  - loop tile persistenti `tile_idx += kLmPersistBlocks` (1951);
  - buffer part_v/part_i `M × kLmPersistBlocks` e merge/argmax/top-k
    (2179-2258, 6231, 6290-6291);
  - engine.cu:7289: "N_TILE=128 persistent path (64 tiles across 56 CTAs!)".
- Env correlati: `PICO_LMHEAD_N128`, `PICO_LMHEAD_TOP16_MINM`,
  `PICO_FP8_AUTOTUNE`, `PICO_DENSE_N64`, `PICO_PREF16`.
- **Ipotesi T04**: provare 56/60 (3×20) /80 (4×20) adeguando insieme stride,
  buffer, merge e launcher; tie-breaking e top-1/top-k corretti.
- **Esito T04** (2026-12-27, `lab_lm.cu`; sweep canonico
  `results/20261227T125744Z-lm` PASS, A/B 56v80 `…125830Z`, conferme
  15-rep `…125946Z`/`…125950Z`, default-rule + occupancy `…130226Z`,
  reduced-plan `…130226Z`): **80 = 4×20 SM vince −15…−19%** sugli epiloghi
  fused (EPI1/2/3, M≥24) e −15.9% su EPI0 M=64; parità a M≤16; **60 (3×20)
  dominato** e scartato; il reduced-plan (righe top-k ristrette) favorisce
  56 (meno partial da mergeare). Bit-exact cross-blks (tol 0/0) + reference
  host fp32 PASS su tutti i casi.
- **Patch** submodule `ae5ad76` (dense.cu:1727-1766): knob in-process
  `g_lm_persist_blocks` (lab A/B) > env `PICO_LM_PERSIST_BLOCKS` >
  **regola candidata T04: 4×SM count rilevata a runtime** (`cudaDeviceGetAttribute`
  → 80 su Thor 20 SM) > fallback `kLmPersistBlocks=56` (rilevamento
  fallito = percorso bit-a-bit v0.14.0). Il valore è risolto su HOST e
  passato ai kernel come argomento `blks`: stride tile, stride partial e
  merge/resta coerenti per costruzione. Default effettivo su Thor: **80**.
  Il servizio live non è aggiornato (decisione deploy in T05).

### 3.4 QSA — Qwen Sparse Attention (10 layer, `qsa.cu`, 21878 righe)

- `kQsaSplits = 14` (common.cuh:137) — "Exact 2.0 waves on 14-SM Thor for
  dim3(14,2) = 28 CTAs": split-KV decode/verify (qsa.cu:7528).
- `kQsaSplitsT1 = 28` (qsa.cu:7701) — "Exact 4.0 waves ... dim3(28,2) = 56
  CTAs (0 extra VRAM vs B*8*14)": percorso t1 (tree/verify).
- Tree-verify batch: `PICO_QSA_VER_SPLITS` default **7**, whitelist
  {1,2,3,4,7,14} (qsa.cu:20880-20903); scratch `split_o [T,16,kQsaSplits,256]`.
- `kTokPerCta = 56` (qsa.cu:3810) — altra rigidezza 4×14.
- **Evidenza Fase 6**: `PICO_QSA_VER_SPLITS=14` end-to-end = nessun effetto
  (i kernel t1 usano ~10.9 KiB SMEM → 6+ CTA/SM; la quantizzazione a onde non
  è il collo di bottiglia per griglie 14–56 CTA). Candidati T04: 10/20 e
  alternative giustificate, con whitelist/template/dispatch/scratch coerenti.
- **Esito T04** (2026-12-27, `lab_qsa.cu`, superfici t1/shkv/tree; campaign
  canoniche warm-clock reps 7: t1 `results/20261227T134953Z-qsa`, shkv
  `…134955Z-qsa`, tree `…134535Z-qsa`; A/B alternati reps 9: t1 B=8/4097
  `…134611Z`, t1 B=8/511 `…134612Z`, t1 B=1/511 `…135751Z`, shkv `…134613Z`,
  tree `…134614Z`; sanity post-patch `…135806Z`; ref host fp32 + base-cmp +
  top-1 100% su tutte le configurazioni):

  Mediane (ms, clock warm — vedi harness.md §3.1 per l'anomalia clock-drop):

  | Configurazione | S=1 | S=7 | S=10 | S=14 | S=20 | S=28 |
  |---|---|---|---|---|---|---|
  | t1 B=1 pos0=511 (dense) | 0.0515 | 0.0179 | **0.0164** | 0.0179 | 0.0163 (cv!) | 0.0174 |
  | t1 B=1 pos0=4097 (sparse) | 0.1833 | 0.0390 | 0.0304 | 0.0319 | 0.0264 | **0.0261** |
  | t1 B=8 pos0=511 (dense) | 0.0541 | **0.0406** | 0.0416 | 0.0468 | 0.0486 | 0.0628 |
  | t1 B=8 pos0=4097 (sparse) | 0.1888 | 0.1067 | **0.0978** | 0.1100 | 0.1091 | 0.1172 |
  | shkv U=512 B=8 blk=8 | 0.3688 | 0.3194 | **0.3153** | 0.3440 | 0.3838 | — |
  | shkv U=0 (dense) | 0.3573 | 0.3166 | **0.3113** | 0.3415 | 0.3830 | — |
  | tree U=512 B=8 blk=8 | 0.4003 | 0.3313 | **0.3218** | 0.3574 | — | — |

  A/B (9 rep, ordine alternato, equivalenza PASS): t1 B=8/4097 S=10
  **−9.4%** (0.0962 vs 0.1062); t1 B=8/511 S=10 +2.9% (regressione dense,
  confermato); t1 B=1/511 S=28 +7.3/+8.1% vs S=10 (ab-vs bit-identico
  max|d|=0); shkv S=10 −1.9%; tree S=10 −2.6%.

- **Verdetto**: S=10 = candidato stabile (verify −1.3…−2.9%; t1 B≥2 sparse
  −8.3/−9.4%); S=14 = peggior fallback ovunque; S=28 = default B=1
  long-context confermato (−14% vs S=10 a pos0=4097); S=7 = best B=8 dense;
  S=1 = 2–3× peggiore ovunque (ancora di correttezza).
- **Spiegazione (wave quantization, t1)**: griglia t1_2w = 2·S·B CTA,
  `launch_bounds(128,4)` → 4 CTA/SM → onda di 80 CTA. B=8: S=7 = 112 CTA =
  1.4 onde (coda sprecona); S=10 = 160 = 2.0 onde esatte (vince −9%);
  S=14 = 224 = 2.8 (peggiore); S=20 = 320 = 4.0 (merge overhead). B=1:
  2·S CTA ≪ 80 → più split aiutano fino al costo di merge (S=20/28 vincono
  a contesto lungo). Tensione con Fase 6: l'effetto a livello kernel è reale
  a B≥2 ma Fase 6 (knob end-to-end 7→14) non aveva mostrato effetti su
  decode tok/s → il kernel QSA è una frazione piccola del decode; T05 deve
  validare end-to-end prima di promuovere.
- **Patch** submodule (qsa.cu, questo commit): whitelist `PICO_QSA_VER_SPLITS`
  estesa a {1,2,3,4,7,**10**,14} su entrambe le path verify (tree `sp_tr` +
  smallt `sp_ver`) con `cudaFuncSetAttribute` MaxDynamicSharedMemorySize per
  `k_qsa_attn_tree_split1_batch<10>` / `k_qsa_attn_sharedkv_mma_split1_batch<10>`
  e `case 10` nei due switch; percorso blk==1: nuovo ramo `b_splits == 10`
  (4w32/2w/mma `<10>` + `split2<10>`) che **corregge il trap**
  `PICO_QSA_BSPLITS=10` → `<kQsaSplits=14>` silenzioso; `qsa_register_pdl`:
  `split2<10>` (mod_bit 2) + carveout `4w32<10>`. **Default invariati**
  (7 verify; 14 t1 B≥2; 28 B=1): stesso schema del patch DFlash2.
  Knob: `PICO_QSA_VER_SPLITS=10`, `PICO_QSA_BSPLITS=10`.
- **Scratch coerente**: `split_o`/`split_ml` dimensionati
  `kMaxSlots*kDfBlock*kQsaQHeads*kQsaSplits(14)*kQsaHeadDim` (engine.cu:778)
  con stride SPLITS nel kernel → S=10 (e qualsiasi S≤28 nel percorso t1)
  senza riallocazioni. Nessun valore non supportato residuo: le whitelist
  coprono {1,2,3,4,7,10,14} (verify) e {7,10,14,28} (t1 via env).
- **Limitazioni**: microbenchmark per-kernel (non end-to-end); unions
  riempite direttamente dal banco (nessun builder hist/topk) → il rumore
  residuo è solo l'ordine di accumulo fp32 ai confini di split, assorbito
  da `tol_ab` 0.016/0.01 (ab-vs max|d| ≤ 0.25 su output bf16 di magnitudine
  ~128 = 1 ULP, rms ~1e-3; i kernel attn split sono atomic-free →
  deterministici a parità di S); max_ctx 4608 nel banco vs 256K nel
  servizio (la superficie sparse usa pos0=4097 ≈ regime kIdxBudget=2048).

### 3.5 DFlash2 drafter (`dflash2.cu`, 1767 righe)

- `kDfSplits = 14` (common.cuh:138) — "Exact 2.0 waves on 14-SM Thor for
  dim3(14,2) = 28 CTAs": percorso split1 non-batch.
- Percorso **batch** (quello del servizio, batch kernel): `pick_df_batch_splits(B)` default
  **7** → 7×2 KV head = 14 CTA/slot ("exact B.0 full waves on 14-SM Thor &
  2x less split_o"); whitelist {1,2,3,4,7,14}; env `PICO_DF_SPLITS`
  (dflash2.cu:1044-1073). Workspace `split_o [8*16*kDfSplits*128]` FP32.
- Costanti: `kDfWindow=2048`, `kDfRingCap=2064`, `kDfBlock=8` (1 anchor + 7
  draft), `kDfQHeads=16`, `kDfKVHeads=2`, head dim 128.
- **Misura T01 (microbench, 2026-12-27, `results/smoke-t01/`)**: kernel batch
  split-attention a finestra piena (pa=2047): S=14 vs S=7 mediana −13.5% (B=1,
  0.0373 vs 0.0431 ms) e −10.1% (B=4, A/B alternato); equivalenza numerica
  PASS; occupancy misurata split1_batch = 3 block/SM (256t), split2 = 12 block/SM.
- **Tensione con Fase 6**: il knob end-to-end 7→14 non aveva effetto
  (decode tok/s). Il microbenchmark mostra un delta di kernel ma il kernel è
  una frazione piccola del decode → T04 deve quantificare il peso della
  componente e non promettere end-to-end.

### 3.6 Altri kernel con geometrie rigide (inventario esteso)

- `hc4.cu` (HC4/MLP): 68 CTA "1.0 single wave on 14 SMs" (515, 1112); 48 CTA
  (806); "Exact-14-SM-Wave 16×7=112 CTAs" (1887); Split-K dim3(7,2)=14 CTA
  (6196); 56 CTA = 4×14 (6317); Wave-4C persistent 14-SM (6577);
  `n_ctas <= 14` fuse silu (6903, 7829); 3 CTAs/SM su 14 SM (5052).
- `engine.cu:7289`:LM head "64 tiles across 56 CTAs".
- `ple.cu`, `vision.cu`, `kv_l2_cache.cu`: nessuna costante 14-SM dedicata
  rilevata da grep (verifica completa in T05 se servisse).

**Classificazione T04 (#33 item 5, 2026-12-27)** — inventario esteso delle
geometrie rigide residue e decisione sui test limitati:

| Geometria | File:riga | Classificazione | Test |
|---|---|---|---|
| `kLmPersistBlocks=56` (4×14) | dense.cu:1727 | costante wave LM head | **fatto** (§3.3): regola runtime 4×SM → 80 su Thor |
| `k_fp8_lmhead_m1_argmax_v8` 56 CTA persistent | dense.cu:1807 | **morto**: definito + PDL-registered (dense.cu:2335) ma mai launchato | nessuno — candidato rimozione upstream |
| `k_argmax_m1_stage1` <<<28,256>>> + stage2 | dense.cu:6576-6582 | fast path M=1 (28=2×14); 256t, risorse ~0 → una wave su 20 SM anche a 28 CTA; kernel µs-scale | nessuno — frazione trascurabile vs LM head |
| `kTopKBlocks=64` / `kFastTopKBlocks=128` | dense.cu:4826-4827 | sampler top-K: grid (64/128, M), 512/32t; chunk = ceil(V/blocks) shape-derived; una volta per step | nessuno — non wave-bound |
| `k_topk_radix_stage1` n_splits=ceil(V/8192)=31 | dense.cu:4376-4388 | shape-derived (tile 8192 colonne, V=248320) | nessuno |
| QSA idx-score `dim3(56,B)` | qsa.cu:20872+, 20954, 21053 | 56=4×14 legacy; **grid-stride loop** → corretto a ogni valore; B=1: 56 CTA × 128t, smem 2 KiB → capienza ≫ 56 → una wave, non wave-bound | nessuno — kernel piccolo vs attn (µs vs 0.1–0.4 ms) |
| `k_qsa_idx_tcgen05_filter_v2/v3/v4`, `kTokPerCta`=32/64/56 | qsa.cu:3406/3796/4277 | costanti di **block-layout** (un thread per token; `launch_bounds(320/576/960,1)` = 1 CTA/SM per la pipeline tcgen05/TMEM); grid ceil(tc/kTokPerCta) ≤ 2 CTA | nessuno — pipeline tcgen05, non knob wave |
| `kQsaSplitsT1=28` | qsa.cu:7701 | costante wave t1 decode | **fatto** (§3.4): best B=1 long-context, default confermato |
| hc4.cu grids (kHidden/64, /32, /16; T·kHC; n_down_ctas; kHCRank/4) | hc4.cu:2656-2790 | shape-derived (kHidden=4096 → 64/128/256 CTA): non costanti wave arbitrarie | nessuno — HC4 coperto da epic precedenti |
| engine self-test (`run_kernel_selftests`) | engine.cu / main.cu:744 | test kernel PTX (non geometria di production) | n/a |

Conclusione: le uniche geometrie **wave-bound** residue erano già coperte dai
patch T04 (LM head, QSA splits, DFlash2 splits); tutto il resto è
shape-derived, block-layout, morto o sotto-soglia di impatto.

## 4. Risorse misurate da ptxas (v0.14.0, sm_110a, `-Xptxas -v`)

Log completi in `experiments/20sm/build/ptxas/*.ptxas.log` (generati 2026-12-27).

| Kernel | Reg | SMEM statica | Spill | Note occupanza |
|---|---|---|---|---|
| `k_df_sliding_attn_mma_split1_batch_s<14>` | 71 | 28688 B | 0 | 256t×71 = 18176 reg → **3 CTA/SM** (coerente con l'occupancy misurata dal lab: 3) |
| `k_df_sliding_attn_split2_s<14>` | 40 | — | 0 | 12 CTA/SM (128t, quasi zero risorse) |
| `k_gdn_inter_chunk_tcgen05_v2_wave1_2p5` | **224** | 0 statica (dyn 216.1 KiB) | 0 | 256t×224 = 57344 reg ≤ 65536 → **1 CTA/SM** vincolato dai registri; conferma l'assunzione upstream |
| `k_gdn_inter_chunk_tcgen05_v2` (fallback 32 CTA) | **206** | 0 statica (dyn 80.06 KiB) | 0 | 128t×206 = 26368 reg; 2 CTA/SM = 52736 reg + 160 KiB SMEM → **compatibile 2 CTA/SM**, come dice il commento upstream |
| `k_moe_nvfp4_gate_up_nosmem_v8_persist<2,4,·>` | 118 | 1024 B | 0 | persist: la grid è il vincolo, non le risorse |
| `k_moe_nvfp4_down_nosmem_v8_persist<2,4,·>` | 98 | 1024 B | 0 | idem |
| `k_fp8_lmhead_mma_n128<8,3>` | 128 | 33440 B | 32 B store (minimi) | 256t×128 = 32768 → 2 CTA/SM register-wise |

Massimi per famiglia: dflash2 72 reg (0 kernel con spill), gdn 224 reg (4 con
spill), moe_nvfp4 158 reg (0 spill), qsa 168 reg (20 con spill), dense 255 reg
(10 con spill). I kernel con spill sono per la maggior parte percorsi alternativi
(filter/flash QSA, split-k dense); i percorsi attivi non spillano tranne
`k_fp8_lmhead_mma_n128` (spill trascurabile, 20–32 B).

Dati chiave per T02: la variante wave1_2p5 è 1 CTA/SM **per i registri** (224
× 256 = 57344 = 87% di 65536; due CTA non starebbero) — quindi 14 CTA
occupano 14 SM interi;
il fallback V2 da 32 CTA a 128 t con 80 KiB SMEM è il candidato 2 CTA/SM.

## 5. Note metodologiche (CTA ≠ SM, busy ≠ occupancy)

1. I commenti upstream "exact N waves on 14-SM Thor" assumono **1 CTA/SM**;
   l'occupazione reale misurata (es. split1_batch df2: 3 block/SM) rende
   irrilevante la quantizzazione a onde per le griglie piccole (Fase 6,
   conferma independently su qsa t1: ~10.9 KiB SMEM → 6+ CTA/SM).
2. Dove la geometria conta davvero è nei kernel **tcgen05/TMEM-saturanti**
   (GDN wave1_2p5 512 col, MoE small experts 480 col, HC4 512 col): lì
   1 CTA/SM è reale e il numero di CTA = numero di SM occupati.
3. "GPU busy" del servizio ≠ occupazione: il lab misura per kernel con CUDA
   events e separa microbenchmark da TTFT/decode end-to-end.

## 6. Riferimenti storici

- `docs/test-report-phase6.md` (2026-12-20): calibrazione split 7→14 su Pico
  0.10 BF16, risultato negativo end-to-end, Fase 6b (patch costanti + rebuild)
  non eseguita. **Questa epic ne è il seguito**: kernel persistenti v0.14
  ricalibrati per 20 SM con microbenchmark isolati.
- Issue #21 (Pico v0.14.0 baseline) e #26 (Jetson AI Lab benchmark): baseline
  live e protocollo campagna precedenti (evitare duplicazioni: qui solo
  microbenchmark di kernel + report comparativo).