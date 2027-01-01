---
name: build-release
description: "Usare in EfestoAI per assegnare milestone, costruire o testare immagini Docker di issue, preparare build cumulative e pubblicare release su richiesta."
---

# Build di sviluppo e release cumulative

## Pianificazione

Usa GitHub come fonte per milestone e issue. Mantieni la destinazione già assegnata
salvo diversa indicazione esplicita. Per una nuova issue o all'avvio di una issue
senza milestone, eredita quella del padre per i subtask, altrimenti usa quella
attiva. Lascia senza milestone il backlog esplicito. Usa la milestone indicata
dal responsabile o, in assenza di indicazioni, l'unica milestone di versione
aperta. Se la destinazione è ambigua o manca, chiedi quale usare prima di
assegnare o consolidare. Non inventare incrementi di versione. La build locale
di una issue autorizzata resta possibile anche senza milestone.

Applica il protocollo github-workflow a ogni esecuzione. La milestone non concede
ai:ready e il completamento dell'ultima issue non autorizza alcun rilascio.

## Sviluppo per issue

Per ogni build di sviluppo usa il tag `dev-<numero issue>`, anche
quando l'issue appartiene a una milestone. Nessun tag Git, nota di rilascio, release o
incremento di versione. Aggiorna Unreleased e la documentazione interessata.
Registra commit, eventuali modifiche locali, ID dell'immagine e test prima di
riutilizzare il tag. Esempio Bash per la issue 41:

```bash
(
  set -eu
  issue=41
  export IMAGE_VERSION="dev-$issue"
  export EFESTOAI_IMAGE="efestoai-thor-qwen4:$IMAGE_VERSION"
  export PICO_TEST_IMAGE="$EFESTOAI_IMAGE"
  make build
  docker image inspect --format '{{.Id}}' "$EFESTOAI_IMAGE"
  make test-engine
)
```

Gli override valgono solo nella subshell. Evita build senza tag esplicito e
non cambiare il servizio attivo per eseguire le prove.

### Pubblicazione eccezionale di una dev

Mantieni le immagini dev locali per default. Non eseguire push automatici
dopo build, test, merge, verifica della issue o pubblicazione della milestone.
Solo se l'utente richiede esplicitamente di pubblicare una build dev, applica
i controlli C04 e i test previsti in AGENTS.md per le immagini da pubblicare.
Se necessario ricostruisci con C04 e ripeti i test sulla nuova immagine.
Pubblica esclusivamente il tag `dev-<numero issue>` autorizzato nel registry
previsto. Non usare `--all-tags`, non aggiornare `latest` o la stabile e non
creare una GitHub Release. L'autorizzazione vale solo per la build indicata.

## Build cumulativa da milestone

1. Risolvi la milestone GitHub aperta richiesta per numero e titolo di versione
   `X.Y.Z`. Elenca tutte le issue, anche chiuse, paginando ed escludendo le PR.
   Registra numeri, stato AI, commit integrati e SHA candidato. Verifica che il
   checkout pulito includa tutte le modifiche previste e nessuna modifica estranea
   rispetto alla stabile. Una milestone da sola non seleziona i commit.
2. Segnala issue mancanti, non verificate o modifiche fuori perimetro. Prima
   della RC richiedi che tutte le issue incluse siano `ai:verified` tramite
   verifica indipendente. Non cambiare label o perimetro per superare il controllo.
3. Per la RC usa il titolo della milestone come versione incorporata e un tag
   Docker locale `X.Y.Z-rc.N` nuovo per ogni tentativo. Prepara changelog,
   metadati e documentazione nel checkout candidato prima della build.
   Prima di eseguire `make build`, prepara anche le note di rilascio:

   - Crea o aggiorna `reports/releases/release-notes-X.Y.Z.md` nel checkout
     candidato, sostituendo X.Y.Z con la versione della milestone. Indica
     versione e link alla milestone. Per ogni nuova RC rigenera la sezione
     delle issue senza duplicare le voci o perdere le altre note editoriali.
   - Elenca una sola volta ogni issue della milestone verificata e integrata
     rispetto alla stabile precedente, anche se ancora aperta su GitHub.
     Escludi PR, attività rinviate e interventi non integrati. Segnala le
     discrepanze come al punto 2 senza dichiarare risolte attività incomplete.
   - Ordina per numero. Per ogni voce inserisci il link diretto, un titolo
     breve e una frase sul risultato concreto per chi usa il prodotto.
     Ricava la descrizione dalla modifica e dalla verifica, evitando di
     presentare come realizzato quanto era soltanto proposto nella issue.
     Formato Markdown da compilare con dati reali:

     ```markdown
     ## Issue risolte

     - [#N](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/N) **Titolo breve** — Risultato verificato.
     ```

   - Controlla che numeri e URL coincidano con l'elenco verificato al punto 1,
     senza omissioni, duplicati o segnaposto. Includi il file nel commit
     candidato e registra lo SHA definitivo prima della build.

   Esempio Bash con titolo e progressivo già verificati:

```bash
(
  set -eu
  version=1.3.0
  rc=1
  export IMAGE_VERSION="$version"
  export EFESTOAI_IMAGE="efestoai-thor-qwen4:$version-rc.$rc"
  export PICO_TEST_IMAGE="$EFESTOAI_IMAGE"
  export LINK_MODE=static PRUNE_CUBLAS=sm110 PRUNE_LT=sm110
  make build
  docker image inspect --format '{{.Id}}' "$EFESTOAI_IMAGE"
  make test-engine
)
```

4. Verifica C04 come prescritto in AGENTS.md. Misura dimensioni compressa ed
   estratta, esegui regressione completa e benchmark contro la stabile su Odino
   in ambiente isolato. Registra evidenze, SHA e ID immagine. Ferma il rilascio
   se i test falliscono o il perimetro cambia. Rivalida ogni nuova build.
5. La richiesta di build termina con il report locale e il percorso delle note. Solo dopo richiesta
   esplicita di pubblicazione, ricontrolla milestone, SHA e ID verificati,
   pubblica su Docker Hub la stessa immagine collaudata come `X.Y.Z` senza
   ricostruirla. Prima di creare il tag Git e aggiornare `latest`, esegui il
   passaggio obbligatorio "Installer stabile" qui sotto. Verifica i digest,
   usa le note della RC validata come corpo della GitHub Release e chiudi
   la milestone a pubblicazione riuscita.
   Predisponi la successiva con il numero concordato. La sostituzione del
   servizio su Odino e la chiusura delle issue richiedono autorizzazioni separate.

   > **Docker Hub (dal 2027-01-01):** esistono due repository —
   > `xcesco/efestoai-thor-qwen4` (storico; è la referenza `image_repo` del
   > manifest) e `xcesco/efestoai-agx-thor-qwen4` (mirror dei tag stabili con
   > digest identici, copiato senza ricompilazione). In pubblicazione chiedere
   > quale repository riceve la nuova release (consigliato: il canonico,
   > opzionalmente mirrorizzato anche sullo storico); registrare la scelta nel
   > manifest (`image_repo`) e non eliminare tag dal repository storico. I tag
   > locali delle immagini dev mantengono il nome storico.

## Installer stabile

Solo per la pubblicazione autorizzata, dopo il push del tag Docker numerico.
Se checkpoint, asset e requisiti dei modelli sono invariati, esegui con
Docker Buildx e l'ID locale della RC verificata (oppure il suo tag locale):

```bash
make release-installer VERSION="$version" TESTED_IMAGE="efestoai-thor-qwen4:$version-rc.$rc" REUSE_MODELS=yes
git diff -- install-manifest.json install.sh
make check-installer
```

Se cambia Pico, passa anche `PICO_VERSION="..."` con la revisione collaudata.
Se cambiano modelli o asset, prepara invece la nuova voce completa nel
manifest con i pin verificati, aggiorna `stable` ed esegui `make sync-installer`.
Controlla budget disco e note, verifica il digest remoto, poi includi
`install-manifest.json`, `install.sh` e l'eventuale modifica di
`deploy/docker-compose.yml` nello stesso commit di release. Crea il tag Git
su quel commit. Se un controllo fallisce, ferma la pubblicazione.
I comandi Make modificano solo i file locali e non pubblicano immagini.
