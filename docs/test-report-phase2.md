# Report dei test Fase 2 — Validazione motore senza modello

> Data: 2026-12-19 · Piattaforma: Odino (Jetson AGX Thor T5000) · Upstream: pico-thor-qwen4 v0.10.0 (commit `8368e68`)
> Log grezzi: `benchmarks/results/20261219-phase2-engine/kernel-tests.log`

## Environment di build/test

| Componente | Valore |
|---|---|
| nvcc | CUDA 13.2.86 (toolkit host `/usr/local/cuda-13.2`) |
| gencode | `-gencode arch=compute_110a,code=sm_110a` (identica a upstream) |
| g++ | 13.3.0, C++20, OpenMP |
| cuBLAS | 13.4.1.3 (host) |
| libcuda | L4T OpenRM 595.113 (`/opt/nvidia/l4t-gpu-libs/openrm/libcuda.so.1`) — **nessun compat DRIVE usato** |
| GPU | NVIDIA Thor, 20 SM, cc 11.0, 122.7 GiB unificati |

## Risultati

### 1. Build da sorgenti — ✅ SUCCESSO

`make -j14` con toolchain host: binario `upstream/pico-thor-qwen4/build/pico-qwen4` (30 MB) prodotto senza errori. La build upstream (tarball release CUDA 13.5.1 + compat libcuda 620.81) **non è stata usata**: compilazione diretta su Jetson con CUDA 13.2, come da piano di porting (R-02 mitigato).

Dipendenze dinamiche verificate con `ldd`: `libcublas.so.13`, `libcublasLt.so.13`, `libcuda.so.1` (L4T), `libcudart.so.13`, `libgomp`, `libstdc++` — nessuna libreria DRIVE OS.

### 2. Self-test kernel sm_110a (`--test-kernels`) — ✅ 79/79 PASS, 0 FAIL

Eseguito standalone (nessun modello richiesto). Coperture verificate nel log:

- Conversioni NVFP4: `cvt.rn.f16x2.e2m1x2`, `ue4m3_to_f16x2` esatte.
- GEMM BF16/FP8 mma (smallm, splitk, batch, grid-split) — max_err=0 dove dichiarato "exact".
- GDN Tensor Core WY (T=256/100/8/5), wy16_tree — exact vs serial.
- QSA dense/sparse tcgen05, small_sharedkv, tree_vs_linear (max_err ≤ 9.8e-4 vs FP32 ref, tk_diff=0).
- QSA indexer tiled: 100% bit-exact top-512 vs full BF16 (pos=70000).
- NVFP4 fused (3way/silu_gu/lm_head, M=28) — exact.
- HC4 mix decode (T=1..64) vs CPU FP32 ref.
- Vision: pos-embed bilinear, flash-attn BF16, scatter HC4, M-RoPE 2-immagini — exact.
- Penalties batch (DRY+spec) vs CPU ref.

Il conteggio 79 coincide con il numero atteso dalla release upstream ("79 sm_110a kernels").

### 3. Test unitari host-only — ✅

| Test | Esito |
|---|---|
| `make test-antiloop` | **38 passed, 0 failed** |
| `make test-spec-tree` | **ALL PASSED** (P1 draft vocab, P2 suffix automaton, P2+P3 tree fusion/width: max_d=15, pick_high=16, pick_easy_b6=10) |
| `make test-loader` | **PASS** — vedi sotto |

### 4. Test loader con checkpoint reali — ✅

Il test loader upstream cerca i pesi in `../qwen4-weights/Qwen4-35B-A3B-NVFP4`; è stato creato un symlink verso `models/` del progetto (nessuna modifica al codice upstream).

Esito:
```
target: 11 shards, 124267 tensors
dflash2: 1 shards, 81 tensors
PLE init OK: shard_rows=1250028 weight_scale=0.005126953125
PLE lookup 6 tokens OK: mean_abs=0.196413 max_abs=0.984375
```

Conferma: il checkpoint **RadixArk/Qwen4-35B-A3B-NVFP4 (rev `b5e5f10`, 11 shard, ~46.9 GB)** è compatibile con il loader upstream (rischio R-07 risolto), così come il drafter DFlash2/DFlash2-Agent (81 tensor).

## Note e limitazioni

- La build è stata fatta con CUDA 13.2/cuBLAS 13.4.1 anziché 13.5.1/13.11 della release upstream: tutti i test kernel passano comunque (R-04 mitigato sperimentalmente per la parte kernel; la validazione end-to-end con modello resterà da fare in Fase 3).
- Nessun test che richieda il modello è stato eseguito in questa fase (caricamento pesi ~47 GB incompatibile con la RAM attualmente disponibile a causa dei servizi vLLM esistenti — rischio R-03).
- HugePages non configurate (vincolo operativo): i test senza modello non le richiedono.

## Prossimi passi

1. Fase 1: build Docker multi-stage (Dockerfile pronto da validare).
2. Fase 3: appena disponibile una finestra di memoria dedicata (vedi R-03), caricamento modello + `--test-parity` + `--test-prefix-cache`.