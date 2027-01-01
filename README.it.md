<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/efestoai-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/efestoai-logo.png" />
    <img src="docs/assets/efestoai-logo.png" alt="EfestoAI logo" width="224" height="224" />
  </picture>
</p>

# EfestoAI — AGX Thor Qwen4

<p align="center">
  <a href="README.md">English</a> · <b>Italiano</b>
</p>

Ho creato **EfestoAI** per rendere semplice l’installazione di **Qwen4-35B-A3B NVFP4**
su **NVIDIA Jetson AGX Thor T5000**. Con un solo comando puoi scaricare i modelli
e avviare il servizio in Docker, senza compilare il motore.

Il progetto si basa sull’ottimo lavoro di [Pico Thor](https://github.com/tu95/pico-thor),
il motore di inferenza che esegue Qwen4 con **DFlash2 Agentic FP8**.
EfestoAI prepara la configurazione, genera la chiave API e verifica che il
servizio risponda. Puoi usare le API OpenAI e Anthropic con immagini, chiamate
a strumenti, streaming e contesti da 256K token.

Abbiamo misurato sullo stesso Thor i tempi di risposta di EfestoAI e della
[ricetta vLLM di NVIDIA Jetson AI Lab](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/). Nel test di scrittura di SPEED-Bench
con una richiesta alla volta, EfestoAI 1.2.1 ha impiegato **2,025 secondi**
contro **3,252**. Con vLLM il primo token è arrivato prima.

[Installazione rapida](#installazione-rapida) · [API e Claude Code](#api-e-claude-code) · [Compilazione](#compilazione) · [Release 1.2.2](https://github.com/xcesco/efestoai-agx-thor-qwen4/releases/tag/1.2.2)

> **Rinomina del repository:** [`efestoai-agx-thor-qwen4`](https://github.com/xcesco/efestoai-agx-thor-qwen4) è il nome canonico. Il [vecchio URL GitHub](https://github.com/xcesco/efestoai-thor-qwen4) resta un redirect. Le immagini Docker esistono sotto entrambi i nomi — `xcesco/efestoai-thor-qwen4` (storico; le release 1.0.0–1.2.1 sono state pubblicate lì e i cinque tag stabili sono mirrorizzati su entrambi i repository con digest identici) e `xcesco/efestoai-agx-thor-qwen4` (canonico; dalla release 1.2.2 il manifest dell'installer lo referencia); servizio/container Compose `efestoai-qwen4` e alias API `qwen4` restano invariati.

## Prestazioni su Thor T5000

EfestoAI ha generato più token al secondo in **8 prove su 9**. Il test ha usato 8 slot su EfestoAI (4 predefiniti) e fino a 4 sequenze attive su vLLM.
I tempi in tabella includono l’attesa del primo token e si riferiscono a una richiesta alla volta.

| Test | EfestoAI (tok/s) | vLLM (tok/s) | Variazione | Secondi (EfestoAI / vLLM) |
|---|---:|---:|---:|---:|
| Scrittura | **128,5** | 78,2 | **+64,3%** | 2,025 / 3,252 |
| Sintesi | **145,0** | 85,8 | **+69,1%** | 1,535 / 2,795 |
| Sintetico | **116,6** | 83,8 | **+39,2%** | 0,994 / 1,570 |

![Throughput aggregato con 1, 4 e 8 richieste simultanee. Nella sintesi con 8 richieste EfestoAI raggiunge 366,1 tok/s contro 218,2. Nel sintetico con 4 richieste perde il 9,5%.](docs/assets/throughput-1.2.1.it.svg)

Il grafico mostra i token al secondo complessivi con 1, 4 e 8 richieste simultanee (C1, C4, C8).
Con 8 richieste di sintesi EfestoAI ha raggiunto **366,1 tok/s** complessivi.
Nel test sintetico a 4 richieste è rimasto indietro del 9,5%. vLLM ha anche
completato prima le risposte brevi su contesti lunghi già in cache.

<details>
<summary>Come abbiamo misurato le prestazioni</summary>

Abbiamo eseguito le due configurazioni sullo stesso T5000 a 120 W in sessioni
separate. I valori sono
le mediane di tre prove dopo il riscaldamento. Nel test sintetico C1 i risultati
di EfestoAI sono variati da 83,6 a 116,8 tok/s.

[Protocollo](benchmarks/protocol/README.md) · [Carichi di lavoro](benchmarks/workloads/README.md) · [Prove a uno slot](reports/pico-v0.14.0/release-notes-1.2.1.md)

</details>

[Confronto completo con NVIDIA](reports/efestoai-1.2.1-vs-official-recipe/REPORT.md) · [Versioni precedenti](docs/benchmark-history.it.md)

## Disco e memoria

Riserva **53 GiB di spazio libero** per l’installazione. L’installer scarica i pesi separatamente dall’immagine Docker.

| Risorsa | Occupazione |
|---|---:|
| [Immagine Docker](benchmarks/results/measure-121/measure.txt) | **366 MiB** da scaricare · 0,58 GiB estratta |
| [Pesi dei modelli su disco](install-manifest.json) | 44,56 GiB |
| RAM del motore con [4 slot](reports/issue37/evidence/memcheck-load.txt) (predefiniti) | **47,42 GiB** |
| RAM del motore con [8 slot](reports/issue37/evidence/memcheck-8slot-load.txt) | **68,51 GiB** |

Ogni slot permette una sessione simultanea da 256K token. Abbiamo misurato
la RAM allocata dal motore con una [build di sviluppo](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/37).

## Installazione rapida

### Prerequisiti

- Jetson AGX Thor T5000 con Linux ARM64 e **53 GiB liberi** su disco.
- **Docker Engine** in esecuzione e accessibile dal tuo utente, con **Docker Compose v2**.
- **NVIDIA Container Toolkit** con il runtime `nvidia` registrato in Docker.
- Accesso a GitHub, Docker Hub e Hugging Face per scaricare script, immagine e modelli.

<details>
<summary>Verifica Docker e il runtime NVIDIA prima di installare</summary>

Esegui questi comandi sul Thor con lo stesso utente che lancerà l’installer.

```bash
docker compose version
docker info --format '{{range $name, $_ := .Runtimes}}{{println $name}}{{end}}'
```

Il primo comando deve mostrare la versione di Compose. Nell’elenco del secondo
deve comparire `nvidia`. Se manca, configura NVIDIA Container Toolkit per Docker
prima di procedere.

Lo [script](install.sh) usa anche `curl`, `openssl`, `sha256sum`, `flock`, `awk`,
`sed` e almeno uno tra `jq` e Python 3.

</details>

### Avvio

**Accesso di rete.** L’installer propone `0.0.0.0:8000`. Limita l’accesso alla
LAN fidata perché lo stato del servizio e le metriche sono pubblici.
Per l’uso solo su Thor scegli `127.0.0.1` quando lo script chiede l’indirizzo.

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash
```

L’installer propone di creare `efestoai-agx-thor-qwen4` nella cartella corrente.
Le installazioni esistenti in `efestoai-thor-qwen4` vengono riutilizzate se rilevate;
usa `--dir` per scegliere esplicitamente la directory (obbligatorio se entrambe contengono un’installazione).
Se la porta è occupata, ti chiede di sceglierne un’altra.

**Entra nella cartella di installazione** per i comandi successivi. Se hai
cambiato porta, usa quella scelta al posto di `8000` in tutti gli esempi.

```bash
docker compose ps
curl -fsS http://127.0.0.1:8000/health
```

Verifica che il container risulti `healthy` e che `/health` risponda `OK`.
Se il servizio non parte, controlla `docker compose logs --tail 50`.

<details>
<summary>Configurazione predefinita e precisione dei modelli</summary>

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

</details>

## API e Claude Code

L’installer mostra la nuova chiave una sola volta. Per rivederla usa
`cat secrets/api-key`. Tienila privata. Per provare le API sul Thor puoi
caricarla nella sessione corrente senza stamparla.

```bash
export PICO_API_KEY="$(cat secrets/api-key)"
```

Gli esempi usano l’alias predefinito `qwen4`. Da un altro computer sulla LAN, usa l’indirizzo del Thor al posto di `127.0.0.1`.

### Chat Completions compatibile con OpenAI

```bash
curl -fsS http://127.0.0.1:8000/v1/chat/completions \
  -H "Authorization: Bearer $PICO_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Saluta in italiano."}],"max_tokens":128}'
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

Puoi inviare fino a 32 immagini per richiesta. Per i video estrai prima i fotogrammi. Il motore non accetta direttamente video o audio.

## Console web

Apri [la console su Thor](http://127.0.0.1:8000/) o `http://<IP-del-Thor>:8000/` dalla LAN per controllare velocità, memoria, cache e contesto di ogni sessione.

<p align="center">
  <img src="docs/assets/efestoai-web-console.webp" alt="Console web di Pico Thor con il servizio Qwen4 su Thor, otto slot configurati (uno attivo), velocità di decode e statistiche della cache" width="560" />
</p>

*Esempio della console con 8 slot, di cui uno attivo. L’installer configura 4 slot per impostazione predefinita.*

## Aggiornamenti e configurazione

Dalla cartella di installazione, esegui il comando che ti serve.

```bash
# Aggiorna alla versione stabile
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash -s -- --dir "$PWD" --update
```

```bash
# Cambia porta, sessioni o drafter
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash -s -- --dir "$PWD" --configure
```

Gli aggiornamenti conservano la chiave e riutilizzano i modelli invariati. Per fermare e riavviare il servizio usa `docker compose down` e `docker compose up -d`.

## Compilazione

Se vuoi modificare il motore, installa anche Git e Make. Il codice in `main` può includere modifiche successive alla versione stabile.

Per un checkout Git esistente, aggiorna il remote senza clonare nuovamente:

```bash
git remote set-url origin https://github.com/xcesco/efestoai-agx-thor-qwen4.git
```

```bash
git clone --recurse-submodules https://github.com/xcesco/efestoai-agx-thor-qwen4.git
cd efestoai-agx-thor-qwen4
cp .env.example .env
chmod 600 .env
make doctor
make build
make models
make models-check
```

Genera una chiave con `openssl rand -hex 32` e assegnala a `PICO_API_KEY`
nel file `.env`. La configurazione da sorgente ascolta su localhost.
Per l’accesso dalla LAN imposta anche `EFESTOAI_BIND=0.0.0.0`.

> **Attenzione** — `make up` ferma il container vLLM `qwen4` se è attivo.
> Verifica che la porta sia libera e che ci sia memoria sufficiente.

```bash
make up
make logs
```

Per fermare il servizio usa `make down`. Per i comandi di test usa `make help`.

<details>
<summary>Opzioni di compilazione e file Compose</summary>

La build predefinita usa cuBLAS e cuBLASLt con collegamento statico e conserva solo il codice per SM110 e SM110a. Per il collegamento dinamico imposta `LINK_MODE=dynamic`, `PRUNE_CUBLAS=none` e `PRUNE_LT=none`. Cambiare questi parametri può richiedere la ricompilazione completa del motore.

[Configurazione](.env.example) · [Compose da sorgente](docker-compose.yml) · [Compose dell’installer](deploy/docker-compose.yml)

</details>

## Modelli

- [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4) — modello base.
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) — drafter predefinito (FP8).
- [Asset di abliteration rank-2](https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors) — per disattivarlo imposta `PICO_QWEN4_SUBSPACE=off`.

I modelli sono scaricati separatamente dall'immagine Docker. Revisioni
fissate, checksum e drafter sperimentali sono nel [manifest](install-manifest.json).

## Documentazione

- [Note della release 1.2.2 (inglese)](reports/releases/release-notes-1.2.2.md) · [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
- [Installer](reports/one-command-installer/REPORT.md) · [Immagine Docker](https://hub.docker.com/r/xcesco/efestoai-agx-thor-qwen4/tags)

<details>
<summary>Archivio tecnico e workflow GitHub</summary>

- [Inventario piattaforma](docs/platform-inventory.md) · [Piano di porting](docs/porting-plan.md) · [Configurazione storica](docs/config-production-20261221.md) · [Contratto runtime Pico v0.14](docs/contratto-runtime-v014-20261226.md) · [Registro rischi](docs/risk-register.md)
- [Workflow agentico GitHub](docs/github-workflow.md)

</details>

## Licenza e riconoscimenti

La licenza di Pico Thor e gli avvisi di terze parti sono disponibili nel
[sottomodulo di Pico Thor](upstream/pico-thor-qwen4).
I checkpoint sono soggetti alle rispettive licenze di Hugging Face.
Le eventuali patch specifiche Jetson sono in [patches/jetson-thor](patches/jetson-thor).
