# pico-qwen4-jetson-thor

Porting containerizzato, riproducibile, ottimizzato e validato sperimentalmente di
[pico-thor-qwen4](https://github.com/tu95/pico-thor-qwen4) (v0.10.0) per
**NVIDIA Jetson AGX Thor T5000** (Blackwell SM110/SM110a, memoria unificata 128 GB).

Il progetto originale è concepito per NVIDIA DRIVE Thor; questo filone lo adatta a
Jetson AGX Thor preservandone le ottimizzazioni e verificandone la correttezza
sperimentalmente. Fa parte del progetto più ampio *Agentic LLM on Thor* ed è
funzionale al sistema agentico *Tantalo*.

## Modello

- **Modello principale**: [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4) (rev `b5e5f103d0413640b83981af5b9cb932fd0e6d53`)
- **Drafter**: [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2) (rev `162f0a55c9d0649a91eaf7d4514df15f6c5c95c8`)
- **Drafter agentico**: [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) (rev `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9`)

I safetensors vengono caricati direttamente, senza conversione di formato.

## Avvio rapido

```bash
make doctor          # inventario piattaforma e verifiche prerequisiti
make build           # build immagine Docker (builder + runtime)
make test-engine     # test kernel/motore senza modello
make models          # download checkpoint (riprendibile)
make test-model      # validazione inferenza (richiede finestra memoria)
make up              # avvio servizio su 127.0.0.1:8030
make test-api        # test API/OpenAI/Anthropic
make benchmark       # benchmark (background, riprendibile)
make report          # report HTML
make validate        # campagna completa
```

Vedi anche `make help`.

## Struttura

```
pico-qwen4-jetson-thor/
├── AGENTS.md              # regole operative per agent
├── ROADMAP.md             # stato fasi e criteri di completamento
├── CHANGELOG.md
├── Makefile               # comandi operativi
├── Dockerfile             # multi-stage: builder / runtime / benchmark
├── docker-compose.yml     # servizio su porta 8030 (localhost)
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

## Licenza e attribuzioni

Il motore upstream è distribuito con la sua licenza (vedi `upstream/pico-thor-qwen4/LICENSE`
e `THIRD_PARTY_LICENSES`), conservata integralmente. I checkpoint HF appartengono ai
rispettivi autori/organizzazioni (vedi le licenze nei repository HF). Questo repository
di orchestrazione non aggiunge codice proprietario al motore: le modifiche specifiche
per Jetson sono patch minime tracciate in `patches/jetson-thor/` e in `CHANGELOG.md`.