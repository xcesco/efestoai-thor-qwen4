# GitHub Agentic Workflow — guida

Protocollo standardizzato che governa il ciclo di vita delle GitHub Issue
affidate ad agenti AI: **GitHub è la fonte autorevole di stato**, ogni
esecuzione è subordinata a un gate fail-closed, la verifica è un'operazione
indipendente dalla realizzazione. Il protocollo è indipendente da repository,
linguaggio, hardware e modello LLM.

- Skill: `.claude/skills/github-workflow/SKILL.md`
- Subagente gestore: `.claude/agents/github-workflow-manager.md`
- Motore: `scripts/github-workflow/ghw.sh` (bash + gh CLI + jq)
- Test: `tests/github-workflow/run-tests.sh` (`make test-github-workflow`)

## Architettura

Tre livelli, separati e riutilizzabili:

| Livello | File | Responsabilità |
|---|---|---|
| Skill (istruzioni) | `.claude/skills/github-workflow/SKILL.md` | Procedura per l'agente principale: quando e come usare il motore, regole del protocollo. |
| Subagente (gestione) | `.claude/agents/github-workflow-manager.md` | Controllo/amministrazione dello stato: gate, transizioni, label, dipendenze, registri, anomalie. Nessuna functionality applicativa. |
| Motore (eseguire) | `scripts/github-workflow/ghw.sh` | Operazioni su GitHub via `gh` CLI: transizioni verificate, commenti, journal locale, lock, dipendenze, Epic. |

Principi di progetto:

1. **Fail-closed**: se una condizione del gate non è verificata si ferma, senza
   modifiche al codice, senza subagent, senza autoapprovazione; il motivo viene
   comunicato. GitHub non raggiungibile → stop.
2. **Post-write verification**: ogni transizione è riscritta e **riletta da
   GitHub** prima di considerarsi riuscita (la sola presenza della label non
   basta: si verifica).
3. **Label ≠ lock atomico**: l'esclusività è garantita da un lock esplicito
   (`$GHW_STATE_DIR/locks/<n>`, `mkdir` atomico) oppure da un orchestratore
   unico; gli avviamenti concorrenti dello stesso issue vengono interrotti.
4. **Journal locale** (`$GHW_STATE_DIR/journal.log`): ogni operazione è
   registrata con esito `ok|pending|failed`; se GitHub è irraggiungibile le
   righe `pending` si riconciliano con `reconcile` al riorientamento.
5. **Nessuna credenziale nel repository**: si usa l'autenticazione di `gh`.
   Override d'ambiente: `GHW_GH` (binario gh), `GHW_STATE_DIR` (default
   `$(pwd)/.ghw`), `GHW_MOCK_DIR` (solo test).
6. **Idempotenza**: `labels-init` e `reconcile` sono ripetibili; le transizioni
   valide dal medesimo stato sono ripetibili senza effetti collaterali.

## Macchina a stati

Etichette (massima una `ai:*` per issue; le altre label si preservano):

| Label | Colore | Significato |
|---|---|---|
| `ai:planned` | `#8957E5` | Pianificata, non ancora autorizzata all'esecuzione. |
| `ai:ready` | `#0075CA` | Approvata: eseguibile. Richiede approvazione esplicita (utente/supervisore). |
| `ai:in-progress` | `#D29922` | In esecuzione (subagent attivo). |
| `ai:completed` | `#2DA44E` | Completata dall'implementatore, in attesa di verifica indipendente. |
| `ai:verified` | `#006B36` | Verificata positivamente da un agente differente. |
| `ai:blocked` | `#D73A4A` | Bloccata: motivo documentato, lavoro parziale preservato. |
| `ai:rework` | `#E99695` | Verifica negativa: ritocco richiesto, poi nuova approvazione. |

```mermaid
stateDiagram-v2
    [*] --> ai:planned
    ai:planned --> ai:ready: approvazione esplicita
    ai:ready --> ai:in-progress: start (gate + lock)
    ai:in-progress --> ai:completed: complete (test ok)
    ai:in-progress --> ai:blocked: block (motivo)
    ai:completed --> ai:verified: verify --pass (verificatore ≠ implementatore)
    ai:completed --> ai:rework: verify --fail
    ai:rework --> ai:ready: approvazione esplicita
    ai:blocked --> ai:ready: approvazione esplicita
    ai:verified --> [*]: chiusura (operazione separata e autorizzata)
```

Versione ASCII (spec):

```
  planned ──approve──► ready ──start──► in-progress ──complete──► completed
     ▲                   ▲                    │                        │
     │                   │                    │ block                  ├──verify --pass──► verified
     │                   │                    ▼                        │
     │                   │                blocked ◄─ (riauthorizza)    └──verify --fail──► rework
     │                   │                                               │
     └───────── rework ──┴───────────────────────────────────────────────┘
                     (riauthorizza)
```

Transizioni ammesse dall'engine (`allowed()`):

- `ai:planned → ai:ready`, `ai:ready → ai:in-progress`
- `ai:in-progress → ai:completed | ai:blocked`
- `ai:completed → ai:verified | ai:rework`
- `ai:rework → ai:ready`, `ai:blocked → ai:ready`

Le transizioni verso `ai:ready` richiedono **approvazione esplicita**
(utente o supervisore da lui autorizzato): nessun agente esecutore può
autoapprovare la propria attività (`approve --by <id>`, e l'engine rifiuta se
l'approvatore coincide con l'implementatore).

## Gate fail-closed (6 condizioni)

Prima di ogni esecuzione, `ghw.sh gate <n>` verifica:

1. **Stato fresco da GitHub** (`gh issue view`, mai dallo stato locale).
2. Issue **aperta**.
3. Label di stato **`ai:ready`**.
4. **Nessun altro stato incompatibile** (nessuna `ai:*` aggiuntiva).
5. **Dipendenze dichiarate soddisfatte** (sezioni `## Dipendenze` /
   `## Dependencies` / `## Depends on` / `## Dipende da`; token `#N`, `Tnn`,
   intervalli; `Tnn` risolti via titoli `[Txx]` e checklist dell'Epic).
6. **Nessuna esecuzione già in corso** per la stessa issue (lock assente o
   proprio).

Su qualunque fallimento: stop, nessuna modifica al codice, nessun subagent,
nessuna promozione a `ai:ready`, motivo comunicato. GitHub irraggiungibile →
stop.

## Responsabilità degli agenti

- **Agente principale (orchestratore)**: usa la skill; delega al *github-workflow
  manager* ogni controllo/aggiornamento di stato; non bypassa il gate; non
  approva da sé; non chiude le issue prematuramente; considera la **verifica
  distinta dal completamento**.
- **github-workflow-manager (subagente)**: solo workflow — verifica
  autorizzazioni, valida transizioni, gestisce label, controlla dipendenze,
  registra stato, verifica il completamento amministrativo dei subtask,
  segnala anomalie, impedisce transizioni non autorizzate. Non implementa
  funzionalità applicative, non autoapprova, non dichiara superata una verifica
  tecnica non realmente effettuata.
- **Subagenti esecutori (implementatori)**: ricevono solo la propria issue, i
  criteri di accettazione, le istruzioni comuni, i file pertinenti e i risultati
  sintetici delle dipendenze; worktree/branch isolati; rispettano il protocollo
  (commento iniziale, completamento con report sintetico, nessuna chiusura).
- **Verificatore (agente differente dall'implementatore)**: analisi criteri e
  modifiche, ripetizione test, regressioni, sicurezza e coerenza, report
  indipendente; esito → `ai:verified` o `ai:rework`.

## Uso (comandi del motore)

```bash
ghw=scripts/github-workflow/ghw.sh

$ghw help                           # aiuto completo del motore
$ghw repo                           # slug del repository corrente (owner/repo)
$ghw labels-init                    # crea/allinea le 7 label ai:* (idempotente)
$ghw gate 12                        # solo controllo: esito OK/NEGATA (rc 0/2)
$ghw deps 12                        # elenco dipendenze e soddisfazione
$ghw start 12 --agent agente-x \    # gate → lock → ai:ready→ai:in-progress → commento → verifica
               --branch feature/x --worktree ~/wt/x [--epic N]
$ghw complete 12 --agent agente-x \ # test ok + sintesi + commit obbligatori; epic-check se subtask
               --tests ok --summary "..." --commit abc1234 [--report reports/x.md] [--limitations T]
$ghw verify 12 --agent ver-y --pass # o --fail; agente ≠ implementatore (dal journal)
$ghw block 12 --agent agente-x --reason "..." [--partial "..."] [--resume "..."]
$ghw approve 12 --by supervisore    # transizione verso ai:ready (da planned/rework/blocked)
$ghw subtasks 1                     # elenco subtask di un'Epic
$ghw epic-check 1                   # completamento amministrativo dell'Epic
$ghw issue 12                       # stato normalizzato (etichette, stato, url)
$ghw status                         # tutte le issue con label ai:*
$ghw lock-acquire 12 --agent x      # lock manuale (orchestratore); $ghw lock-release 12
$ghw reconcile                      # rigira le righe 'pending' del journal
$ghw journal [N]                    # estratto del journal locale (ultime N righe)
```

Esempio di ciclo completo:

```bash
$ghw approve 12 --by odino          # utente approva: planned -> ready
$ghw start 12 --agent impl-1 --branch feat/12
# ... implementazione ...
$ghw complete 12 --agent impl-1 --tests ok --summary "X" --commit 1a2b3c4 --report reports/12.md
# ... agente diverso esegue la verifica ...
$ghw verify 12 --agent ver-1 --pass # completed -> verified
# chiusura: operazione separata e autorizzata (es. gh issue close 12)
```

Esempio di blocco e ripresa:

```bash
$ghw block 12 --agent impl-1 --reason "dipendenza #9 in riprova" \
       --partial "API implementata, test pendenti" --resume "quando #9 -> verified"
# ... più tardi, nuova autorizzazione ...
$ghw approve 12 --by odino          # blocked -> ready
$ghw start 12 --agent impl-1 --branch feat/12   # il gate richiederà #9 soddisfatta
```

## Gestione Epic

- Un'issue **Epic** contiene una checklist `- [ ] #N — Txx …` dei subtask e
  ogni subtask dichiara `Epic: #1` e le proprie `## Dipendenze`.
- Il gate vale per **ogni issue eseguita** (anche i subtask): un subagent parte
  solo se la propria issue è `ai:ready` e le dipendenze (anche `Tnn` → `#N`
  via titoli/checklist) sono soddisfatte — nessun aggiramento di dipendenze.
- `ai:in-progress` solo quando l'attività è **realmente** avviata (lock preso
  da `start`). Nessun subtaglio non autorizzato (stato senza approvazione).
- L'Epic si completa (`complete`) solo quando **tutti** i subtask necessari sono
  ≥ `ai:completed`/`ai:verified` e le modifiche sono integrate/validate
  (`epic-check` fallisce finché resta un subtask pendente, rc 1).
- `Tnn` → `#N`: la mappa si costruisce da (a) titoli `[Tnn]` di tutte le issue
  e (b) le coppie `#N … Tnn` della checklist dell'Epic; un token non risolto
  fallisce il gate ("dipendenza non risolta").

## Gestione blocchi

- `block` mette `ai:blocked` **quando possibile** (se GitHub è raggiungibile),
  con motivo, lavoro già fatto documentato, risultati parziali preservati e
  condizioni di ripresa; il commento lo registra.
- Se GitHub è irraggiungibile le informazioni restano nel journal locale per la
  riconciliazione (`reconcile` al ripristino della connessione).
- **Nessuna ripresa automatica**: da `ai:blocked` si torna `ai:ready` solo con
  nuova approvazione esplicita.

## Procedura di approvazione

Le transizioni verso `ai:ready` (da `ai:planned`, `ai:rework`, `ai:blocked`)
richiedono approvazione esplicita di utente o supervisore:

```bash
# via motore (registra il journal e verifica su GitHub):
$ghw approve 12 --by odino

# manualmente con gh CLI (la label è la fonte autorevole):
gh issue edit 12 --remove-label ai:planned --add-label ai:ready
gh issue edit 12 --remove-label ai:rework  --add-label ai:ready
gh issue edit 12 --remove-label ai:blocked --add-label ai:ready
```

L'engine rifiuta l'autoapprovazione quando l'approvatore registrato coincide
con l'implementatore.

## Procedura di verifica

1. L'implementatore termina (`complete`): implementazione fatta, criteri
   soddisfatti, test passati, modifiche incluse in un commit locale, report
   sintetico (sintesi, branch+commit, test, risultati, limitazioni,
   riferimento report), nessun errore bloccante → `ai:completed`.
2. Un **agente differente** esegue la verifica: analizza criteri e modifiche,
   ripete i test, controlla regressioni/sicurezza/consistenze, produce un report
   indipendente.
3. Esito: positivo → `verify --pass` (`ai:verified`); negativo → `verify --fail`
   (`ai:rework`) e **attesa di nuova approvazione** prima di ritoccare.
4. La **chiusura** dell'issue è operazione separata, esplicitamente autorizzata
   (non automatica).

## Installazione in altri repository

1. Copiare `scripts/github-workflow/ghw.sh` (es. in `scripts/github-workflow/`)
   e, opzionalmente, `tests/github-workflow/` (mock gh + suite).
2. Copiare `.claude/skills/github-workflow/SKILL.md` e
   `.claude/agents/github-workflow-manager.md` (o rigenerarli dalla skill).
3. Aggiungere la sezione «GitHub Agentic Workflow» a `AGENTS.md`/`CLAUDE.md`
   del repository target (sette affermazioni, senza duplicare la skill).
4. Eseguire `scripts/github-workflow/ghw.sh labels-init` sul repository target
   (crea/allinea le 7 label; le issue non vengono toccate).
5. Adattare le istruzioni operative del repository (lingua della documentazione,
   convenzioni dei report) — il motore è repository-agnostico: nessuna
   dipendenza da linguaggio, hardware o modello LLM; nessuna credenziale nel
   repository (solo `gh` autenticato).

Idempotenza: rilanciando `labels-init` e la suite dei test non si modificano
stato né issue reali.

## Limiti e garanzie efficaci

- **Garantisce**: una sola label `ai:*` per issue; transizioni solo dalla tabella
  ammissibile e verificate su GitHub (rilettura post-scrittura); gate con 6
  condizioni; approvazione esplicita verso `ai:ready` (anti autoapprovazione
  via journal); esclusività di esecuzione (lock `mkdir` atomico + orchestratore
  unico); verifica indipendente (verificatore ≠ implementatore); Epic completa
  solo con subtask completati; journal e riconciliazione.
- **Non garantisce** (limiti): il lock è locale al filesystem del machine
  (non replicato su GitHub) — due machine diverse sullo stesso repository non
  si scambiano i lock; il journal è locale e va riconciliato; `gh` è l'unico
  canale verso GitHub (niente MCP obbligatorio, ma MCP GitHub resta
  compatibile); le issue reali non vengono chiuse dal motore; la qualità
  tecnica della verifica dipende dall'agente verificatore, non dal protocollo.
- Il protocollo **non** modifica il codice applicativo e non introduce
  dipendenze da uno specifico modello LLM.