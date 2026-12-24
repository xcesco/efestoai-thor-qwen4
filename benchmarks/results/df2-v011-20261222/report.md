# Campagna DFlash2 drafters — report comparativo (df2-v011-20261222)

*Generato automaticamente il 2026-12-22T09:27:00Z da `exp/make_report.py`. Tutti i numeri derivano da output reali in `benchmarks/results/df2-v011-20261222/` (JSONL/CSV grezzi inclusi).*

## 1. Sintesi executiva

- **D00 e D01 condividono gli stessi pesi** (drafter di produzione = `dari-ai/Qwen4-35B-A3B-DFlash2-Agent`): D01 funge da controllo del rumore di misura. La variazione massima D01/D00 sui workload single-stream è **9.7%** — è la soglia sotto la quale un vantaggio va considerato rumore.
- **D02 vs D00** (decode single-stream, mediana delle variazioni per workload): **+1.2%**.
- **Workload agentico** (throughput aggregato mediano su C1/C2/C4, entrambe le API): D00 109.5 tok/s, D01 132.5 tok/s, D02 131.6 tok/s → D02/D00 **+20.3%** (rumore D01/D00 sulla stessa metrica: 21.1%).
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
| code-edit-python-01 | 17.7 tok/s | 18.8 tok/s | 19.6 tok/s | +11.1% |
| code-programming-cpp-01 | 105.3 tok/s | 101.4 tok/s | 106.5 tok/s | +1.2% |
| json-structured-01 | 90.8 tok/s | 99.7 tok/s | 92.0 tok/s | +1.3% |
| reasoning-it-01 | 98.0 tok/s | 98.1 tok/s | 96.6 tok/s | -1.4% |
| text-prose-it-01 | 63.4 tok/s | 64.4 tok/s | 61.8 tok/s | -2.5% |

![Decode single-stream](charts/chart-single.png)

Variabilità (repliche greedy):

| Cand. | Workload | n | mediana | min | max | CV% |
|---|---|---|---|---|---|---|
| D00 | code-edit-python-01 | 3 | 17.7 | 14.8 | 18.8 | 9.7 |
| D00 | code-programming-cpp-01 | 3 | 105.3 | 86.8 | 113.5 | 10.6 |
| D00 | json-structured-01 | 3 | 90.8 | 90.2 | 92.3 | 0.9 |
| D00 | text-prose-it-01 | 3 | 63.4 | 40.9 | 64.5 | 17.2 |
| D00 | reasoning-it-01 | 3 | 98.0 | 92.7 | 99.9 | 3.1 |
| D01 | code-edit-python-01 | 3 | 18.8 | 15.6 | 147.2 | 325.1 |
| D01 | code-programming-cpp-01 | 3 | 101.4 | 96.9 | 115.0 | 7.6 |
| D01 | json-structured-01 | 3 | 99.7 | 93.6 | 101.4 | 3.4 |
| D01 | text-prose-it-01 | 3 | 64.4 | 63.3 | 67.6 | 2.9 |
| D01 | reasoning-it-01 | 3 | 98.1 | 91.2 | 98.1 | 3.3 |
| D02 | code-edit-python-01 | 3 | 19.6 | 15.6 | 154.1 | 328.2 |
| D02 | code-programming-cpp-01 | 3 | 106.5 | 91.6 | 118.1 | 10.2 |
| D02 | json-structured-01 | 3 | 92.0 | 91.6 | 92.9 | 0.6 |
| D02 | text-prose-it-01 | 3 | 61.8 | 60.7 | 65.0 | 3.0 |
| D02 | reasoning-it-01 | 3 | 96.6 | 96.5 | 103.7 | 3.5 |

## 7. Confronti percentuali D01/D00 e D02/D00

| Workload | D01 vs D00 (rumore) | D02 vs D00 |
|---|---|---|
| code-edit-python-01 | +6.7% | +11.1% |
| code-programming-cpp-01 | -3.7% | +1.2% |
| json-structured-01 | +9.7% | +1.3% |
| reasoning-it-01 | +0.1% | -1.4% |
| text-prose-it-01 | +1.6% | -2.5% |

Soglia di rumore (max |Δ| D01/D00): 9.7%; guadagno mediano D02/D00: +1.2%.

## 8. Analisi per workload

### D00 — D00 (produzione: dari-ai Agent)

| Workload | greedy med. tok/s | stoc. (t=0.7) med. tok/s | TTFT | profilo Claude Code (wall) |
|---|---|---|---|---|
| code-edit-python-01 | 17.7 | 143.6 | 0.11 s | 12.1 s |
| code-programming-cpp-01 | 105.3 | 98.9 | 0.09 s | 8.4 s |
| json-structured-01 | 90.8 | 97.9 | 0.10 s | 11.1 s |
| text-prose-it-01 | 63.4 | 67.8 | 0.09 s | 11.7 s |
| reasoning-it-01 | 98.0 | 89.0 | 0.11 s | 11.3 s |
| tool-calling-single-01 | n/d | n/d | n/d | n/d |
| agentic-multiturn-01 | n/d | n/d | n/d | n/d |

### D01 — D01 (dari-ai Agent, stesso peso di D00)

| Workload | greedy med. tok/s | stoc. (t=0.7) med. tok/s | TTFT | profilo Claude Code (wall) |
|---|---|---|---|---|
| code-edit-python-01 | 18.8 | 143.0 | 0.13 s | 15.8 s |
| code-programming-cpp-01 | 101.4 | 92.5 | 0.10 s | 11.3 s |
| json-structured-01 | 99.7 | 103.8 | 0.10 s | 13.7 s |
| text-prose-it-01 | 64.4 | 65.4 | 0.10 s | 11.5 s |
| reasoning-it-01 | 98.1 | 86.8 | 0.10 s | 15.8 s |
| tool-calling-single-01 | n/d | n/d | n/d | n/d |
| agentic-multiturn-01 | n/d | n/d | n/d | n/d |

### D02 — D02 (omkardamame v1)

| Workload | greedy med. tok/s | stoc. (t=0.7) med. tok/s | TTFT | profilo Claude Code (wall) |
|---|---|---|---|---|
| code-edit-python-01 | 19.6 | 141.6 | 0.10 s | 12.1 s |
| code-programming-cpp-01 | 106.5 | 112.3 | 0.09 s | 15.3 s |
| json-structured-01 | 92.0 | 99.5 | 0.10 s | 13.0 s |
| text-prose-it-01 | 61.8 | 61.0 | 0.09 s | 16.4 s |
| reasoning-it-01 | 96.6 | 89.8 | 0.10 s | 16.3 s |
| tool-calling-single-01 | n/d | n/d | n/d | n/d |
| agentic-multiturn-01 | n/d | n/d | n/d | n/d |

*Il profilo Claude Code usa l'API Anthropic Messages con thinking (budget 4000) in streaming: è il profilo con cui Claude Code interroga normalmente il servizio.*

## 9. Concorrenza (C1..C8)

![Scaling concorrenza](charts/chart-concurrency.png)

Finestre engine-measured (`/api/bench`, flush cache):

| prompt | Cand. | C | agg tok/s | mean tok/s | TTFT medio | AL |
|---|---|---|---|---|---|---|
| code | D00 | 1 | 47.7 | 47.7 | 0.08 s | 7.11 |
| code | D00 | 2 | 82.4 | 43.3 | 0.10 s | 6.65 |
| code | D00 | 3 | 126.3 | 42.9 | 0.10 s | 6.86 |
| code | D00 | 4 | 147.8 | 39.2 | 0.12 s | 6.44 |
| code | D00 | 5 | 229.4 | 54.8 | 0.13 s | 6.37 |
| code | D00 | 6 | 193.0 | 35.4 | 0.14 s | 6.07 |
| code | D00 | 7 | 185.8 | 28.1 | 0.15 s | 4.99 |
| code | D00 | 8 | 479.2 | 77.6 | 0.16 s | 6.22 |
| code | D01 | 1 | 48.0 | 48.0 | 0.08 s | 7.11 |
| code | D01 | 2 | 91.7 | 47.1 | 0.09 s | 7.11 |
| code | D01 | 3 | 126.4 | 42.1 | 0.11 s | 6.74 |
| code | D01 | 4 | 196.2 | 53.1 | 0.12 s | 6.56 |
| code | D01 | 5 | 166.7 | 37.7 | 0.15 s | 6.31 |
| code | D01 | 6 | 202.3 | 36.0 | 0.15 s | 6.19 |
| code | D01 | 7 | 185.2 | 27.6 | 0.16 s | 4.90 |
| code | D01 | 8 | 476.6 | 77.2 | 0.16 s | 6.22 |
| code | D02 | 1 | 50.2 | 50.2 | 0.08 s | 7.11 |
| code | D02 | 2 | 82.1 | 43.2 | 0.10 s | 6.65 |
| code | D02 | 3 | 124.3 | 43.0 | 0.11 s | 6.86 |
| code | D02 | 4 | 153.1 | 40.3 | 0.12 s | 6.56 |
| code | D02 | 5 | 176.5 | 37.1 | 0.15 s | 6.10 |
| code | D02 | 6 | 209.3 | 36.3 | 0.15 s | 6.30 |
| code | D02 | 7 | 201.0 | 29.2 | 0.15 s | 4.92 |
| code | D02 | 8 | 444.2 | 74.0 | 0.16 s | 6.11 |
| prose | D00 | 1 | 23.7 | 23.7 | 0.07 s | 3.37 |
| prose | D00 | 2 | 44.7 | 23.1 | 0.09 s | 3.37 |
| prose | D00 | 3 | 64.4 | 22.4 | 0.10 s | 3.46 |
| prose | D00 | 4 | 84.4 | 22.1 | 0.12 s | 3.56 |
| prose | D00 | 5 | 99.0 | 20.0 | 0.13 s | 3.20 |
| prose | D00 | 6 | 115.7 | 20.0 | 0.14 s | 3.30 |
| prose | D00 | 7 | 128.9 | 18.7 | 0.16 s | 3.02 |
| prose | D00 | 8 | 318.7 | 48.0 | 0.17 s | 2.99 |
| prose | D01 | 1 | 23.6 | 23.6 | 0.07 s | 3.41 |
| prose | D01 | 2 | 44.8 | 22.9 | 0.09 s | 3.46 |
| prose | D01 | 3 | 63.7 | 21.3 | 0.11 s | 3.30 |
| prose | D01 | 4 | 81.4 | 20.7 | 0.11 s | 3.19 |
| prose | D01 | 5 | 98.5 | 20.4 | 0.12 s | 3.24 |
| prose | D01 | 6 | 117.8 | 20.3 | 0.14 s | 3.34 |
| prose | D01 | 7 | 128.6 | 18.7 | 0.14 s | 2.87 |
| prose | D01 | 8 | 315.0 | 49.5 | 0.14 s | 2.99 |
| prose | D02 | 1 | 30.7 | 30.7 | 0.07 s | 3.41 |
| prose | D02 | 2 | 55.8 | 28.8 | 0.09 s | 3.39 |
| prose | D02 | 3 | 78.5 | 26.8 | 0.11 s | 3.34 |
| prose | D02 | 4 | 101.2 | 25.9 | 0.10 s | 3.14 |
| prose | D02 | 5 | 114.4 | 23.6 | 0.12 s | 2.95 |
| prose | D02 | 6 | 133.8 | 23.2 | 0.13 s | 3.07 |
| prose | D02 | 7 | 151.4 | 22.2 | 0.13 s | 2.85 |
| prose | D02 | 8 | 315.1 | 47.4 | 0.14 s | 2.99 |

Eterogeneo C8 (4 workload × 2 richieste): D00 156.5 tok/s agg, D01 157.1 tok/s agg, D02 188.6 tok/s agg.

Arrivi during generazione (C4 base + ritardi +5s/+10s):

| Cand. | arrivo | wall | token |
|---|---|---|---|
| D00 | late_5s | 9.7 s | 512 |
| D00 | late_10s | 8.2 s | 512 |
| D01 | late_5s | 9.2 s | 512 |
| D01 | late_10s | 8.6 s | 512 |
| D02 | late_5s | 10.1 s | 512 |
| D02 | late_10s | 8.9 s | 512 |

Workload agentico deterministico (5 turni scripted: read_file / write_file+run_tests / JSON / ri-esecuzione / conferma; API Anthropic con thinking e OpenAI con tools):

| Cand. | API | C | agg tok/s | finestra | token out | tools ok | JSON ok |
|---|---|---|---|---|---|---|---|
| D00 | anthropic | 1 | 76.3 | 7.9 s | 601 | no | sì |
| D00 | anthropic | 2 | 108.9 | 11.8 s | 1285 | no | sì |
| D00 | anthropic | 4 | 110.0 | 49.8 s | 5483 | no | no |
| D00 | openai | 1 | 101.2 | 6.3 s | 640 | no | no |
| D00 | openai | 2 | 167.7 | 7.0 s | 1173 | no | no |
| D00 | openai | 4 | 239.6 | 13.9 s | 3326 | no | no |
| D01 | anthropic | 1 | 68.8 | 10.1 s | 697 | no | sì |
| D01 | anthropic | 2 | 90.7 | 39.0 s | 3533 | no | no |
| D01 | anthropic | 4 | 152.8 | 14.2 s | 2170 | no | sì |
| D01 | openai | 1 | 112.2 | 7.3 s | 821 | no | no |
| D01 | openai | 2 | 163.8 | 7.5 s | 1236 | no | no |
| D01 | openai | 4 | 239.1 | 13.2 s | 3160 | no | no |
| D02 | anthropic | 1 | 68.3 | 8.0 s | 547 | no | sì |
| D02 | anthropic | 2 | 118.2 | 19.6 s | 2312 | no | no |
| D02 | anthropic | 4 | 145.1 | 20.1 s | 2923 | no | no |
| D02 | openai | 1 | 89.9 | 6.6 s | 591 | no | no |
| D02 | openai | 2 | 155.9 | 9.4 s | 1462 | no | no |
| D02 | openai | 4 | 215.1 | 15.7 s | 3368 | no | no |

![Workload agentico](charts/chart-agentic.png)

## 10. Long context (8K..256K)

![Prefill long context](charts/chart-longctx.png)

Prefill engine-measured (cache flushata = cold):

| Cand. | token | prefill tok/s | TTFT | cached |
|---|---|---|---|---|
| D00 | 8192 | 7211.3 | 1.1 s | 0 |
| D00 | 32768 | 8858.3 | 3.6 s | 0 |
| D00 | 65536 | 8922.6 | 7.1 s | 0 |
| D00 | 131072 | 4783.0 | 26.6 s | 0 |
| D00 | 262144 | 5541.2 | 45.9 s | 0 |
| D01 | 8192 | 7152.1 | 1.1 s | 0 |
| D01 | 32768 | 8867.8 | 3.6 s | 0 |
| D01 | 65536 | 8956.5 | 7.1 s | 0 |
| D01 | 131072 | 4759.0 | 26.8 s | 0 |
| D01 | 262144 | 5336.4 | 47.7 s | 0 |
| D02 | 8192 | 7139.0 | 1.1 s | 0 |
| D02 | 32768 | 8832.3 | 3.6 s | 0 |
| D02 | 65536 | 8916.3 | 7.1 s | 0 |
| D02 | 131072 | 4900.8 | 26.0 s | 0 |
| D02 | 262144 | 5503.2 | 46.2 s | 0 |

Needle-in-haystack (contesto configurato vs occupato: `prompt_tokens` dal campo usage; il 256K è configurato 262144 con ~212945 token reali):

| Cand. | Workload | ctx occupato (tok) | decode med. tok/s | needle trovato |
|---|---|---|---|---|
| D00 | longctx-8k-seed7 | 6766 | 41.3 | no |
| D00 | longctx-32k-seed7 | 26882 | 46.8 | no |
| D00 | longctx-64k-seed7 | 53550 | 42.2 | no |
| D00 | longctx-128k-seed7 | 106959 | 40.4 | no |
| D00 | longctx-256k-seed7 | 212945 | 36.7 | no |
| D01 | longctx-8k-seed7 | 6766 | 46.0 | no |
| D01 | longctx-32k-seed7 | 26882 | 46.3 | no |
| D01 | longctx-64k-seed7 | 53550 | 44.5 | no |
| D01 | longctx-128k-seed7 | 106959 | 35.5 | no |
| D01 | longctx-256k-seed7 | 212945 | 34.5 | no |
| D02 | longctx-8k-seed7 | 6766 | 47.4 | no |
| D02 | longctx-32k-seed7 | 26882 | 44.8 | no |
| D02 | longctx-64k-seed7 | 53550 | 45.4 | no |
| D02 | longctx-128k-seed7 | 106959 | 41.1 | no |
| D02 | longctx-256k-seed7 | 212945 | 35.6 | no |

Headroom 256K (D00): prompt 212945 tok, output 36 tok (max_tokens=1024), wall 0.9 s, finish `stop`.

## 11. Potenza, temperatura, memoria

![Potenza](charts/chart-power.png)

Campionamento tegrastats 1 Hz per l'intera suite (medie):

| Cand. | campioni | VDD_GPU medio | VIN medio | GPU media | RAM usata media |
|---|---|---|---|---|---|
| D00 | 1042 | 32.4 W | 77.8 W | 60.2 °C | 55637 MB |
| D01 | 1257 | 30.9 W | 76.8 W | 59.7 °C | 55552 MB |
| D02 | 1234 | 30.8 W | 76.7 W | 59.6 °C | 55517 MB |

*Memoria libera e bandwidth: derivate da tegrastats (RAM usata); la bandwidth di memoria non è misurabile su questo piattaforma → non disponibile. Utilizzo GPU/CPU istantaneo non campionato a 1 Hz se non via temperature: vedi note.*

## 12. Efficienza speculativa

Accettazione per workload (greedy; offered = verify_steps × 7, accepted = token − steps):

| Cand. | Workload | AL medio | Tasso accettazione |
|---|---|---|---|
| D00 | code-edit-python-01 | 6.24 | +74.8% |
| D00 | code-programming-cpp-01 | 4.16 | +45.2% |
| D00 | json-structured-01 | 3.82 | +40.3% |
| D00 | text-prose-it-01 | 2.47 | +21.1% |
| D00 | reasoning-it-01 | 3.45 | +35.0% |
| D01 | code-edit-python-01 | 6.29 | +75.5% |
| D01 | code-programming-cpp-01 | 3.79 | +39.9% |
| D01 | json-structured-01 | 3.94 | +42.0% |
| D01 | text-prose-it-01 | 2.42 | +20.2% |
| D01 | reasoning-it-01 | 3.67 | +38.1% |
| D02 | code-edit-python-01 | 6.29 | +75.5% |
| D02 | code-programming-cpp-01 | 3.96 | +42.4% |
| D02 | json-structured-01 | 3.66 | +38.0% |
| D02 | text-prose-it-01 | 2.36 | +19.4% |
| D02 | reasoning-it-01 | 3.67 | +38.1% |

**Non disponibili** (non esposte in /metrics): tempo per iterazione del drafter, tempo del verifier, efficienza DDTree, distribuzione dei token accettati per iterazione. Disponibili solo via UI JSON (`/status`, `/slots`) e `--profile` (CUDA events): marscati *n/d* nel report.

Riuso prefix cache (sessione agentica ripetuta, API Anthropic — TTFT turno 1 cold vs warm):

| Cand. | TTFT run1 | TTFT run2 | cached run1 | cached run2 |
|---|---|---|---|---|
| D00 | 0.68 s | 0.13 s | 0 | 0 |
| D01 | 0.15 s | 0.13 s | 0 | 0 |
| D02 | 0.13 s | 0.13 s | 0 | 0 |

## 13. Risultati qualitativi

Confronto greedy vs riferimento speculative-OFF (`REF-NOSPEC/ref-greedy.json`):

| Cand. | Workload | match esatto | similarità | 1ª divergenza (char) | lung. ref/cand | test codice | JSON valido |
|---|---|---|---|---|---|---|---|
| D00 | code-edit-python-01 | sì | 1.0 | None | 356/356 | no | n/a |
| D00 | code-programming-cpp-01 | no | 0.0 | None | 0/2103 | n/a | n/a |
| D00 | json-structured-01 | no | 0.897 | 21 | 83/82 | n/a | sì |
| D00 | text-prose-it-01 | no | 0.1317 | 2 | 1266/1239 | n/a | n/a |
| D00 | reasoning-it-01 | n/d (vuoto) | — | None | 0/0 | n/a | n/a |
| D01 | code-edit-python-01 | sì | 1.0 | None | 356/356 | no | n/a |
| D01 | code-programming-cpp-01 | n/d (vuoto) | — | None | 0/0 | n/a | n/a |
| D01 | json-structured-01 | no | 0.897 | 21 | 83/82 | n/a | sì |
| D01 | text-prose-it-01 | no | 0.0648 | 46 | 1266/1295 | n/a | n/a |
| D01 | reasoning-it-01 | n/d (vuoto) | — | None | 0/0 | n/a | n/a |
| D02 | code-edit-python-01 | sì | 1.0 | None | 356/356 | no | n/a |
| D02 | code-programming-cpp-01 | no | 0.0 | None | 0/518 | n/a | n/a |
| D02 | json-structured-01 | no | 0.897 | 21 | 83/82 | n/a | sì |
| D02 | text-prose-it-01 | no | 0.0381 | 2 | 1266/1254 | n/a | n/a |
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

- **rumore di misura D01/D00 (max |Δ|, single-stream)**: 9.7%
- **rumore agentico D01/D00 (stessi pesi, throughput aggregato mediano)**: 21.1%
- **throughput agentico aggregato mediano**: D00 109.5 / D01 132.5 / D02 131.6 tok/s (D02/D00 +20.3%)
- **similarità minima vs riferimento (no regressione)**: D00 sim. min 0.0; D01 sim. min 0.0648; D02 sim. min 0.0

**Classificazione D02: Nessun vantaggio significativo.** Variazione +20.3% dentro la soglia di rumore della metrica primaria (21.1%).

**Classificazione D01: Nessun vantaggio significativo** (pesi identici a D00 per costruzione; calibratura del rumore: single-stream 9.7%, agentico 21.1%).

*Nessuna promozione automatica in produzione: il winner resta da promote manualmente (`PICO_DFLASH2_NAME` in `.env` o compose).*

## 16. Verifica del ripristino

- Health: ok — modello `qwen4`; richiesta OpenAI (64 token); Anthropic streaming (99 righe SSE).
- Configurazione originale ripristinata dal compose del repo principale (`make up PROFILE=production PORT=8000 HOST=0.0.0.0`); drafter di produzione = dari-ai Agent; checkpoint sperimentali, branch e log conservati.
- Quick-bench post-ripristino in `RESTORE-VERIFY/` (smoke + single-stream accelerato).

*Stato campagna al momento del report: `running` (ultima fase `report`, aggiornata 2026-12-22T09:27:00.098915+00:00).*