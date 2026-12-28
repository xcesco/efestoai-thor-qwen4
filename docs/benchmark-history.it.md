# Prestazioni delle versioni precedenti

[English](benchmark-history.en.md) · **Italiano** · [Torna al README](../README.it.md)

Ogni campagna usa una configurazione e un protocollo specifici. Confronta i risultati all’interno della stessa prova.

## 1.2.0 — configurazione nativa a 20 SM (Epic #30)

Il test T06 ha confrontato la configurazione per i 20 SM del T5000 con
quella di riferimento calibrata per i 14 SM di DRIVE Thor. Nel test sintetico
C1 la mediana è salita da **106,2 a 117,7 tok/s (+10,9%)** rispetto alla
baseline preriscaldata dello stesso test. Le due repliche senza interferenze
hanno raggiunto 117,7 e 117,8 tok/s. La prima, con un agente in esecuzione,
si è fermata a 58,4 tok/s. Il valore di 112,4 tok/s nel grafico seguente appartiene
alla campagna precedente.

Il tempo per token di output (TPOT) è diminuito del 6,5% nel test sintetico
C1 e dell’11,0–12,3% a 255K, mentre a 131.072 token è aumentato del 5,9%.
A C4 e C8 le code dovute ai diversi slot disponibili (2 contro 8) impediscono
di isolare l’effetto delle ottimizzazioni.

La release usa `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_GDN_OPT_MASK`,
`PICO_MOE_PCTAS_DN`, `PICO_MOE_WARPS_DN` e `PICO_MOE_M9_TC_CTAS`. Il motore
non verifica il numero di SM. Su Thor con un numero diverso di SM occorre
ripetere le misure.

[Report T06 (sintesi inglese)](../experiments/20sm/docs/report-t06.en.md) ·
[Report T06 (italiano, completo)](../experiments/20sm/docs/report-t06.md) ·
[Banco kernel 20 SM](../experiments/20sm/README.md)

[Note della release 1.2.0](../reports/pico-v0.14.0/release-notes-1.2.0.md)

## 1.1.0 — confronto con NVIDIA vLLM

Il 27 dicembre 2026 abbiamo confrontato EfestoAI **1.1.0** (8 slot a C1/C8, 4 a C4) con la
ricetta NVIDIA vLLM eseguita sullo stesso Thor T5000. Con una richiesta
alla volta (C1), il throughput di output è aumentato del **34,1%** nel test
sintetico, del **64,3%** nella scrittura e del **70,0%** nella sintesi.
Le percentuali usano le mediane dei CSV prima dell’arrotondamento nel grafico.

![Throughput end-to-end C1: sintetico 112,4 vs 83,8 tok/s; scrittura 128,5 vs 78,2; sintesi 145,9 vs 85,8.](assets/benchmark-c1.it.png)

A C8, EfestoAI ha raggiunto **354,7 tok/s aggregati** nella sintesi rispetto
a 218,2 tok/s (+62,5%), ma la configurazione NVIDIA ammetteva al massimo
quattro sequenze, accodando le altre: la concorrenza effettiva lato server è
diversa. A C4 NVIDIA ha prevalso nel throughput sintetico (207,4 vs
194,0 tok/s, −6,5% per EfestoAI), mentre EfestoAI ha prevalso nella scrittura
e nella sintesi. Con un prompt target di 255K, il TTFT a cache fredda è stato
28,4 vs 46,7 s (un solo campione cold), ma NVIDIA ha TTFT inferiore a cache
calda e prefill sovrapposto più efficace nello stress a quattro sessioni su
contesti lunghi. Il decode per token di Pico è più lento a C8.

*Metodo:* 2026-12-27, JetPack R39.2.1, 120 W, stesso dispositivo, workload
congelato, tre repliche (mediane prevalentemente a cache calda). Input sintetico target 2048 token
(~2262 misurati); 128 token in output. Limite SPEED-Bench 256 token
(tronca il reasoning nella scrittura). I tok/s di output includono il TTFT
e non misurano il puro decode. Si confrontano due deployment con checkpoint,
decodifica speculativa e impostazioni differenti, non i soli motori.
Al momento della campagna non erano pubblicati risultati Qwen4 nel catalogo NVIDIA.

[Report completo, C1/C4/C8 e contesti lunghi](../reports/jetson-ai-lab-benchmark/REPORT.md) ·
[Riprodurre i benchmark](benchmarks-jetson-ai-lab.it.md) ·
[Risultati CSV/JSON](../reports/jetson-ai-lab-benchmark/data/)

## 1.1.0 — validazione A/B

Il 26 dicembre 2026 il confronto a 8 slot tra la 1.0.1 e la candidata 1.1.0 ha usato gli stessi checkpoint, DFlash2-Agent, contesto da 262.144 token, seed 7, temperatura 0 e tre repliche, una di riscaldamento. Il throughput aggregato è passato da 52,3 a 66,1 tok/s (+26,3%). Su 18 carichi, 14 sono risultati più veloci e 16 hanno rispettato la soglia del 5%. Nessuna regressione funzionale critica.

[Note della release 1.1.0](../reports/pico-v0.14.0/release-notes-1.1.0.md) · [Report T04](../reports/pico-v0.14.0/T04.md) · [Dati A/B](../benchmarks/results/20261226-t04-ab/)

## 1.0.1 — validazione dell’immagine

L’esperimento #14 ha verificato il linking statico e il pruning di cuBLAS per SM110/SM110a con 8 slot, contesto da 262.144 token e Vision. L’obiettivo era ridurre le dimensioni dell’immagine mantenendo funzionalità, qualità e prestazioni.

[Report sul pruning](../reports/cuda-library-pruning/REPORT.md) · [Dati originali](../benchmarks/results/cuda-pruning-20261223/)

## Configurazione di riferimento 7UB-RIF (21 dicembre 2026)

La prova su Thor T5000 con CUDA 13.5.1 usava 8 slot, contesto da 65.536 token, dense e KV in FP8, LoRA, DFlash2-Agent, Vision e tre repliche. La tabella mostra il throughput aggregato su più sessioni. La campagna ha registrato 18 carichi misurati, uno saltato e nessun errore.

| Sessioni concorrenti | Throughput aggregato (tok/s) |
|---|---:|
| 1 | 104,13 |
| 2 | 159,00 |
| 3 | 200,58 |
| 4 | 217,25 |
| 5 | 260,43 |
| 6 | 279,05 |
| 7 | 299,46 |
| 8 | 324,46 |

[Configurazione e risultati](config-riferimento-7ub-20261221.md) · [Dati originali](../benchmarks/results/7ub-ref-20261221/)
