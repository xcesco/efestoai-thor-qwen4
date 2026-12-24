# Riepilogo performance — Pico Qwen4-35B-A3B su Jetson AGX Thor (2026-12-22)

*Report di riepilogo: cosa misura e cosa restituisce il sistema dopo la campagna sui drafter DFlash2 (D00/D01/D02) e l'addendum agentico n=11. Tutti i numeri derivano da evidenze incluse in un commit (regola 6): `benchmarks/results/df2-exp-20261222/` (campagna, report 16 sezioni + chart), `benchmarks/results/df2-agentic-n11/` (addendum n=11, summary.md/json), `docs/schema-performance.md` (KPI di produzione, evidenze 7UB-RIF/7E). Finestre run: campagna pass-3 02:31:24–03:07:09Z (rc=0 ×4 + restore + report); addendum n=11 06:45:47–07:25:08Z (rc=0 ×3 + restore).*

## 1. Configurazione in produzione (post-campagna, verificata)

| Componente | Valore |
|---|---|
| Target | RadixArk/Qwen4-35B-A3B-NVFP4 rev `b5e5f103d041`, NVFP4 |
| Drafter | **dari-ai/Qwen4-35B-A3B-DFlash2-Agent** rev `3c4b6387b3e9` (= D00, invariato) |
| LoRA | OpenUncensored rank-2 rev `9ee1c4d4a185` |
| KV cache / slot | FP8 / 8 slot × 262144 ctx |
| Immagine | `pico-qwen4-jetson-thor:runtime` (cuda135, mode 9 MoE) |
| Servizio | porta 8000 (bind 0.0.0.0), modello servito `qwen4`, health ok |

Verifica post-restore (07:25:08Z): container healthy, drafter Agent caricato, `/v1/models` → `qwen4`. **Nessuna promozione automatica**: il winner (se ce fosse) si promuove a mano via `PICO_DFLASH2_NAME`.

## 2. KPI di produzione (riferimento 7UB-RIF / 7E — `docs/schema-performance.md`)

| KPI | Valore | Fonte |
|---|---|---|
| Record aggregato | **324.46 tok/s** (8 slot × 64K, mediana n=3) | 7UB-RIF |
| Decode single-stream | **300.4 tok/s** @256K ctx, T=0 | 7E |
| Prefill @24K | **9,704.4 tok/s** (2.46 s) | 7E |
| TTFT decode c=1 | **90.8 ms** | 7E |
| Acceptance length (AL) | **8.26** | 7E |
| Scaling L1→L8 | **×3.12** (39% dell'ideale lineare) | 7UB-RIF |
| Mediana aggregata 6 workload | 133.91 tok/s; needle 256K ✓ 120.8 tok/s | 7E |

## 3. Verdetti campagna drafter (criteri in ordine di priorità)

Criteri: throughput agentico e2e → nessuna regressione qualitativa → C4 → long context → stabilità → efficienza energetica → memoria libera.

| Cand. | Ruolo | Classificazione | Motivo |
|---|---|---|---|
| **D00** | baseline = produzione | **Raccomandato** (resta in produzione) | riferimento; nessuna regressione |
| **D01** | stessi pesi di D00 | **Nessun vantaggio significativo** | calibratura rumore: single-stream max \|Δ\| 19.9%, agentico 0.7% |
| **D02** | omkardamame v1 | **Non raccomandato** | regressione qualitativa (cpp **vuoto**, sim min 0.0) + agentico −8.0%; a n=11 nessun vantaggio sistemico (§11) |

Nota onesta su D02: il vantaggio **single-stream è reale e grande** (+49.0% mediano, §4) e il **wall del profilo Claude Code migliora su 3/5 workload** (§5) — ma i criteri #1 (agentico) e #2 (qualità) prevalgono e lo mandano a "Non raccomandato". Sarebbe candidato «per workload specifici» se non ci fosse la regressione di qualità sul workload cpp.

## 4. Decode single-stream (greedy T=0 seed 42, mediana n=3)

| Workload | D00 | D01 | D02 | D02 vs D00 | Rumore D01/D00 |
|---|---|---|---|---|---|
| code-edit-python-01 | 153.1 | 147.0 | 147.2 | −3.9% | −4.0% |
| code-programming-cpp-01 | 121.7 | 97.5 | 133.3 | +9.6% | −19.9% |
| json-structured-01 | 99.0 | 86.6 | 147.6 | **+49.0%** | −12.5% |
| reasoning-it-01 | 93.4 | 94.3 | 150.4 | **+61.0%** | +0.9% |
| text-prose-it-01 | 65.1 | 61.8 | 114.3 | **+75.5%** | −5.1% |

*Guadagno mediano D02/D00 +49.0% contro soglia di rumore 19.9% (max |Δ| D01/D00): su json/reasoning/prose il vantaggio è fuori rumore; su cpp (+9.6%) e code-edit (−3.9%) dentro il rumore. CV repliche: D02 0.0–4.9% (stabilissimo), D00 2.5–7.1%, D01 4.8–34.2%.*

![Decode single-stream](../benchmarks/results/df2-exp-20261222/charts/chart-single.png)

## 5. Profilo Claude Code (Anthropic Messages + thinking, wall time)

È il profilo con cui Claude Code interroga il servizio (thinking budget 4000, streaming):

| Workload | D00 | D01 | D02 | D02 vs D00 |
|---|---|---|---|---|
| code-edit-python-01 | 13.8 s | 12.6 s | 11.5 s | −17% |
| code-programming-cpp-01 | 9.2 s | 14.9 s | 9.5 s | +3% |
| json-structured-01 | 14.7 s | 18.7 s | 7.7 s | **−48%** |
| text-prose-it-01 | 14.5 s | 14.5 s | 6.4 s | **−56%** |
| reasoning-it-01 | 8.7 s | 10.0 s | 8.7 s | pari |

*Il wall time migliora per D02 su 3/5 workload (dove D00 non è già veloce) ma con catene di ragionamento più lunghe: più token consumati per completare il task (§9 AL più basso, §11 token C1 +23–25%).*

## 6. Concorrenza (finestre engine-measured `/api/bench`, flush cache)

| Cella | D00 | D01 | D02 | Lettura |
|---|---|---|---|---|
| code C1 | 305.5 | 307.4 | 306.0 | stabili (≈ KPI 7E 300.4) |
| code C8 | 671.3 | 671.1 | **450.2** | D02 −33% fuori dall'accordo D00/D01 |
| prose C1 | 141.5 | 143.3 | **32.9** | outlier finestra D02 (−77%) |
| prose C8 | 432.4 | 438.4 | 415.6 | D02 −4% |
| eterogeneo C8 | 342.5 | 342.6 | 330.8 | D02 −3.4% |
| arrivi C4+5s/+10s | 6.6/5.3 s | 5.5/4.8 s | 6.6/5.5 s | wall comparabili |

*C3–C7 (code) sono rumorosi **a parità di pesi**: D01 vs D00 −40% (C3) e −71% (C5) → quelle celle non sono leggibili se non con n>1; C1 e C8 concordano su D00/D01 (±0.3%).*

![Scaling concorrenza](../benchmarks/results/df2-exp-20261222/charts/chart-concurrency.png)

## 7. Long context 8K–256K (invariante al drafter)

Prefill cold (cache flushata):

| Token | D00 tok/s | D02 tok/s | TTFT (tutti) |
|---|---|---|---|
| 8,192 | 9,278.4 | 9,409.6 | 0.8–0.9 s |
| 32,768 | 9,754.2 | 9,760.5 | 3.3 s |
| 65,536 | 9,524.7 | 9,536.2 | 6.7 s |
| 131,072 | 9,262.6 | 9,271.3 | 13.7 s |
| 262,144 | 8,912.9 | 8,924.0 | 28.5–28.6 s |

*Delta D02/D00 ≤ +1.4% su tutta la gamma → il long context è determinato dal **target**, non dal drafter (D01 dentro ±0.3%).* Needle-in-haystack seed7: decode 26.4–64.8 tok/s, needle trovato **no** identico su D00/D01/D02 → anche questo invariante al drafter (il riferimento needle di produzione 7E resta 120.8 tok/s @256K ✓). Headroom 256K (D00): prompt 212,945 tok + output 36, finish `stop`, wall 1.1 s.

![Prefill long context](../benchmarks/results/df2-exp-20261222/charts/chart-longctx.png)

## 8. Potenza, temperatura, memoria (tegrastats 1 Hz, intera suite)

| Cand. | VDD_GPU medio | VIN medio | GPU media | RAM usata media |
|---|---|---|---|---|
| D00 | 30.7 W | 77.6 W | 59.0 °C | 55,876 MB |
| D01 | 31.1 W | 76.9 W | 59.5 °C | 56,072 MB |
| D02 | 31.6 W | 78.4 W | 60.2 °C | 55,795 MB |

*Costo del drafter trascurabile: Δ ≤ 0.9 W VDD_GPU e ≤ 1.2 °C tra candidati; RAM entro 276 MB. Bandwidth di memoria non misurabile su questa piattaforma → n/d.*

![Potenza](../benchmarks/results/df2-exp-20261222/charts/chart-power.png)

## 9. Efficienza speculativa (acceptance length, greedy)

| Workload | D00 AL | D02 AL | Δ D02/D00 |
|---|---|---|---|
| code-edit-python-01 | 6.55 | 6.29 | −4.0% |
| code-programming-cpp-01 | 3.76 | 3.72 | −1.1% |
| json-structured-01 | 3.88 | 3.82 | −1.5% |
| text-prose-it-01 | 3.08 | 2.59 | −15.9% |
| reasoning-it-01 | 3.85 | 3.46 | −10.1% |

*D01 ≈ D00 (rumore). D02 ha AL **più bassa su tutti e 5** i workload ma decode single-stream più alto (§4): guadagna da catene più lunghe/veloci, non da accettazione migliore. **Non disponibili** in `/metrics`: tempo drafter, tempo verifier, efficienza DDTree, distribuzione token accettati per iterazione (n/d, disponibili solo via UI JSON / `--profile`).*

## 10. Qualità (greedy vs riferimento speculative-OFF)

| Workload | D00 | D01 | D02 |
|---|---|---|---|
| code-edit-python-01 | match sì, sim 1.0 | identico D00 | match sì, sim 1.0 |
| code-programming-cpp-01 | sim 0.3991 (div @36, 1248/586 char) | identico D00 | **sim 0.0 — output vuoto** (1248/0; budget 2048 assorbito da reasoning, fin=length) |
| json-structured-01 | match sì, sim 1.0 | identico D00 | match sì, sim 1.0 |
| text-prose-it-01 | sim 0.0814 (div @2) | identico D00 | sim 0.1544 (div @86) — **migliore** |
| reasoning-it-01 | n/d (vuoto 0/0) | n/d (vuoto) | n/d (vuoto) |

*Tool calling valido su tutti e 3 (read_file + run_tests). Multimodale: titolo letto via Anthropic sì / via OpenAI no — identico su tutti e 3 (percorso engine, non drafter). Sanity stocastico: finish `stop`, rep_ratio 1.0, test codice fail — identici. D00 ≡ D01 byte-identici sulla qualità (controllo determinismo confermato).*

**La regressione chiave di D02 è il workload cpp vuoto**: il budget `max_tokens` 2048 (pavimento introdotto dal thinking budget, commit `ab3aaa4`) viene interamente consumato dalla catena di ragionamento più lunga → output finale 0 caratteri. Sul prose D02 è invece più simile al riferimento (0.1544 vs 0.0814) ma entrambi lontani.

## 11. Agentic — addendum n=11 (verifica finale su «finiscono prima / più token?»)

Dataset n=11 per cella (api × C), metrica primaria su pool **warm** (rep 1–10 = 10×C sessioni; rep 0 = cold-start post-boot ~5× l'e2e). 0 sessioni in errore su 462 (154 per candidata).

**Soglia di rumore (D01/D00, stessi pesi):**

| Path | e2e D01/D00 | Token | Completamenti |
|---|---|---|---|
| openai | ×1.000 / ×1.004 / ×0.996 | identici | identici (10/10, 20/20, 40/40) |
| anthropic (thinking) | **×1.374 / ×1.094 / ×0.901** | ×1.004 / ×0.786 / ×0.840 | **±3 task** (rerun_ok 0/10 vs 1/10, 2/40 vs 5/40…) |

**D02/D00 (e2e mediano warm):**

| Cella | D00 | D02 | Ratio | Verdetto |
|---|---|---|---|---|
| anthropic C1 | 6.73 s | 6.77 s | ×1.006 | pari (nel rumore) |
| anthropic C2 | 10.02 s | 8.84 s | ×0.882 | −12%, code pesanti → dubbia |
| anthropic C4 | 13.04 s | 11.59 s | ×0.889 | ≈ rumore (D01 ×0.901) |
| openai C1 | 3.84 s | 4.58 s | **×1.193** | più lento, reale (rumore ±0.5%) |
| openai C2 | 7.95 s | 6.29 s | **×0.791** | più veloce, reale |
| openai C4 | 7.96 s | 8.22 s | ×1.033 | ≈ pari |

**Token mediano D02/D00:** +22.7% (anthropic C1) e +25.5% (openai C1) **fuori rumore**; −28.6% (openai C2) fuori rumore; entro il rumore altrove. Completamenti identici ovunque (openai 100% per tutti; anthropic entro banda ±3).

**Risposta alle due domande:** i task **non** finiscono sistematicamente prima (unico vantaggio reale: openai C2 −21%; unico svantaggio reale: openai C1 +19%); i token sono di più **solo a C1** (+23–25%) — e lì a openai C1 più token ⇒ più e2e a parità di completamenti = «più lavoro per lo stesso risultato, dopo». La lettura n=1 («D02 1.5–2.6× più lento su anthropic») **non regge a n=11**: era varianza del thinking.

![Workload agentico](../benchmarks/results/df2-exp-20261222/charts/chart-agentic.png)

## 12. Sintesi finale

- **Cosa hai in produzione**: Qwen4-35B-A3B NVFP4 + drafter DFlash2-Agent + LoRA uncensored, 8×256K, healthy su :8000 — con i KPI §2 (record 324.46 tok/s aggregato, 300.4 single-stream, prefill 9.7K tok/s, TTFT 90.8 ms, AL 8.26, scaling ×3.12).
- **Il drafter alternativo (D02) non promuove**: single-stream +49% mediano e wall Claude Code migliori su 3/5, ma regressione qualitativa (cpp vuoto, sim min 0.0), agentico senza vantaggio sistemico a n=11, AL più bassa ovunque, code C8 −33%. Classificazione: **Non raccomandato**.
- **D01** (stessi pesi) resta la riga di calibratura del rumore: single-stream 19.9%, agentico 0.7%, openai deterministico ±0.5%, anthropic ±10–37%.
- **Evidenze**: `benchmarks/results/df2-exp-20261222/report.md` (+ `.html` autonomo, `charts/*.png` ×5, JSONL/CSV grezzi, `RESTORE-VERIFY/`), `benchmarks/results/df2-agentic-n11/summary.md` (+ `summary.json`, grezzi per candidata), `docs/schema-performance.md`.