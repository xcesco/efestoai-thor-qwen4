# EfestoAI Pico v0.14.0 (release 1.2.1, 8 slot) vs recipe NVIDIA vLLM ufficiale per Qwen4-35B-A3B

[English](REPORT.en.md) · **Italiano**

Benchmark di nuova esecuzione per la **release 1.2.1** di
`efestoai-thor-qwen4`: il servizio EfestoAI, ricreato con **8 slot** così che
ogni caso di concorrenza del protocollo congelato (C1 / C4 / C8) sia coperto
nativamente, misurato contro la **ricetta NVIDIA vLLM ufficiale** per
Qwen4-35B-A3B dichiarata dal [Jetson AI
Lab](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/).

Il protocollo, il client, i workload e le definizioni di metrica sono quelli
congelati per il report della campagna
[t02](../jetson-ai-lab-benchmark/REPORT.md) (Epic #26, issue #29). Questo
report **riesegue solo il lato EfestoAI** e **riporta** le mediane
`vllm-recipe-r3` per il lato ricetta: stesso container, stessa immagine,
stessa revisione del checkpoint, invariati da t02. Protocollo e dataset:
[§3 del report t02](../jetson-ai-lab-benchmark/REPORT.md) e
[benchmarks/protocol](../../benchmarks/protocol/README.md).

- **Data di esecuzione**: 2026-12-27 — prima run (contesa) ~21:45 → 22:25
  UTC; **ri-esecuzione quiet 22:28 → 23:05 UTC**, le mediane qui riportate;
  il servizio live è stato ripristinato al preset di produzione a 4 slot
  dopo (23:09 UTC)
- **Host**: NVIDIA Jetson AGX Thor T5000 (tegra264), JetPack R39.2.1, 128 GB
  di RAM unificata, nvpmodel 120 W
- **Profilo A (EfestoAI)**: Pico Thor v0.14.0, immagine
  `efestoai-thor-qwen4:1.2.1`, digest
  `sha256:7d049851af99416f76800acb4da5b51db27187373f932434622ca8c9dd8a4ffb`,
  `PICO_MAX_SLOTS=8` (ricreato per questa run; il preset di produzione è 4
  slot ed è stato ripristinato dopo), `PICO_PLE_CACHE_MB=512`, decodifica
  speculativa DFlash2, i knob promossi da T06 come default di release
  (`PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_QSA_VER_SPLITS=7`,
  `PICO_GDN_OPT_MASK=240150335`, `PICO_MOE_PCTAS_DN=400`,
  `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20`), subspace abliteration
  rank-2 attivo
- **Profilo B (ricetta NVIDIA ufficiale)**: `xcesco/vllm-qwen4-thor:2026.12`,
  ImageID `sha256:0020f3d8a7169302312410a589dc5f02a2ec9df2f1d6acb8761096049a977d29`,
  checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev
  `ec22828e5c35e505b43c195133deb49a97e1c851`. Ricetta come dichiarata dalla
  pagina Jetson AI Lab più le impostazioni solo-host che la pagina non
  stampa (max-num-seqs 4, gpu-memory-utilization 0.70, kv-cache `fp8_e4m3`,
  max-num-batched-tokens 16384, MTP `num_speculative_tokens` 3, prefix
  caching)
- **Directory della run**: headline =
  [`benchmarks/results/20261227-efestoai-8slot-quiet/`](../../benchmarks/results/20261227-efestoai-8slot-quiet/)
  (finestra quiet); la prima run, contesa, è conservata in
  [`benchmarks/results/20261227-efestoai-8slot-vs-jetsonlab/`](../../benchmarks/results/20261227-efestoai-8slot-vs-jetsonlab/)
  come evidenza della bimodalità. Suite `throughput`, `speedbench` (writing
  + summarization), `longctx`; concorrenza 1, 4, 8; 3 repliche; mediane
  delle repliche non-warmup

**Risultato principale — finestra quiet, 45/45 unità misurate, 0 errori di
richiesta.** A concorrenza abbinata il servizio EfestoAI 1.2.1 batte la
ricetta vLLM ufficiale su **8 delle 9** unità sintetiche/SPEED-Bench: tutte e
sei le unità SPEED-Bench (+24.5% … +69.1%) e le due rimanenti di throughput
(C1 **+39.2%**, C8 +5.4%). L'unica regressione è l'unità sintetica C4
(−9.5%). Il contesto lungo è l'immagine speculare: la prefix caching della
ricetta vince le unità warm a output corto (−13.1% … −57.0% di tok/s warm)
mentre il prefill cold di EfestoAI è **1.64–1.75× più veloce** e la
decodifica (TPOT) **1.6–2.1× più veloce**.

| Unità (mediana `output_tok_s`) | EfestoAI 1.2.1 (8 slot, quiet) | Ricetta vLLM (`vllm-recipe-r3`) | Δ |
|---|---|---|---|
| throughput C1 | **116.646** | 83.825 | **+39.2%** ¹ |
| throughput C4 | 187.792 | 207.403 | −9.5% |
| throughput C8 | 228.165 | 216.469 | +5.4% |
| speedbench/writing C1 | 128.451 | 78.198 | +64.3% |
| speedbench/writing C4 | 242.686 | 194.971 | +24.5% |
| speedbench/writing C8 | 314.720 | 196.506 | +60.2% |
| speedbench/summarization C1 | 145.020 | 85.785 | +69.0% |
| speedbench/summarization C4 | 278.609 | 217.484 | +28.1% |
| speedbench/summarization C8 | 366.098 | 218.247 | +67.7% |

¹ La mediana C1 cade sul modo **alto** di accettazione DFlash2/DDTree; una
replica è caduta sul modo basso (spread delle repliche 28.45%). Contro il
modo basso la stessa unità leggerebbe −0.3%. Dettaglio e dispersione per
unità: §4a.

Sono state eseguite due run il 2026-12-27 sulla stessa ricreazione a 8 slot:
una prima run **contesa** (turni della sessione agent che si sovrappongono
alle unità iniziali — il throughput C1 ha letto 75.504 tok/s, il modo basso)
e una **ri-esecuzione quiet** le cui mediane sono i numeri di riferimento
qui riportati. La run contesa è conservata come evidenza della bimodalità,
non scartata.

## 1. La ricetta ufficiale: dichiarata, non pubblicata

La pagina del modello sul Jetson AI Lab dichiara la **ricetta** ma pubblica
**nessun numero di benchmark** per Qwen4-35B-A3B: il catalog
`src/data/benchmarks.json` (rev `1291c46b7412…`, blob `e3f4a9d4a6ac…`,
riverificata durante la campagna t02) ha 22 chiavi di modello e **nessuna voce
`qwen4-35b-a3b`**. Ciò che la pagina dichiara:

| Voce | Valore dichiarato |
|---|---|
| Checkpoint | `local-inference-lab/Qwen4-35B-A3B-NVFP4` (base `Qwen/Qwen4-35B-A3B`), NVFP4 |
| Serving | vLLM, server OpenAI-compatible, porta 8000, `api_key="EMPTY"` |
| `--max-model-len` | 262144 (256K) di default; fino a 1M su Thor |
| `num_speculative_tokens` | 3 (testa MTP da 2B); alternative 1 / 2 / disattiva MTP |
| `gpu-memory-utilization` | 0.70 (Thor) / 0.75 (Orin) |
| Footprint | 42.5 GiB su disco, circa 24 GiB di memoria; la tabella n-gram da 19 GiB resta su SSD |
| Modello | 35B MoE, 3B attivi (+20B PLE), testa MTP da 2B |
| Prerequisiti | Thor 128 GB o Orin 64 GB; JetPack 7.2.1 (R39.2.1); NVMe ≥ 85 GB liberi |
| Thinking | attivo di default, `reasoning_effort="high"` |

**Non stampato dalla pagina**: `max-num-seqs`, `kv-cache-dtype`,
`max-num-batched-tokens`, prefix caching, la revisione del checkpoint, il tag
dell'immagine. Il lato ricetta di questo confronto è quindi la
**misura locale** `vllm-recipe-r3` (campagna Epic #26, 2026-12-27, 00:26 →
03:51 UTC), eseguita sotto la ricetta dichiarata dalla pagina più le
impostazioni host elencate sopra, con lo stesso protocollo e client
congelati. È una misura della ricetta ufficiale **su questo host**, non un
numero pubblicato dal vendor — la stessa baseline del report t02
([§9](../jetson-ai-lab-benchmark/REPORT.md)).

Il lato EfestoAI è deliberatamente **non** equivalente alla ricetta: Pico Thor
serva la stessa famiglia di checkpoint con decodifica speculativa DFlash2 (non
MTP), il proprio layout di cache KV/PLE, e slot per sessione invece del
continuous batching di vLLM. Il confronto è quindi EfestoAI-come-distribuito
vs ricetta-ufficiale-come-dichiarata, con le note di comparabilità del §5
allegate a ogni riga.

## 2. Comandi effettivamente eseguiti

Dalla radice del repository, su `main` al tag 1.2.1:

```bash
# Ricrea il servizio live a 8 slot (il preset di .env resta a 4; l'override
# di shell vince su di esso). Downtime dell'ordine del minuto; i pesi
# ricaricano da cache safetensors calda in ~2 s.
PICO_MAX_SLOTS=8 docker compose up -d --force-recreate
# -> [pico-qwen4] Engine ready: 8 slots x 262144 ctx (kv=fp8, vision=bf16-vit,
#    ckpts=1+1, slots=23.01 GiB, l2_ram=0.00 GiB), GPU free=33.34 / 122.74 GiB

# Benchmark completo, ogni caso di concorrenza, 3 repliche (ri-esecuzione
# quiet; la prima run, contesa, usò lo stesso comando con un'altra directory
# di output):
./scripts/run-jetson-bench.sh \
  benchmarks/results/20261227-efestoai-8slot-quiet \
  --suites throughput,speedbench,longctx \
  --concurrency 1,4,8 --replicates 3

# Ripristina il preset di produzione (4 slot) dopo la run:
docker compose up -d --force-recreate
# -> Engine ready: 4 slots x 262144 ctx (..., slots=12.50 GiB, ...),
#    GPU free=43.91 / 122.74 GiB
```

I numeri del lato ricetta non sono rieseguiti qui; sono riportati da
[`vllm-recipe-r3`](../../benchmarks/results/20261227-t02-campaign/vllm-recipe-r3/)
via le CSV curate
([throughput](../jetson-ai-lab-benchmark/data/table-throughput.csv),
[writing](../jetson-ai-lab-benchmark/data/table-speedbench-writing.csv),
[summarization](../jetson-ai-lab-benchmark/data/table-speedbench-summarization.csv),
[contesto lungo](../jetson-ai-lab-benchmark/data/table-longcontext.csv)).

## 3. Protocollo, dataset e definizioni di metrica

Invariati rispetto a t02 (§3 del
[report t02](../jetson-ai-lab-benchmark/REPORT.md)) e
[benchmarks/protocol](../../benchmarks/protocol/README.md):

| Suite | Workload | Richieste | Concorrenza | Repliche |
|---|---|---|---|---|
| `throughput` | random 2048-in target / 128-out, `ignore_eos` | 50 | 1, 4, 8 | 3 |
| `speedbench/writing` | 80 campioni congelati, cap 256, EOS naturale | 80 | 1, 4, 8 | 3 |
| `speedbench/summarization` | 80 campioni congelati, cap 256, EOS naturale | 80 | 1, 4, 8 | 3 |
| `longctx` | 32768 / 131072 / 255000 token di prompt, cap 64 | 2 probe × 3 repliche | 1 | 3 |

Temperature 0, seed 42, timeout 300 s; 10 richieste di warmup per replica
throughput e 2 per replica speedbench, escluse dalle mediane. Definizioni di
metrica vincolanti: `output_tok_s` = token d'usage sulla finestra della
richiesta (TTFT inclusa); **TPOT** = (e2e − TTFT)/(completion_tokens − 1);
**ITL** degenera a zero su Pico (chunk multi-token a raffica) e non è mai
confrontato tra runtime. Le mediane usano `statistics.median` sulle repliche
non-warmup; la dispersione è riportata come spread min–max delle repliche.

## 4. Risultati

### 4a. Throughput sintetico e SPEED-Bench

| Suite | C | EfestoAI tok/s | Ricetta tok/s | Δ | Dispersione E | TTFT p50 E / N (ms) | TPOT p50 E / N (ms) | E2E p50 E / N (s) |
|---|---|---|---|---|---|---|---|---|
| throughput | 1 | **116.646** | 83.825 | **+39.2%** | 28.45% ¹ | 295.3 / 57.5 | 5.60 / 11.9 | 0.994 / 1.570 |
| throughput | 4 | 187.792 | 207.403 | −9.5% | 0.80% | 408.3 / 132.2 | 16.30 / 17.6 | 2.463 / 2.375 |
| throughput | 8 | 228.165 | 216.469 | +5.4% | 5.41% | 552.4 / 2366.5 | 24.30 / 17.5 | 3.830 / 4.645 |
| speedbench/writing | 1 | 128.451 | 78.198 | +64.3% | 1.73% | 108.7 / 58.5 | 7.40 / 12.5 | 2.025 / 3.252 |
| speedbench/writing | 4 | 242.686 | 194.971 | +24.5% | 1.64% | 163.2 / 140.0 | 15.80 / 19.7 | 4.230 / 5.168 |
| speedbench/writing | 8 | 314.720 | 196.506 | +60.2% | 0.84% | 196.2 / 5194.2 | 24.10 / 19.6 | 6.438 / 10.181 |
| speedbench/summarization | 1 | 145.020 | 85.785 | +69.0% | 2.33% | 114.6 / 60.3 | 6.20 / 11.3 | 1.535 / 2.795 |
| speedbench/summarization | 4 | 278.609 | 217.484 | +28.1% | 0.92% | 158.1 / 138.9 | 13.20 / 17.6 | 3.131 / 4.326 |
| speedbench/summarization | 8 | 366.098 | 218.247 | +67.7% | 0.83% | 216.7 / 4221.4 | 20.30 / 17.7 | 4.905 / 8.119 |

E = EfestoAI 1.2.1, 8 slot, run quiet (`20261227-efestoai-8slot-quiet`);
N = ricetta vLLM (`vllm-recipe-r3`, riportata da t02). La dispersione è lo
spread delle repliche lato EfestoAI (max−min)/mediana sulle 3 repliche
non-warmup; il lato ricetta porta i propri spread era-t02. L'E2E p50 è più
veloce lato EfestoAI su **8 delle 9** righe (eccezione: throughput C4,
2.463 s vs 2.375 s).

¹ **Disclosure di bimodalità (throughput C1).** Repliche
[83.590, 116.773, 116.646] tok/s: la mediana cade sul modo **alto** di
accettazione DFlash2/DDTree — 116.6–116.8 tok/s, coerente con l'ancora C1
pulita 117.7/117.8 tok/s misurata per la configurazione promossa (note
benchmark del README) — mentre una replica è caduta sul modo basso (83.590).
Lo stesso binario oscillò 54.29 → 117.73 tok/s (2.17×) nella finestra quiet
T06 ([release notes 1.2.1](../pico-v0.14.0/release-notes-1.2.1.md)). Contro
il modo basso questa unità leggerebbe −0.3%; il delta +39.2% in evidenza
dipende dal modo ed è riportato come tale. Tutte le altre unità hanno
spread ≤ 5.41%.

Lettura per riga:

- **throughput C1 (+39.2%)** — l'unità like-for-like: richiesta singola,
  nessuna coda, workload congelato e definizioni di metrica identici.
  EfestoAI decodifica a 5.60 ms/token vs 11.9 ms (2.1× più veloce) e chiude
  la finestra da 128 token in 0.994 s vs 1.570 s. La colonna TTFT (295.3 vs
  57.5 ms) è l'effetto prefix-cache del §5: vLLM serve i repeat warm dalla
  sua prefix cache; i prompt random da 2048 token non condividono prefisso
  oltre al system prompt, quindi il wall clock è dominato dalla decodifica
  su entrambi i lati.
- **throughput C4 (−9.5%)** — l'unica regressione, e l'unica riga di
  throughput configuration-different (§5): 8 slot EfestoAI vs 4 ammissioni
  vLLM. Il TPOT di EfestoAI resta migliore (16.30 vs 17.6 ms) ma il suo TTFT
  è 3.1× peggiore (408.3 vs 132.2 ms) e con output da 128 token la finestra
  è dominata dal TTFT. Il profilo `pico-4slot` di t02 misurò 194.017 tok/s
  (−6.5%): la ricreazione a 8 slot non cambia materialmente il quadro.
- **throughput C8 (+5.4%)** — 8 sessioni EfestoAI native vs un vLLM
  `max-num-seqs 4` che accoda: TTFT p50 552.4 vs 2366.5 ms (0.23×) a fronte
  di +5.4% di throughput aggregato. Il TPOT è peggiore (24.30 vs 17.5 ms) —
  otto contesti concorrenti ripartono le SM — ma la finestra end-to-end è
  3.830 s vs 4.645 s.
- **speedbench, tutte e sei le unità (+24.5% … +69.1%)** — workload a EOS
  naturale su 80 campioni congelati: il margine più grande e più coerente
  del report. A C1/C4 i rapporti TTFT (1.14–1.90×) mostrano di nuovo
  l'effetto prefix-cache mentre il TPOT è 0.55–0.80× (EfestoAI decodifica
  più veloce); a C8 l'effetto coda inverte il rapporto TTFT (0.04–0.05×).
  EfestoAI chiude **ogni** unità SPEED-Bench più veloce end-to-end (writing
  2.025/4.230/6.438 s vs 3.252/5.168/10.181 s; summarization
  1.535/3.131/4.905 s vs 2.795/4.326/8.119 s).

### 4b. Contesto lungo — prefill cold vs warm-dominant

| Size | Regime | n | EfestoAI TTFT p50 (s) | Ricetta TTFT p50 (s) | EfestoAI TPOT p50 (ms) | Ricetta TPOT p50 (ms) | EfestoAI tok/s | Ricetta tok/s | EfestoAI E2E p50 (s) | Ricetta E2E p50 (s) |
|---|---|---|---|---|---|---|---|---|---|---|
| 32768 | cold | 1 | **2.7941** | 4.8940 | 5.1 | 10.6 | 12.111 | 9.732 | 2.971 | 5.445 |
| 32768 | warm-dominant | 3 | 0.5184 | 0.0853 | 5.0 | 10.6 | 51.876 | 79.915 | 0.693 | 0.662 |
| 131072 | cold | 1 | **11.3317** | 19.6587 | 5.1 | 10.7 | 3.127 | 2.621 | 11.511 | 20.215 |
| 131072 | warm-dominant | 3 | 0.3702 | 0.1748 | 5.1 | 10.2 | 65.318 | 75.152 | 0.549 | 0.703 |
| 255000 | cold | 1 | **28.5127** | 46.7028 | 7.4 | 11.9 | 1.251 | 1.141 | 28.772 | 47.333 |
| 255000 | warm-dominant | 3 | 1.1023 | 0.2555 | 7.4 | 11.9 | 26.378 | 61.307 | 1.360 | 1.040 |

Regimi: *cold* = replica 0 di probe-1, un singolo campione (miss della cache
KV/PLE); *warm-dominant* = la mediana delle 3 repliche di probe-1 — la
stessa costruzione del lato ricetta (la riga `warm-dominant-matrix` delle
CSV t02). Per tok/s e TTFT la mediana cade su un valore warm. Le mediane
probe-2 (tutte warm) — 51.923 / 65.265 / 26.452 tok/s — concordano con le
mediane warm-dominant entro 0.1–0.3%.

- **Il prefill cold favorisce EfestoAI 1.64–1.75×** (2.794 vs 4.894 s;
  11.332 vs 19.659 s; 28.513 vs 46.703 s) e riproduce i cold TTFT
  `pico-8slot` di t02 (2.806 / 11.315 / 28.441 s) entro 0.3%. Anche il
  tok/s cold è avanti (+24.4% / +19.3% / +9.6%).
- **Il TTFT warm favorisce la ricetta** (0.085–0.256 s vs 0.370–1.102 s):
  prefix caching di vLLM vs la cache PLE da 512 MB — differenza di
  policy/capacità della cache, non di velocità di prefill (le righe cold
  sopra).
- **Il TPOT warm favorisce EfestoAI 1.6–2.1× a ogni dimensione** (5.0–7.4
  vs 10.2–11.9 ms).
- **Il tok/s warm favorisce la ricetta** (−35.1% / −13.1% / −57.0%): con
  output cap-64 la finestra della richiesta è dominata dal TTFT, quindi il
  vantaggio TTFT della prefix cache domina la metrica. L'end-to-end è
  misto: patta a 32K (0.693 vs 0.662 s), EfestoAI −21.9% a 128K (0.549 vs
  0.703 s), +30.8% a 255K (1.360 vs 1.040 s).

## 5. Comparabilità e avvertenze

- **C1 è like-for-like**: concorrenza abbinata, workload congelato identico,
  definizioni di metrica identiche.
- **C4 è configuration-different**: vLLM ammette fino a 4 sequenze dentro un
  solo scheduler di continuous batching (`max-num-seqs 4`); EfestoAI alloca 4
  slot per sessione. Il delta è riportato, non rivendicato come
  like-for-like.
- **C8 è configuration-different con code**: 8 sessioni concorrenti EfestoAI
  vs 8 richieste ammesse da un vLLM con `max-num-seqs 4`, che accoda (TTFT p50
  alto). Il throughput aggregato a C8 non è la velocità di un utente singolo.
- **Contesa**: il servizio live serve anche la sessione agent che guida questo
  benchmark (~1 richiesta per turno, idle drift 0); il warmup del runner
  assorbe gli effetti di primo-hit e le mediane mediano 3 repliche, ma
  l'avvertenza è ereditata dalle limitazioni t02 e dal precedente della
  finestra quiet A/B 1.2.1.
- **Bimodalità DFlash2/DDTree**: l'unità throughput può oscillare sullo
  stesso binario (precedente T06, ~2.17×); le mediane da sole non sono
  interpretabili, da cui la colonna dello spread.
- **Contesto lungo warm-dominant**: cold = un singolo campione (probe-1
  rep0); la matrice riportata è la mediana warm-dominant di 3 repliche, con
  la riga cold mono-campione divulgata a parte.

**Note di comparabilità del contesto lungo.** (i) La mediana warm-dominant
include la replica cold; per tok/s e TTFT la mediana di 3 cade su un valore
warm (probe-2 lo conferma), quindi la riga è leggibile come "warm" — ma
n=3 con un membro cold è più sottile della riga warm n=5 della ricetta, che
le CSV t02 riportano comunque (83.739 / 74.476 / 61.969 tok/s). (ii) La
prefix caching della ricetta è una feature di deployment (il system prompt
è condiviso tra le repliche dello stesso campione congelato); la cache PLE
di EfestoAI (512 MB) è una differenza di capacità/policy, e le righe cold
mostrano che il prefill sottostante è più veloce lato EfestoAI. (iii)
`output_tok_s` conta i token di completion su una finestra che include il
TTFT; a temperature 0 i due motori possono comunque produrre lunghezze di
completion diverse a parità di prompt, quindi i rapporti tok/s del contesto
lungo sono indicativi e non esatti — le colonne E2E e TTFT/TPOT sono quelle
robuste.

## 6. Risorse host

Un solo log `tegrastats` a 1 Hz a copertura della run quiet: 2206 righe,
22:28 → 23:05 UTC (23:28 → 00:05 CET locale; i timestamp di tegrastats sono
locali).

| Scope | Picco RAM (MB) | SWAP (MB) | tj max (°C) | CPU max (°C) | VDD_GPU max (mW) | VIN max (mW) |
|---|---|---|---|---|---|---|
| 8-slot run quiet — `tegrastats.log` (1 Hz) | 84509 / 125686 | 690 / 32768 | 68.406 | 64.031 | 55339 | 159934 |

- **Termica**: tj al picco 68.4 °C, sotto il soffitto di 70.1 °C osservato
  nella campagna t02; CPU 64.0 °C. Nessun thermal throttling durante la run.
- **Potenza**: VDD_GPU al picco 55339 mW vs 55362 mW della fase pico t02
  (−0.04%) — la stessa involucre di ~55 W GPU sotto nvpmodel 120 W. Picco
  VIN 159934 mW vs 167628 mW in t02.
- **RAM**: 84509 su 125686 MB (67%), SWAP intatta (690/32768 MB). Il picco
  è sopra il picco della fase pico t02 (58821 MB) sullo stesso tool; il
  delta non è isolato qui — questa finestra porta anche la sessione agent e
  i container co-residenti, e i workspace dei knob promossi (split DFlash2,
  DDTREE) sono parte del footprint 1.2.1. Entrambe le cifre sono letture di
  finestra system-wide, non isolazioni per processo.
- **Headroom lato motore** (il numero autorevole sulla capienza degli
  slot): la riga `cudaMemGetInfo` del motore stesso a 8 slot — arena slot
  23.01 GiB, `GPU free=33.34 / 122.74 GiB` dopo pesi, arena slot, workspace
  DFlash2 e warmup cuBLASLt (`nvidia-smi` restituisce N/A su questo host
  Tegra).

## 7. Limitazioni

Ereditate da t02 (§12) e specifiche di questa nuova esecuzione:

1. **Il lato ricetta è riportato, non rieseguito.** `vllm-recipe-r3` è stata
   eseguita nella campagna t02 su questo host con la stessa immagine e lo
   stesso checkpoint; il suo container è ora fermo. I delta confrontano
   quindi una misura EfestoAI 1.2.1 fresca contro una misura vLLM era-t02.
2. **Il lato EfestoAI è girato sul servizio live ricreato a 8 slot.** Il
   preset di produzione è 4 slot (ripristinato dopo la run); i risultati C4
   qui **non** sono quindi i numeri C4 del preset di produzione (il profilo
   `pico-4slot` di t02 resta il riferimento per quello).
3. **La contesa della sessione agent** (§5) non è rimossa dalle mediane.
4. **L'headroom di memoria a 8 slot** è riportato dalla riga
   `cudaMemGetInfo` del motore stesso (`nvidia-smi` restituisce N/A su questo
   host Tegra); i picchi `tegrastats` (§6) sono letture di finestra
   system-wide.
5. **Nessun numero NVIDIA pubblicato per Qwen4-35B-A3B** esiste, quindi la
   misura locale della ricetta è la baseline; nessun delta contro modelli
   fratelli.
6. **Confronto di deployment, non solo di performance del motore**:
   quantizzazione del checkpoint, decodifica speculativa (DFlash2 vs MTP),
   layout della cache, slot e ammissione differiscono tutti.

## 8. Procedura sicura ed evidenza del ripristino

- Il container live `efestoai-qwen4` è stato ricreato sul posto
  (`--force-recreate`) con `PICO_MAX_SLOTS=8`; il file `.env` **non** è stato
  modificato (l'override di shell vince su di esso), quindi il preset di
  produzione resta documentato a 4 slot.
- Evidenza engine-ready catturata da `docker logs`: 8 slot × 262144 ctx,
  arena slot 23.01 GiB, `GPU free=33.34 / 122.74 GiB` dopo tutte le allocazioni
  (pesi, arena slot, workspace DFlash2, warmup cuBLASLt).
- Dopo la run: force-recreate senza override (ritorno a 4 slot) e smoke
  check — `Engine ready: 4 slots x 262144 ctx (…, slots=12.50 GiB,
  l2_ram=0.00 GiB), GPU free=43.91 / 122.74 GiB` alle 23:09:15 UTC,
  container healthy, e una chat completion servita in 0.13 s di wall (prompt
  da 31 token; `fin=length` sul cap da 16 token, artefatto da modello
  reasoner). La riga pulita a 4 slot `GPU free=43.91` supersede anche la
  lettura 4-slot contaminata di prima (14.29 GiB, presa mentre il candidato
  A/B era ancora su).

## 9. Riferimenti diretti

| Sorgente | Rev / digest | Data |
|---|---|---|
| Immagine `efestoai-thor-qwen4:1.2.1` | `sha256:7d049851af99416f76800acb4da5b51db27187373f932434622ca8c9dd8a4ffb` | 2026-12-27 |
| Immagine `xcesco/vllm-qwen4-thor:2026.12` | ImageID `sha256:0020f3d8a716…`, build `f247de72ba79…` | — |
| Checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` | `ec22828e5c35e505b43c195133deb49a97e1c851` | — |
| `NVIDIA-AI-IOT/jetson-ai-lab` `src/data/benchmarks.json` | repo `1291c46b7412…`, blob `e3f4a9d4a6ac…` | 2026-12-24 |
| Pagina Jetson AI Lab Qwen4-35B-A3B (ricetta) | https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/ | — |
| Misura lato ricetta `vllm-recipe-r3` | [campagna t02](../../benchmarks/results/20261227-t02-campaign/vllm-recipe-r3/) | 2026-12-27 |
| Run lato EfestoAI | headline [`20261227-efestoai-8slot-quiet`](../../benchmarks/results/20261227-efestoai-8slot-quiet/); contesa [`20261227-efestoai-8slot-vs-jetsonlab`](../../benchmarks/results/20261227-efestoai-8slot-vs-jetsonlab/) | 2026-12-27 |
| Protocollo + client | [t01](../jetson-ai-lab/T01.md), [protocol/README.md](../../benchmarks/protocol/README.md) | 2026-12-26/27 |

## 10. Riproduzione

```bash
# Lato EfestoAI (questo report):
PICO_MAX_SLOTS=8 docker compose up -d --force-recreate
./scripts/run-jetson-bench.sh benchmarks/results/20261227-efestoai-8slot-quiet \
  --suites throughput,speedbench,longctx --concurrency 1,4,8 --replicates 3
# mediane:
python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d['medians_by_unit'], indent=1))" \
  benchmarks/results/20261227-efestoai-8slot-quiet/summary.json
```

Il runner riprende da `checkpoints.json` quando si ripete lo stesso comando e
la stessa directory di output (i passi di warmup sono conservati nei raw
results ed esclusi da `medians_by_unit`). Il lato ricetta è riproducibile dai
generatori della campagna t02
([data](../../scripts/jetson-bench-report-data.py),
[figure](../../scripts/jetson-bench-report-figures.py)).