# Piano di porting — Pico-Thor-Qwen4 su Jetson AGX Thor T5000

> Strategia-guida: **minor numero possibile di modifiche al motore originale**.
> Ogni modifica è confinata in `patches/jetson-thor/` (quilt-style, applicato al submodule upstream) o in file di configurazione/infrastruttura del progetto.

## Principio

Il motore upstream è già scritto per Blackwell `sm_110a` e per la famiglia "Thor". Jetson AGX Thor T5000 condivide la stessa architettura GPU (SM110, tcgen05, memoria unificata). Le differenze note sono:

1. **Numero SM**: 14 (DRIVE, Assumption upstream) vs **20** (Odino, misurato).
2. **Stack driver**: compat libcuda 620.81 bundle (DRIVE) vs libcuda L4T OpenRM 595.113 (Jetson).
3. **Toolkit**: CUDA 13.5.1/cuBLAS 13.11 bundle vs CUDA 13.2/cuBLAS 13.4.1 host.
4. **Gestione memoria**: hugepages nvmap (DRIVE) vs unificata L4T (Jetson).

Nessuna di queste differisce a livello di ISA: il binario `sm_110a` è lo stesso. Il porting è quindi **di build/deploy/tuning**, non di riscrittura.

## Decisione di build

- **Build da sorgenti** con toolchain del container builder (CUDA 13.x aarch64), gencode `-gencode arch=compute_110a,code=sm_110a` (identica a upstream).
- **Non usare** il tarball runtime compat DRIVE (`cuda13/compat/libcuda.so`): nel container runtime si usa il libcuda iniettato da NVIDIA Container Toolkit (`--gpus`), che su Jetson monta il libcuda L4T corretto.
- cuBLAS: si tenta prima quello del toolkit CUDA del container builder (13.x); se l'host/container ha cuBLAS 13.4.1 e il codice usa API introdotte in 13.11, si valuta (a) pin di una versione cuBLAS ≥ richiesta nel builder, (b) patch minima. Verifica empirica in Fase 1/2.
- HugePages: **non configurate**. Il motore viene eseguito in container con memoria unificata L4T; si verifica empiricamente che `init` e i test passino senza `nr_hugepages`. Se si rileva una dipendenza reale, si documenta e si chiede autorizzazione (vincolo).

## Gestione sorgenti upstream

- `upstream/pico-thor-qwen4` come **git submodule** pinnato a `v0.10.0` (`8368e682fce932d7fea9ef4052ffd176e54fd3f8`).
- Patch specifiche Jetson in `patches/jetson-thor/*.patch`, applicate dal Dockerfile builder (o da `make build`) con `git apply`.
- Identificatori e commenti del codice in inglese (vincolo); documentazione in italiano.

## Calibrazione SM (Fase 6, solo dopo baseline)

Parametri candidati (tutti in `src/common.cuh` / `src/kernels/qsa.cu`):

| Parametro | Valore DRIVE (14 SM) | Candidato Jetson (20 SM) | Nota |
|---|---|---|---|
| `kQsaSplits` | 14 (2.0 wave, 28 CTA) | 20 (2.0 wave, 40 CTA) o 10 (1.0 wave) | da validare A/B |
| `kDfSplits` | 14 | 20 o 10 | idem |
| `kQsaSplitsT1` | 28 (4.0 wave, 56 CTA) | 20 (1.0 wave) o 40 | da validare A/B |
| grid `<<<56,…>>>` | 4 wave × 14 | 40 (2/SM) o 60 (3/SM) | i kernel persistenti usano work-queue: il conteggio esatto non è vincolante per la correttezza |
| grid `<<<14,…>>>` (tcgen05, 1 CTA/SM) | 14 | 20 | 1 CTA/SM obbligato per serializzazione tcgen05.alloc |
| `pico_ensure_persisting_l2` | 18 MiB | 24 MiB | il codice già clampa al max di device; estensione banale |

Regola: ogni variazione è un esperimento A/B con test di correttezza + benchmark riproducibile; se non riproducibile, resta documentata ma non promossa.

## Ordine di esecuzione delle fasi

1. **Fase 0** (questa): inventario, clone, analisi → documenti.
2. **Fase 1**: Dockerfile multi-stage (builder/runtime/benchmark) arm64; make build; immagine runtime senza Python.
3. **Fase 2**: test kernel standalone (`--test-kernels`), test loader/antiloop/spec-tree, CUDA graph, memoria — **senza modello**.
4. **Fase 3**: inferenza con modello (richiede finestra memoria dedicata — vedi R-03).
5. **Fase 4**: servizio HTTP su porta 8030 (localhost), test API/multimodali/agentici. *(dal 2026-12-21: servizio su porta 8000 — cut-over `qwen4`→Pico, `docs/switchover-qwen4-pico-20261221.md`)*
6. **Fase 5**: benchmark (kernel/motore/servizio/agentico), runner riproducibile, report HTML.
7. **Fase 6**: ottimizzazione T5000 (calibrazione SM ecc.), solo A/B verificati.
8. **Fase 7**: confronto vLLM (configurazioni KD03/R20 del progetto Agentic LLM on Thor), solo con finestre dedicate.

## Criteri di non-regressione

- I test di correttezza upstream (`--test-kernels`, `--test-parity`, test loader) devono passare **prima** di qualsiasi tuning.
- Nessuna modifica ai pesi, nessuna quantizzazione aggiuntiva, nessun LoRA (vincoli).
- Greedy parity decoding standard vs speculativo: token identici (bit-exact) come dichiarato upstream da verificare sperimentalmente.