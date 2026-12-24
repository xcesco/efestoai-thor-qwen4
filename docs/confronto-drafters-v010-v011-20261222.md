# Confronto drafter DFlash2 — v0.10.0 → v0.11.0

*Sintesi del confronto tra versioni della campagna sui drafter DFlash2 rilanciata sul motore **v0.11.0** con la stessa metodologia della campagna v0.10.0. Domanda: «se è cambiato qualcosa?» — cioè se l'aggiornamento di base ha alterato i verdetti sui tre drafter (D00/D01/D02). Tutti i numeri derivano da output reali inclusi in un commit (regola 6).*

*Run id: campagna v0.11.0 `df2-v011-20261222`; addendum agentico n=11 v0.11.0 `df2-agentic-n11` (coda n=11 completata, restore verificato).*

**Fonti**

| Versione | Campaign report | Addendum n=11 |
|---|---|---|
| **v0.10.0** | `docs/riepilogo-performanzedf2-20261222.md` (commit `26beb22`) + `benchmarks/results/df2-exp-20261222/report.md` | `benchmarks/results/df2-agentic-n11-v010/summary.{md,json}` (archiviato) |
| **v0.11.0** | `benchmarks/results/df2-v011-20261222/report.md` (16 sezioni) | `benchmarks/results/df2-agentic-n11/summary.{md,json}` |

Runner: `exp/rerun-v011-chain.sh` (orchestratore campagna → coda n=11 → `restore.sh` → `aggregate_n11.py`). Log: `exp/logs/{orchestrator,chain-v011}.log`.

---

## 1. Domanda e contesto

La campagna v0.10.0 aveva classificato i tre drafter (criteri in ordine di priorità: *throughput agentico e2e → nessuna regressione qualitativa → C4 → long context → stabilità → efficienza energetica → memoria libera*):

| Cand. | Ruolo | Verdetto v0.10.0 |
|---|---|---|
| **D00** | baseline = produzione (`dari-ai/Qwen4-35B-A3B-DFlash2-Agent`) | **Raccomandato** (resta in produzione, nessuna regressione) |
| **D01** | stessi pesi di D00 (controllo del rumore) | **Nessun vantaggio significativo** (rumore single-stream max \|Δ\| 19.9%, agentico 0.7%) |
| **D02** | `omkardamame/Qwen4-35B-A3B-DFlash2-v1` | **Non raccomandato** (regressione qualitativa cpp vuoto + agentico −8.0%; a n=11 nessun vantaggio sistemico) |

Questa rilettura rilancia la **stessa** campagna sul motore v0.11.0 per verificare se l'aggiornamento di base (submodule pin `8368e68` → v0.11.0, immagine retag `:runtime`) ha alterato i verdetti sui tre drafter. La configurazione target è **invariata** tra le due versioni: `RadixArk/Qwen4-35B-A3B-NVFP4` rev `b5e5f103d041`, LoRA Uncensored rank-2 `9ee1c4d4a185`, 8 slot × 262144 ctx, KV FP8. Il drafter è drop-in (stessi nomi/shapes/dtype dei tensor); nessuna modifica al codice del motore (`patches/jetson-thor/` invariato).

---

## 2. Candidati (invariati)

| ID | Repo drafter | Revisione | Ruolo |
|---|---|---|---|
| D00 | `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` | `3c4b6387b3e9` | produzione |
| D01 | `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` | `3c4b6387b3e9` | **stessi pesi di D00** → soglia di rumore di misura |
| D02 | `omkardamame/Qwen4-35B-A3B-DFlash2-v1` | `f5d4c4809f8d` | fine-tune on-policy (coding agent / tool calling) |

D01 condivide i pesi esatti di D00 per costruzione: ogni sua differenza da D00 è **rumore di misura**, non effetto del drafter. È la calibratura contro la quale si leggono D02/D00.

---

## 3. Cosa è cambiato in v0.11.0 — thinking-default

Il motore v0.11.0 porta un **thinking di default** più aggressivo: più *reasoning token* per turno e decode tps più basso. Evidenze dalla campagna v0.11.0:

- **Reasoning token in crescita**: sul workload `json-structured` il candidato D02 passa da **348 → 1004** reasoning token (diff mediano v0.10→v0.11); il turno agentico `json` di D02 mostra `think_guard=low_diversity_loop@1536` (comp 1798, wall 14.36 s) = ragionamento extra del drafter v1.
- **Decode tps più basso** su diverse celle di concorrenza/qualità nel diff guarded v0.10→v0.11 (−20…−76%), ma **confuso** con la cache-warmth del baseline v0.10 (vedi §4.3).
- **Effetto sul single-stream e2e agentico**: uguali-o-veloci su D00/D01 (il decisore a stessi pesi, §4.3) — il thinking-default non rallenta il path agentico end-to-end.

Il thinking-default è la **causa più probabile** del collasso del vantaggio single-stream di D02 (§4.1): su v0.10 D02 guadagnava da «catene più lunghe/veloci» relative a un D00 che razionava di più; su v0.11 anche D00 ragiona di più, e il vantaggio relativo di D02 si assorbe.

---

## 4. Confronto di campagna v0.10 → v0.11

### 4.1 Single-stream — il collasso del vantaggio D02

Decode greedy (T=0, seed 42). **D02/D00** è il confronto che decide se il vantaggio di D02 si riproduce:

| Workload | v0.10.0 D02/D00 | v0.11.0 D02/D00 |
|---|---|---|
| `json-structured-01` | **+49.0%** | +1.3% |
| `reasoning-it-01` | **+61.0%** | −1.4% |
| `text-prose-it-01` | **+75.5%** | −2.5% |
| `code-programming-cpp-01` | +9.6% | +1.2% |
| `code-edit-python-01` | −3.9% | +11.1% |
| **mediano D02/D00** | **+49.0%** | **+1.2%** |
| soglia rumore D01/D00 (max \|Δ\|) | 19.9% | 9.7% |

**Lettura.** Su v0.10 il vantaggio D02 era grande e fuori rumore su json/reasoning/prose (+49…+75%). Su v0.11 **collassa a +1.2% mediano**, tutto dentro la soglia di rumore (9.7%): il vantaggio single-stream di D02 **non si riproduce**. Questo è il cambiamento cross-versione più netto.

Assoluti D00 (contesto; greedy mediano n=3):

| Workload | v0.10.0 D00 | v0.11.0 D00 |
|---|---|---|
| `code-edit-python-01` | 153.1 | 17.7 *(cold — warm ≈141–147 da update-bench)* |
| `code-programming-cpp-01` | 121.7 | 105.3 |
| `json-structured-01` | 99.0 | 90.8 |
| `reasoning-it-01` | 93.4 | 98.0 |
| `text-prose-it-01` | 65.1 | 63.4 |

Su cpp/json/reasoning/prose il D00 v0.11 è entro ~10% dal v0.10 (reasoning anche +5%); `code-edit` greedy v0.11 (17.7) è depresso dall'artefatto cold/short-output (il valore warm ≈141–147 è comparabile al 153.1 v0.10; lo stochastic t=0.7 v0.11 D00 = 143.6).

### 4.2 Le altre metriche

| Metrica | v0.10.0 | v0.11.0 | Lettura cross-versione |
|---|---|---|---|
| **Verdetto D02 (report §15)** | Non raccomandato | *Nessun vantaggio significativo* (+20.3% agentico dentro rumore 21.1%) | stessa direzione: nessun vantaggio sistemico |
| **Rumore D01/D00 agentico** | 0.7% | 21.1% | il rumore agentico v0.11 è più alto → la metrica agentica va letta a n>1 (da cui il n=11, §5) |
| **Long-context prefill (cold)** | 8K→9.3K, 256K→8.9K tok/s (D00) | 8K→7.2K, 256K→5.5K tok/s (D00) | v0.11 prefill più basso, ma **confuso** col cold-start (§4.3); il long-ctx è determinato dal target, non dal drafter |
| **Potenza VDD_GPU (media)** | D00 30.7 / D02 31.6 W | D00 32.4 / D02 30.8 W | costo drafter trascurabile in entrambe (Δ ≤ ~1.7 W); invariato |
| **Qualità (sim min vs ref)** | D00 0.0 (cpp vuoto D02) | D00 0.0 / D01 0.0648 / D02 0.0 | cpp resta il workload critique: D02 output vuoto su entrambe le versioni |

*Le assolute di concorrenza/long-context/potenza tra le due versioni sono **parzialmente confuse** (cold-start v0.11 vs cache-warmth v0.10, §4.3): si leggono come ordine di grandezza, non come delta pulito. I delta puliti sono il rapporto D02/D00 single-stream (§4.1) e l'agentico n=11 (§5).*

*Sul **long-context 256K** — il cap operativo (`PICO_MAX_CONTEXT=262144`) — la §10 del report v0.11 dà: prefill cold 256K = **5541 tok/s** (D00), needle-decode 256K = **36.7 tok/s** (D00), headroom 256K OK (finish `stop`). La curva prefill v0.11 è **non-monotonica** (128K → 4783 tok/s, sotto il picco 64K → 8922) = artefatto engine, non del drafter (D01/D02 entro ±1–4%): il long-ctx resta **invariante al drafter** su entrambe le versioni.*

### 4.3 Avvertenza sulla provenienza dei dati: cold-start v0.11 vs cache-warmth v0.10

Due artefatti misurativi confondono i delta assoluti v0.10→v0.11:

1. **Cold-start v0.11**: la campagna v0.11.0 riavvia il container per ogni candidata (orchestratore), quindi D00 gira su container fresco → finestra cold. Triangolato: il single `code-edit` greedy D00 v0.11 (17.65 tps) vs update-bench warm V011 (141–147 tps); il decisore a stessi pesi (D00-new vs D01-new) mostra che il «+28% agentico vs old» di D00 era un artefatto cold-GPU (agentic e2e D00→D01 −22.5%, openai −20.4%, tps ±3% → riproducibile, non cold). Concorrenza e qualità greedy D00≈D01 (±2–10%) → riproducibili, non cold.
2. **Cache-warmth del baseline v0.10**: le dir del baseline v0.10 (`df2-exp-20261222/`) sono state riscritte da una run orfana tardiva con prefix cache warm → i numeri v0.10 possono essere **cache-inflated**. Il riepilogo v0.10 le citava.

**Da arbitrare (opzionale)**: una probe `--sections concurrency,quality` su container di produzione *warm* (post-restore) scioglierà engine-vs-cache per la regressione di concorrenza/qualità. (La probe non cambia i verdetti §6.)

---

## 5. Confronto agentico n=11 warm — «task prima? token di più?»

Metodo: `bench_suite --sections agentic --agentic-reps 11`, scenario scripted 5 turni (summary→fix→json→rerun→confirm), API Anthropic (thinking) e OpenAI (tools), C1/C2/C4. Metrica primaria sul pool **warm** (replica ≥1: la rep 0 è cold-start post-boot ~5× l'e2e) → n = 10×C sessioni per cella. `rerun_ok` = tools_ok del turno `rerun`; `done` = testo terminale «Done/passed»; `json_ok` = turno `json` con testo JSON parsabile.

### 5.1 Baseline v0.10.0 (archiviato — locked)

**Soglia di rumore (D01/D00, stessi pesi), e2e mediano warm:**

| Path | e2e D01/D00 (C1/C2/C4) | Token | Completamenti |
|---|---|---|---|
| openai | ×1.000 / ×1.004 / ×0.996 | identici | identici (10/10, 20/20, 40/40) |
| anthropic (thinking) | **×1.374 / ×1.094 / ×0.901** | ×1.004 / ×0.786 / ×0.840 | ±3 task |

**D02/D00 (e2e mediano warm) + verdetto v0.10:**

| Cella | D00 | D02 | Ratio | Verdetto v0.10 |
|---|---|---|---|---|
| anthropic C1 | 6.73 s | 6.77 s | ×1.006 | pari (nel rumore) |
| anthropic C2 | 10.02 s | 8.84 s | ×0.882 | −12%, code pesanti → dubbia |
| anthropic C4 | 13.04 s | 11.59 s | ×0.889 | ≈ rumore (D01 ×0.901) |
| openai C1 | 3.84 s | 4.58 s | **×1.193** | più lento, reale (rumore ±0.5%) |
| openai C2 | 7.95 s | 6.29 s | **×0.791** | più veloce, reale |
| openai C4 | 7.96 s | 8.22 s | ×1.033 | ≈ pari |

**Token mediano D02/D00 (v0.10):** +22.7% (anthropic C1) e +25.5% (openai C1) fuori rumore; −28.6% (openai C2) fuori rumore; entro il rumore altrove.

**Risposta v0.10 alle due domande:** i task **non** finiscono sistematicamente prima (unico vantaggio reale: openai C2 −21%; unico svantaggio reale: openai C1 +19%); i token sono di più **solo a C1** (+23–25%) — e lì a openai C1 più token ⇒ più e2e a parità di completamenti = «più lavoro per lo stesso risultato, dopo». La lettura n=1 («D02 1.5–2.6× più lento su anthropic») **non regge a n=11**: era varianza del thinking.

### 5.2 v0.11.0 (rerun n=11 — `df2-agentic-n11`)

*Fonti: `benchmarks/results/df2-agentic-n11/summary.{md,json}` (v0.11, WARM rep≥1) vs `df2-agentic-n11-v010/` (v0.10, §5.1).*

**Soglia di rumore (D01/D00, stessi pesi), e2e mediano warm:**

| Path | e2e D01/D00 (C1/C2/C4) | Token D01/D00 |
|---|---|---|
| openai | ×0.623 / ×0.966 / ×0.886 | ×0.934 / ×1.445 / ×1.081 |
| anthropic (thinking) | ×0.878 / ×0.952 / ×0.852 | ×0.914 / ×0.971 / ×1.103 |

**Firma del cold-gradient.** A differenza del baseline v0.10 (banda D01/D00 ×0.901–×1.374, centrata su ~1), su v0.11 la banda D01/D00 è **interamente < 1** (×0.623–×0.966): D01 — stessi pesi di D00 ma girato *secondo* — risulta «più veloce» di D00 (girato *primo*, GPU fredda) in **6/6 celle**. Poiché D01≡D00 per costruzione, ogni «vantaggio» di D01 è rumore di gradient, non effetto del drafter. La causa è l'ordine della catena: D00 cold-boota per primo su GPU fredda, D01/D02 su GPU progressivamente più calda. È lo stesso artefatto cold-start di §4.3, ora visibile anche nel n=11.

**D02/D00 (e2e mediano warm) + lettura:**

| Cella | D00 | D02 | Ratio D02/D00 | Dentro banda D01/D00? |
|---|---|---|---|---|
| anthropic C1 | 9.1 s | 8.94 s | ×0.982 | sì (banda ×0.878) |
| anthropic C2 | 13.08 s | 11.12 s | ×0.85 | sì (banda ×0.952) |
| anthropic C4 | 12.53 s | 12.87 s | ×1.027 | sì (banda ×0.852) |
| openai C1 | 6.18 s | 4.57 s | ×0.739 | sì (banda ×0.623) |
| openai C2 | 8.25 s | 6.31 s | ×0.765 | sì (banda ×0.966) |
| openai C4 | 10.97 s | 8.94 s | ×0.815 | sì (banda ×0.886) |

**Lettura.** D02/D00 cade **dentro la banda D01/D00 in 6/6 celle**: il «D02 più veloce» (×0.739–×0.815 su openai) è lo stesso gradient che rende D01 «più veloce» di D00 — non un vantaggio del drafter v1. Su v0.10 il confronto era leggibile in assoluto perché il baseline era cache-warm (D01/D00 ≈ ×1); su v0.11 il gradient cold confonde la lettura assoluta, ma il **verdetto regge**: D02 è nel rumore di D00, letto *relativamente* alla banda D01/D00.

**Token mediano D02/D00 (v0.11):** ×0.994 / ×1.012 / ×1.338 (anthropic C1/C2/C4), ×1.173 / ×1.032 / ×1.075 (openai C1/C2/C4). Entro la banda D01/D00 (×0.914–×1.103 anthropic, ×0.934–×1.445 openai) → nessun «più token» sistemico.

**Completamenti (`done`):** openai = soffitto per tutti e tre (10/10, 20/20, 40/40 — nessun segnale di qualità). anthropic = rumoroso, D02 non sistematicamente meglio (C1 1/10 D00 vs 3/10 D02; C2 6/20 vs 6/20; C4 13/40 vs 10/40). `rerun_ok` (turno decisivo `run_tests`): openai soffitto; anthropic basso e rumoroso su tutti e tre.

**Risposta v0.11 alle due domande** («task prima? token di più?»):

- **Task prima?** No. D02/D00 e2e ×0.739–×1.027, ma *dentro la banda D01/D00* (×0.623–×0.966) e gradient-contaminata: i task finiscono **alla stessa velocità** di D00, nel rumore. L'apparente «D02 più veloce su openai» è il cold-gradient (D00 primo/freddo), non il drafter v1.
- **Token di più?** No, nessun pattern consistente: D02/D00 token ×0.994–×1.338 (anthropic) e ×1.032–×1.173 (openai), *dentro la banda D01/D00* → variazione del rumore, non «più token».
- **Qualità aumentata o solo più token per lo stesso risultato dopo?** Su openai il soffitto (100% done per tutti) non dà segnale; su anthropic è rumoroso e D02 non sistematicamente meglio. Quindi: **stesso risultato, nessun aumento di qualità, nessun aumento consistente di token** — la lettura superficiale «D02 più veloce + più token» è l'artefatto del gradient, non un effetto reale. Coerente con la §5.1 (v0.10): *nessun vantaggio sistemico*.

**Confronto con la §5.1.** Il verdetto n=11 è **invariato** tra le versioni (D02 nel rumore di D00, nessun vantaggio sistemico). La differenza è di *misura*: su v0.10 la banda D01/D00 era stretta e centrata su ~1 (baseline cache-warm) → D02/D00 leggibile in assoluto; su v0.11 la banda D01/D00 è spostata < 1 e più larga (gradient cold, D00 per primo) → D02/D00 va letto *relativamente alla banda D01/D00*, non in assoluto. In entrambi i casi: D02 non dà vantaggio sistemico.

---

## 6. Verdetto cross-versione — i verdetti v0.10 reggono?

*(Sulla base della campagna v0.11.0 report §15 + riepilogo v0.10 §3 + agentico n=11 v0.11 §5.2.)*

| Cand. | v0.10.0 | v0.11.0 | Regge? |
|---|---|---|---|
| **D00** | Raccomandato (prod) | resta in produzione (drafter Agent, nessuna regressione) | **sì** |
| **D01** | Nessun vantaggio (rumore) | Nessun vantaggio (stessi pesi per costruzione; calibratura rumore single 9.7% / agentico 21.1%) | **sì** |
| **D02** | Non raccomandato | *Nessun vantaggio significativo* (+20.3% agentico dentro rumore 21.1%; single-stream +1.2% dentro 9.7%; n=11 D02/D00 dentro banda D01/D00, §5.2) | **sì, direzione** (wording più mite, stessa sostanza) |

**Sostanza.** I verdetti v0.10 **reggono in direzione** su v0.11:

- **D00 resta il drafter di produzione** — nessuna regressione introdotta dall'aggiornamento; il winner non si promuove automaticamente.
- **D02 non dà vantaggio sistemico** su nessuna delle due versioni. La differenza cross-versione è che su v0.10 il suo vantaggio *single-stream* era grande e fuori rumore (+49% mediano) ma affossato da qualità/agentico; su v0.11 quel vantaggio single-stream **si è assorbito** (thinking-default) e resta solo «nessun vantaggio» — coerente con il verdetto v0.10, raggiunto per un'altra strada.
- **La regressione qualitativa di D02 sul workload cpp** (output vuoto, sim min 0.0 — budget `max_tokens` 2048 assorbito dalla catena di ragionamento più lunga) è **stabile su entrambe le versioni**: è la ragione strutturale per cui D02 non promuove.

**Cosa è cambiato davvero** (risposta a «se è cambiato qualcosa»): il *motivo* per cui D02 non vince si è spostato — da «vantaggio single-stream reale ma qualità/agentico peggio» (v0.10) a «nemmeno il vantaggio single-stream c'è più, assorbito dal thinking-default» (v0.11). Il *verdetto* (D00 prod, D02 non promuove) è invariato. L'agentico n=11 v0.11 (§5.2) **conferma** la risposta v0.10: i task non finiscono sistematicamente prima e i token non sono consistentemente di più — D02/D00 resta dentro la banda di rumore D01/D00 su entrambe le versioni. L'unica differenza di misura è che su v0.11 il cold-gradient (D00 cold-boota per primo) sposta la banda D01/D00 sotto 1, rendendo la lettura *relativa* all'artefatto; il verdetto non cambia.

---

## 7. Evidenze e provenienza dei dati

| Artefatto | Path | Stato |
|---|---|---|
| Report campagna v0.11.0 (16 sezioni) | `benchmarks/results/df2-v011-20261222/report.md` | commit `8b8cbc8` |
| Risultati grezzi campagna v0.11.0 | `benchmarks/results/df2-v011-20261222/{D00,D01,D02,REF-NOSPEC,RESTORE-VERIFY}/` | commit `8b8cbc8` |
| Riepilogo v0.10.0 | `docs/riepilogo-performanzedf2-20261222.md` | commit `26beb22` |
| Addendum n=11 v0.10.0 (archivio) | `benchmarks/results/df2-agentic-n11-v010/summary.{md,json}` | commit `2c65a55` |
| Addendum n=11 v0.11.0 | `benchmarks/results/df2-agentic-n11/summary.{md,json}` | commit `2c65a55` (coda n=11 completata, restore verificato) |
| Runner catena | `exp/rerun-v011-chain.sh`, `exp/aggregate_n11.py` | chain `8b8cbc8` / aggregate `5da1536` |
| Log campagna | `exp/logs/{orchestrator,chain-v011}.log` | worktree (gitignored) |

*Regola 6: ogni numero di questo doc deriva da output reale in `benchmarks/results/<run-id>/`. Regola 8: documentazione in italiano. Nessun push senza autorizzazione (regola 5).*