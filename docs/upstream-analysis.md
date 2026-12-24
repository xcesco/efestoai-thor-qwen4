# Analisi repository upstream — tu95/pico-thor-qwen4

> Release analizzata: **v0.10.0**, commit tag `8368e682fce932d7fea9ef4052ffd176e54fd3f8`
> (HEAD `main` al momento del clone: `8368e68` "release: v0.10.0 — server-side single-SSE Pi Agent bench…").
> Clone locale in `upstream/pico-thor-qwen4/` (git submodule candidato, revisione da fissare).

## 1. Architettura del motore

Motore di inferenza LLM **monolitico, scritto interamente in CUDA C++20 / PTX inline**, zero dipendenze Python/PyTorch a runtime. Un solo binario `build/pico-qwen4` contiene:

- **Loader pesi**: `src/safetensors.cpp` + `src/weights.cu` — caricamento diretto di HF safetensors grezzi, zero conversione di formato. Supporta NVFP4 (moe_nvfp4), BF16 dense, LoRA opzionale.
- **Kernel CUDA** (`src/kernels/`):
  - `dense.cu` — GEMM dense (FP8/BF16, mma m16n8k16, tcgen05), argmax/top-k, lm_head persist N_TILE=128.
  - `moe_nvfp4.cu` — MoE NVFP4 grouped GEMM (Mode 9 Hybrid), work-queue persistente, TMA.
  - `gdn.cu` — Gated DeltaNet (state-space ricorrente) con kernel tcgen05 persistenti.
  - `qsa.cu` — Quantum/Sparse Attention (indicizzatore BF16 lossless), split-k attention.
  - `hc4.cu` — hyper-connection 4-stream.
  - `ple.cu` — Position-Lookup Embedding (n-gram, cache su disco).
  - `dflash2.cu` — drafter speculativo DFlash2 (draft + verify, DDTree pairwise).
  - `vision.cu` — encoder visivo BF16 27 layer (ViT nativo, Qwen4 multimodale).
- **Engine** (`src/engine.cu`, ~8000+ righe): orchestrazione slot, KV cache (FP8/BF16), prefix cache, CUDA Graph, scheduler, self-test integrati.
- **KV L2 cache** (`src/kv_l2_cache.cu`): prefisso L2 opzionale in RAM GPU (`--kv-ram-cache-gb`).
- **Speculative tree** (`src/spec_tree.hpp`): P1 vocab dynamic (5 slice), P2 suffix automaton (depth 15, N=16), P3 dynamic width calibrato su Thor.
- **HTTP server** (`src/http/`): API OpenAI (Chat/Completions/Responses), Anthropic Messages + count_tokens, SGLang endpoints, Prometheus `/metrics`, SSE, web dashboard embedded (`web/`), tokenizer nativo C++ (tiktoken.model), vision preprocessor nativo.
- **Anti-loop guardrails** (`src/antiloop.hpp`): DRY + ThinkLoopGuard.

## 2. Opzioni CLI reali (da `src/main.cu`, non inventate)

```
--model <dir>            directory safetensors modello target
--dflash2 <dir>           directory drafter DFlash2
--lora <dir>             LoRA opzionale (non usato in questa fase)
--no-dflash / --no-vision
--dense-dtype {fp8,bf16} / --kv-dtype {fp8,bf16}
--max-slots N (≤8) / --max-context N
--kv-ram-cache-gb N / --kv-ram-min-tokens N
--test-kernels           self-test kernel standalone (NO modello richiesto)
--test-prefix-cache      test prefix cache (richiede modello)
--test-parity            test parity speculativo (richiede modello)
--test-batch4/--test-batch8/--test-mixed-agent
--profile / --bench / --max-tokens / --prompt-ids / --prompt-file
--serve-sock / --serve-http --host --port --alias --web-dir --api-key
```

Test unitari host-only nel Makefile upstream: `test-loader` (safetensors + PLE disk reader), `test-antiloop`, `test-spec-tree`; più `tests/test_cpp_tokenizer.cpp`, `tests/test_sglang_api.py`.

## 3. Dipendenze di compilazione e runtime

| Dipendenza | Uso | Nota Jetson |
|---|---|---|
| nvcc + CUDA 13.x (`sm_110a`) | compilazione kernel | host ha CUDA 13.2 → **OK** |
| g++ C++20 + OpenMP | HTTP/tokenizer | host g++ 13.3 → **OK** |
| libcublas / libcublasLt 13.x | GEMM | host 13.4.1.3 (upstream release usa 13.11.0.59) → da verificare a build/runtime |
| libcudart 13 | runtime | host OK |
| libcuda (driver) | API driver | **Differenza chiave**: upstream bundle `cuda13/compat/libcuda.so.1.1` (620.81, user-mode compat per DRIVE OS con driver CUDA 12.x). Su Jetson si usa il libcuda di L4T (OpenRM, driver 595.113). **Il compat DRIVE NON va usato su Jetson** (vincolo operativo + rischio R-02). |
| third_party header-only | `httplib.h`, `json.hpp`, `stb_image.h` | vendored, nessuna azione |
| HugePages (`ensure_hugepages.sh`) | tuning memoria DRIVE OS | su Jetson la memoria è unificata e gestita da L4T; **non toccare** (vincolo). Da verificare se il motore funziona senza. |

## 4. Elementi specifici di DRIVE OS e parametri fissati nel codice

1. **Dimensioni delle griglie calibrate su 14 SM** (`src/common.cuh:137-138`):
   - `kQsaSplits = 14`, `kDfSplits = 14` — "Exact 2.0 waves on 14-SM Thor for dim3(14,2)=28 CTAs".
   - `kQsaSplitsT1 = 28` (qsa.cu:7697) — "Exact 4.0 waves on 14-SM Thor".
   - Avvii dei kernel con dimensioni fisse `<<<56,256>>>` (4 wave × 14 SM), `<<<14,128>>>` (1 CTA/SM per serializzazione `tcgen05.alloc`), `<<<dim3(56,B),128>>>`, `<<<28,256>>>` in `moe_nvfp4.cu`, `gdn.cu`, `qsa.cu`, `dense.cu`.
   - **Odino ha 20 SM.** Le grid restano funzionalmente corrette (i kernel persistenti distribuiscono il lavoro via grid-stride/indici di tile), ma la quantizzazione delle wave cambia → da ricalibrare in Fase 6, mai per prime.
2. **L2 persisting**: `pico_ensure_persisting_l2` richiede 18 MiB ("Thor sm_110a has 18 MiB persistingL2CacheMaxSize") ma legge dinamicamente `prop.persistingL2CacheMaxSize` e limita il valore → su Jetson (24 MiB max, 32 MiB L2 totale) il codice si adatta già; valuta estensione a 24 MiB in Fase 6.
3. **Shared memory**: kernel MoE usano 167936 B (164 KiB) — entro il limite opt-in Jetson (227 KiB) → OK.
4. **Setup script** (`scripts/setup_cuda13_thor.sh`): scarica tarball GitHub Release (runtime compat DRIVE + binario prebuilt sm_110a). **Non adatto a Jetson**: noi compiliamo da sorgente con toolchain host/container. Lo script resta un riferimento, non viene eseguito.
5. **`install_service.sh` / systemd**: non usato (vincolo: no modifiche systemd; useremo Docker).
6. **Hugepages**: `ensure_hugepages.sh` scrive `/proc/sys/vm/nr_hugepages` — **non eseguito** (vincolo). Da verificare se il motore parte senza (la doc dice "Mandatory on DRIVE OS RT kernels" per il nvmap page pool; su Jetson L4T la gestione memoria è diversa).
7. PTX inline: 612 blocchi `asm`, con `tcgen05.*` (tensor memory Blackwell), `cp.async.*`, `mma.*` (f16/bf16/tf32/e4m3) — tutti supportati da `sm_110a` con CUDA 13.2.

## 5. Memoria: stima fabbisogno

- Pesi NVFP4 RadixArk: ~46.9 GB su disco (11 shard). Il doc DRIVE indica "GPU carveout ~23 GiB" per il tier 4×262K: il modello viene caricato in memoria unificata con parte dei pesi/indici in carveout GPU. Su Jetson (memoria unificata, nessun carveout separato) il processo allocherà ~pesi + KV cache + workspace (`kFp8ScratchBytes` 368 MiB, `kSharedBigBytes` 960 MiB).
- KV cache: FP8 ≈ 10.3 KiB/token su 10 layer QSA; 4 slot × 262144 token ≈ 10.8 GB in FP8.
- **Impatto**: con vLLM attivo (~81 GB occupati) la fase 3 non è eseguibile subito → finestra dedicata richiesta (rischio R-03).

## 6. Differenze attese Jetson vs DRIVE Thor (sintesi)

| Aspetto | DRIVE Thor (upstream) | Jetson AGX Thor T5000 (Odino) |
|---|---|---|
| SM | 14 | **20** |
| Memoria | 64 GiB | 122.7 GiB unificata |
| L2 | 18 MiB persist max | 32 MiB L2, 24 MiB persist max |
| Driver | CUDA 12.x + compat 620.81 bundle | L4T OpenRM 595.113 nativo |
| HugePages | necessarie (nvmap pool) | da verificare, prob. non necessarie |
| CUDA toolkit release | 13.5.1 bundle | 13.2 host (nvcc supporta sm_110a) |
| cuBLAS release | 13.11.0.59 bundle | 13.4.1.3 host |

## 7. Licenza

Upstream: vedi `LICENSE` (1070 B) e `THIRD_PARTY_LICENSES` nel repo — licenza da conservare integralmente, con attribuzioni nel nostro README.