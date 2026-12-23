# Experiment — Riduzione immagine Docker mediante pruning CUDA/cuBLAS (issue #14)

**Run-id:** `cuda-pruning-20261223` · **Data:** 2026-12-23 · **Host:** Odino
(Jetson AGX Thor T5000, driver 595.113, CUDA host 13.5)
**Branch:** `experiment/thor-cuda-library-pruning` · **Worktree:**
`/home/odino/git/pico-qwen4-exp-cuda` · **Agente:** `impl-cuda14`
**Baseline:** `xcesco/efestoai-thor-qwen4:1.0.0` (`edfc1d670a40`, v0.12.0 /
`6b747da`, build sha `2b0d0cf`)

## 1. Obiettivo e criteri di accettazione

Specializzare le librerie CUDA/cuBLAS dell'immagine di produzione per il
target reale (Jetson AGX Thor T5000 = SM110) e misurarne il beneficio in
dimensione **senza regressioni** funzionali, qualitative o prestazionali.
Risultati negativi documentati. Criteri dell'issue:

- riduzione ≥ 20% della dimensione **estratta** vs B00 (download compresso
  riportato separatamente);
- gate kernel + parity/suite/API/streaming/tools/reasoning/structured
  output/Claude Code/multimodal/security;
- checkpoint/DFlash2/LoRA/dtype/8 slot/262144 ctx/vision invariati;
- conferma MoE prefill **mode 9** + cuBLASLt **13.11.0.59**;
- 256K, concurrency 1/2/4/8, stress 8×256K, TTFT/TPOT/prefill/decode,
  drafter acceptance, memoria, cold/warm start, crash/restart;
- nessuna auto-promozione; verifica indipendente separata.

## 2. Varianti

| Variants | Link | nvprune cublas | nvprune cublasLt | Image id |
|---|---|---|---|---|
| B00 | dynamic | — | — | `edfc1d670a40` |
| C01 | static | none | none | `5492a1d5ddcd` |
| C02 | static | sm_110+sm_110a | none | `53818a66d908` |
| C03 | static | none | sm_110+sm_110a | `bd64bb3925ab` |
| C04 | static | sm_110+sm_110a | sm_110+sm_110a | `b0243b93c7c7` |

Dettaglio completo in `candidates.csv`. Tutti i candidati buildati dallo
stesso Dockerfile multi-stage (layer di compilazione shared in cache;
link/strip/staging per-variante) con `BUILD_SHA=7ab635e`.

## 3. Metodo

### 3.1 Inventario architetture (`architecture-inventory.txt`)

- `libcublas.so.13` (59,361,560 B): 1352 ELF, sm_75…sm_120 — 192 cubin
  sm_110 su Thor.
- `libcublasLt.so.13` (619,653,896 B): 5256 ELF, 14 architetture; **1009
  cubin sm_110 vs 3 sm_110a**; PTX solo compute_120 (inutile su CC 11.0).
- Thor T5000 = CC 11.0: cubin compatibili solo sm_110/sm_110a (stessa
  family). Decisione: target nvprune = **{sm_110, sm_110a}** — cuBLASLt
  ha 1009 euristiche sm_110 vs 3 sm_110a, therefore conservare entrambi.
- nvprune accetta solo static library/relocatable object (non .so): da qui
  la necessità del **static link** per i candidati.
- Librerie statiche nel toolkit CUDA 13.5.1: `libcublas_static.a`
  125,485,776 B; `libcublasLt_static.a` 929,233,282 B.

### 3.2 Dockerfile (multi-stage, BuildKit)

- Stage `builder`: compilazione dei 20 object dell'engine in un layer
  condiviso (cache BuildKit tra varianti); copia delle `.a` in `/static`;
  `nvprune -gencode arch=compute_110,code=sm_110 -gencode
  arch=compute_110a,code=sm_110a` su `libcublas_static.a` /
  `libcublasLt_static.a` quando `PRUNE_CUBLAS`/`PRUNE_LT` ≠ `none`; link
  statico (`make qwen4 LDFLAGS=… --start-group <Lt> <cublas> libculibos.a
  --end-group -lcuda -lcudart -lpthread -lgomp`) o dinamico (invariato);
  `strip --strip-all` sul binario per i candidati statici.
- Stage `runtime`: per i candidati statici vengono staged **solo**
  `libcudart.so.13` (802,096 B) + engine; per B00 invariato
  (cudart+cublas+cublasLt).
- `libculibos.a` (31,322 B) necessario dentro il `--start-group`
  (`culibosLoadLibrary`/`culibosGetProcAddress`); annotato in inventory.
- ARG `LINK_MODE`/`PRUNE_CUBLAS`/`PRUNE_LT` ri-dichiarati **dentro** lo
  stage builder (fix: gli ARG pre-`FROM` non sono visibili nelle RUN).

### 3.3 Misura dimensioni (docker 29.1.3, containerd store)

Metrica omogenea per tutte le immagini via `scripts/exp-measure-image.sh`:

- **estratta** = `du -sx --block-size=1 /` dentro il container;
- **compressa** = `docker image inspect .Size` (= somma layer del manifest
  arm64, download Hub);
- breakdown: `du` di `/usr/local/cuda/lib64`, `/opt/pico`, size del
  binario engine, `ldd`.

Nota: `baseline.json` riporta anche il du del container **live** B00
(824,479,744 B, include il writable layer); la misura comparativa usa il
container pulito (824,299,520 B) per tutte e cinque le immagini.

## 4. Risultati dimensioni (`image-sizes.csv`)

| Variants | Binario engine (strip) | Estratta (du) | Δ estratta vs B00 | Compressa | Δ compressa |
|---|---|---|---|---|---|
| B00 | 23,847,024 | 824,299,520 | — | 555,590,776 | — |
| C01 | 633,411,728 | 754,843,648 | **−8.43%** | 511,585,005 | −7.92% |
| C02 | 629,020,816 | 750,452,736 | **−8.96%** | 507,229,471 | −8.70% |
| C03 | 509,221,008 | 630,652,928 | **−23.49%** | 388,240,542 | −30.12% |
| C04 | 504,830,096 | 626,262,016 | **−24.02%** | 383,883,039 | −30.91% |

### 4.1 Analisi

- Il **static link da solo** (C01) vale solo −8.4%: elimina le `.so` dal
  runtime ma l'engine incorpora l'intero device code multi-arch
  (`.nv_fatbin` = 175,928,400 B) più le tabelle host.
- Il **pruning è il fattore decisivo**: C03 (cublasLt pruned) porta
  `.nv_fatbin` a 51,798,192 B; C04 (entrambi) a 47,409,840 B.
- `.data` (139.7 MB) e `.cask_resource` (133.4 MB) sono **identiche** in
  tutte le varianti statiche (tabelle host, arch-invarianti): il pruning
  agisce solo su `.nv_fatbin`.
- C01/C02 **non** raggiungono il criterio ≥20% (risultato negativo
  documentato): senza pruning di cublasLt la riduzione si arrestano a
  ~8–9%.
- C03 vs C04: −23.49% vs −24.02% (estratta); il pruning di libcublas
  aggiunge ~0.5 punti. C04 è il candidato migliore su entrambe le metriche.
- Compresso (download): C04 −30.91% — beneficio maggiore del criterio
  perché la compressione zstd penalizza di più il device code multi-arch.

### 4.2 Criterio ≥20% (estratta)

| Variants | Δ estratta | Criterio ≥20% |
|---|---|---|
| C01 | −8.43% | ✗ |
| C02 | −8.96% | ✗ |
| C03 | −23.49% | ✓ |
| C04 | −24.02% | ✓ |

## 5. Conferme functional-invarianti

- Checkpoint/DFlash2/LoRA/dtype/slot/ctx/vision: invariati per
  costruzione (stessi `/models`, stesso entrypoint, stessa config
  compose): boot log C04 = `8 slots x 262144 ctx`, vision encoder 27L ViT
  BF16 851.8 MiB, LoRA abliteration 26L, weights 21.34 GiB GPU.
- **cuBLASLt 13.11.0.59 + MoE prefill mode 9**: la libcublasLt statica
  proviene dallo stesso toolkit CUDA 13.5.1 (stessa `cublasLtGetVersion()`
  = 131100 ≥ soglia 130400 di `dense.cu:5690-5691`); la selezione mode 9
  è l'auto-default (`moe_nvfp4.cu:6828-6840`) — nessun env forzato.
  Evidenza runtime: gate kernel C04 con `moe_tcgen05_nvfp4` e grouped
  NVFP4 PASS (79/79).
- Gate kernel senza modello (`scripts/test-engine.sh --docker`):
  **PASS=79 FAIL=0 su tutti e quattro** i candidati (`gate-c0*.log`).

## 6. Finestre di test GPU (evidence)

_Pianificate: C04 full, B00 paired re-run, C03 full, C01/C02 reduced
(parity + prefix-cache), rollback finale su `runtime`._

| Finestra | Image | Esito | Evidence |
|---|---|---|---|
| gate kernel ×4 | c01–c04 | 79 PASS / 0 FAIL | `gate-c0*.log` |
| C04 full (suite + t09 campaign) | exp-c04 | _in corso_ | `c04-suite.log`, `c04-campaign/` |
| B00 paired re-run | runtime | _da eseguire_ | |
| C03 full | exp-c03 | _da eseguire_ | |
| C01/C02 reduced | exp-c01/c02 | _da eseguire_ | |
| rollback + health/smoke | runtime | _da eseguire_ | |

## 7. Limitazioni e rischi

- nvprune scarta il PTX compute_120: su Thor è inerte (CC 11.0 < 12.0),
  ma una futura GPU sm_120+ richiederebbe rebuild con quel target.
- Le tabelle host (`.data` + `.cask_resource` ≈ 273 MB) dominano il
  residuo: oltre il pruning l'ulteriore margine è limitato senza
  changes nel sorgente dell'engine.
- Static link: le euristiche cuBLASLt selezionano cubin sm_110/sm_110a
  (conservati); nessun altro target è raggiungibile da Thor.
- `libculibos.a` va linkato esplicitamente (dipendenza non ovvia del
  link statico).

## 8. Raccomandazione

_C04 (static + entrambi pruned sm_110+sm_110a + strip): −24.02% estratta
/ −30.91% compressa, criterio ≥20% soddisfatto, gate 79/79, parità
funzionale da completare con le finestre GPU._ Promozione a `runtime`
soggetta a esito delle finestre + verifica indipendente + approvazione.

## 9. Riproduzione

```bash
cd /home/odino/git/pico-qwen4-exp-cuda
docker build --target runtime \
  --build-arg LINK_MODE=static \
  --build-arg PRUNE_CUBLAS=sm110 --build-arg PRUNE_LT=sm110 \
  --build-arg IMAGE_VERSION=1.0.0-exp-c04 \
  --build-arg BUILD_SHA=7ab635e \
  -t efestoai-thor-qwen4:exp-c04 .
./scripts/exp-measure-image.sh efestoai-thor-qwen4:exp-c04 <out-dir>
```

(B00: `LINK_MODE=dynamic` o Dockerfile upstream; C01: entrambi `none`;
C02: `PRUNE_CUBLAS=sm110 PRUNE_LT=none`; C03: `PRUNE_CUBLAS=none
PRUNE_LT=sm110`.)

## 10. Mappa evidenze

| File | Contenuto |
|---|---|
| `benchmarks/results/cuda-pruning-20261223/baseline.json` | metriche B00 + metodo |
| `…/architecture-inventory.txt` | inventario architetture/toolchain |
| `…/image-sizes.csv` | misure omogenee B00/C01–C04 |
| `…/candidates.csv` (reports/) | config di build per variante |
| `…/build-c0*.log`, `gate-c0*.log` | build e gate kernel |
| `…/c04-suite.log`, `…/c04-campaign/` | finestra C04 |
| `reports/cuda-library-pruning/candidates.csv` | tabella varianti |
| `reports/cuda-library-pruning/benchmarks.csv` | metriche campagne |
| `reports/cuda-library-pruning/validation-results.json` | esiti gate/suite |