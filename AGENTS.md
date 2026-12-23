# AGENTS.md — Operating rules for pico-qwen4-jetson-thor

Progetto: porting containerizzato e validato di pico-thor-qwen4 v0.10.0 su NVIDIA Jetson AGX Thor T5000 (machine "Odino").

## Regole operative (vincolanti)

1. **Non toccare i servizi vLLM esistenti** (container `qwen4` porta 8000, `neon-*`, ecc.). Nessun arresto, restart o riconfigurazione di container estranei al progetto.
2. **Porta progetto: 8030**, esposizione iniziale solo su `127.0.0.1`. *Override 2026-12-21 (direttiva utente): Pico ha sostituito il servizio vLLM `qwen4` e lavora sulla porta **8000** (bind `0.0.0.0` già autorizzato 2026-12-20; token identico a quello di `qwen4`, custodito in `.env` locale — mai nel repository). Cut-over e rollback: `scripts/switchover-pico.sh`, `docs/switchover-qwen4-pico-20261221.md`.*
3. **Nessuna modifica globale dell'host** senza autorizzazione esplicita: driver NVIDIA, CUDA di sistema, JetPack/L4T, hugepages, kernel, systemd, configurazioni Docker globali, profilo energetico, reboot, cancellazione modelli.
4. **Nessun token/credenziale nel repository.** I repo HF target sono pubblici; non copiare `HF_TOKEN` da altri container.
5. **Nessun push/pubblicazione su remoti** senza autorizzazione.
6. **Nessun risultato sintetico o inventato**: ogni affermazione di test/benchmark deve derivare da output reali salvati in `benchmarks/results/<run-id>/`.
7. Modifiche al motore upstream solo tramite **patch minime** in `patches/jetson-thor/`, applicate al submodule; identificatori e commenti del codice in **inglese**.
8. Documentazione (README, docs, report) in **italiano**.
9. Commit git piccoli e descrittivi; baseline prima di ogni modifica significativa.
10. Se una fase è bloccata, procedere con le fasi indipendenti e documentare il blocco (vedi `docs/risk-register.md`).

## Layout

- `upstream/pico-thor-qwen4/` — submodule git pinnato a v0.10.0 (`8368e68`).
- `patches/jetson-thor/` — patch specifiche Jetson (quilt-style).
- `configs/` — configurazioni di execution (slot, contesto, dtype).
- `scripts/` — utility di build/deploy/test/benchmark.
- `tests/` — test di piattaforma, kernel, inferenza, API, multimodali, agentici, stabilità.
- `benchmarks/` — workload versionati, runner, risultati (`results/<run-id>/`).
- `docs/` — analisi, inventario, piano di porting, registro rischi.
- `models/` — checkpoint (NON committare; vedi `.gitignore`).

## Comandi principali

Vedi `make help`. Flusso tipico: `make doctor` → `make build` → `make test-engine` → `make up` → `make test-api` → `make benchmark`.

## GitHub Agentic Workflow

Le issue affidate ad agenti AI seguono il protocollo descritto in
`docs/github-workflow.md` (skill: `.claude/skills/github-workflow/`, motore:
`scripts/github-workflow/ghw.sh`, gestore: `.claude/agents/github-workflow-manager.md`).

1. Ogni esecuzione di issue è subordinata al gate `ai:ready` (fail-closed: 6
   condizioni verificate su GitHub; su qualunque fallimento si ferma).
2. L'agente principale usa il **github-workflow manager** (subagente) per ogni
   controllo o aggiornamento dello stato.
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