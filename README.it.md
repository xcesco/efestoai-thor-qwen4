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

EfestoAI Thor Qwen4 è un porting containerizzato di [Pico Thor](https://github.com/tu95/pico-thor)
per **NVIDIA Jetson AGX Thor T5000** (Blackwell SM110/SM110a, 128 GB di memoria unificata).
L'obiettivo è ottenere prestazioni di inferenza locale superiori alla
[ricetta vLLM NVIDIA Jetson AI Lab](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/)
per Qwen4-35B-A3B, soprattutto nei workload interattivi e agentici, mantenendo
il supporto a contesti lunghi, immagini e API OpenAI e Anthropic.

**Release:** [1.2.1](https://github.com/xcesco/efestoai-thor-qwen4/releases/tag/1.2.1) ·
**Motore:** Pico Thor v0.14.0 + patch della campagna 20 SM ·
**Immagine:** [`xcesco/efestoai-thor-qwen4:1.2.1`](https://hub.docker.com/r/xcesco/efestoai-thor-qwen4/tags) ·
**Piattaforma:** `linux/arm64`, CUDA 13.5.1

## Prestazioni su Jetson AGX Thor

### 1.1.0 — confronto con NVIDIA vLLM

Il 27 dicembre 2026 abbiamo confrontato EfestoAI **1.1.0** (8 slot a C1/C8, 4 a C4) con la
ricetta NVIDIA vLLM eseguita sullo stesso Thor T5000. Con una richiesta
alla volta (C1), il throughput di output è aumentato del **34,1%** nel test
sintetico, del **64,3%** nella scrittura e del **70,0%** nella sintesi.
Le percentuali usano le mediane dei CSV prima dell’arrotondamento nel grafico.

![Throughput end-to-end C1: sintetico 112,4 vs 83,8 tok/s; scrittura 128,5 vs 78,2; sintesi 145,9 vs 85,8.](docs/assets/benchmark-c1.it.png)

A C8, EfestoAI ha raggiunto **354,7 tok/s aggregati** nella sintesi rispetto
a 218,2 tok/s (+62,5%), ma la configurazione NVIDIA ammetteva al massimo
quattro sequenze, accodando le altre: la concorrenza effettiva lato server è
diversa. A C4 NVIDIA ha prevalso nel throughput sintetico (207,4 vs
194,0 tok/s, −6,5% per EfestoAI), mentre EfestoAI ha prevalso nella scrittura
e nella sintesi. Con un prompt target di 255K, il TTFT a cache fredda è stato
28,4 vs 46,7 s (un solo campione cold), ma NVIDIA ha TTFT inferiore a cache
calda e prefill sovrapposto più efficace nello stress a quattro sessioni su
contesti lunghi. Il decode per token di Pico è più lento a C8.

*Metodo:* 2026-12-27, JetPack R39.2.1, 120 W, stesso dispositivo, workload
congelato, tre repliche (mediane prevalentemente a cache calda). Input sintetico target 2048 token
(~2262 misurati); 128 token in output. Limite SPEED-Bench 256 token
(tronca il reasoning nella scrittura). I tok/s di output includono il TTFT
e non misurano il puro decode. Si confrontano due deployment con checkpoint,
decodifica speculativa e impostazioni differenti, non i soli motori.
Al momento della campagna non erano pubblicati risultati Qwen4 nel catalogo NVIDIA.

[Report completo, C1/C4/C8 e contesti lunghi](reports/jetson-ai-lab-benchmark/REPORT.md) ·
[Riprodurre i benchmark](docs/benchmarks-jetson-ai-lab.it.md) ·
[Risultati CSV/JSON](reports/jetson-ai-lab-benchmark/data/)

### 1.2.0 — configurazione nativa a 20 SM (Epic #30)

Il test T06 ha confrontato la configurazione per i 20 SM del T5000 con
quella di riferimento calibrata per i 14 SM di DRIVE Thor. Nel test sintetico
C1 la mediana è salita da **106,2 a 117,7 tok/s (+10,9%)** rispetto alla
baseline preriscaldata dello stesso test. Le due repliche senza interferenze
hanno raggiunto 117,7 e 117,8 tok/s. La prima, con un agente in esecuzione,
si è fermata a 58,4 tok/s. Il valore di 112,4 tok/s nel grafico appartiene
alla campagna precedente.

Il tempo per token di output (TPOT) è diminuito del 6,5% nel test sintetico
C1 e dell’11,0–12,3% a 255K, mentre a 131.072 token è aumentato del 5,9%.
A C4 e C8 le code dovute ai diversi slot disponibili (2 contro 8) impediscono
di isolare l’effetto delle ottimizzazioni.

La release usa `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_GDN_OPT_MASK`,
`PICO_MOE_PCTAS_DN`, `PICO_MOE_WARPS_DN` e `PICO_MOE_M9_TC_CTAS`. Il motore
non verifica il numero di SM. Su Thor con un numero diverso di SM occorre
ripetere le misure.

[Report T06 (sintesi inglese)](experiments/20sm/docs/report-t06.en.md) ·
[Report T06 (italiano, completo)](experiments/20sm/docs/report-t06.md) ·
[Banco kernel 20 SM](experiments/20sm/README.md)

### 1.2.1 — pruning C04 delle librerie NVIDIA

La 1.2.1 mantiene il motore e le impostazioni della 1.2.0. Il profilo C04
dell’esperimento #14 applica `nvprune` a cuBLAS e cuBLASLt per sm_110 e
sm_110a, le collega staticamente e rimuove i simboli superflui. In
`/usr/local/cuda/lib64` resta solo `libcudart.so.13`. L’immagine occupa
**366 MiB compressa e 0,58 GiB estratta** (−30,9% e −24,0% rispetto alla 1.2.0).

Nel confronto C1 con la 1.2.0 a motori preriscaldati, il throughput sui sei
test a contesto lungo è variato dal **−2,4% al +1,9%**. A 255K il TPOT è
aumentato dell’11,0%. Nel test sintetico la mediana è scesa da **85,1 a
52,8 tok/s (−38,0%)**. Le tre repliche della 1.2.1 variavano da 52,7 a
100,9 tok/s. Con questa variabilità il test non isola l’effetto del pruning.
Le [note della release](reports/pico-v0.14.0/release-notes-1.2.1.md)
riportano i valori per replica e discutono il ruolo di DFlash2.

Il layout dynamic-link della 1.2.0 resta disponibile come override degli
build-arg del compose (`LINK_MODE=dynamic PRUNE_CUBLAS=none PRUNE_LT=none`).

## Funzionalità

- Input nativo di immagini, fino a 262.144 token per sessione e 1/2/4/8 sessioni configurabili.
- Chat Completions compatibile con OpenAI e Anthropic Messages nativa, streaming e tool calling.
- Modello NVFP4, pesi dense e cache KV FP8, decodifica speculativa DFlash2 agentica; abliteration rank-2 opzionale (abilitata di default).
- Console web di monitoraggio e API autenticate.
- Runtime Docker compatto: **366 MiB compressi / 0,58 GiB estratti** per la
  1.2.1 (cuBLAS/cuBLASLt statici + pruning C04: la build di default dal 1.2.1),
  esclusi i pesi. La 1.2.0 usava il layout più grande a link dinamico non
  potato (530 MiB / 0,77 GiB — esattamente il layout misurato nella campagna
  20 SM): resta disponibile come override degli build-arg del compose
  (`LINK_MODE=dynamic`, `PRUNE_CUBLAS=none`, `PRUNE_LT=none`), e il layout
  potato si può ri-selezionare esplicitamente (`LINK_MODE=static`,
  `PRUNE_CUBLAS=sm110`, `PRUNE_LT=sm110`).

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

```bash
cd efestoai-thor-qwen4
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
| Drafter | `agentic-fp8` |
| Precisione dense / KV | FP8 / FP8 |
| Visione / abliteration rank-2 | Abilitate / abilitata |

La chiave API si trova in `secrets/api-key` (permessi 0600). Non pubblicarla
né condividerla. L'installer ascolta su tutte le interfacce IPv4: limita
l'accesso alla LAN fidata tramite firewall. Liveness e metriche sono
senza autenticazione. Non esporre il servizio direttamente a Internet.
Per limitare l'accesso a localhost usa `--bind 127.0.0.1`.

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

*Schermata di una sessione con 8 slot configurati e 1 attivo. I 127,4 tok/s
indicano la velocità di decodifica in quell’istante. Il grafico C1 misura
invece il throughput end-to-end, incluso il TTFT. L’installer usa 4 slot
per impostazione predefinita.*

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
(generala con `openssl rand -hex 32`). `PICO_MAX_SLOTS=4` è il default di
Compose, dell'entrypoint e dell'installer: uno slot è un contesto KV in
parallelo (~3.1 GiB l'uno a 256K fp8, quindi 4 slot riservano 12.50 GiB).
Il preset validato da 8 slot della 1.0.x resta disponibile come override nel
`.env` (`PICO_MAX_SLOTS=8`). Il Compose da sorgente ascolta su localhost per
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

- [Protocollo benchmark](benchmarks/protocol/README.md) · [Workload](benchmarks/workloads/README.md) · [Riferimento storico](docs/config-riferimento-7ub-20261221.md) · [Validazione della release 1.1.0](reports/pico-v0.14.0/T04.md) · [Banco 20 SM e report T06](experiments/20sm/README.md)
- [Note della release 1.2.1 (inglese)](reports/pico-v0.14.0/release-notes-1.2.1.md) · [Note della release 1.2.0 (inglese)](reports/pico-v0.14.0/release-notes-1.2.0.md) · [Note della release 1.1.0 (inglese)](reports/pico-v0.14.0/release-notes-1.1.0.md) · [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
- [Inventario piattaforma](docs/platform-inventory.md) · [Piano di porting](docs/porting-plan.md) · [Configurazione storica](docs/config-production-20261221.md) · [Contratto runtime Pico v0.14](docs/contratto-runtime-v014-20261226.md) · [Registro rischi](docs/risk-register.md)
- [Workflow agentico GitHub](docs/github-workflow.md)

## Licenza e riconoscimenti

Basato su [Pico Thor](https://github.com/tu95/pico-thor); la licenza e le
notifiche di terze parti sono conservate nel [submodule upstream](upstream/pico-thor-qwen4).
I checkpoint sono soggetti alle rispettive licenze di Hugging Face.
Le eventuali patch specifiche Jetson sono in [patches/jetson-thor](patches/jetson-thor).
