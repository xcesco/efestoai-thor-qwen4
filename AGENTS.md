# AGENTS.md — Operating rules for efestoai-agx-thor-qwen4

Progetto: porting containerizzato di Pico Qwen4 su NVIDIA Jetson AGX Thor T5000
(Odino). Per la stabile consulta la release pubblicata su GitHub. La versione
upstream del motore è distinta dalla versione di EfestoAI.

## Identità del progetto

- Repository GitHub canonico: `xcesco/efestoai-agx-thor-qwen4`; `xcesco/efestoai-thor-qwen4` resta l'alias tramite redirect GitHub.
- Docker Hub (dal 2027-01-01): `xcesco/efestoai-thor-qwen4` (storico; è il
  riferimento `image_repo` del manifest dell'installer) e
  `xcesco/efestoai-agx-thor-qwen4` (mirror dei cinque tag stabili con digest
  identici) restano entrambi disponibili e non si eliminano tag. I tag locali
  delle immagini mantengono il nome storico. Il repository di pubblicazione
  della prossima release stabile si sceglie con autorizzazione esplicita.
- Il servizio/container predefinito è `efestoai-qwen4`, l'alias del modello esposto è `qwen4`. Le directory di installazione legacy restano valide.

## Build e versioni

Prima di assegnare una milestone, creare una build o preparare una release,
leggi e applica [build-release](.claude/skills/build-release/SKILL.md).

- Sviluppo per issue: tag Docker `dev-<numero issue>` locale per default. Usa gli
  override della skill anche per i test. Mantieni la versione ufficiale e
  registra le modifiche in `Unreleased`.
- Nessun push automatico delle immagini dev. Solo su richiesta esplicita
  dell'utente pubblica il tag dev indicato, con pruning C04 e test. Questo
  permesso non si estende alle build successive, a `latest` o alle release.
- Build cumulativa: perimetro e versione derivano dalla milestone GitHub.
  Verifica i commit inclusi e lo stato `ai:verified` di tutte le issue prima
  della RC locale `X.Y.Z-rc.N`. Applica sempre C04 alla RC.
- Prima di ogni build da milestone crea o aggiorna le note di rilascio in
  `reports/releases/release-notes-X.Y.Z.md`. Per ogni issue risolta includi
  numero con link GitHub, titolo e breve descrizione del risultato verificato.
  Usa le stesse note per la pubblicazione autorizzata.
- Completare una issue o richiedere una build non autorizza mai una release.
  Tag Git, pubblicazione della stabile e aggiornamento di `latest` solo su richiesta
  esplicita di rilascio. Il deploy su Odino è separato.

## Regole operative (vincolanti)

1. **Non toccare i servizi esterni al progetto.** Il servizio di progetto è il
   container `efestoai-qwen4` (motore Pico, porta 8000; nelle installazioni
   storiche può essere `efestoai-thor-qwen4`): arresti/riavvii solo pianificati e con procedura di ripristino
   documentata. Il servizio vLLM `qwen4` (ex servizio sostituito al
   cut-over 2026-12-21) resta **fermo come rollback** (restart `no`, container
   e immagine intatti); gli altri container (`neon-*`, `portainer`, ecc.) non
   si toccano.
2. **Porta progetto: 8000** (dal cut-over 2026-12-21; la porta pre-switchover
   8030 è ritirata da T02, 2026-12-23). **Bind (T07)**: default `127.0.0.1`
   (solo localhost, `PICO_BIND` assente nel compose); posture LAN **esplicita**
   = `PICO_BIND=0.0.0.0` (autorizzato 2026-12-20) **più** `PICO_API_KEY` nel
   `.env` locale (mai nel repository). Il token è identico a quello del
   ritirato `qwen4`, così i client esistenti (Claude Code) funzionano
   invariati. Cut-over e rollback: `scripts/switchover-pico.sh`,
   `docs/switchover-qwen4-pico-20261221.md`; sicurezza API:
   `scripts/test-security.sh`, `reports/consolidation-1.0.0/T07.md`.
3. **Nessuna modifica globale dell'host** senza autorizzazione esplicita: driver NVIDIA, CUDA di sistema, JetPack/L4T, hugepages, kernel, systemd, configurazioni Docker globali, profilo energetico, reboot, cancellazione modelli.
4. **Nessun token/credenziale nel repository.** I repo HF target sono pubblici; non copiare `HF_TOKEN` da altri container.
5. **Nessun push/pubblicazione su remoti** senza autorizzazione.
6. **Nessun risultato sintetico o inventato**: ogni affermazione di test/benchmark deve derivare da output reali salvati in `benchmarks/results/<run-id>/`.
7. Modifiche al motore upstream solo tramite **patch minime** in `patches/jetson-thor/`, applicate al submodule; identificatori e commenti del codice in **inglese**. Directory `patches/jetson-thor/` **vuota** dallo sviluppo v0.12.0 (zero patch da rebase; cfr. CHANGELOG).
8. **README.md in inglese**, **README.it.md in italiano**, con selettore di lingua in apertura. Guide e report pubblici dei benchmark in entrambe le lingue, collegati dal README corrispondente; aggiornare insieme le due versioni mantenendo identici dati, grafici, configurazioni e limitazioni. Conservare report tecnici storici e raw nella lingua originale. Altra documentazione e report interni in italiano; commenti e identificatori in inglese; nessun termine cinese.
9. Commit git piccoli e descrittivi; baseline prima di ogni modifica significativa.
10. Se una fase è bloccata, procedere con le fasi indipendenti e documentare il blocco (vedi `docs/risk-register.md`).

## Pruning CUDA obbligatorio per le immagini Docker da pubblicare

Per ogni build runtime destinata alla pubblicazione su qualsiasi registry, incluse
release candidate, ricostruzioni e aggiornamenti di tag, applicare il profilo C04
di [issue #14](reports/cuda-library-pruning/REPORT.md). Passare esplicitamente
questi argomenti di build anche se i default locali o di Compose sono diversi:

```sh
--build-arg LINK_MODE=static \
--build-arg PRUNE_CUBLAS=sm110 \
--build-arg PRUNE_LT=sm110
```

Prima del push verificare nei log della build che entrambi gli archivi cuBLAS
e cuBLASLt siano stati sottoposti a `nvprune` per `sm_110` e `sm_110a` e che
il linker usi gli archivi ridotti. Controllare che il binario finale non dipenda
da `libcublas.so` o `libcublasLt.so`. La dipendenza da `libcudart.so.13` è prevista.
Eseguire i test di release sulla stessa immagine da pubblicare e registrarne
l'identificativo e gli esiti. Se il pruning manca, fallisce o non è verificabile,
fermare la pubblicazione e segnalare il problema. Non ripiegare sul linking dinamico.

Le build locali di sviluppo e benchmark possono usare altri profili. Prima di
promuoverle a release, ricostruirle e validarle con C04 se non già conformi.

## Layout

- `upstream/pico-thor-qwen4/` — submodule git fissato a v0.12.0 (`6b747da`).
- `patches/jetson-thor/` — patch specifiche Jetson (quilt-style); vuote dal v0.12.0.
- `configs/engine-defaults.yaml` — documentazione del profilo production validato.
- `scripts/` — utility di build/deploy/test/benchmark/aggiornamento (`update.sh`, `migrate-container.sh`, `gpu-mutex.sh`, `doctor.sh`, `test-security.sh`, `github-workflow/ghw.sh`).
- `tests/` — test di piattaforma, kernel, inferenza, API, multimodali, agentici, stabilità, workflow GitHub.
- `benchmarks/` — workload versionati, runner, risultati (`results/<run-id>/`).
- `docs/` — analisi, inventario, piano di porting, registro rischi, guida GitHub workflow.
- `reports/consolidation-1.0.0/` — report di consolidamento Epic #1 (T01…T10 + verifiche).
- `.env.example` — template di configurazione; `.env` locale (segreti) da NON includere in un commit.
- `models/` — checkpoint (NON includere in un commit; vedi `.gitignore`; solo nel checkout principale, i worktree non li hanno).

## Comandi principali

Vedi `make help`. Flusso tipico: `make doctor` → build e test con gli override di `build-release` → `make models` → `make up` (profilo `production`, default da T02) → `make test-api` → `make benchmark`. Sicurezza API: `make test-security` (T07). Aggiornamento upstream transazionale: `make update-dry` / `make update REF=…` (T05). Protocollo issue: `make test-github-workflow`.

## GitHub Agentic Workflow

Le issue affidate ad agenti AI seguono il protocollo descritto in
`docs/github-workflow.md` (skill: `.claude/skills/github-workflow/`, motore:
`scripts/github-workflow/ghw.sh`, gestore: `.claude/agents/github-workflow-manager.md`).

1. Ogni esecuzione di issue è subordinata al gate `ai:ready` (fail-closed: 6
   condizioni verificate su GitHub; su qualunque fallimento si ferma).
2. L'agente principale **può** delegare al **github-workflow manager**
   (subagente) oppure eseguire direttamente i controlli e gli aggiornamenti di
   stato con `ghw.sh` (direttiva utente 2026-12-23, vedi `CLAUDE.md`): la
   scelta è a sua valutazione. Le garanzie del protocollo restano invariate.
3. Gli agenti esecutori rispettano il protocollo (commenti di avvio e
   completamento, branch/worktree isolati, nessuna chiusura).
4. Nessun agente bypassa il gate; le transizioni verso `ai:ready` richiedono
   approvazione esplicita di utente/supervisore (nessuna autoapprovazione).
5. Completamento e verifica sono operazioni distinte: la verifica è indipendente
   (agente differente dall'implementatore).
6. Le issue non si chiudono prematuramente: chiusura = operazione separata e
   autorizzata.
7. **GitHub è la fonte autorevole di stato** (label `ai:*` + commenti); il
   journal locale serve solo per la riconciliazione.