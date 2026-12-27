# EfestoAI — Thor Qwen4

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/efestoai-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/efestoai-logo.png" />
    <img src="docs/assets/efestoai-logo.png" alt="EfestoAI logo" width="224" height="224" />
  </picture>
</p>

<p align="center">
  <a href="README.md">English</a> · <b>Italiano</b>
</p>

EfestoAI è una famiglia di soluzioni per l'inferenza AI locale, specifiche per
l'hardware. Thor Qwen4 è un porting containerizzato di
[Pico Thor](https://github.com/tu95/pico-thor) per **NVIDIA Jetson AGX Thor T5000**
(Blackwell SM110/SM110a, 128 GB di memoria unificata), ottimizzato e validato per
eseguire localmente Qwen4-35B-A3B.

- API Chat Completions compatibile con OpenAI e API Anthropic Messages nativa, con streaming e tool calling.
- Fino a 262.144 token per sessione, concorrenza configurabile e input nativo di immagini.
- Pesi del modello NVFP4, pesi dense e cache KV FP8, decodifica speculativa DFlash2 e sottospazio di abliteration rank-2 senza LoRA abilitato di default.
- Console web integrata per monitorare il servizio.

**Release corrente:** [1.1.0](https://github.com/xcesco/efestoai-thor-qwen4/releases/tag/1.1.0) ·
**Immagine Docker:** [`xcesco/efestoai-thor-qwen4:1.1.0`](https://hub.docker.com/r/xcesco/efestoai-thor-qwen4/tags) ·
**Motore:** Pico Thor v0.14.0 · **Architettura:** `linux/arm64` · **CUDA:** 13.5.1.

**Release 1.1.0** — Motore Pico Thor **v0.14.0**: sottospazio di abliteration
rank-2 senza LoRA (416 KiB di memoria GPU, disattivabile con
`PICO_QWEN4_SUBSPACE=off`), file della chiave API con ricaricamento a caldo,
console web v0.14 e rafforzamento della sicurezza del gateway.
Validata su Odino con una campagna A/B rispetto alla baseline 1.0.1 congelata:
**+26,3% di throughput aggregato** a parità di 8 slot (metrica storica della
campagna), 14/18 workload più veloci, 16/18 entro la soglia del 5%, nessuna
regressione funzionale critica. L'immagine finale impiega la configurazione
di pruning C04 (link statico + nvprune sm_110/sm_110a + strip): 366 MiB compressi /
0,58 GiB estratti, come la 1.0.1. Vedi le
[note della release (inglese)](reports/pico-v0.14.0/release-notes-1.1.0.md) e
il [report T04 in italiano](reports/pico-v0.14.0/T04.md).

L'immagine corrente occupa circa 0,58 GiB una volta estratta, come registrato
nel manifest della release. Contiene il runtime di inferenza e la console web,
non i pesi del modello. L'installer scarica e verifica separatamente i checkpoint richiesti.

## Installazione rapida

### Requisiti

- NVIDIA Jetson AGX Thor T5000 con driver NVIDIA e runtime Docker GPU funzionanti.
- Docker Engine, Docker Compose v2, `curl`, `openssl`, `sha256sum`, `flock`, `awk` e `sed`, più `jq` oppure Python 3.
- Accesso a Internet verso GitHub, Docker Hub e Hugging Face.
- Almeno **53 GiB di spazio libero** su disco per immagine, checkpoint e file temporanei (budget del manifest: 52,4 GiB). Deve essere disponibile anche memoria unificata sufficiente.

### Installazione e avvio

Esegui il seguente comando dalla directory in cui vuoi creare l'installazione:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash
```

In alternativa, scarica e ispeziona lo script prima di eseguirlo:

```bash
curl -fsSLo install.sh https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh
less install.sh
bash install.sh
```

L'installer seleziona la release stabile dal [manifest](install-manifest.json),
scarica l'immagine fissata al digest, scarica e verifica i checkpoint, crea un
file `.env` privato con una chiave API, avvia il servizio ed esegue smoke test
delle API. Non occorre clonare i sorgenti né compilare localmente.

Il primo avvio può richiedere diversi minuti per caricare il modello. Verifica
che nessun altro servizio di inferenza occupi la stessa memoria GPU o porta.

### Verifica dell'installazione

```bash
cd efestoai-thor-qwen4
docker compose ps
curl -fsS http://127.0.0.1:8000/health
```

Apri [http://127.0.0.1:8000/](http://127.0.0.1:8000/) su Thor, oppure
`http://<IP-LAN-Thor>:8000/` da un altro dispositivo fidato. L'installer
ascolta di default su `0.0.0.0` (tutte le interfacce IPv4); negli URL del
client usa l'indirizzo IP reale, non `0.0.0.0`. L'alias predefinito del
modello è `qwen4`. La chiave API è salvata nel file privato
`secrets/api-key` (permessi 0600): non condividerlo né committarlo.
Vedi [Utilizzo delle API](#utilizzo-delle-api) per gli esempi.

### Impostazioni predefinite dell'installer

| Impostazione | Valore predefinito |
| --- | --- |
| Directory di installazione | `./efestoai-thor-qwen4` |
| Nome container e progetto Compose | `efestoai-qwen4` |
| Bind host / porta HTTP | `0.0.0.0:8000` (tutte le interfacce IPv4) |
| Alias modello | `qwen4` |
| Contesto massimo per sessione | 262.144 token |
| Sessioni concorrenti | 4 |
| Drafter DFlash2 | `agentic-fp8` |
| Pesi dense / cache KV | FP8 / FP8 |
| Visione / abliteration rank-2 uncensored | Abilitate / abilitata |

Scegli 1, 2, 4 o 8 sessioni concorrenti in base alla memoria a disposizione.
I subtotali di memoria GPU misurati all'avvio per la configurazione di
riferimento sono 24,47, 27,59, 33,84 e 44,35 GiB rispettivamente. Includono i
pesi e la cache KV per slot, non l'intera memoria unificata di sistema:
serve ulteriore margine.

### Aggiornamento, riconfigurazione e gestione del servizio

Esegui i seguenti comandi dalla directory padre originale, oppure usa
`--dir /path/to/installation` per indicare un'installazione esistente:

```bash
# Aggiornamento alla release stabile corrente
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --update

# Modifica interattiva delle impostazioni
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --configure

# Verifica dei prerequisiti e dello stato senza modifiche
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --check
```

Aggiornamenti e riconfigurazioni verificano gli artefatti prima di fermare il
servizio e ripristinano automaticamente la configurazione precedente se
l'avvio o gli smoke test falliscono. I file dei modelli invariati, la chiave
API esistente e il bind configurato vengono conservati. Per abilitare l'accesso
LAN su un'installazione limitata a localhost, usa `--configure --bind 0.0.0.0 --non-interactive -y`.
Per limitare l'installazione a localhost, usa `--bind 127.0.0.1`.
Dalla 1.0.x alla 1.1.0 l'installer riusa modello base e drafter fissati,
scarica il nuovo asset rank-2 e conserva il vecchio adattatore LoRA per
il rollback. Usa `--dry-run` per visualizzare le modifiche previste.
Per tutte le opzioni, comprese `--slots`, `--drafter`, `--port`, `--bind`
e `--version`, esegui:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --help
```

Dalla directory di installazione usa `docker compose logs -f` per seguire i
log, `docker compose down` per fermare il servizio e `docker compose up -d`
per avviarlo.

## Installazione da sorgente

Usa questo metodo per compilare o modificare il motore, eseguire test di
sviluppo o riprodurre un deployment locale. Installa Git e Make oltre ai
requisiti precedenti.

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

Controlla `.env` prima dell'avvio. Imposta `PICO_API_KEY` con una chiave
privata generata casualmente (per esempio con `openssl rand -hex 32`,
salvandola in `.env`). Imposta `PICO_MAX_SLOTS=4` per allinearti
all'installazione rapida oppure mantieni la configurazione di riferimento
validata a 8 slot presente nei sorgenti. L'immagine è compilata localmente
come `efestoai-thor-qwen4:runtime` per impostazione predefinita.

```bash
make up
make logs
```

Esegui `make up` solo se intendi cambiare lo stato del servizio: il mutex
GPU ferma un eventuale container vLLM legacy denominato `qwen4`.
Per fermare questo deployment usa `make down`. Non avviare contemporaneamente
deployment da installer e sorgenti sulla stessa porta o con memoria GPU insufficiente.

### Compilazione e test

```bash
make test-ci         # Controlli statici e test installer/workflow (senza GPU)
make test-engine     # Test del motore e dei kernel
make test-api        # Test sul servizio in esecuzione
make test-security   # Test di autenticazione e sicurezza API
make help
```

La build usa immagini base fissate, il submodule Pico Thor fissato alla
v0.14.0 (`5a127b9`) e metadati OCI che identificano la revisione dei sorgenti.
Per visualizzare o eseguire un aggiornamento upstream usa `make update-dry`
oppure `make update REF=<upstream-tag>`: il candidato viene promosso solo
dopo il superamento dei controlli di regressione configurati. Vedi
[scripts/update.sh](scripts/update.sh).

## Configurazione

Le impostazioni sono nel file locale `.env`. Le variabili del deployment
usano il prefisso `EFESTOAI_`, quelle del motore `PICO_`. Ogni deployment
ha un solo servizio Compose, senza profili.

| Variabile | Funzione |
| --- | --- |
| `EFESTOAI_PORT` | Porta HTTP host (default 8000) |
| `EFESTOAI_BIND` | Bind host (installer: `0.0.0.0`; fallback Compose da sorgente: `127.0.0.1`) |
| `EFESTOAI_CONTAINER_NAME` | Nome del container |
| `EFESTOAI_MODELS_DIR` | Percorso host dei file dei modelli |
| `PICO_ALIAS` | Nome del modello esposto |
| `PICO_MAX_SLOTS` | Numero massimo di sessioni concorrenti |
| `PICO_MAX_CONTEXT` | Lunghezza massima del contesto per sessione |
| `PICO_DENSE_DTYPE` | Precisione dei pesi dense |
| `PICO_KV_DTYPE` | Precisione cache KV |
| `PICO_QWEN4_SUBSPACE` | Abliteration rank-2: vuoto per il rilevamento automatico (default), `off` per il modello standard, o percorso esplicito dell'asset nel container |
| `PICO_API_KEY` | Chiave di autenticazione API |

Per i deployment gestiti dall'installer usa `--configure` per aggiornare
le impostazioni in modo transazionale. Per i sorgenti consulta
[.env.example](.env.example). La configurazione Compose del solo deployment
si trova in [deploy/docker-compose.yml](deploy/docker-compose.yml); le build
da sorgente usano [docker-compose.yml](docker-compose.yml).

Le nuove installazioni ascoltano di default su tutte le interfacce IPv4
(`0.0.0.0`) e richiedono una chiave API generata automaticamente, se non fornita.
Limita l'accesso alla LAN fidata tramite firewall host/rete. Per consentire solo
localhost usa `EFESTOAI_BIND=127.0.0.1` (o `--bind 127.0.0.1` in installazione).
I sorgenti senza credenziali gestite dall'installer mantengono il fallback
solo localhost: per la LAN imposta esplicitamente `EFESTOAI_BIND=0.0.0.0`
e una `PICO_API_KEY` robusta prima dell'avvio.
Gli endpoint pubblici di liveness e metriche non richiedono autenticazione.
Non esporre direttamente il servizio a Internet.

## Utilizzo delle API

I client compatibili con OpenAI e Anthropic usano lo stesso indirizzo e porta.
Per le richieste autenticate imposta la variabile shell `PICO_API_KEY` con la
chiave della tua configurazione privata (installer: `secrets/api-key`).
Gli esempi si eseguono su Thor. Da un client LAN fidato sostituisci
`127.0.0.1` con l'IP LAN reale di Thor; adatta porta e alias se modificati.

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

Il modello supporta testo e immagini in input e testo in output. Il motore
accetta fino a 32 immagini per richiesta; i video possono essere inviati come
sequenza di immagini, ma non sono supportati la decodifica video nativa né
l'input audio.

## Benchmark su Jetson AGX Thor

Misure effettuate il **2026-12-27** (campagna `20261227-t02-campaign`) su
NVIDIA Jetson AGX Thor T5000 (JetPack R39.2.1, 128 GB di memoria unificata,
`nvpmodel` 120 W). Confronto tra **EfestoAI Pico Thor v0.14.0** (release 1.1.0,
digest immagine `e2592c0813f6`) e **ricetta NVIDIA vLLM Qwen4-35B-A3B**
(`max-num-seqs 4`, `gpu-memory-utilization 0.70`), sullo stesso host e
con lo stesso protocollo congelato (temperatura 0, seed 42, tre repliche;
mediane delle repliche).

| Workload | Concorrenza | EfestoAI Pico | Ricetta NVIDIA vLLM | Delta |
|---|---|---|---|---|
| Throughput sintetico (target 2048 input / 128 output) | 1 | 112,4 tok/s | 83,8 tok/s | **+34,1%** |
| Throughput sintetico | 8 | 240,5 tok/s | 216,5 tok/s | **+11,1%** |
| SPEED-Bench writing | 1 | 128,5 tok/s | 78,2 tok/s | **+64,3%** |
| SPEED-Bench writing | 8 | 304,3 tok/s | 196,5 tok/s | **+54,8%** |
| SPEED-Bench summarization | 1 | 145,9 tok/s | 85,8 tok/s | **+70,0%** |
| SPEED-Bench summarization | 8 | 354,7 tok/s | 218,2 tok/s | **+62,5%** |

Token di output al secondo aggregati sull'intera finestra delle richieste
(TTFT incluso). Delta = (EfestoAI / NVIDIA − 1) × 100. A C1 la concorrenza
è comparabile; a C4 e C8 le configurazioni differiscono (NVIDIA
`max-num-seqs 4` ammette al massimo quattro sequenze, perciò a C8 accoda
richieste; EfestoAI alloca 4 o 8 slot per sessione). C4 è l'abbinamento più
vicino alla ricetta (4 slot vs `max-num-seqs 4`). I casi in cui EfestoAI
**non prevale** sono: throughput sintetico a C4 (194,0 vs 207,4 tok/s,
−6,5%), stress a quattro sessioni con prefill sovrapposto NVIDIA (TTFT
Pico cresce di circa 12 s per sessione) e TTFT a cache calda su contesti
lunghi. Pico ha TPOT migliore a C1 e C4, peggiore a C8.

Tabelle complete, grafici, picchi di risorse, anomalie e limitazioni:
[report dei benchmark in italiano](reports/jetson-ai-lab-benchmark/REPORT.md);
[guida per riprodurre i benchmark](docs/benchmarks-jetson-ai-lab.it.md);
[dati esportati (CSV/JSON)](reports/jetson-ai-lab-benchmark/data/).
Il catalogo NVIDIA Jetson AI Lab **non contiene un valore pubblicato per
Qwen4-35B-A3B** alla data della campagna: la baseline è quindi la misura
locale effettuata con la ricetta NVIDIA (vedi report).

## Modelli e validazione

La configurazione predefinita usa i seguenti checkpoint:

- Modello base: [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4).
- Drafter: [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent).
- Abliteration rank-2 uncensored: [qwen4-abliteration_edit.safetensors](https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors) (421 KiB su disco, circa 416 KiB di memoria GPU). L'installer scarica l'asset dalla release Pico Thor, verifica il checksum SHA-256 nel manifest e lo salva come `models/Qwen4-35B-A3B-NVFP4/abliteration_edit.safetensors` (rispetto alla directory predefinita). Pico lo rileva automaticamente all'avvio. Il vecchio adattatore LoRA da 138 MB non è più necessario e rimane sul disco dopo l'aggiornamento per il rollback.

L'installer supporta altre varianti di drafter; vedi revisioni, checksum
e stato sperimentale in [install-manifest.json](install-manifest.json).

Il profilo di riferimento a 8 slot ha raggiunto **324,5 token/s aggregati**
nella campagna 7UB-RIF su NVIDIA Jetson AGX Thor T5000 (otto sessioni concorrenti
con contesto di test 64K). È un **risultato storico**, antecedente alla release
1.1.0 e ottenuto con un workload differente (contesto 64K, harness 7UB-RIF).
Non è confrontabile con la tabella dei [benchmark su Jetson AGX Thor](#benchmark-su-jetson-agx-thor),
né rappresenta la velocità di una singola sessione o una garanzia per ogni
workload/release. Vedi [configurazione di riferimento ed evidenze](docs/config-riferimento-7ub-20261221.md)
e [report di validazione 1.0.1](reports/cuda-library-pruning/REPORT.md).

## Documentazione

- [Inventario piattaforma](docs/platform-inventory.md) e [piano di porting](docs/porting-plan.md)
- [Configurazione storica di riferimento (2026-12-21)](docs/config-production-20261221.md), [contratto runtime Pico v0.14](docs/contratto-runtime-v014-20261226.md) e [registro rischi](docs/risk-register.md)
- [Progettazione e validazione dell'installer](reports/one-command-installer/REPORT.md)
- [Workload dei benchmark](benchmarks/workloads/README.md) e [risultati grezzi](benchmarks/results/)
- [Guida benchmark Jetson AI Lab](docs/benchmarks-jetson-ai-lab.it.md), [protocollo](benchmarks/protocol/README.md) e [report dettagliato](reports/jetson-ai-lab-benchmark/REPORT.md)
- [Roadmap](ROADMAP.md), [changelog](CHANGELOG.md) e [release GitHub](https://github.com/xcesco/efestoai-thor-qwen4/releases)
- [Workflow agentico GitHub](docs/github-workflow.md)

I report storici e le evidenze conservano la lingua, la versione e le
configurazioni originali. I benchmark correnti sono disponibili anche
[in inglese](README.md), con gli stessi dati e grafici.

## Licenza e riconoscimenti

Il motore di inferenza è basato su [Pico Thor](https://github.com/tu95/pico-thor).
La licenza originale e le notifiche di terze parti sono conservate nel
[submodule upstream](upstream/pico-thor-qwen4). I checkpoint dei modelli
sono soggetti alle rispettive licenze di Hugging Face. Le modifiche
specifiche Jetson, quando necessarie, sono mantenute in
[patches/jetson-thor](patches/jetson-thor).
