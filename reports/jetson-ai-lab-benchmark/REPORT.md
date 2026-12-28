# Benchmark Jetson AI Lab — EfestoAI Pico v0.14.0 (release 1.1.0) vs recipe NVIDIA vLLM per Qwen4-35B-A3B

[English](REPORT.en.md) · **Italiano**

Report di dettaglio della campagna `20261227-t02-campaign` (issue #29, epic
#26). Esecuzione: [T02](../jetson-ai-lab/T02.md); protocollo congelato e
client: [T01](../jetson-ai-lab/T01.md) e
[benchmarks/protocol/README.md](../../benchmarks/protocol/README.md).
[Guida per riprodurre i benchmark](../../docs/benchmarks-jetson-ai-lab.it.md).
Sezione sintetica nel [README in italiano](../../README.it.md).

**Ogni numero di questo report è ricalcolabile**: i generatori
[scripts/jetson-bench-report-data.py](../../scripts/jetson-bench-report-data.py)
(riconciliazione + export CSV/JSON) e
[scripts/jetson-bench-report-figures.py](../../scripts/jetson-bench-report-figures.py)
(figure) leggono i raw di T02 e scrivono
[data/](data/) e [figures/](figures/). Nessun numero è battuto a mano.

- **Data esecuzione**: 2026-12-27, 00:26 → 03:51 UTC
- **Host**: NVIDIA Jetson AGX Thor T5000 (tegra264), JetPack R39.2.1, 128 GB
  RAM unificata (tegrastats 125686 MB), SWAP 32768 MB, nvpmodel 120 W
- **Profilo A (EfestoAI)**: Pico Thor v0.14.0, immagine `efestoai-thor-qwen4:1.1.0`,
  digest `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8`,
  `PICO_MAX_SLOTS=8` (+ valutazione 4 slot), `PICO_PLE_CACHE_MB=512`,
  DFlash2 spec decode, rank-2 abliteration subspace on
- **Profilo B (NVIDIA)**: `xcesco/vllm-qwen4-thor:2026.12`, checkpoint
  `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev
  `ec22828e5c35e505b43c195133deb49a97e1c851`, recipe ufficiale
  (max-num-seqs 4, gpu-memory-utilization 0.70, kv-cache `fp8_e4m3`,
  max-num-batched-tokens 16384, MTP num-speculative-tokens 3, prefix caching)
- **Run canonical**: `vllm-recipe-r3` (45 unità, 0 errori), `pico-8slot`
  (36 unità, 0 errori), `pico-4slot` (27 unità, 0 errori). Esiti negativi
  conservati: `vllm-recipe` (invalido), `vllm-recipe-r2` (parziale) —
  [data/table-negative-runs.csv](data/table-negative-runs.csv)

## 1. Setup e discrepanza di recipe

Il testo dell'issue #28 indica max-num-seqs **16** / gpu-memory-utilization
**0.75**; la pagina Jetson AI Lab e il deployment host indicano **4 / 0.70**.
È stata usata la recipe **host (= pagina)**: la coppia C4
(`pico-4slot` vs `vllm-recipe-r3` C4) è quindi recipe-exact sul numero di
sequenze ammesse. La discrepanza resta registrata in
[T02 §3](../jetson-ai-lab/T02.md) ed è esportata in
[data/published-values.json](data/published-values.json).

Discrepanza di perimetro: il profilo EfestoAI a 8 slot contro vLLM a 4
sequenze non è like-for-like sul meccanismo di ammissione (slot per sessione
vs continuous batching). Ogni riga delle tabelle porta la colonna
`comparability`: `like-for-like` a C1, `configuration-different` a C4 e C8,
con nota. Il delta è riportato, non rivendicato come pareggiato.

## 2. Comandi eseguiti (reali)

Dal branch `epic26/t02-execution`, worktree `/home/odino/git/wt-epic26/t02`;
ripresi da [T02 §14](../jetson-ai-lab/T02.md). `D =
benchmarks/results/20261227-t02-campaign`.

```bash
# vLLM canonical (r3) — container qwen4 in esecuzione, host :8000:
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime vllm \
  --suites throughput,speedbench,longctx \
  --concurrency 1,4,8 --longctx-concurrency 1 --replicates 3 \
  --output-dir "$D/vllm-recipe-r3" > "$D/vllm-recipe-r3-nohup.log" 2>&1 &

# Pico 8 slot (produzione, dopo restore #1):
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime pico \
  --suites throughput,speedbench,longctx \
  --concurrency 1,8 --replicates 3 \
  --output-dir "$D/pico-8slot" > "$D/pico-8slot-nohup.log" 2>&1 &

# Pico 4 slot (phase-4slot-and-restore.sh, recreate con PICO_MAX_SLOTS=4):
./scripts/run-jetson-bench.sh "$D/pico-4slot" \
  --suites throughput,speedbench,longctx --concurrency 4 --replicates 3

# Stress multi-sessione C4 (adapter, 3 varianti):
PICO_API_KEY="$KEY" python3 -I "$D/adapters/longctx_c4_stress.py" \
  http://127.0.0.1:8000 <label> --sizes 32768,131072 --sessions 4 \
  --out "$D/stress/<file>.json"

# Cross-check vllm bench serve (dentro il container qwen4):
docker exec qwen4 vllm bench serve --backend openai \
  --base-url http://127.0.0.1:8000 --model qwen4 \
  --tokenizer local-inference-lab/Qwen4-35B-A3B-NVFP4 \
  --endpoint /v1/completions --header "Authorization: Bearer $K" \
  --dataset-name random --random-input-len 2048 --random-output-len 128 \
  --num-prompts 50 --max-concurrency 1 --seed 42 \
  --percentile-metrics ttft,tpot,itl,e2el

# Aggregato campagna (matrice esiti):
python3 "$D/aggregate_campaign.py" "$D"
```

Rigenerazione di questo report (dalla radice del repo):

```bash
python3 -I scripts/jetson-bench-report-data.py       # 8 check PASS, 12 file in data/
python3 -I scripts/jetson-bench-report-figures.py    # 4 PNG in figures/
```

Il generatore dati esce con status 1 se un check fallisce; gli ultimi run
registrano **8 PASS / 0 FAIL** in
[data/reconciliation.json](data/reconciliation.json).

## 3. Dataset e campionamento

| Suite | Workload | Request | Concurrence | Repliche | Note |
|---|---|---|---|---|---|
| `throughput` | random 2048-in target / 128-out, `ignore_eos` | 50 | 1, 4, 8 | 3 | warmup 10 req per replica, escluso dalle mediane |
| `speedbench/writing` | 80 sample congelati, cap 256, EOS naturale | 80 | 1, 4, 8 | 3 | reasoning troncato ~254 tok/req su entrambi i runtime |
| `speedbench/summarization` | 80 sample congelati, cap 256, EOS naturale | 80 | 1, 4, 8 | 3 | EOS naturale dominante |
| `longctx` | 32768 / 131072 / 255000 prompt token, cap 64 | 2 probe × 3 repliche | 1 | 3 | cold = probe-1 rep0 (1 campione) |

Temperature 0, seed 42, timeout 300 s. Checksum workload identici nei 5
manifest (throughput `9ddbf764…`, writing `48996d9f…`, summarization
`e1d3aa74…`; check R6). Il prompt throughput tokenizza a **~2262 token**,
non 2048: il conteggio autorevole è `usage.prompt_tokens`.

Definizioni di metrica (vincolanti, da
[benchmarks/protocol/README.md](../../benchmarks/protocol/README.md)):
`output_tok_s` = token `usage` / finestra (primo request → ultima fine, TTFT
incluso); **TPOT** = (e2e − TTFT)/(completion_tokens − 1) è la stima di
decode puro; **ITL** è inter-chunk e su Pico degenere a 0 (chunk multi-token
a raffica) → mai usare ITL come decode tra runtime. Mediane su repliche con
`statistics.median`; dispersione come min/max e spread % per replica.

## 4. Riconciliazione (check R1–R8)

| Check | Esito | Dettaglio |
|---|---|---|
| R1 mediane raw → outcomes-matrix | PASS | 252 celle su 63 righe; 18 gruppi warmup saltati (il client li esclude da `medians_by_unit`) |
| R2 identità token (somma usage, tok/window) | PASS | 162 unit summary contro i propri request record |
| R3 identità errori e numero unità | PASS | 45 / 36 / 27 unità non-warmup |
| R4 warmup nel raw, escluso dalle mediane | PASS | nessuna chiave/valore/replica warmup in `medians_by_unit` |
| R5 nessuna unità troncata/fallita in un delta | PASS | tutte le unità canonical complete |
| R6 checksum workload e protocollo uguali | PASS | 5 manifest |
| R7 build misurata = digest release 1.1.0 | PASS | digest + restore 8 slot + healthy |
| R8 picchi risorse ricalcolati dai log tegrastats | PASS | vedi §8 (due scope) |

Il check R2 è quello che ha richiesto più cura: il client scrive **una
passata di warmup per replica**, quindi la chiave di grouping deve includere
`replicate`; senza, 30 request di warmup collassano in un bucket e la somma
usage non torna (3840 vs 1280). Corretto nel generatore, non nei dati.

## 5. Throughput sintetico e SPEED-Bench

Sorgenti: [table-throughput.csv](data/table-throughput.csv),
[table-speedbench-writing.csv](data/table-speedbench-writing.csv),
[table-speedbench-summarization.csv](data/table-speedbench-summarization.csv).
Delta = (EfestoAI / NVIDIA − 1) × 100. `E/N` = ratio EfestoAI/NVIDIA < 1
significa EfestoAI più veloce.

| Suite | C | EfestoAI tok/s | NVIDIA tok/s | Delta | Dispersione E (rep min–max, %) | TTFT p50 E/N (ms, ratio) | TPOT p50 E/N (ms, ratio) |
|---|---|---|---|---|---|---|---|
| throughput | 1 | **112.427** | 83.825 | **+34.1%** | 88.267–112.498 (21.55%) | 296.6 / 57.5 (5.158) | 6.3 / 11.9 (0.529) |
| throughput | 4 | 194.017 | **207.403** | **−6.5%** | 98.737–195.927 (50.09%) | 443.3 / 132.2 (3.353) | 15.0 / 17.6 (0.852) |
| throughput | 8 | **240.455** | 216.469 | **+11.1%** | 238.676–240.628 (0.81%) | 598.6 / 2366.5 (0.253) | 24.8 / 17.5 (1.417) |
| writing | 1 | **128.508** | 78.198 | **+64.3%** | 124.226–128.768 (3.53%) | 109.8 / 58.5 (1.877) | 7.3 / 12.5 (0.584) |
| writing | 4 | **234.748** | 194.971 | **+20.4%** | 226.475–239.342 (5.48%) | 166.6 / 140.0 (1.190) | 16.1 / 19.7 (0.817) |
| writing | 8 | **304.255** | 196.506 | **+54.8%** | 300.725–308.125 (2.43%) | 204.6 / 5194.2 (0.039) | 25.2 / 19.6 (1.286) |
| summarization | 1 | **145.864** | 85.785 | **+70.0%** | 140.980–145.986 (3.43%) | 115.1 / 60.3 (1.909) | 6.2 / 11.3 (0.549) |
| summarization | 4 | **268.572** | 217.484 | **+23.5%** | 256.856–271.475 (5.44%) | 159.0 / 138.9 (1.145) | 13.9 / 17.6 (0.790) |
| summarization | 8 | **354.692** | 218.247 | **+62.5%** | 348.604–355.184 (1.86%) | 220.7 / 4221.4 (0.052) | 21.1 / 17.7 (1.192) |

Lettura:

- A C1 EfestoAI vince su tutte e tre le suite; il vantaggio è decode-bound
  (TPOT 6.2–7.3 ms vs 11.3–12.5 ms) e il TTFT NVIDIA resta inferiore
  (prefill più rapido).
- A C4 recipe-exact il throughput sintetico è l'**unico caso in cui NVIDIA
  vince** (−6.5%): 4 slot Pico contro 4 sequenze ammesse, ma i meccanismi
  differiscono. Su speedbench EfestoAI vince comunque (+20.4 / +23.5%).
- A C8 EfestoAI vince sul throughput aggregato (+11.1 / +54.8 / +62.5%) ma
  **perde sul decode per-token** (TPOT ratio 1.417 / 1.286 / 1.192): NVIDIA
  mette in coda (TTFT p50 2.37–5.19 s) e paga in latenza, EfestoAI ammette 8
  sessioni e paga in TPOT. Il throughput aggregato C8 non è prestazione
  single-user.
- **Differenza di convenzione vs T02**: T02 §8.1/§8.7 scrive "vLLM +6.9%" a
  C4 (reciproco 207.403/194.017 − 1); la convenzione di questa issue
  (EfestoAI/NVIDIA − 1) dà **−6.5%**. Entrambe giuste sotto la propria
  convenzione; qui vale la convenzione della issue.
- **Over-claim T02 §8.7 corretto**: "Decode: Pico vince ovunque" è falso a
  C8 (TPOT ratio 1.417 / 1.286 / 1.192 > 1). Vale a C1 e C4.

### 5.1 Grafico

![Aggregate output throughput — EfestoAI Pico vs NVIDIA vLLM recipe](figures/fig-throughput-speedbench.png)

Pannelli = suite; righe = concurrency; barre = mediana su 3 repliche;
etichette di valore a fine barra (rilievo per i due hue sotto 3:1 su bianco);
`delta %` per riga. Condizioni complete nel blocco in fondo al PNG.

## 6. Latenza

![Latenza breakdown — TTFT, TPOT, E2E](figures/fig-latency.png)

Tre pannelli, un asse y ciascuno (mai doppio asse): TTFT su scala logaritmica
(copre due ordini di grandezza). E2E ridisegnato in ms per coerenza di unità.
`latency_direction` nelle CSV: "lower is better; ratio = EfestoAI / NVIDIA".

## 7. Long context e stress C4

Sorgenti: [table-longcontext.csv](data/table-longcontext.csv),
[table-stress-c4.csv](data/table-stress-c4.csv),
[table-c4-default.csv](data/table-c4-default.csv).

![Long context 32K/128K/255K](figures/fig-longcontext.png)

| Size | Regime | n | EfestoAI TTFT p50 (s) | NVIDIA TTFT p50 (s) | EfestoAI TPOT p50 (ms) | NVIDIA TPOT p50 (ms) |
|---|---|---|---|---|---|---|
| 32K | cold | 1 | **2.806** | 4.894 | **5.00** | 10.60 |
| 32K | warm | 5 | 0.521 | **0.082** | **4.90** | 10.60 |
| 128K | cold | 1 | **11.315** | 19.659 | **5.10** | 10.70 |
| 128K | warm | 5 | 0.372 | **0.164** | **5.10** | 10.70 |
| 255K | cold | 1 | **28.441** | 46.703 | **7.40** | 11.90 |
| 255K | warm | 5 | 1.101 | **0.253** | **7.30** | 12.90 |

Lettura:

- **Prefill cold**: EfestoAI 1.64–1.74x più veloce (4.894/2.806 = 1.744;
  19.659/11.315 = 1.737; 46.703/28.441 = 1.642).
- **TTFT warm**: NVIDIA 2–6x più veloce (0.082–0.253 s vs 0.372–1.101 s):
  block cache ~100% hit vs PLE Pico 84–98% con lookup più lento.
- **Decode (TPOT)**: EfestoAI ~1.4–2.1x più veloce su tutte le size e ogni
  regime.
- Anomalia: a 128K warm il TTFT EfestoAI (0.372 s) è **inferiore** a quello
  32K warm (0.521 s) perché il hit-rate PLE a 128K è 98% contro 84% a 32K —
  più prompt, meno prefill. Non è un errore.
- `pico-4slot` ≈ `pico-8slot` nel throughput a cache calda a C1 (51.880 vs 51.849 a 32K;
  65.036 vs 65.378 a 128K; 26.342 vs 26.426 a 255K tok/s): lo scarto resta sotto l’1% per le tre dimensioni. Il grafico usa il profilo 8 slot.
- vLLM non espone `cached_tokens` per-request → le righe warm di NVIDIA sono
  **inferite** dal collasso del TTFT, non osservate (`observed_cache`
  sempre `cold`).

### 7.1 Stress multi-sessione C4 (protocollo adapter, configuration-different)

![Stress C4 — prefill sovrapposto vs serializzato](figures/fig-stress-c4.png)

| Run | Regime | 32K wall / TTFT p50 / hit | 128K wall / TTFT p50 / hit | TTFT per sessione (128K) |
|---|---|---|---|---|
| vllm-recipe-r3 | warm | 0.95 s / 0.188 s / 100% | 1.29 s / 0.373 s / 100% | 0.370 / 0.371 / 0.375 / 0.373 |
| vllm-recipe-r3 | cold (post-restart) | 6.01 s / 5.296 s / 75% | 24.96 s / 19.964 s / 60.7% | 19.964 / 19.964 / 19.968 / 19.962 |
| pico-4slot | 32K warm da campaign, 128K evicted | 2.60 s / 1.833 s / 83.8% | 47.91 s / 36.710 s / **0%** | 12.580 / 24.634 / 36.710 / 47.694 |

Lettura: a 128K il TTFT EfestoAI cresce di ~12 s per sessione (incrementi
12.054 / 12.077 / 10.984 s) = **prefill serializzato tra gli slot**, nessun
chunked-prefill overlap; lo 0% di hit è causato dall'eviction dei blocchi
128K dalla PLE (512 MB) operata dal workload 255K della campaign. NVIDIA
resta piatto (prefill sovrapposto). `/reset_prefix_cache` → 404 su questa
build vLLM: il regime cold è ottenuto con `docker restart qwen4`. Pico non
espone `admission_rejections` (vuoto nella CSV, non zero).

### 7.2 Profilo 4 slot (default installer) vs recipe NVIDIA

Sorgente: [table-c4-default.csv](data/table-c4-default.csv). Righe complete
con dispersioni, TTFT p99, finish reasons, token totali. Sintesi: throughput
−6.5%, writing +20.4%, summarization +23.5%; TPOT EfestoAI inferiore su
tutte (0.852 / 0.817 / 0.790); TTFT NVIDIA inferiore su tutte (3.353 / 1.190 /
1.145). `latency_better = nvidia` su tutte e tre.

## 8. Risorse host (tegrastats)

Sorgente: [table-resources.csv](data/table-resources.csv). **Due scope**,
perché i picchi RAM/VIN di T02 §9 non sono riproducibili dal log primario
dichiarato:

| Scope | RAM picco (MB) | SWAP | tj max (°C) | CPU max (°C) | VDD_GPU max (mW) | VIN max (mW) |
|---|---|---|---|---|---|---|
| fase vLLM — log primario `tegrastats-vllm-phase2.log` (1 Hz) | 63525 / 125686 | 694 / 32768 | 70.093 | 65.843 | 56147 | 156094 |
| fase vLLM — scope T02 §9 (primario + log secondario 5 s) | 63690 / 125686 | 694 / 32768 | 70.093 | 65.843 | 56147 | 159342 |
| fase Pico — `tegrastats-pico-phase.log` (1 Hz) | 58821 / 125686 | 694 / 32768 | 67.531 | 63.000 | 55362 | 167628 |

- Il picco RAM vLLM (03:53:36 CET = 02:53:36 UTC) cade dentro la finestra
  dichiarata (00:54:32 → 02:56:10 UTC); il picco VIN dello scope T02
  (03:56:31 CET = 02:56:31 UTC) cade **21 s dopo** la fine dichiarata,
  durante il restore di Pico. Le altre quattro cifre vLLM coincidono tra i
  due scope.
- I picchi Pico coincidono esattamente con T02 §9.
- Profilo: nvpmodel 120 W; `jetson_clocks` non eseguibile (root-only, no
  sudo) → frequenze osservate via tegrastats. Nessun throttle termico
  evidente (tj ≤ 70.1 °C).

## 9. Valori pubblicati NVIDIA (N/A dichiarato)

Sorgente: `NVIDIA-AI-IOT/jetson-ai-lab`, `src/data/benchmarks.json`,
rev `1291c46b741215d5e876cdc251d98f687218cb13` (2026-12-24), blob
`e3f4a9d4a6acbb6dd67231df96c05d318bccc233`, file toccato l'ultima volta da
`d6b39145653a` (2026-11-10). Ri-verificato live il 2026-12-27: 22 chiavi
modello, **nessuna `qwen4-35b-a3b`** → **N/A**.

Conseguenza: la baseline è la recipe NVIDIA ufficiale misurata **localmente**
nella stessa campagna sotto lo stesso protocollo congelato. Qwen4 non è
sostituito da altri modelli. Le sorelle A3B (`qwen3-5-35b-a3b`,
`qwen3-6-35b-a3b`) sono elencate in
[data/published-values.json](data/published-values.json) **solo come
contesto**, senza delta calcolato.

## 10. Cache e spec decode

Sorgente: [cache-and-spec-decode.json](data/cache-and-spec-decode.json).

- vLLM server, baseline cumulativa: prefix-cache 1994672/2113930 = **94.4%**
  (include storia pre-campagna → non promettere un hit-rate per-request su
  vLLM); spec decode drafts 6713 / draft tokens 20139.
- `vllm bench serve` acceptance: C1 32.31% (accepted length 1.97;
  per-position 52.51 / 28.36 / 16.06%), C8 34.34% (2.03; 55.67 / 30.15 /
  17.19%). Cross-check unilaterale (CLI vLLM; nessun equivalente su Pico).
- Pico `cached_tokens` per-request: needle 83.8% / 97.7% / 96.8% a
  32K/128K/255K; campaign longctx 84% @32K e 98% @128K; stress 83.8% @32K e
  **0%** @128K (eviction).
- Lo snapshot vLLM finale è post-restart (contatori resettati) → non
  cumulativo di campagna; i delta puliti sono negli stress JSON.

## 11. Anomalie registrate

1. **Scope tegrastats**: i picchi RAM/VIN vLLM di T02 §9 vengono dal log
   secondario a 5 s, non dal primario 1 Hz dichiarato; il picco VIN dello
   scope T02 cade 21 s fuori finestra. Entrambi gli scope esportati (§8).
2. **Convenzione delta**: T02 "+6.9%" (reciproco) vs questa issue "−6.5%"
   (§5). Registrata, non riscritta in T02.
3. **Over-claim T02 §8.7** "Pico vince ovunque" sul decode: falso a C8 (§5).
4. **Asimmetria cold della replica 0**: `vllm-recipe-r3` ha eseguito
   `--concurrency 1,4,8` in un unico processo, quindi a C4 i 50 prompt sono
   già in cache (rep0 C4 = 207.403 = mediana, spread 4.42%); `pico-4slot` ha
   eseguito `--concurrency 4` in processo separato dopo recreate del
   container (rep0 C4 = 98.737 vs 194.017/195.927, spread **50.09%**, TTFT
   rep0 0.978 s vs 0.443 s). La mediana EfestoAI a C4 è rep1, cioè un valore
   warm: la mediana salva il confronto ma l'asimmetria va dichiarata. Lo
   stesso vale a C1 (`pico-8slot` rep0 88.267 vs 112.498/112.427; spread
   21.55%) e su `vllm-recipe-r3` C1 (rep0 64.013, TTFT 7.9x il mediano).
   `pico-8slot` C8 ha spread 0.81% (warm da C1).
5. **`pico-4slot@255000` senza campione cold**: il probe-1 rep0 mostra
   `observed_cache='warm'` con `cached_tokens=22528` (8.8% di 256025) e TTFT
   26.196 s, contro il cold reale di `pico-8slot` 28.441 s. Entrambi i run
   eseguono longctx nello stesso ordine (32768 → 131072 → 255000, confermato
   dai `runner.log`): i blocchi 32K sopravvivono nella probe 255K solo nel
   profilo 4 slot. Meccanismo non dimostrato (eviction PLE / allocazione
   per-slot) → registrato, non spiegato.
6. **Lunghezza completion vLLM non deterministica a 255K**: 54/56/64/64/56/64
   token tra repliche nonostante temperature 0 e seed 42, mentre Pico è
   costante a 36; a 32K e 128K vLLM è costante a 53. Divergenza reasoning
   tra runtime (Pico `delta.reasoning_content`, vLLM `delta.reasoning`).
7. **vLLM `observed_cache` sempre "cold"** (nessun `cached_tokens`
   per-request) → split cold/warm di vLLM inferito dal TTFT.
8. **Esiti negativi conservati**: `vllm-recipe` invalido (bug tuple client,
   978 errori HTTP 400, throughput gonfiato ~2x) e `vllm-recipe-r2` parziale
   (18 errori longctx). Restano visibili in `outcomes-matrix.csv` con
   provenance onesta; la matrice esiti usa solo i tre run canonical.

## 12. Limitazioni

Erede da T02 §12 (15 voci, integrali in
[T02 §12](../jetson-ai-lab/T02.md)): longctx C1-only nel protocollo
congelato; mediane warm-dominant (cold = singola replica); metriche vLLM
finali post-restart; niente `jetson_clocks`; cap 256 troncato su writing;
C8 > max-num-seqs 4 → code; interferenza sessione agente (~1 req/turno su
:8000, drift idle 0, non rimossa dalle mediane); vLLM senza `cached_tokens`
per-request; prompt throughput ~2262 token; timestamp tegrastats locali CET;
workload longctx fuori dai checksum; ITL Pico degenere; cross-check bench
serve unilaterale; regimi needle diversi; profilo 4 slot valutato a C4 +
longctx C1.

Proprie di questo report:

1. **Nessuna misura live su :8000 in T03** (interferenza con la sessione
   agente): i dati sono quelli congelati di T02; al massimo ispezioni docker
   read-only.
2. **Nessun valore pubblicato NVIDIA per Qwen4-35B-A3B** → baseline locale
   (§9); nessun delta contro le sorelle A3B.
3. **C4 e C8 configuration-different**: il delta è riportato con la nota, non
   rivendicato come like-for-like (§1).
4. **Il confronto attribuisce al motore solo una parte**: checkpoint,
   quantizzazione NVFP4, MTP vs DFlash2, rank-2 abliteration, numero di
   slot, sampling, cache e sistema sono differenti tra i due profili; le
   differenze non sono attribuite al solo engine.
5. **Nessuna claim di qualità derivata dai soli tok/s**: la bontà della
   risposta (needle, forma dell'output) è osservata solo dove misurata
   (T02 §8.6) e non generalize.

## 13. Procedura sicura e evidenza di restore

- Produzione `efestoai-qwen4` in pausa con `docker stop` (non `rm`) durante
  la fase vLLM; lock GPU esclusivo; smoke pre-stop `smoke/pico-pre.txt`.
- Restore verificato **2 volte** (post1 02:57:17Z, post2 03:39:12Z): health,
  smoke OpenAI, smoke Anthropic (end_turn + testo), identità digest
  `e2592c0813f6…`, mounts `:ro`, porta `0.0.0.0:8000`, RestartCount 0,
  `PICO_MAX_SLOTS=8`. Check R7 del generatore.
- Resume keyed da `protocol_hash` (include `runtime_label` + concurrency →
  checkpoint non condivisi tra runtime); `--force` per rerun integrali;
  warmup presente nel raw, escluso dalle mediane.
- Albero finale pulito; esiti negativi conservati con
  `NEGATIVE-OUTCOME.txt`.

## 14. Posizione di EfestoAI (raccomandazione)

**Dove EfestoAI vince** (mediane su 3 repliche, medesimo protocollo):

- TPOT inferiore a C1 e C4; a C1: 6.2–7.3 ms vs 11.3–12.5 ms (throughput /
  speedbench). Nei long context: 4.9–7.4 ms vs 10.2–12.9 ms, ossia ~1.4–2.1x.
  Per i valori assoluti a C4, più elevati, vedi §5.
- Prefill cold su long context: 1.64–1.74x (2.806 vs 4.894 s a 32K).
- Throughput end-to-end a C1 (+34.1%) e C8 (+11.1%) e SPEED-Bench a C1/C4/C8
  (+20.4% … +70.0%).
- Ammissione a 8 sessioni reali dove vLLM (max-num-seqs 4) mette in coda:
  TTFT p50 0.20–0.60 s vs 2.37–5.19 s a C8.

**Dove EfestoAI perde**:

- Throughput sintetico recipe-exact a C4 (−6.5%): 4 slot vs 4 sequenze
  ammesse, meccanismo diverso.
- TTFT warm su long context e speedbench C1 (0.37–1.10 s vs 0.08–0.25 s;
  110–115 ms vs 58–60 ms): la block cache vLLM hit ~100% con lookup rapido
  batte la PLE Pico 84–98%.
- Stress multi-sessione C4 a 128K con prefill sovrapposto di NVIDIA: TTFT
  EfestoAI cresce ~12 s/sessione (prefill serializzato, hit 0%).
- Decode per-token a C8 (TPOT ratio 1.19–1.42): paga l'ammissione di 8
  sessioni.

**Rilevanza per workload agentici**: un agente emette molte richieste brevi e
con prompt riutilizzato (system prompt + storia): il regime è decode-bound a
concorrenza bassa-media, cioè esattamente dove EfestoAI vince (TPOT e
throughput C1). La storia riutilizzata è però servita dalla PLE con hit
84–98%, non ~100% come dalla block cache vLLM: su prompt lunghi e
riutilizzati il TTFT warm di NVIDIA resta inferiore. Per batch offline
concorrenti oltre 4 sessioni il vantaggio di ammissione di EfestoAI è netto;
per una singola sessione con prompt molto lungo e cache calda NVIDIA
prefilla più in fretta.

**Nessuna claim di qualità generalize**: i tok/s non misurano la bontà della
risposta; l'unica evidenza di correttezza del contenuto è il needle probe
(T02 §8.6, needle `ZULU-7-7902699B`, 3/3 su entrambi i runtime, regimi
diversi annotati).

## 15. Riferimenti diretti

| Sorgente | Rev / digest | Data |
|---|---|---|
| `NVIDIA-AI-IOT/jetson-ai-lab` `src/data/benchmarks.json` | repo `1291c46b7412…`, blob `e3f4a9d4a6ac…` | 2026-12-24 (file: `d6b39145653a`, 2026-11-10) |
| Checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` | `ec22828e5c35e505b43c195133deb49a97e1c851` | — |
| Immagine `xcesco/vllm-qwen4-thor:2026.12` | ImageID `sha256:0020f3d8a716…`, build `f247de72ba79…` | — |
| Immagine `efestoai-thor-qwen4:1.1.0` | `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8` | — |
| Tutorial NVIDIA `genai-benchmarking` / `benchmarks.ts` | congelati in T01 §3 | — |
| Esecuzione campagna | [T02](../jetson-ai-lab/T02.md) (branch `epic26/t02-execution`) | 2026-12-27 |
| Protocollo + client | [T01](../jetson-ai-lab/T01.md), [protocol/README.md](../../benchmarks/protocol/README.md) | 2026-12-26/27 |

## 16. Rigenerazione

```bash
python3 -I scripts/jetson-bench-report-data.py       # data/: 12 CSV/JSON, 8 PASS
python3 -I scripts/jetson-bench-report-figures.py    # figures/: 4 PNG
```

Entrambi i generatori sono stdlib + matplotlib 3.6.3 (numpy 1.26.4, Python
3.12.3) e leggono esclusivamente
`benchmarks/results/20261227-t02-campaign/`. Le palette dei grafici sono gli
slot categorici 1–3 dell'istanza di riferimento dataviz, validate su
superficie bianca (worst adjacent CVD Delta E 26.6; all-pairs 12.6 sul set a
tre serie); arancio 2.88:1 e acqua 2.54:1 su bianco → etichette dirette su
ogni segno e CSV come table view.
