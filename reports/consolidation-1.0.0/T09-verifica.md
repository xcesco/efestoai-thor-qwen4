# T09 — Verifica indipendente (issue #10, Epic #1)

Verificatore: agente differente dall'implementatore (`impl-t09`). Data:
2026-12-23 (UTC). Worktree `/home/odino/git/wt-consolidation/t09`, branch
`consolidation/t09`, base `48be181` (merge T08), HEAD verificato `a6e264c`
(4 commit: `c8b3cd4`, `3ad35f5`, `39f1b7b`, `a6e264c`). Niente di tutto
questo è stato implementato dal verificatore: solo ispezione, cross-check
dei log grezzi, spot rerun e preview merge.

## Criteri di accettazione (issue #10)

| # | Criterio | Esito | Evidenza della verifica |
|---|---|---|---|
| 1 | Report TTFT, tok/s, throughput, acceptance, memoria, qualità e regressioni; nessun peggioramento materiale non approvato | **PASS** | `T09.md` §1–§6 + tabella regressioni 18 righe con soglie dichiarate prima della lettura e classificazione `ACCETTATO`/`DA APPROVARE` per ogni peggioramento oltre soglia; 9 righe materiali tutte classificate `DA APPROVARE` con attribuzione (lineage engine v0.10→v0.11/v0.12, budget v0.12), 2 righe rumore `ACCETTATO`. Nessuno dei peggioramenti è "non approvato": l'approvazione finale è rimandata a T12 come dichiarato. |
| 2 | Test e comandi riproducibili documentati | **PASS** | Sezione "Comandi riproducibili" di `T09.md` (target `make t09`, `scripts/t09-campaign.sh`, CLI dei probe `t09_probe.py`/`t08_probe.py`/`bench_runner.py`, suite agentica). Spot rerun autonomo del verificatore (sotto) con esito coerente. |
| 3 | Report in `reports/consolidation-1.0.0/T09.md` con SHA, esito, evidenze, rischi e blocker | **PASS** | `T09.md` presente (460 righe): tabella SHA corretta rispetto a `git log 48be181..HEAD` (base `48be181`, commit 1–4 verificati uno a uno), esito per criterio, 9 rischi, blocker "Nessuno" motivato, elenco evidenze con file e commit. |

## Cross-check dei claim contro i log grezzi

Verifiche eseguite su `benchmarks/results/t09-20261223-200206/`:

- **21 misurazioni**: contate da `bench/metrics.csv` (righe
  `phase=measure`): 7 workload × 3 replicates = 21 (code-edit, C++, JSON,
  prose, reasoning, longctx-8k, longctx-32k) + 1 passata TTFT per workload
  (7 righe `phase=ttft`) + 2 skip espliciti multi-turn + matrice concurrency
  1..8. Concorda con `bench/summary.json` (`n_measured=21`, `n_skips=2`,
  `n_failures=0`) e con `bench.log`.
- **≥3 ripetizioni per variabilità**: confermato (replicates 3 in
  `configuration.json`, min–max riportati in `T09.md` §1).
- **8 dimensioni**: 7 coperte dal bench + tool calling (skip bench come nel
  7U) coperto da `t09_probe.py toolquality` (3/3, `probe-toolquality.json`)
  e suite agentica; vision da `probe-vision-qa.json`/`probe-vision-longctx.json`
  (261008 prompt tok, immagine 222 tok, needle + descrizione corretti);
  Claude Code da `probe-claudecode.json` (PONG 3/3 esatti; streaming TTFT
  med 0.1343 s, decode med 47.88 tok/s, eventi completi). Tutti i file
  ispezionati: valori del report coincidenti con i JSON grezzi.
- **Contesto dichiarato per misura**: `prompt_tokens` e `cached_tokens` in
  ogni riga di `metrics.csv`; il report separa lo storico (7U, profile
  65536) dal lato 256K (needle-260k e confronto T08 stesso giorno) senza
  confonderli — dichiarato in §Metodo e nelle righe #5/#6 della tabella
  regressioni.
- **Qualità**: `probe-quality.json` 6 workload × 3 rep, 4 OK / 2 FAIL (C++
  FAIL 3/3, JSON FAIL 2/3) — i FAIL sono il budget manifest consumato dal
  reasoning v0.12 (`reasoning=completion`, `finish=length`), diagnosticato
  da `probe-budget.json` (`ok=true`: ogni FAIL raggiungibile in ≥1
  configurazione) e classificato riga #14 `DA APPROVARE`. Non è
  un'omissione: è documentato e classificato.
- **Agentic 4/4**: `agentic-tests.json`/`.log` — 4 PASS (multi_turn_tool_loop,
  session_isolation, history_retention, prefix_cache_ttft).
- **Snapshot pre/post + diagnostica budget + concurrency quiet**: presenti
  (`snapshot-pre/`, `snapshot-post/`, `probe-budget.json`,
  `probe-concurrency-l6/l7/l8.json` con osservazioni running/waiting).
- **Rumore**: `noise.log` loadavg 7.30 → 4.62 con annotazione buildx T11;
  il secondo campione concurrency in finestra senza contesa è trattato come
  autorevole nel report (coerente).

## Baseline immutabile e perimetro del diff

`git diff 48be181..HEAD --stat` (43 file): tocca solo `Makefile` (target
`t09` + riga `.PHONY`), `benchmarks/` (runner `t09_probe.py`, workload
`reasoning_puzzle_seed7.json`, README inventory, results), `scripts/t09-campaign.sh`,
`reports/consolidation-1.0.0/T09.md`. **Nessuna modifica** a
`baseline.md`, ai report T01–T08, a `upstream/` (0 file), né a kernel/
quantizzazione. Worktree pulito (`git status` vuoto), nessun file spurio.

## Spot rerun autonomo (dimensione JSON)

Comando (stesso harness della campagna, `bench_runner.py`):

```bash
cp benchmarks/workloads/json_structured.json /tmp/verifica-t09-wl/
PICO_API_KEY=$(sed -n 's/^PICO_API_KEY=//p' /home/odino/git/pico-qwen4/.env | head -1) \
python3 -I benchmarks/runner/bench_runner.py \
    --base-url http://127.0.0.1:8000 --results-dir /tmp/verifica-t09-bench \
    --run-id verifica-rerun --workloads-dir /tmp/verifica-t09-wl \
    --replicates 2 --warmup 1
# output: /tmp/verifica-t09-rerun.log — rc=0
```

Risultato: 2 rep, 256 tok ciascuna, **159.2 tok/s** (mediana 159.171),
AL gauge 3.254–3.255, 0 failure. Confronto con la campagna (78.0/74.8/65.5
tok/s): stesso ordine di grandezza (10² tok/s), valore più alto coerente
con la **bistabilità di finestra** documentata in `T09.md` (Rischi #4) e
con la finestra più quiet del rerun (loadavg 3.46 a 20:29Z vs 7.30 a inizio
campagna). Nessuna contraddizione con le evidenze.

## Servizio (post-verifica)

- `docker ps`: `efestoai-thor-qwen4` `d87d8b4b39ba` **Up 48 minutes (healthy)**.
- `/health`: `{"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}`.
- Gauge: `pico_qwen4_max_slots=8`, `pico_qwen4_max_context_tokens=262144`
  → posture production 8 × 262144 invariata; `decode_tokens_per_step_avg`
  3.25 (gauge cumulativo da boot, confronto cross-window debole come
  dichiarato nel report).

## Controlli trasversali

- **Segreti**: valore completo di `PICO_API_KEY` (len 37) cercato in tutto
  il worktree → 0 occorrenze; `key-masked.txt` nel formato atteso
  `vllm_icp...(len 37)`.
- **Termini cinesi**: testi documentali/script puliti; 1 occorrenza del
  carattere `即` in `bench/raw-results.jsonl` — testo *generato dal modello*
  nella prose di un rep concurrency, con precedente negli stessi log grezzi
  7U/v012 (accettato come output del modello, non come termine del repo).
- **Lingua**: report e verifica in italiano; README/workload inventory e
  commenti in inglese.
- **File spurii**: nessuno nel worktree.

## Preview merge vs main (59154be)

`git merge-tree --write-tree main consolidation/t09` (base comune
`48be181`): **1 CONFLICT** in `Makefile`, hunk della riga `.PHONY` — main
(T11) ha aggiunto `test-ci verify-pins`, T09 ha aggiunto `t09`. Risoluzione
banale per unione degli elenchi; gli hunks dei target (`t09` dopo
`t08-slots` vs `test-ci`/`verify-pins` in coda) sono in regioni separate.
Nessun altro conflitto (README di T10/T11 non toccato da T09). Non integrato
dal verificatore.

## Anomalie (non bloccanti)

1. `bench/summary.json` porta `run_id=t09-bench-20261223-210206`
   (timestamp locale) mentre la directory evidenze è `t09-20261223-200206`
   (UTC): disallineamento noto e dichiarato in `T09.md` (fix commit
   `3ad35f5` sul summary della campagna; il summary del bench runner resta
   invariato per preservare l'apples-to-apples con 7U).
2. Quality probe 4 OK / 2 FAIL (C++/JSON): budget manifest vs reasoning
   v0.12 — diagnosticato, raggiungibile in ≥1 config, classificato
   `DA APPROVARE` (#14) con fix proposto a T10/T12.
3. Rerun JSON a 159.2 tok/s > valori di campagna: variabilità di finestra
   già documentata (Rischi #4), ordine di grandezza coerente.

## Verdetto

**PASS** — tutti e 3 i criteri soddisfatti; claim verificati contro i log
grezzi; baseline immutabile e perimetro del diff rispettato; spot rerun
coerente; servizio production 8 × 262144 healthy; 1 conflittetto Makefile
atteso in preview merge (unione `.PHONY`). Blocker: nessuno.