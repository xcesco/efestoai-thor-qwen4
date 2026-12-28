<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/efestoai-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/efestoai-logo.png" />
    <img src="docs/assets/efestoai-logo.png" alt="EfestoAI logo" width="224" height="224" />
  </picture>
</p>

# EfestoAI — Thor Qwen4

<p align="center">
  <a href="README.md">English</a> · <b>Italiano</b>
</p>

EfestoAI esegue **Qwen4-35B-A3B NVFP4** con **DFlash2 Agentic FP8** su
NVIDIA Jetson AGX Thor T5000. Usa [Pico Thor](https://github.com/tu95/pico-thor)
in Docker e supporta contesti da 256K, immagini e API OpenAI e Anthropic.

Con una richiesta alla volta, **EfestoAI 1.2.1 ha completato un riassunto in
1,535 s contro 2,795 s** con la [ricetta vLLM di NVIDIA Jetson AI Lab](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/).
Nel test di scrittura ha generato **128,5 contro 78,2 token/s**. L’immagine Docker
pesa **366 MiB** da scaricare, esclusi i modelli.

**Release:** [1.2.1](https://github.com/xcesco/efestoai-thor-qwen4/releases/tag/1.2.1) ·
**Motore:** Pico Thor v0.14.0 + patch della campagna 20 SM ·
**Immagine:** [`xcesco/efestoai-thor-qwen4:1.2.1`](https://hub.docker.com/r/xcesco/efestoai-thor-qwen4/tags) ·
**Piattaforma:** `linux/arm64`, CUDA 13.5.1

## Prestazioni rispetto alla ricetta NVIDIA

EfestoAI ha ottenuto un throughput superiore in **8 prove su 9**, comprese
tutte le prove di scrittura e sintesi di SPEED-Bench. La tabella mostra
i risultati con una richiesta alla volta, incluso il tempo al primo token.

| Test | EfestoAI (tok/s) | vLLM (tok/s) | Variazione | Tempo totale EfestoAI / vLLM |
|---|---:|---:|---:|---:|
| Scrittura | **128,5** | 78,2 | **+64,3%** | 2,025 / 3,252 s |
| Sintesi | **145,0** | 85,8 | **+69,1%** | 1,535 / 2,795 s |
| Sintetico | **116,6** | 83,8 | **+39,2%** | 0,994 / 1,570 s |

![Throughput aggregato con 1, 4 e 8 richieste simultanee. Nella sintesi con 8 richieste EfestoAI raggiunge 366,1 tok/s contro 218,2. Nel sintetico con 4 richieste perde il 9,5%.](docs/assets/throughput-1.2.1.it.svg)

C1, C4 e C8 indicano 1, 4 e 8 richieste simultanee. Il grafico mostra il
**totale** dei token generati al secondo. Mediane di tre repliche dopo il
riscaldamento sullo stesso T5000 a 120 W. Il progetto ha misurato entrambe
le configurazioni in sessioni separate, con 8 slot per EfestoAI e un massimo
di 4 sequenze attive per vLLM.

**Quando conviene vLLM?** In tutte e tre le prove a richiesta singola ha restituito
il primo token più rapidamente. Vince anche nel sintetico C4 (−9,5% per EfestoAI) e nelle risposte brevi
su contesti lunghi già in cache. Il sintetico C1 è variabile, da 83,6 a
116,8 tok/s per EfestoAI.

[Confronto completo e metodo](reports/efestoai-1.2.1-vs-official-recipe/REPORT.md) ·
[Prove a uno slot](reports/pico-v0.14.0/release-notes-1.2.1.md) ·
[Versioni precedenti](docs/benchmark-history.it.md)

## Quanto spazio serve?

| Risorsa | Occupazione |
|---|---:|
| [Immagine Docker 1.2.1](benchmarks/results/measure-121/measure.txt) | **366 MiB** compressa · **0,58 GiB** estratta · **1,01 GB** su disco secondo Docker |
| [Pesi su disco](install-manifest.json) | 44,56 GiB · prevedere **53 GiB liberi** per l’installazione |
| RAM unificata del motore · [4 slot](reports/issue37/evidence/memcheck-load.txt) predefiniti | **47,42 GiB** |
| RAM unificata del motore · [8 slot](reports/issue37/evidence/memcheck-8slot-load.txt) | **68,51 GiB** |

Le misure del motore provengono dalla [build di sviluppo strumentata](https://github.com/xcesco/efestoai-thor-qwen4/issues/37)
e includono pesi, cache KV, stato degli slot e memoria di lavoro. Passare da
4 a 8 slot richiede circa **21 GiB in più**.

## Funzionalità

- Input nativo di immagini, fino a 262.144 token per sessione e 1/2/4/8 sessioni configurabili.
- Chat Completions compatibile con OpenAI e Anthropic Messages nativa, streaming e tool calling.
- Decodifica speculativa con DFlash2 e abliteration rank-2 attiva per impostazione predefinita.
- Console web di monitoraggio e API autenticate.
- Il profilo C04 predefinito usa cuBLAS e cuBLASLt con linking statico e pruning
  per SM110 e SM110a. Per il linking dinamico usa gli argomenti di build
  `LINK_MODE=dynamic`, `PRUNE_CUBLAS=none` e `PRUNE_LT=none`.

## Installazione rapida

**Requisiti:** Jetson AGX Thor T5000 con Docker abilitato alla GPU, Docker
Compose v2, `curl`, `openssl`, `sha256sum`, `flock`, `awk`, `sed` e
`jq` oppure Python 3; accesso a GitHub, Docker Hub e Hugging Face; almeno
**53 GiB di spazio libero** su disco e memoria unificata sufficiente.

Dalla directory in cui vuoi installare il progetto:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash
```

Puoi [ispezionare lo script](install.sh) prima di eseguirlo. L'installer
scarica l'immagine stabile fissata al digest, scarica e verifica i checkpoint,
genera la configurazione privata e una chiave API, avvia il servizio ed
esegue smoke test. Non è necessaria la compilazione. Il primo avvio può
impiegare alcuni minuti: verifica che GPU e porta non siano occupate da
altri servizi di inferenza.

Posizionati nella cartella di installazione e verifica il servizio.
Se hai scelto una porta diversa, sostituisci `8000` con quella configurata.

```bash
docker compose ps
curl -fsS http://127.0.0.1:8000/health
```

**Console web:** [http://127.0.0.1:8000/](http://127.0.0.1:8000/) su Thor,
oppure `http://<IP-LAN-Thor>:8000/` da un dispositivo della LAN fidata.

| Impostazione installer | Default |
|---|---|
| Container / progetto Compose | `efestoai-qwen4` |
| Bind / porta | `0.0.0.0:8000` |
| Alias modello | `qwen4` |
| Contesto massimo per sessione | 262.144 token |
| Sessioni concorrenti | 4 |
| Modello principale | Qwen4-35B-A3B **NVFP4** |
| Drafter | DFlash2 Agentic **FP8** (`agentic-fp8`) |
| Cache KV | FP8 |
| Encoder visivo | BF16 (abilitato) |
| Abliteration rank-2 | Abilitata |

[Precisione dei componenti e verifica della configurazione](docs/precision.it.md)

La chiave API si trova in `secrets/api-key` (permessi 0600). Non pubblicarla
né condividerla. L'installer ascolta su tutte le interfacce IPv4: limita
l'accesso alla LAN fidata tramite firewall. Liveness e metriche sono
senza autenticazione. Non esporre il servizio direttamente a Internet.
Per limitare l'accesso a localhost usa `--bind 127.0.0.1`.

### Visualizzare la chiave API

Posizionati nella cartella di installazione ed esegui il comando seguente.

```bash
cat secrets/api-key
```

La chiave non è nel `.env`: sul container è montata in `/run/secrets/api-key`. Le chiavi appena generate sono mostrate una sola volta sul terminale interattivo dopo il successo; gli aggiornamenti conservano la chiave esistente. Non condividere la chiave.


### Aggiornamento e configurazione

Dalla directory padre originale (oppure specifica `--dir /path/to/installation`):

```bash
# Aggiornamento alla release stabile corrente
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --update

# Modifica interattiva delle impostazioni
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --configure

# Tutte le opzioni, comprese --check, --dry-run, --bind, --port e --slots
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --help
```

Aggiornamenti e riconfigurazioni conservano modelli invariati, chiavi
esistenti e bind e ripristinano il servizio se l'avvio o gli smoke test
falliscono. Dalla directory di installazione usa `docker compose logs -f`,
`docker compose down` oppure `docker compose up -d` per gestire il servizio.
Vedi [progettazione e validazione dell'installer](reports/one-command-installer/REPORT.md).

## Utilizzo delle API

Su Thor, dalla directory dell'installazione gestita dall'installer, carica
la chiave privata senza stamparla:

```bash
export PICO_API_KEY="$(cat secrets/api-key)"
```

Da un client remoto usa l'IP LAN di Thor e configura la chiave in modo sicuro.

### Chat Completions compatibile con OpenAI

```bash
curl -fsS http://127.0.0.1:8000/v1/chat/completions \
  -H "Authorization: Bearer $PICO_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Hello"}],"max_tokens":128}'
```

### Anthropic Messages

```bash
curl -fsS http://127.0.0.1:8000/v1/messages \
  -H "x-api-key: $PICO_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Hello"}],"max_tokens":128}'
```

### Claude Code

```bash
export ANTHROPIC_BASE_URL=http://127.0.0.1:8000/
export ANTHROPIC_AUTH_TOKEN="$PICO_API_KEY"
```

Sono supportate fino a 32 immagini per richiesta; i video possono essere
inviati come sequenze di frame. Decodifica video nativa e input audio non sono supportati.

## Console web

La console integrata mostra throughput in tempo reale, cache hit rate, memoria,
temperatura e utilizzo del contesto per slot.

<p align="center">
  <img src="docs/assets/efestoai-web-console.webp" alt="Console web di Pico Thor con il servizio Qwen4 su Thor, otto slot configurati (uno attivo), velocità di decode e statistiche della cache" width="560" />
</p>

*Esempio della console con 8 slot, di cui uno attivo. L’installer configura 4 slot per impostazione predefinita.*

## Installazione da sorgente

Per lo sviluppo o la compilazione locale, installa Git e Make oltre ai
requisiti dell'installazione rapida.

```bash
git clone --recurse-submodules https://github.com/xcesco/efestoai-thor-qwen4.git
cd efestoai-thor-qwen4
cp .env.example .env
chmod 600 .env
make doctor
make build
make models
make models-check
```

Controlla `.env` e configura una `PICO_API_KEY` privata e casuale
(generala con `openssl rand -hex 32`). `PICO_MAX_SLOTS=4` è il valore predefinito.
Per abilitare 8 sessioni simultanee imposta `PICO_MAX_SLOTS=8` nel file
`.env`. Il Compose da sorgente ascolta su localhost per
default; imposta esplicitamente `EFESTOAI_BIND=0.0.0.0` e una chiave robusta
per l'accesso LAN.

Due note di build: il Compose risolve `image:` come `EFESTOAI_IMAGE` →
`PICO_IMAGE` → `efestoai-thor-qwen4:1.2.1`, quindi con un `.env` che pinna
`PICO_IMAGE` la `make build` taga la build appena prodotta con quel valore —
per una nuova release tagga esplicitamente (`docker tag <image-id>
efestoai-thor-qwen4:<release>`). E cambiare il *valore* di un `ARG` del
Dockerfile (es. `LINK_MODE`) invalida la cache dei layer a valle:
aspettarsi una ricompilazione completa del motore.

```bash
make up
make logs
```

Esegui `make up` soltanto se intendi cambiare lo stato del servizio: il
mutex GPU ferma l'eventuale container vLLM legacy `qwen4`. Non avviare i
due deployment sulla stessa porta o con memoria GPU insufficiente.
Usa `make down` per fermare il servizio e `make test-ci`,
`make test-engine`, `make test-api`, `make test-security` e `make help`
per i test. Vedi [.env.example](.env.example), [Compose da sorgente](docker-compose.yml)
e [Compose per il deployment](deploy/docker-compose.yml) per la configurazione.

## Modelli

- [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4) — modello base.
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) — drafter predefinito (FP8).
- [Asset di abliteration rank-2](https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors) — non richiede LoRA; circa 416 KiB di memoria GPU; `PICO_QWEN4_SUBSPACE=off` lo disabilita.

I modelli sono scaricati separatamente dall'immagine Docker; revisioni
fissate, checksum e drafter sperimentali sono nel [manifest](install-manifest.json).

## Documentazione

- [Protocollo benchmark](benchmarks/protocol/README.md) · [Workload](benchmarks/workloads/README.md)
- [Note della release 1.2.1 (inglese)](reports/pico-v0.14.0/release-notes-1.2.1.md) · [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
- [Inventario piattaforma](docs/platform-inventory.md) · [Piano di porting](docs/porting-plan.md) · [Configurazione storica](docs/config-production-20261221.md) · [Contratto runtime Pico v0.14](docs/contratto-runtime-v014-20261226.md) · [Registro rischi](docs/risk-register.md)
- [Workflow agentico GitHub](docs/github-workflow.md)

## Licenza e riconoscimenti

Basato su [Pico Thor](https://github.com/tu95/pico-thor); la licenza e le
notifiche di terze parti sono conservate nel [submodule upstream](upstream/pico-thor-qwen4).
I checkpoint sono soggetti alle rispettive licenze di Hugging Face.
Le eventuali patch specifiche Jetson sono in [patches/jetson-thor](patches/jetson-thor).
