# Inventario piattaforma — Odino (Jetson AGX Thor T5000)

> Rilevato il 2026-12-19 tramite comandi diretti sulla macchina. Tutti i valori sono misurati, non presumuti.

## Sistema operativo e firmware

| Componente | Valore rilevato |
|---|---|
| Modello hardware | NVIDIA Jetson AGX Thor Developer Kit (T5000) |
| SoC | tegra264 |
| OS | Ubuntu 24.04.5 LTS (Noble) |
| Kernel | 6.8.12-1029-tegra (PREEMPT, aarch64) |
| L4T | R39 (release), REVISION 2.2, GCID 48648412, data 2026-11-13 |
| JetPack | L4T 39.2.2 → JetPack 7.x (pacchetti `nvidia-l4t-*` 39.2.2-20261112230500) |
| Driver NVIDIA | 595.113 (nvidia-smi), libcuda via `/usr/lib/aarch64-linux-gnu/libcuda.so.1` → `/opt/nvidia/l4t-gpu-libs/openrm/libcuda.so.1` (stack OpenRM di L4T) |
| NVIDIA Container Toolkit | cli 1.19.1 / lib 1.19.1 |

## Toolchain

| Componente | Valore |
|---|---|
| CUDA Toolkit (host) | 13.2 (V13.2.86), `/usr/local/cuda-13.2` |
| nvcc | 13.2.86 — supporta `-arch=sm_110a` (verificato compilando) |
| cuBLAS / cuBLASLt | 13.4.1.3 (`libcublas-13-2`, `libcublas-dev-13-2`) |
| g++ / gcc | 13.3.0 (C++20 completo, OpenMP) |
| CPU | 14 core ARM64 |
| Docker | 29.1.3 |
| Docker Compose | 2.40.3 |

## GPU

| Parametro | Valore misurato |
|---|---|
| Nome | NVIDIA Thor |
| Compute capability | 11.0 (SM110, gencode `sm_110a` supportato) |
| **Numero SM** | **20** (vs 14 SM assunti da upstream per DRIVE Thor — vedi `docs/porting-plan.md`) |
| Memoria globale | 122.7 GiB unificata (`integrated=1`), condivisa con host |
| L2 cache | 32 MiB (persistingL2CacheMaxSize = 24 MiB) |
| Shared memory per SM | 233472 B (228 KiB); per block opt-in: 232448 B (227 KiB) |
| Registri | 65536 per SM e per block |
| Warp size | 32; max thread/SM: 1536 |
| Cooperative launch | sì (cooperativeLaunch=1) |
| Memory bus | 256 bit |
| Frequenza GPU corrente | 1386 MHz (devfreq `gpu-gpc-0`, max rilevato ~1692 MHz) |
| Frequenza memoria (bwmgr) | 4266 MHz corrente |
| Profilo energetico | NV Power Mode 120W (mode 1); `jetson_clocks` richiede root (non applicato) |

## Memoria e storage

| Risorsa | Valore |
|---|---|
| RAM totale | 122 GiB (unificata GPU/CPU) |
| RAM disponibile al momento del rilevamento | ~37–40 GiB (vLLM `qwen4` in esecuzione occupa ~81 GiB) |
| Swap | 31 GiB (quasi inutilizzato) |
| Disco `/` | 936 GB totali, 595 GB usati, **294 GB liberi** (nvme0n1p1) |

## Servizi esistenti (VINCOLATI — non toccare)

Container in esecuzione rilevati: `qwen4` (vLLM `xcesco/vllm-qwen4-thor:2026.12`, porta **8000**), `neon-*` (voice lab: 8015–8021, 8445), `docling-serve` (5001), `llm-open-webui` (3000), `swarmui` (7801), `searxng` (81), `portainer` (59000), buildkit. *(Snapshot iniziale invariato; dal 2026-12-21 `qwen4` è in pensione — fermo con restart `no`, sostituito da Pico su :8000: `docs/switchover-qwen4-pico-20261221.md`.)*

- **Porta dedicata del progetto: 8030 — libera** (verificato con `ss -tln`). *(Nota 2026-12-21: dal cut-over la porta del servizio è **8000** — `qwen4` ritirato, Pico in servizio permanente su :8000; vedi `docs/switchover-qwen4-pico-20261221.md`. 8030 resta libera come fallback.)*
- Nota: il container `qwen4` espone una variabile d'ambiente `HF_TOKEN` nei suoi Env: **credenziale non riusare e non copiare nel repository**.

## Checkpoint disponibili

### Già in cache HF (`~/.cache/huggingface/hub`) — solo metadati, pesi assenti
- `models--RadixArk--Qwen4-35B-A3B-NVFP4` (11 MB di metadati, **nessun peso**)
- `models--RadixArk--Qwen4-35B-A3B-Dflash2` (44 KB di metadati, **nessun peso**)

### Nel container vLLM `qwen4` (non modificato)
- `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev `79ff2f57e1debb9133b79db88fccacb63019268c`: 9 shard safetensors, ~33.5 GB — checkpoint **diverso** da quello target (repo RadixArk, 11 shard, ~46.9 GB). Non riutilizzato come sostituto.

### Download avviati il 2026-12-19 in `models/` (repo pubblico, nessuna auth necessaria)
| Modello | Repo | Revisione (sha) | Dimensione |
|---|---|---|---|
| Modello principale | `RadixArk/Qwen4-35B-A3B-NVFP4` | `b5e5f103d0413640b83981af5b9cb932fd0e6d53` | ~46.9 GB (11 shard) |
| Drafter | `RadixArk/Qwen4-35B-A3B-Dflash2` | `162f0a55c9d0649a91eaf7d4514df15f6c5c95c8` | ~0.75 GB |
| Drafter agentico | `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` | `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9` | ~0.75 GB |

### Altri modelli in cache HF (non target, presenti)
`incoai/Qwen3.8-Flash-Next-DFlash2`, `nvidia/Qwen3.8-Flash-Next-{FP4-Local,NVFP4}`, `unsloth/Qwen4-35B-A3B-GGUF`, `unsloth/bge-small-en-v1.5`, `unsloth/Inkling-2-Mini-GGUF`, `unsloth/Z-Image-Turbo(-GGUF)`.

### Disco locale
- `/home/odino/qwen4/R21-QAD-MTP1207-BF16/model/`: checkpoint BF16 parziali (progetto vLLM R21, 6.1 GB dir) — non riutilizzato da Pico (formato diverso).

## Vincoli operativi attivi

1. `sudo` richiede password → **nessuna modifica a hugepages, profilo energetico, driver, systemd o kernel** senza autorizzazione esplicita.
2. I servizi vLLM esistenti (porta 8000 e neon-*) non vanno toccati.
3. RAM disponibile (~37–40 GiB) **insufficiente** per caricare il modello NVFP4 (~47 GB di pesi) in coesistenza con vLLM: la fase 3 richiederà una finestra di test dedicata (vedi risk register R-03).
4. Le grid dei kernel upstream sono calibrate su 14 SM (DRIVE Thor); Odino ne ha 20 → impatto prestazionale, non di correttezza (vedi porting-plan).