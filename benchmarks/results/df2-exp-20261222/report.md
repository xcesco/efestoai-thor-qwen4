# Campagna DFlash2 drafters — report comparativo (df2-exp-20261222)

*Generato automaticamente il 2026-12-22T03:08:38Z da `exp/make_report.py`. Tutti i numeri derivano da output reali in `benchmarks/results/df2-exp-20261222/` (JSONL/CSV grezzi inclusi).*

## 1. Sintesi executiva

- **D00 e D01 condividono gli stessi pesi** (drafter di produzione = `dari-ai/Qwen4-35B-A3B-DFlash2-Agent`): D01 funge da controllo del rumore di misura. La variazione massima D01/D00 sui workload single-stream è **19.9%** — è la soglia sotto la quale un vantaggio va considerato rumore.
- **D02 vs D00** (decode single-stream, mediana delle variazioni per workload): **+49.0%**.
- **Workload agentico** (throughput aggregato mediano su C1/C2/C4, entrambe le API): D00 190.9 tok/s, D01 192.2 tok/s, D02 175.6 tok/s → D02/D00 **-8.0%** (rumore D01/D00 sulla stessa metrica: 0.7%).
- La raccomandazione finale (sezione 15) applica i criteri in ordine di priorità: throughput agentico e2e → nessuna regressione qualitativa → C4 → long context → stabilità → efficienza energetica → memoria libera.

## 2. Configurazioni a confronto

| ID | Ruolo | Repo drafter | Revisione |
|---|---|---|---|
| D00 | BASELINE — drafter in produzione | dari-ai/Qwen4-35B-A3B-DFlash2-Agent | `3c4b6387b3e9` |
| D01 | dari-ai/Qwen4-35B-A3B-DFlash2-Agent (pesi identici a D00: controllo del rumore di misura) | dari-ai/Qwen4-35B-A3B-DFlash2-Agent | `3c4b6387b3e9` |
| D02 | omkardamame/Qwen4-35B-A3B-DFlash2-v1 (fine-tune on-policy, focus coding agent / tool calling) | omkardamame/Qwen4-35B-A3B-DFlash2-v1 | `f5d4c4809f8d` |

**Modello target (invariato):** `RadixArk/Qwen4-35B-A3B-NVFP4` rev `b5e5f103d041`, NVFP4; KV cache FP8; LoRA Uncensored `9ee1c4d4a185`; immagine `pico-qwen4-jetson-thor:runtime` (digest `d88477b065d1`); profilo `production` (8 slot × 262144 ctx). Nessuna modifica al target, nessuna ricompilazione: il drafter è drop-in (stessi nomi/shapes/dtype dei tensor, BF16, 81 tensor).

Snapshot di preflight (docker ps, compose config risolta, ambiente mascherato, stato sistema) in `preflight/*.txt` — contiene image/digest/volumi/checkpoint/profilo energetico/hugepages/memoria.

## 3. Revisioni dei checkpoint

| Componente | Repo | Revisione completa |
|---|---|---|
| Target NVFP4 | RadixArk/Qwen4-35B-A3B-NVFP4 | `b5e5f103d0413640b83981af5b9cb932fd0e6d53` |
| Drafter D00/D01 | dari-ai/Qwen4-35B-A3B-DFlash2-Agent | `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9` |
| Drafter D02 | omkardamame/Qwen4-35B-A3B-DFlash2-v1 | `f5d4c4809f8dd1afffdd0db4c2d8cf56771888f7` |
| LoRA | OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA rank-2 | `9ee1c4d4a1857b24a48693361224671d3b54e30c` |

I tensor D02 hanno nomi/shapes/dtype identici a D00/D01 ma hash diversi (pesi realmente differenti): drop-in confermato, zero modifiche al codice del motore.

## 4. Modifiche al codice

- **Motore upstream**: nessuna patch (`patches/jetson-thor/` invariato). Il loader (`weights.cu`) è name-driven: il checkpoint compatibile entra senza toccare il codice.
- **Sostituzione drafter**: variabile d'ambiente di compose `PICO_DFLASH2_NAME` (override shell > `.env`); l'orchestratore riavvia il container per candidata. REF-NOSPEC usa `PICO_EXTRA_ARGS="--no-dflash"`.
- **Nuovo codice solo nel branch sperimentale** `experiment/df2-drafters` (worktree `pico-qwen4-exp`): `exp/orchestrator.py`, `exp/bench_suite.py`, `exp/make_report.py`, `exp/{launch,stop,restore,watchdog}.sh`, workload aggiuntivi (`longctx_65536.json`, `reasoning_it.json`).

## 5. Metodologia

- **Variabili invarianti**: modello/revisione target, NVFP4, FP8 KV, kernel, profilo energetico, parametri MoE, scheduling, slot, contesto massimo (262144), prefix caching, parametri DDTree, reasoning effort, sampling, workload, seed, token generati. Misurato solo il beneficio del drafter.
- **Repliche**: ≥3 per configurazione (mediana/min/max/variabilità CV riportati); warmup escluso dal calcolo.
- **Token**: contati solo dai campi `usage` (target-emitted); i token speculativi scartati sono esclusi. Streaming usato solo per il timing TTFT.
- **Cache**: cold (flush engine) vs warm/steady-state distinti via `cached_tokens` (usage).
- **Metriche speculative**: derivate da delta dei contatori Prometheus (`verify_steps` × 7 = offered; `completed_tokens` − `steps` = accepted). **Drafter time / verifier time / efficienza DDTree non esposte in /metrics** (disponibili solo via UI JSON e `--profile`): marcate *non disponibili*.
- **Qualità**: confronto greedy contro riferimento con speculative OFF (`REF-NOSPEC/ref-greedy.json`): match esatto, similarità SequenceMatcher, prima divergenza; test automatici sul codice generato (4 casi su `merge_sorted`), validità JSON, validità tool-call.

## 6. Risultati numerici — single stream

Decode tok/s mediano (greedy, temp 0, seed 42):

| Workload | D00 | D01 | D02 | D02 vs D00 |
|---|---|---|---|---|
| code-edit-python-01 | 153.1 tok/s | 147.0 tok/s | 147.2 tok/s | -3.9% |
| code-programming-cpp-01 | 121.7 tok/s | 97.5 tok/s | 133.3 tok/s | +9.6% |
| json-structured-01 | 99.0 tok/s | 86.6 tok/s | 147.6 tok/s | +49.0% |
| reasoning-it-01 | 93.4 tok/s | 94.3 tok/s | 150.4 tok/s | +61.0% |
| text-prose-it-01 | 65.1 tok/s | 61.8 tok/s | 114.3 tok/s | +75.5% |

![Decode single-stream](charts/chart-single.png)

Variabilità (repliche greedy):

| Cand. | Workload | n | mediana | min | max | CV% |
|---|---|---|---|---|---|---|
| D00 | code-edit-python-01 | 3 | 153.1 | 147.8 | 158.3 | 2.8 |
| D00 | code-programming-cpp-01 | 3 | 121.7 | 103.5 | 121.8 | 7.1 |
| D00 | json-structured-01 | 3 | 99.0 | 91.6 | 99.8 | 3.7 |
| D00 | text-prose-it-01 | 3 | 65.1 | 63.2 | 72.3 | 6.0 |
| D00 | reasoning-it-01 | 3 | 93.4 | 89.7 | 95.3 | 2.5 |
| D01 | code-edit-python-01 | 3 | 147.0 | 138.2 | 156.7 | 5.1 |
| D01 | code-programming-cpp-01 | 3 | 97.5 | 95.5 | 110.0 | 6.6 |
| D01 | json-structured-01 | 3 | 86.6 | 82.8 | 96.1 | 6.5 |
| D01 | text-prose-it-01 | 3 | 61.8 | 58.7 | 65.9 | 4.8 |
| D01 | reasoning-it-01 | 3 | 94.3 | 88.1 | 159.3 | 34.2 |
| D02 | code-edit-python-01 | 3 | 147.2 | 145.6 | 160.4 | 4.5 |
| D02 | code-programming-cpp-01 | 3 | 133.3 | 123.9 | 140.0 | 4.9 |
| D02 | json-structured-01 | 3 | 147.6 | 147.5 | 147.6 | 0.0 |
| D02 | text-prose-it-01 | 3 | 114.3 | 114.0 | 114.8 | 0.3 |
| D02 | reasoning-it-01 | 3 | 150.4 | 149.7 | 150.8 | 0.3 |

## 7. Confronti percentuali D01/D00 e D02/D00

| Workload | D01 vs D00 (rumore) | D02 vs D00 |
|---|---|---|
| code-edit-python-01 | -4.0% | -3.9% |
| code-programming-cpp-01 | -19.9% | +9.6% |
| json-structured-01 | -12.5% | +49.0% |
| reasoning-it-01 | +0.9% | +61.0% |
| text-prose-it-01 | -5.1% | +75.5% |

Soglia di rumore (max |Δ| D01/D00): 19.9%; guadagno mediano D02/D00: +49.0%.

## 8. Analisi per workload

### D00 — D00 (produzione: dari-ai Agent)

| Workload | greedy med. tok/s | stoc. (t=0.7) med. tok/s | TTFT | profilo Claude Code (wall) |
|---|---|---|---|---|
| code-edit-python-01 | 153.1 | 145.5 | 0.10 s | 13.8 s |
| code-programming-cpp-01 | 121.7 | 91.8 | 0.09 s | 9.2 s |
| json-structured-01 | 99.0 | 98.1 | 0.09 s | 14.7 s |
| text-prose-it-01 | 65.1 | 67.8 | 0.10 s | 14.5 s |
| reasoning-it-01 | 93.4 | 118.1 | 0.07 s | 8.7 s |
| tool-calling-single-01 | n/d | n/d | n/d | n/d |
| agentic-multiturn-01 | n/d | n/d | n/d | n/d |

### D01 — D01 (dari-ai Agent, stesso peso di D00)

| Workload | greedy med. tok/s | stoc. (t=0.7) med. tok/s | TTFT | profilo Claude Code (wall) |
|---|---|---|---|---|
| code-edit-python-01 | 147.0 | 150.2 | 0.10 s | 12.6 s |
| code-programming-cpp-01 | 97.5 | 94.6 | 0.11 s | 14.9 s |
| json-structured-01 | 86.6 | 98.1 | 0.12 s | 18.7 s |
| text-prose-it-01 | 61.8 | 62.7 | 0.09 s | 14.5 s |
| reasoning-it-01 | 94.3 | 146.9 | 0.07 s | 10.0 s |
| tool-calling-single-01 | n/d | n/d | n/d | n/d |
| agentic-multiturn-01 | n/d | n/d | n/d | n/d |

### D02 — D02 (omkardamame v1)

| Workload | greedy med. tok/s | stoc. (t=0.7) med. tok/s | TTFT | profilo Claude Code (wall) |
|---|---|---|---|---|
| code-edit-python-01 | 147.2 | 124.6 | 0.10 s | 11.5 s |
| code-programming-cpp-01 | 133.3 | 170.8 | 0.07 s | 9.5 s |
| json-structured-01 | 147.6 | 170.6 | 0.07 s | 7.7 s |
| text-prose-it-01 | 114.3 | 98.5 | 0.06 s | 6.4 s |
| reasoning-it-01 | 150.4 | 142.9 | 0.07 s | 8.7 s |
| tool-calling-single-01 | n/d | n/d | n/d | n/d |
| agentic-multiturn-01 | n/d | n/d | n/d | n/d |

*Il profilo Claude Code usa l'API Anthropic Messages con thinking (budget 4000) in streaming: è il profilo con cui Claude Code interroga normalmente il servizio.*

## 9. Concorrenza (C1..C8)

![Scaling concorrenza](charts/chart-concurrency.png)

Finestre engine-measured (`/api/bench`, flush cache):

| prompt | Cand. | C | agg tok/s | mean tok/s | TTFT medio | AL |
|---|---|---|---|---|---|---|
| code | D00 | 1 | 305.5 | 305.5 | 0.08 s | 8.26 |
| code | D00 | 2 | 368.0 | 190.0 | 0.08 s | 6.56 |
| code | D00 | 3 | 474.8 | 159.3 | 0.10 s | 6.68 |
| code | D00 | 4 | 188.9 | 51.7 | 0.12 s | 6.56 |
| code | D00 | 5 | 569.6 | 120.8 | 0.13 s | 6.46 |
| code | D00 | 6 | 586.3 | 104.6 | 0.14 s | 6.17 |
| code | D00 | 7 | 609.5 | 90.9 | 0.15 s | 6.10 |
| code | D00 | 8 | 671.3 | 88.5 | 0.16 s | 6.26 |
| code | D01 | 1 | 307.4 | 307.4 | 0.08 s | 8.26 |
| code | D01 | 2 | 368.7 | 190.3 | 0.10 s | 6.56 |
| code | D01 | 3 | 284.4 | 94.4 | 0.10 s | 6.74 |
| code | D01 | 4 | 148.9 | 39.4 | 0.12 s | 6.44 |
| code | D01 | 5 | 166.7 | 37.2 | 0.12 s | 6.18 |
| code | D01 | 6 | 228.8 | 39.0 | 0.14 s | 6.10 |
| code | D01 | 7 | 234.9 | 34.6 | 0.15 s | 5.08 |
| code | D01 | 8 | 671.1 | 88.5 | 0.16 s | 6.26 |
| code | D02 | 1 | 306.0 | 306.0 | 0.08 s | 8.26 |
| code | D02 | 2 | 389.4 | 202.1 | 0.10 s | 6.74 |
| code | D02 | 3 | 462.6 | 155.3 | 0.10 s | 6.68 |
| code | D02 | 4 | 508.0 | 134.8 | 0.12 s | 6.48 |
| code | D02 | 5 | 570.3 | 120.0 | 0.15 s | 6.40 |
| code | D02 | 6 | 613.3 | 107.3 | 0.16 s | 6.32 |
| code | D02 | 7 | 611.1 | 90.5 | 0.16 s | 6.12 |
| code | D02 | 8 | 450.2 | 76.0 | 0.16 s | 6.11 |
| prose | D00 | 1 | 141.5 | 141.5 | 0.07 s | 3.20 |
| prose | D00 | 2 | 214.2 | 118.5 | 0.09 s | 3.48 |
| prose | D00 | 3 | 274.8 | 95.6 | 0.10 s | 3.32 |
| prose | D00 | 4 | 304.4 | 78.7 | 0.11 s | 2.99 |
| prose | D00 | 5 | 368.0 | 75.0 | 0.13 s | 3.12 |
| prose | D00 | 6 | 414.0 | 70.9 | 0.14 s | 3.32 |
| prose | D00 | 7 | 405.6 | 61.1 | 0.16 s | 3.04 |
| prose | D00 | 8 | 432.4 | 56.1 | 0.16 s | 2.97 |
| prose | D01 | 1 | 143.3 | 143.3 | 0.07 s | 3.20 |
| prose | D01 | 2 | 210.4 | 111.2 | 0.09 s | 3.32 |
| prose | D01 | 3 | 276.5 | 93.3 | 0.10 s | 3.27 |
| prose | D01 | 4 | 323.8 | 84.0 | 0.12 s | 3.25 |
| prose | D01 | 5 | 354.5 | 72.0 | 0.13 s | 3.00 |
| prose | D01 | 6 | 399.4 | 68.8 | 0.14 s | 3.07 |
| prose | D01 | 7 | 421.2 | 63.9 | 0.15 s | 3.18 |
| prose | D01 | 8 | 438.4 | 56.6 | 0.16 s | 3.07 |
| prose | D02 | 1 | 32.9 | 32.9 | 0.07 s | 3.20 |
| prose | D02 | 2 | 186.9 | 95.8 | 0.09 s | 2.86 |
| prose | D02 | 3 | 242.6 | 87.5 | 0.11 s | 3.07 |
| prose | D02 | 4 | 293.4 | 76.6 | 0.11 s | 2.98 |
| prose | D02 | 5 | 334.2 | 70.5 | 0.12 s | 2.96 |
| prose | D02 | 6 | 363.6 | 65.5 | 0.13 s | 3.00 |
| prose | D02 | 7 | 395.5 | 59.2 | 0.14 s | 2.99 |
| prose | D02 | 8 | 415.6 | 55.2 | 0.14 s | 2.68 |

Eterogeneo C8 (4 workload × 2 richieste): D00 342.5 tok/s agg, D01 342.6 tok/s agg, D02 330.8 tok/s agg.

Arrivi during generazione (C4 base + ritardi +5s/+10s):

| Cand. | arrivo | wall | token |
|---|---|---|---|
| D00 | late_5s | 6.6 s | 512 |
| D00 | late_10s | 5.3 s | 512 |
| D01 | late_5s | 5.5 s | 512 |
| D01 | late_10s | 4.8 s | 512 |
| D02 | late_5s | 6.6 s | 512 |
| D02 | late_10s | 5.5 s | 512 |

Workload agentico deterministico (5 turni scripted: read_file / write_file+run_tests / JSON / ri-esecuzione / conferma; API Anthropic con thinking e OpenAI con tools):

| Cand. | API | C | agg tok/s | finestra | token out | tools ok | JSON ok |
|---|---|---|---|---|---|---|---|
| D00 | anthropic | 1 | 114.0 | 5.7 s | 653 | no | sì |
| D00 | anthropic | 2 | 173.1 | 10.2 s | 1761 | no | sì |
| D00 | anthropic | 4 | 208.8 | 12.1 s | 2517 | no | no |
| D00 | openai | 1 | 150.8 | 3.9 s | 591 | no | no |
| D00 | openai | 2 | 219.7 | 9.4 s | 2056 | no | no |
| D00 | openai | 4 | 313.9 | 10.8 s | 3397 | no | no |
| D01 | anthropic | 1 | 119.8 | 7.8 s | 933 | no | sì |
| D01 | anthropic | 2 | 173.8 | 10.3 s | 1793 | no | no |
| D01 | anthropic | 4 | 210.7 | 16.4 s | 3463 | no | no |
| D01 | openai | 1 | 152.0 | 3.9 s | 591 | no | no |
| D01 | openai | 2 | 219.8 | 9.4 s | 2056 | no | no |
| D01 | openai | 4 | 312.8 | 10.9 s | 3397 | no | no |
| D02 | anthropic | 1 | 113.6 | 14.7 s | 1667 | no | sì |
| D02 | anthropic | 2 | 163.4 | 16.8 s | 2751 | no | no |
| D02 | anthropic | 4 | 187.8 | 22.8 s | 4273 | no | no |
| D02 | openai | 1 | 158.8 | 4.7 s | 742 | no | no |
| D02 | openai | 2 | 224.9 | 6.5 s | 1468 | no | no |
| D02 | openai | 4 | 309.1 | 10.9 s | 3355 | no | no |

![Workload agentico](charts/chart-agentic.png)

## 10. Long context (8K..256K)

![Prefill long context](charts/chart-longctx.png)

Prefill engine-measured (cache flushata = cold):

| Cand. | token | prefill tok/s | TTFT | cached |
|---|---|---|---|---|
| D00 | 8192 | 9278.4 | 0.9 s | 0 |
| D00 | 32768 | 9754.2 | 3.3 s | 0 |
| D00 | 65536 | 9524.7 | 6.7 s | 0 |
| D00 | 131072 | 9262.6 | 13.7 s | 0 |
| D00 | 262144 | 8912.9 | 28.6 s | 0 |
| D01 | 8192 | 9253.7 | 0.9 s | 0 |
| D01 | 32768 | 9736.0 | 3.3 s | 0 |
| D01 | 65536 | 9507.6 | 6.7 s | 0 |
| D01 | 131072 | 9230.3 | 13.8 s | 0 |
| D01 | 262144 | 8887.9 | 28.6 s | 0 |
| D02 | 8192 | 9409.6 | 0.8 s | 0 |
| D02 | 32768 | 9760.5 | 3.3 s | 0 |
| D02 | 65536 | 9536.2 | 6.7 s | 0 |
| D02 | 131072 | 9271.3 | 13.7 s | 0 |
| D02 | 262144 | 8924.0 | 28.5 s | 0 |

Needle-in-haystack (contesto configurato vs occupato: `prompt_tokens` dal campo usage; il 256K è configurato 262144 con ~212945 token reali):

| Cand. | Workload | ctx occupato (tok) | decode med. tok/s | needle trovato |
|---|---|---|---|---|
| D00 | longctx-8k-seed7 | 6766 | 51.5 | no |
| D00 | longctx-32k-seed7 | 26882 | 51.7 | no |
| D00 | longctx-64k-seed7 | 53550 | 26.4 | no |
| D00 | longctx-128k-seed7 | 106959 | 64.8 | no |
| D00 | longctx-256k-seed7 | 212945 | 34.2 | no |
| D01 | longctx-8k-seed7 | 6766 | 51.4 | no |
| D01 | longctx-32k-seed7 | 26882 | 51.8 | no |
| D01 | longctx-64k-seed7 | 53550 | 26.4 | no |
| D01 | longctx-128k-seed7 | 106959 | 64.8 | no |
| D01 | longctx-256k-seed7 | 212945 | 34.3 | no |
| D02 | longctx-8k-seed7 | 6766 | 52.0 | no |
| D02 | longctx-32k-seed7 | 26882 | 51.3 | no |
| D02 | longctx-64k-seed7 | 53550 | 26.4 | no |
| D02 | longctx-128k-seed7 | 106959 | 64.8 | no |
| D02 | longctx-256k-seed7 | 212945 | 34.4 | no |

Headroom 256K (D00): prompt 212945 tok, output 36 tok (max_tokens=1024), wall 1.1 s, finish `stop`.

## 11. Potenza, temperatura, memoria

![Potenza](charts/chart-power.png)

Campionamento tegrastats 1 Hz per l'intera suite (medie):

| Cand. | campioni | VDD_GPU medio | VIN medio | GPU media | RAM usata media |
|---|---|---|---|---|---|
| D00 | 655 | 30.7 W | 77.6 W | 59.0 °C | 55876 MB |
| D01 | 838 | 31.1 W | 76.9 W | 59.5 °C | 56072 MB |
| D02 | 594 | 31.6 W | 78.4 W | 60.2 °C | 55795 MB |

*Memoria libera e bandwidth: derivate da tegrastats (RAM usata); la bandwidth di memoria non è misurabile su questo piattaforma → non disponibile. Utilizzo GPU/CPU istantaneo non campionato a 1 Hz se non via temperature: vedi note.*

## 12. Efficienza speculativa

Accettazione per workload (greedy; offered = verify_steps × 7, accepted = token − steps):

| Cand. | Workload | AL medio | Tasso accettazione |
|---|---|---|---|
| D00 | code-edit-python-01 | 6.55 | +79.3% |
| D00 | code-programming-cpp-01 | 3.76 | +39.4% |
| D00 | json-structured-01 | 3.88 | +41.1% |
| D00 | text-prose-it-01 | 3.08 | +29.7% |
| D00 | reasoning-it-01 | 3.85 | +40.8% |
| D01 | code-edit-python-01 | 6.95 | +85.0% |
| D01 | code-programming-cpp-01 | 3.73 | +39.0% |
| D01 | json-structured-01 | 4.56 | +50.8% |
| D01 | text-prose-it-01 | 2.85 | +26.4% |
| D01 | reasoning-it-01 | 4.06 | +43.7% |
| D02 | code-edit-python-01 | 6.29 | +75.5% |
| D02 | code-programming-cpp-01 | 3.72 | +38.9% |
| D02 | json-structured-01 | 3.82 | +40.3% |
| D02 | text-prose-it-01 | 2.59 | +22.7% |
| D02 | reasoning-it-01 | 3.46 | +35.1% |

**Non disponibili** (non esposte in /metrics): tempo per iterazione del drafter, tempo del verifier, efficienza DDTree, distribuzione dei token accettati per iterazione. Disponibili solo via UI JSON (`/status`, `/slots`) e `--profile` (CUDA events): marscati *n/d* nel report.

Riuso prefix cache (sessione agentica ripetuta, API Anthropic — TTFT turno 1 cold vs warm):

| Cand. | TTFT run1 | TTFT run2 | cached run1 | cached run2 |
|---|---|---|---|---|
| D00 | 0.10 s | 0.10 s | 0 | 0 |
| D01 | 0.10 s | 0.10 s | 0 | 0 |
| D02 | 0.10 s | 0.10 s | 0 | 0 |

## 13. Risultati qualitativi

Confronto greedy vs riferimento speculative-OFF (`REF-NOSPEC/ref-greedy.json`):

| Cand. | Workload | match esatto | similarità | 1ª divergenza (char) | lung. ref/cand | test codice | JSON valido |
|---|---|---|---|---|---|---|---|
| D00 | code-edit-python-01 | sì | 1.0 | None | 356/356 | no | n/a |
| D00 | code-programming-cpp-01 | no | 0.3991 | 36 | 1248/586 | n/a | n/a |
| D00 | json-structured-01 | sì | 1.0 | None | 82/82 | n/a | sì |
| D00 | text-prose-it-01 | no | 0.0814 | 2 | 1361/1267 | n/a | n/a |
| D00 | reasoning-it-01 | n/d (vuoto) | — | None | 0/0 | n/a | n/a |
| D01 | code-edit-python-01 | sì | 1.0 | None | 356/356 | no | n/a |
| D01 | code-programming-cpp-01 | no | 0.3991 | 36 | 1248/586 | n/a | n/a |
| D01 | json-structured-01 | sì | 1.0 | None | 82/82 | n/a | sì |
| D01 | text-prose-it-01 | no | 0.0814 | 2 | 1361/1267 | n/a | n/a |
| D01 | reasoning-it-01 | n/d (vuoto) | — | None | 0/0 | n/a | n/a |
| D02 | code-edit-python-01 | sì | 1.0 | None | 356/356 | no | n/a |
| D02 | code-programming-cpp-01 | no | 0.0 | None | 1248/0 | n/a | n/a |
| D02 | json-structured-01 | sì | 1.0 | None | 82/82 | n/a | sì |
| D02 | text-prose-it-01 | no | 0.1544 | 86 | 1361/1360 | n/a | n/a |
| D02 | reasoning-it-01 | n/d (vuoto) | — | None | 0/0 | n/a | n/a |

*`lung. ref/cand` = caratteri del testo generato. `0/0` → budget `max_tokens` (pavimento 2048) interamente assorbito da `reasoning_content` con thinking ON: ref e candidati entrambi vuoti, confronto non interpretabile (segnalato `n/d`). Troncature `fin=length` identiche su ref e candidati perché stesso budget: il confronto resta fair.*
Tool calling (D00): turno 1 → ['read_file', 'run_tests'] — validità **sì**, tool call viste 2.
Tool calling (D01): turno 1 → ['read_file', 'run_tests'] — validità **sì**, tool call viste 2.
Tool calling (D02): turno 1 → ['read_file', 'run_tests'] — validità **sì**, tool call viste 2.
Multimodale (D00): titolo grafico letto via API OpenAI = no; via API Anthropic = sì.
Multimodale (D01): titolo grafico letto via API OpenAI = no; via API Anthropic = sì.
Multimodale (D02): titolo grafico letto via API OpenAI = no; via API Anthropic = sì.
Sanity stocastico (D00): finish `stop`, rep_ratio 1.0, test codice fail.
Sanity stocastico (D01): finish `stop`, rep_ratio 1.0, test codice fail.
Sanity stocastico (D02): finish `stop`, rep_ratio 1.0, test codice fail.

## 14. Problemi incontrati

- Nessun errore registrato (tutti gli step ok).

## 15. Raccomandazione per Tantalo

Criteri in ordine di priorità:

- **rumore di misura D01/D00 (max |Δ|, single-stream)**: 19.9%
- **rumore agentico D01/D00 (stessi pesi, throughput aggregato mediano)**: 0.7%
- **throughput agentico aggregato mediano**: D00 190.9 / D01 192.2 / D02 175.6 tok/s (D02/D00 -8.0%)
- **similarità minima vs riferimento (no regressione)**: D00 sim. min 0.0814; D01 sim. min 0.0814; D02 sim. min 0.0

**Classificazione D02: Non raccomandato.** Regressione qualitativa (similarità min scende) e throughput agentico -8.0%.

**Classificazione D01: Nessun vantaggio significativo** (pesi identici a D00 per costruzione; calibratura del rumore: single-stream 19.9%, agentico 0.7%).

*Nessuna promozione automatica in produzione: il winner resta da promote manualmente (`PICO_DFLASH2_NAME` in `.env` o compose).*

## 16. Verifica del ripristino

- Health: ok — modello `qwen4`; richiesta OpenAI (64 token); Anthropic streaming (207 righe SSE).
- Configurazione originale ripristinata dal compose del repo principale (`make up PROFILE=production PORT=8000 HOST=0.0.0.0`); drafter di produzione = dari-ai Agent; checkpoint sperimentali, branch e log conservati.
- Quick-bench post-ripristino in `RESTORE-VERIFY/` (smoke + single-stream accelerato).

*Stato campagna al momento del report: `done` (ultima fase `report`, aggiornata 2026-12-22T03:07:09+00:00).*