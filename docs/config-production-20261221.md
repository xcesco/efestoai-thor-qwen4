# Configurazione «production» — U-fp8 uncensored, 8 slot × 256K, vision

> **Aggiornamento 2026-12-27 — documento storico.** Per le nuove installazioni di EfestoAI 1.1.0 (Pico v0.14.0), seguire il [README corrente](../README.md): il profilo `production` e il parametro `PICO_LORA_DIR` non sono più necessari. La Quick Install usa 4 slot di default e l'abliteration Rank-2 senza LoRA. L'installer riutilizza i pesi e il drafter già presenti e scarica/verifica il file `abliteration_edit.safetensors` (421 KiB) nella directory del modello. Configurazioni e misure sottostanti restano quelle del 21 dicembre.

**Data**: 2026-12-21 · **Stato**: **in servizio permanente** (dal cut-over del 2026-12-21, porta 8000 — `docs/switchover-qwen4-pico-20261221.md`); preparata e validata live · **Evidenze**:
`benchmarks/results/config-production-20261221/`

Richiesta utente (2026-12-21): preparare Dockerfile e docker-compose per la
configurazione U-fp8 validata dalla campagna 7U (migliori performance di progetto),
con **contesto fino a 256K**, **supporto immagini e video** e — se supportato dal
modello — anche **audio**.

---

## 1. La configurazione

Profilo **`production`** in `docker-compose.yml` (servizio `pico-production`, stesso
container `pico-qwen4` e porta degli altri profili — **8000** dal cut-over del
2026-12-21, letta da `.env` (`PICO_PORT`) — mutualmente esclusivi).
I knob sono **fissati nel compose** (non env-overridable) per riproducibilità:

| Knob | Valore | Origine |
|---|---|---|
| `PICO_MODEL_DIR` | `/models/Qwen4-35B-A3B-NVFP4` | checkpoint RadixArk (rev `b5e5f10`) |
| `PICO_DFLASH2_DIR` | `/models/Qwen4-35B-A3B-DFlash2-Agent` | drafter agentico |
| `PICO_LORA_DIR` | `/models/Qwen4-35B-A3B-Uncensored-LoRA` | LoRA abliteration OpenUncensored (rank-2, 26 layer, 416 KiB) |
| `PICO_DENSE_DTYPE` | `fp8` | validato: r3 + campagna 7U |
| `PICO_KV_DTYPE` | `fp8` | validato: 7F/7U |
| `PICO_MAX_SLOTS` | `8` | sessione multipla: 322.0 tok/s aggregati (record, 7U) |
| `PICO_MAX_CONTEXT` | `262144` | 256K per slot (default nativo del motore) |
| Vision | on (sempre) | ViT 27L bf16 + merger, 851.8 MiB — compilato nel binario |

**Dockerfile: nessuna modifica necessaria.** La torre vision è compilata nel binario
(`vision=on` di default all'avvio), non servono ffmpeg/PyTorch: le immagini entrano
come base64/data-URL e vengono pre-processate in C++ puro (`vision_prep.cpp`).
Per la vision non serve nulla di aggiuntivo nel Dockerfile. L'immagine runtime
di produzione è dal 2026-12-21 la build **CUDA 13.5.1** validata in 7E (parity
bit-exact, prefill +2,0%, mode 9 MoE; Dockerfile `ARG CUDA_VERSION` default
13.5.1) — vedi `docs/report-7e-20261221.md`; la precedente immagine mode-5
(CUDA 13.2.0) è conservata come rollback.

### Avvio

```bash
make up PROFILE=production        # servizio permanente su :8000 (porta da .env; qwen4 è in pensione)
make mutex-status                 # stato mutex (guard make up; watcher se reinstallato)
make vllm-restore                 # viceversa: ferma pico, riavvia qwen4
make down                        # ferma il profilo attivo
# oppure, equivalenti:
docker compose --profile production up -d
```

Nota: con `PICO_BIND=0.0.0.0` (come nell'`.env` corrente, autorizzato 2026-12-20)
l'API è esposta su tutte le interfacce; dal cut-over del 2026-12-21 `PICO_API_KEY`
è **attiva** (stesso token/alias del `qwen4` ritirato, custodito in `.env` — mai
nel repository): richieste senza chiave ottengono 401 su `/v1/messages` e
`/v1/chat/completions`.

---

## 2. Funzionalità (tutte verificate live il 2026-12-21, finestra 11:46–11:55Z)

| Capability | Stato | Evidenza |
|---|---|---|
| **Contesto 256K** | ✅ **funziona end-to-end** | Needle test a **256.025 prompt token**: HTTP 200, risposta esatta `ZULU-7-7902699B` in **29.2 s** totali (~8.8K tok/s di prefill). 128K: 106.959 token in 11.8 s. `/metrics`: `max_context=262144`, `kv_cache_size_tokens=2097152` (8×262144) |
| **Immagini** | ✅ **supportate** | Suite multimodale **3/3 PASS** (QA «red circle», multi-turno «blue», input malformato → 400 senza crash). Probe 3 immagini in un messaggio: risposta **«red, green, blue»** corretta (`imgs=3`, prompt 241 token). Limite: **32 immagini/richiesta** (`kMaxImagesPerReq`) |
| **Video** | ⚠️ **non nativo — usare i frame come immagini** | Il motore **non decodifica file video** (nessun decoder, nessun ffmpeg). Una parte `video_url` viene accettata solo sintatticamente (token segnaposto `<|video_pad|>`): il modello **allucina** una descrizione («A man in a dark suit stands at a wooden podium…» su un finto mp4 di 12 byte) — **non usare `video_url`**. Percorso supportato e verificato: inviare i **frame come più parti `image`** (fino a 32), con esito corretto (P1b). Il ViT ha supporto temporale interno (`grid_t`, temporal patch 2) ma al layer HTTP non esiste un percorso video |
| **Audio** | ❌ **non supportato dal modello** | Il checkpoint **non contiene una torre audio**: `model.safetensors.index.json` ha 0 chiavi `audio.*` (esistono solo `model.visual.*`). Il motore inserisce solo segnaposto `<|audio_pad|>`. Probe: il modello risponde onestamente «I don't see any audio attached to your message» — nessun crash, ma nessuna comprensione audio. Qwen4-35B-A3B è un modello VL (vision+testo), non Omni |

### Fonti immagini accettate (`vision_prep.cpp`)

- `data:image/...;base64,...` (data-URL) — ✅
- base64 raw — ✅
- `http://host/path` (fetch offline, solo HTTP) — ✅
- `https://...` — ❌ richiede data-URL (modalità pure-C++ offline, no OpenSSL)
- `file://...` — solo con `PICO_ALLOW_LOCAL_IMAGE_PATHS` abilitato
- Formati: PNG/JPEG con decode EXIF-orient, compositing alpha su bianco, resize
  bicubico smart (Qwen-VL style); max 4096×4096 pixel.

---

## 3. Memoria e boot (misurati, finestra 11:46Z)

```
Weights loaded in 2.37s: 21.34 GiB (dense=fp8, dflash2=on, vision=on, ablate=26L)
Vision Encoder: 27L ViT + Merger (851.8 MiB BF16)
LoRA abliteration: 26 layers (416.0 KiB)
Engine ready: 8 slots x 262144 ctx (kv=fp8, slots=23.01 GiB), GPU free=8.86/122.74 GiB
```

- Il pool KV a 8×256K occupa **23.01 GiB** (vs 7.43 GiB a 8×64K della campagna 7U).
- `GPU free=8.86 GiB` è il valore conservativo di `cudaMemGetInfo` (esclude la cache
  reclaimabile): `MemAvailable` host = **73.2 GiB** → margine ampio, boot ripetuto
  due volte nella stessa finestra senza problemi.
- Prefix-cache checkpoint: `ckpts=1+1` (a ctx 64K la 7U usava `1+2` — il motore
  adatta il numero di checkpoint alla memoria residua; funzionante comunque).
- Decode sanity sulla config production (singola sessione, prompt corto):
  **dec=413 ms per 107 token ≈ 259 tok/s** — coerente con i 234.7 tok/s medians della
  7U a ctx 64K. I numeri di riferimento completi (322.0 tok/s aggregati a 8 sessioni,
  TTFT, matrice di concorrenza) restano quelli di
  `benchmarks/results/7u-20261221/u-fp8-8slot/` (misurati a ctx 65536; il percorso
  decode non dipende dalla dimensione del pool KV).

---

## 4. Limiti noti e avvertenze

1. **`video_url` allucina**: accettato sintatticamente, il modello inventa il
   contenuto. Usare i frame come parti `image` (verificato). Eventuale supporto video
   nativo richiederebbe un decoder a monte (estrazione frame) — fuori scope «patch
   minime» (regola 7 AGENTS.md); i frame si possono estrarre côté client (es. ffmpeg
   sul client) e inviare come immagini.
2. **Audio impossibile** con questo checkpoint (nessuna torre audio): non è una
   limitazione di configurazione. Per audio servirebbe un modello Omni-class.
3. **Modello reasoning**: il budget `max_tokens` deve includere i token di reasoning
   (nelle probe i primi 32/64 token erano tutti reasoning → risposta vuota con
   `max_tokens` bassi; con 512 le risposte sono corrette).
4. **32 immagini/richiesta**: oltre → HTTP 400 motivato.
5. **`https://` remote**: non supportato offline; usare data-URL o `http://`.
6. Il profilo production **fissa** slots/ctx/dtype: per varianti usare i profili
   `standard`/`uncensored` con le variabili `.env` (documentate in `.env.example`).

---

## 5. Indice evidenze (`benchmarks/results/config-production-20261221/`)

| File | Contenuto |
|---|---|
| `00-pre.txt` | pre-state (qwen4 running, watcher up, MemAvailable) |
| `01-up.log` | `make up PROFILE=production`: mutex stop qwen4 11:46:54Z, switch da pico-standard, health 200 a 11:47:00Z |
| `02-boot.txt` | log di boot completo (pesi 21.34 GiB/2.37 s, ViT 851.8 MiB, LoRA 26L, slots 23.01 GiB @ 8×262144), docker stats, mem host |
| `03-health.txt` | `/health`, `/v1/models` (`max_model_len=262144`, `vision:true`), `/metrics` (KV 2.097.152 token) |
| `04-vision-suite.log` + `04-vision/` | suite multimodale 3/3 PASS |
| `05-multimodal-probes.txt` | prime probe (P0 decode sanity 259 tok/s; P1–P3 con max_tokens bassi → reasoning esaurito; bug script harness conservato in `05-multimodal-probes-firstrun-scriptbug.txt`) |
| `05-multimodal-probes2.txt` | probe definitive max_tokens=512: **P1b «red, green, blue»** ✓; **P2b video_url → allucinazione** (documentata); **P3b audio → «no audio attached»** |
| `05b-*/05c-*` | log delle due finestre brevi di ri-probe |
| `06-longctx.txt` | needle test 128K (106.959 tok, 11.8 s) e **255K (256.025 tok, 29.2 s)** — risposta esatta entrambi |
| `07-restore.log` + `08-post.txt` | teardown: pico exited(0), qwen4 healthy 200 dopo ~2 min, watcher running |
| `scripts/` | copia degli script di validazione (riproducibilità) |

Stato finale della finestra: **qwen4 in esecuzione** (servizio utente ripristinato),
**pico-qwen4 fermo**, watcher `pico-mutex` attivo. Per attivare la configurazione:
`make up PROFILE=production`.

**Nota (cut-over 2026-12-21)**: da allora il profilo `production` è il servizio
**permanente** su :8000 (`qwen4` fermo con restart `no` = rollback); la finestra
sopra resta il record di validazione iniziale. Vedi
`docs/switchover-qwen4-pico-20261221.md`.

**Nota (2026-12-21 sera)**: il watcher `pico-mutex` è stato rimosso su
decisione utente (`make mutex-uninstall`); infrastruttura conservata e
reinstallabile (`make mutex-install`). Guard `make up` invariato; la
direzione inversa è manuale (`make vllm-restore` o ordine di rollback
documentato).