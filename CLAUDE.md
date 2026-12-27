# CLAUDE.md — note operative per l'agente principale

Questo file completa `AGENTS.md` (regole vincolanti del progetto: leggilo
per primo). `README.md` in **inglese**, `README.it.md` in **italiano**, con
selettore di lingua e collegamenti alle rispettive guide e risultati dei
benchmark. Mantenere allineate entrambe le versioni e condividere i dati
grezzi e le figure; preservare report tecnici storici nella lingua originale.
Altra documentazione interna in italiano, nessun token nel repository,
nessun push senza autorizzazione, commit piccoli.

## GitHub Agentic Workflow

Le issue AI seguono il protocollo in `docs/github-workflow.md`. Sintesi
operativa (dettagli nella skill `.claude/skills/github-workflow/SKILL.md`):

- Ogni esecuzione di issue è subordinata al gate `ai:ready` (fail-closed):
  stato aggiornato da GitHub, issue aperta, label unica `ai:*`, dipendenze
  soddisfatte, nessun lock altrui, GitHub raggiungibile.
- L'agente principale **può** delegare a subagenti (incluso il
  **github-workflow-manager**, `.claude/agents/github-workflow-manager.md`)
  oppure eseguire direttamente i controlli e gli aggiornamenti di stato con
  `ghw.sh`: la scelta è a sua discrezione (direttiva utente 2026-12-23).
  Le garanzie del protocollo restano invariate.
- Gli agenti esecutori rispettano il protocollo: commentare avvio/completamento
  (agente, data/ora, branch/worktree, epic; sintesi, commit, test, limitazioni,
  report), preservare le label estranee, non chiudere le issue.
- Nessun agente bypassa il gate; verso `ai:ready` serve approvazione esplicita
  di utente/supervisore (nessuna autoapprovazione).
- **Completamento e verifica sono distinti**: verifica indipendente da un
  agente differente (`ai:verified` / `ai:rework`).
- Le issue non si chiudono prematuramente: chiusura separata e autorizzata.
- **GitHub è la fonte autorevole di stato**; motore `scripts/github-workflow/ghw.sh`,
  test `make test-github-workflow`.