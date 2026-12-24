---
name: github-workflow
description: "Governa il ciclo di vita delle GitHub Issues affidate ad agenti AI: gate fail-closed ai:ready, label di stato ai:*, transizioni consentite, dipendenze, epic/subtask, verifica indipendente, riconciliazione. Usare quando si deve avviare, completare, verificare, bloccare o approvare una issue, orchestrare i subtask di un'Epic, oppure installare il protocollo in un altro repository. GitHub Agentic Workflow; gh CLI; issue state machine; ai:planned ai:ready ai:in-progress ai:completed ai:verified ai:blocked ai:rework."
---

# GitHub Agentic Workflow

Protocollo standardizzato per governare le issue GitHub affidate ad agenti AI.
**GitHub è la fonte autorevole dello stato**: ogni transizione viene scritta su
GitHub e riverificata; il registro locale (`.ghw/`) esiste solo per la
riconciliazione quando GitHub non è raggiungibile.

Il motore operativo è `scripts/github-workflow/ghw.sh` (bash + `gh` CLI + `jq`,
nessuna credenziale nel repository). Questa skill documenta le procedure;
la guida completa è in `docs/github-workflow.md`.

## Quando usarla

- Si deve **eseguire** un'issue assegnata a un agente (gate, avvio, completamento).
- Si deve **approvare** o **verificare** un'attività, o orchestrare un'**Epic**.
- Si deve **installare** il protocollo in un altro repository.
- Qualsiasi dubbio su **stato, label, dipendenze o transizioni** di un'issue affidata a un agente.

## Prerequisiti

1. `gh` CLI autenticato sul repository (`gh auth status`); in alternativa MCP GitHub
   (la skill funziona con entrambi; i comandi qui sotto usano `gh`/`ghw.sh`).
2. `jq` disponibile.
3. Identificare il repository: `ghw.sh repo` (usa il remote corrente).

## Stati e transizioni (esclusivi)

Label di stato: `ai:planned` → `ai:ready` → `ai:in-progress` →
`ai:completed` → `ai:verified` | `ai:rework`; `ai:blocked`; al massimo **una**
label `ai:*` per issue; le label estranee (`bug`, `p0`, …) si preservano sempre.

Transizioni consentite (l'engine le rifiuta tutte le altre):

```
ai:planned     -> ai:ready        (approvazione esplicita utente/supervisore)
ai:ready       -> ai:in-progress  (start, dopo gate + lock)
ai:in-progress -> ai:completed    (complete, criteri + test ok)
ai:in-progress -> ai:blocked      (block, con motivo e risultati parziali)
ai:completed   -> ai:verified     (verificatore indipendente, esito positivo)
ai:completed   -> ai:rework       (verificatore indipendente, esito negativo)
ai:rework      -> ai:ready        (nuova approvazione)
ai:blocked     -> ai:ready        (nuova approvazione dopo sblocco)
```

Verso `ai:ready` serve **sempre** un'approvazione esplicita: nessun agente
esecutore autoapprova la propria attività (`approve --by <id>`; l'engine
rifiuta se l'approvatore coincide con l'implementatore registrato).

## Gate fail-closed (prima di ogni esecuzione)

```bash
ghw.sh gate <n>
```

L'engine verifica, in ordine: (1) stato fresco da GitHub, (2) issue aperta,
(3) label `ai:ready`, (4) nessuna label `ai:*` incompatibile/multipla,
(5) dipendenze dichiarate soddisfatte, (6) nessuna esecuzione già in corso
(label `ai:in-progress` o lock attiva). Se GitHub non è raggiungibile →
interrompere. Al primo fallimento: niente modifiche al codice, niente
subagenti, nessuna auto-promozione a `ai:ready`; comunicare il motivo.

## Avvio, completamento, verifica, blocco

```bash
ghw.sh start <n> --agent <id> [--branch X | --worktree X] [--epic <m>]
ghw.sh complete <n> --tests ok|fail --summary <T> --commit <SHA> \
                [--agent <id>] [--branch X] [--report P] [--limitations T]
ghw.sh verify <n> --pass|--fail --agent <id> [--notes T] [--report P]
ghw.sh block <n> --reason <T> [--agent <id>] [--partial T] [--resume T]
ghw.sh approve <n> --by <id> [--notes T]
```

- `start`: gate + lock atomica (le label **non** sono un lock) + sostituzione
  `ai:ready`→`ai:in-progress` + riverifica su GitHub + commento
  (agente, data/ora, branch/worktree, epic). Solo dopo, l'implementazione.
- `complete`: esige test dichiarati `ok`, sintesi e commit; per un'Epic esige
  che tutti i subtask siano ≥ `ai:completed`/`ai:verified`. L'issue **non si
  chiude**: la chiusura è operazione separata e autorizzata.
- `verify`: il verificatore deve essere un agente **diverso** da quello che ha
  implementato (l'engine lo controlla dal registro locale).
- `block`: conserva motivo, risultati parziali e condizioni di ripresa; la
  ripresa non è automatica.

## Epic e subtask

```bash
ghw.sh subtasks <n>     # checklist dell'Epic + sub-issue native, con stato
ghw.sh epic-check <n>   # tutti i subtask ≥ ai:completed/ai:verified?
```

Regole di orchestrazione: gate sull'Epic; `ai:in-progress` sull'Epic e su ogni
subtask **solo quando effettivamente avviato**; subtask non autorizzati non si
avviano; le dipendenze non si aggirano. Ogni subagente riceve **soltanto**: la
propria issue, i criteri di accettazione, le istruzioni operative comuni, i
file pertinenti e i risultati sintetici delle dipendenze — mai l'intero
contesto dell'Epic. Branch/worktree isolati quando opportuno.

## Subagenti a valutazione dell'orchestratore

L'orchestratore **può** delegare a subagenti specializzati (manager di stato,
implementatore, verificatore) oppure agire **direttamente** nel contesto
principale con `ghw.sh`, in base alla propria valutazione (costo, latenza,
sensibilità dello stato, fallimenti di subagent). Le garanzie del protocollo
non cambiano in nessun caso: gate fail-closed, approvazione esplicita verso
`ai:ready`, verifica indipendente (verificatore ≠ implementatore, controllato
dal journal), lock esplicita, journal, riverifica post-scrittura su GitHub.

Dipendenze: sezioni `## Dipendenze` (o `Dependencies`/`Depends on`) con token
`#N`, `Tnn` o intervalli (`T02–T04`); i `Tnn` sono risolti dai titoli `[Tnn]`
delle issue e dalla checklist dell'Epic (`#N … Tnn`).

## Errori, riconciliazione, idempotenza

- Ogni transizione tenta l'edit delle label e poi **riverifica** lo stato su
  GitHub; se l'edit fallisce o lo stato non coincide, la transizione è
  registrata come `pending` nel journal (`.ghw/journal.log`).
- `ghw.sh reconcile` rigioca le transizioni pending quando GitHub torna
  raggiungibile (applica, marks already-done, segnala conflitti).
- `ghw.sh labels-init` crea/allinea le 7 label `ai:*` con i colori di
  specifica; è idempotente e non tocca le issue.
- `ghw.sh journal [N]`, `ghw.sh issue <n>`, `ghw.sh status`, `ghw.sh deps <n>`:
  ispezione.

## Installazione in altri repository

1. Copiare `scripts/github-workflow/`, `.claude/skills/github-workflow/`,
   `.claude/agents/github-workflow-manager.md`, `tests/github-workflow/`,
   `docs/github-workflow.md` e la sezione "GitHub Agentic Workflow" di
   `AGENTS.md`/`CLAUDE.md`.
2. `gh auth login` (o MCP GitHub) + `jq` sul host.
3. `./scripts/github-workflow/ghw.sh labels-init`.
4. `./tests/github-workflow/run-tests.sh` (mock gh: le issue reali non vengono
   modificate dai test).
5. Nessuna credenziale nei file del progetto: `ghw.sh` usa l'autenticazione di
   `gh`; override per test via `GHW_GH`, `GHW_STATE_DIR`, `GHW_MOCK_DIR`.

## Limiti

- La label non è un lock atomico: l'esclusività la garantiscono lock esplicita
  (directory in `.ghw/locks/`) e orchestratore unico; un avvio concorrente
  della stessa issue viene interrotto.
- Il journal locale non è replicato: su machine diverse la riconciliazione
  richiede lo stesso repository di lavoro (o GitHub raggiungibile).
- La verifica tecnica la fa l'agente verificatore: il manager la **registra**,
  non la dichiara superata se non effettivamente effettuata.