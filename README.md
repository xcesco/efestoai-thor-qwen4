# pico-qwen4-jetson-thor

Porting containerizzato, riproducibile, ottimizzato e validato sperimentalmente di
[pico-thor-qwen4](https://github.com/tu95/pico-thor-qwen4) (v0.10.0) per
**NVIDIA Jetson AGX Thor T5000** (Blackwell SM110/SM110a, memoria unificata 128 GB).

Il progetto originale è concepito per NVIDIA DRIVE Thor; questo filone lo adatta a
Jetson AGX Thor preservandone le ottimizzazioni e verificandone la correttezza
sperimentalmente. Fa parte del progetto più ampio *Agentic LLM on Thor* ed è
funzionale al sistema agentico *Tantalo*.

## Modello

**Checkpoint principale**: [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4)
(rev `b5e5f103d0413640b83981af5b9cb932fd0e6d53`, 44 GB su 11 shard safetensors,
licenza Apache 2.0). I safetensors vengono caricati direttamente, senza conversione
di formato. Quantizzazione **NVFP4**: float a 4 bit con gruppi di 16, applicata agli
esperti MoE (vedi `quantization_config` nel `config.json` del checkpoint).

**Architettura** (verificata dal `config.json` del checkpoint:
`Qwen4MoeForConditionalGeneration`):

- MoE: 40 layer, hidden 2048, vocabolario 248.320; **256 esperti per layer con
  routing top-8** + esperto condiviso
- **Attenzione ibrida**: 30 layer a attenzione lineare (Gated DeltaNet, stato
  ricorrente) + 10 layer a attenzione piena (QSA, KV cache in FP8 nel profilo production)
- Limite posizionale nativo: 1.048.576 token; il profilo production usa 262.144
  (default del motore)
- **Vision-language nativo**: ViT 27 layer BF16 (temporal patch 2, spatial merge 2),
  fino a 32 immagini per richiesta; **audio: non supportato** — il checkpoint non
  contiene una torre audio
- Modello di tipo *reasoning*: il budget `max_tokens` include i token di reasoning

**Drafter per speculative decoding (DFlash2**, 754 MB ciascuno**)**:

- [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2) (rev `162f0a55c9d0649a91eaf7d4514df15f6c5c95c8`)
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) (rev `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9`) — variante agentica

**LoRA uncensored** (profili `uncensored` e `production`):
[OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA](https://huggingface.co/OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA)
(rev `9ee1c4d4a1857b24a48693361224671d3b54e30c`, 132 MB, Apache 2.0) — abliteration
rank-2 su 26 layer; il motore applica la proiezione sull'output MoE aggregato, il che
è **esattamente equivalente** all'applicazione per-esperto (verificato in
`docs/phase7a-uncensored.md` §3).

**Layout su disco**: `./models/` (~46 GB in totale), montato read-only nel container e
**non incluso nell'immagine Docker**. Download riprendibile con `make models`;
inventario di repository, revisione e checksum in `models/MANIFEST.json`.

## Avvio rapido

```bash
make doctor          # inventario piattaforma e verifiche prerequisiti
make build           # build immagine Docker (builder + runtime)
make test-engine     # test kernel/motore senza modello
make models          # download checkpoint (riprendibile)
make test-model      # validazione inferenza (richiede finestra memoria)
make up              # avvio servizio su 0.0.0.0:8000 (porta da .env; PROFILE di default: standard)
make test-api        # test API/OpenAI/Anthropic
make benchmark       # benchmark (background, riprendibile)
make report          # report HTML
make validate        # campagna completa
```

Vedi anche `make help`.

## Configurazioni (profili)

Tre profili mutualmente esclusivi (stesso container `pico-qwen4`, stessa porta —
**8000 dal cut-over del 2026-12-21**, definita in `.env` — stessi pesi — switch con
`make down` + `make up PROFILE=…`):

| Profilo | Comando | Descrizione |
|---|---|---|
| `standard` | `make up PROFILE=standard` | Riferimento sperimentale Phase 4–6, senza LoRA |
| `uncensored` | `make up PROFILE=uncensored` | + LoRA abliteration OpenUncensored (rank-2, 26 layer) |
| **`production`** | `make up PROFILE=production` | **Versione di riferimento del progetto** — U-fp8 (campagna 7U-B, ripetuta come 7UB-RIF sull'immagine adottata mode 9): fp8 dense + kv-fp8 + LoRA uncensored, **8 slot × 256K contesto**, vision attiva. Record di progetto: **324.5 tok/s aggregati a 8 sessioni** (matrice @64K, campagna 7UB-RIF), 241.6 tok/s code-edit singola sessione, TTFT migliori. Knob fissati nel compose (riproducibile) — dettagli: `docs/config-riferimento-7ub-20261221.md` |

Il profilo `production` supporta: contesto fino a **262144 token**, **immagini**
(fino a 32 parti/richiesta; base64, data-URL, `http://`, `file://` con
`PICO_ALLOW_LOCAL_IMAGE_PATHS`), **video come sequenza di frame** inviati come più
parti `image` (il motore non decodifica file video). **Audio: non supportato** — il
checkpoint non contiene una torre audio. Dettagli e evidenze:
`docs/config-production-20261221.md`.

Il GPU mutex (`scripts/gpu-mutex.sh`) garantisce che `pico-qwen4` e il servizio
vLLM `qwen4` non siano mai in esecuzione insieme: `make up` arresta `qwen4`
prima del bring-up. Il watcher persistente `pico-mutex` (direzione inversa) è
stato **rimosso post cut-over** su decisione utente (2026-12-21); l'infrastruttura
resta e si reinstalla con `make mutex-install` (stato: `make mutex-status`).
Ripristino vLLM: `make vllm-restore` (ferma pico e riavvia `qwen4` — la
direzione inversa è da allora manuale).

**Dal 2026-12-21 Pico ha sostituito `qwen4`** (direttiva utente): lo stesso
servizio vLLM esterno è stato fermato e Pico lavora al suo posto sulla porta
**8000**, con stesso nome modello servito (`qwen4`) e stesso token API — quindi
Claude Code (`ANTHROPIC_BASE_URL=http://127.0.0.1:8000/`) e qualsiasi client
esistente funzionano **senza modifiche**. Pico espone nativamente l'API
Anthropic Messages (`/v1/messages` con tool e streaming) oltre agli endpoint
OpenAI-compatible. `qwen4` resta fermo (restart policy `no`, container e
immagine intatti) come rollback; il cut-over è riproducibile con
`scripts/switchover-pico.sh` e documentato in
`docs/switchover-qwen4-pico-20261221.md`. Il watcher `pico-mutex` (rete di
sicurezza della direzione inversa) è stato rimosso post cut-over su decisione
utente (2026-12-21 sera); reinstallabile con `make mutex-install`.

## Struttura

```
pico-qwen4-jetson-thor/
├── AGENTS.md              # regole operative per agent
├── ROADMAP.md             # stato fasi e criteri di completamento
├── CHANGELOG.md
├── Makefile               # comandi operativi
├── Dockerfile             # multi-stage: builder / runtime / benchmark
├── docker-compose.yml     # servizio su porta 8000 dal 2026-12-21 (profili standard/uncensored/production)
├── .env.example
├── upstream/              # submodule pico-thor-qwen4 @ v0.10.0 (8368e68)
├── patches/jetson-thor/   # patch minime specifiche Jetson
├── configs/               # configurazioni di esecuzione
├── scripts/               # utility
├── tests/                 # platform/ kernels/ inference/ api/ multimodal/ agentic/ stability/
├── benchmarks/            # workloads/ runner/ results/<run-id>/
└── docs/                  # analisi, inventario, piano, rischi (in italiano)
```

## Documentazione

- `docs/platform-inventory.md` — inventario misurato di Odino.
- `docs/upstream-analysis.md` — analisi del motore upstream v0.10.0.
- `docs/porting-plan.md` — strategia di porting DRIVE→Jetson.
- `docs/risk-register.md` — rischi e mitigazioni.
- `docs/config-production-20261221.md` — definizione completa del profilo `production` (U-fp8).
- `docs/config-riferimento-7ub-20261221.md` — **versione di riferimento del progetto** (matrice, gate, gap noti).
- `docs/switchover-qwen4-pico-20261221.md` — cut-over del servizio: Pico sostituisce vLLM `qwen4` sulla porta 8000 (analisi, timeline, rollback).
- `docs/dashboard.html` — dashboard di consolidamento del progetto (numeri estratti dalle evidenze; rigenerabile con `make dashboard`).

## Licenza e attribuzioni

Il motore upstream è distribuito con la sua licenza (vedi `upstream/pico-thor-qwen4/LICENSE`
e `THIRD_PARTY_LICENSES`), conservata integralmente. I checkpoint HF appartengono ai
rispettivi autori/organizzazioni (vedi le licenze nei repository HF). Questo repository
di orchestrazione non aggiunge codice proprietario al motore: le modifiche specifiche
per Jetson sono patch minime tracciate in `patches/jetson-thor/` e in `CHANGELOG.md`.