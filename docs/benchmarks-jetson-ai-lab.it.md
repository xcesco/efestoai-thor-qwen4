# Riprodurre il benchmark Jetson AI Lab su Jetson AGX Thor

[English](benchmarks-jetson-ai-lab.md) · **Italiano**

Guida per riprodurre le misure del [report T03 in italiano](../reports/jetson-ai-lab-benchmark/REPORT.md).
Il registro di esecuzione è [T02](../reports/jetson-ai-lab/T02.md) e il
protocollo congelato è descritto in [benchmarks/protocol/README.md](../benchmarks/protocol/README.md).

Tutte le prove sotto sono state eseguite su NVIDIA Jetson AGX Thor T5000
(tegra264), JetPack R39.2.1, 128 GB di memoria unificata, modalità
`nvpmodel` 120 W. La campagna `20261227-t02-campaign` si è svolta il
2026-12-27, 00:26 → 03:51 UTC.

## 1. Configurazioni confrontate

| Configurazione | Build | Identità |
|---|---|---|
| EfestoAI | Pico Thor v0.14.0, release 1.1.0 | immagine `efestoai-thor-qwen4:1.1.0`, digest `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8`; `PICO_MAX_SLOTS=8` (più valutazione a 4 slot), `PICO_PLE_CACHE_MB=512`, decodifica speculativa DFlash2, sottospazio di abliteration rank-2 abilitato |
| NVIDIA | ricetta vLLM Qwen4-35B-A3B | immagine `xcesco/vllm-qwen4-thor:2026.12`, checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev `ec22828e5c35e505b43c195133deb49a97e1c851`; `max-num-seqs 4`, `gpu-memory-utilization 0.70`, `kv-cache fp8_e4m3`, `max-num-batched-tokens 16384`, MTP `num-speculative-tokens 3`, prefix caching attivo |

Il testo dell'issue #28 riporta `max-num-seqs 16` / `gpu-memory-utilization 0.75`;
secondo il registro di esecuzione la pagina Jetson AI Lab e il deployment host
indicano **4 / 0.70**. È stata usata la ricetta host (= pagina), quindi
l'abbinamento C4 (`pico-4slot` vs `vllm-recipe-r3` C4) corrisponde al numero
di sequenze ammesse dalla ricetta. La discrepanza è registrata in T02 §3.

Nel catalogo NVIDIA Jetson AI Lab **non è pubblicata alcuna voce Qwen4-35B-A3B**
(`NVIDIA-AI-IOT/jetson-ai-lab`, `src/data/benchmarks.json`, rev
`1291c46b741215d5e876cdc251d98f687218cb13`, 2026-12-24; 22 chiavi modello,
nessuna `qwen4-35b-a3b`; ricontrollato il 2026-12-27). La baseline è
pertanto la ricetta NVIDIA misurata localmente secondo lo stesso protocollo
congelato. I checkpoint A3B affini (`qwen3-5-35b-a3b`,
`qwen3-6-35b-a3b`) sono indicati soltanto come contesto, mai come sostituti.

## 2. Preparazione dell'host e dei servizi

Due progetti Compose condividono la scheda; soltanto uno è in esecuzione alla
volta (lock GPU esclusivo):

- Produzione `efestoai-qwen4` (Compose nel checkout principale): EfestoAI Pico,
  porta `0.0.0.0:8000`, modelli montati in sola lettura `:ro`. Sospeso
  con `docker stop` (mai `rm`) durante la fase vLLM; prima dell'arresto
  viene eseguito uno smoke test (`smoke/pico-pre.txt`: GET `/v1/models`,
  OpenAI Chat non in streaming, Anthropic Messages).
- Laboratorio `qwen4`: ricetta NVIDIA vLLM, served-model-name `qwen4`,
  `max-model-len 262144`, `mem_limit 85g`, `cpus 10.0`. Pronto circa
  3 min dopo l'avvio. `/reset_prefix_cache` restituisce **404** su questa
  build, quindi il regime cold è ottenuto con `docker restart qwen4`.

Nessun altro servizio è stato modificato (portainer, neon-*, xmoney-*, buildkit).
Nessuna variazione al profilo energetico o ai driver: `jetson_clocks` richiede
root, l'host non dispone di sudo. Il profilo registrato è `nvpmodel` 120 W
più le frequenze osservate tramite tegrastats.

## 3. Comandi del runner congelato

`D = benchmarks/results/20261227-t02-campaign`. Client
`benchmarks/runner/jetson_bench.py` (solo stdlib, Python 3.12.3), script di lancio
`scripts/run-jetson-bench.sh`. Client unico per entrambi i runtime.

```bash
# Ricetta vLLM, esecuzione canonica r3 (container qwen4 attivo, host :8000):
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime vllm \
  --suites throughput,speedbench,longctx \
  --concurrency 1,4,8 --longctx-concurrency 1 --replicates 3 \
  --output-dir "$D/vllm-recipe-r3" > "$D/vllm-recipe-r3-nohup.log" 2>&1 &

# EfestoAI Pico, 8 slot (produzione, dopo il ripristino #1):
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime pico \
  --suites throughput,speedbench,longctx \
  --concurrency 1,8 --replicates 3 \
  --output-dir "$D/pico-8slot" > "$D/pico-8slot-nohup.log" 2>&1 &

# EfestoAI Pico, 4 slot (default installer; ricrea il container
# con PICO_MAX_SLOTS=4 tramite phase-4slot-and-restore.sh):
./scripts/run-jetson-bench.sh "$D/pico-4slot" \
  --suites throughput,speedbench,longctx --concurrency 4 --replicates 3

# Stress C4 multi-sessione (protocollo adapter, tre varianti:
# vllm warm, vllm cold dopo il riavvio, pico-4slot):
PICO_API_KEY="$KEY" python3 -I "$D/adapters/longctx_c4_stress.py" \
  http://127.0.0.1:8000 <label> --sizes 32768,131072 --sessions 4 \
  --out "$D/stress/<file>.json"

# Prova di correttezza needle:
python3 -I "$D/correctness/needle_probe.py" http://127.0.0.1:8000 <label> \
  > "$D/correctness/needle-<label>.txt"

# Verifica incrociata con la CLI vLLM (nel container qwen4):
docker exec qwen4 vllm bench serve --backend openai \
  --base-url http://127.0.0.1:8000 --model qwen4 \
  --tokenizer local-inference-lab/Qwen4-35B-A3B-NVFP4 \
  --endpoint /v1/completions --header "Authorization: Bearer $K" \
  --dataset-name random --random-input-len 2048 --random-output-len 128 \
  --num-prompts 50 --max-concurrency 1 --seed 42 \
  --percentile-metrics ttft,tpot,itl,e2el

# Aggregazione della campagna (matrice esiti e riepilogo):
python3 "$D/aggregate_campaign.py" "$D"
```

La ripresa delle prove è basata su `protocol_hash`, che include
`runtime_label` e la lista delle concorrenze: i checkpoint non vengono
condivisi tra runtime; `--force` riesegue integralmente un'unità.
Il warmup (10 richieste per throughput, 2 per SPEED-Bench) è registrato
con `phase="warmup"`, escluso dalle mediane ma conservato nel JSONL grezzo.

## 4. Dataset e campionamento

| Suite | Workload | Richieste | Concorrenza | Repliche |
|---|---|---|---|---|
| `throughput` | `--dataset-name random`, target 2048 input / 128 output, `ignore_eos` | 50 | 1, 4, 8 | 3 |
| `speedbench/writing` | 80 campioni congelati, limite 256, EOS naturale | 80 | 1, 4, 8 | 3 |
| `speedbench/summarization` | 80 campioni congelati, limite 256, EOS naturale | 80 | 1, 4, 8 | 3 |
| `longctx` | 32768 / 131072 / 255000 token prompt, limite 64 | 2 probe × 3 repliche | 1 | 3 |

Temperatura 0, seed 42, timeout 300 s. I checksum dei workload sono identici
nei cinque manifest (throughput `9ddbf764…`, writing `48996d9f…`,
summarization `e1d3aa74…`). Il prompt sintetico contiene **~2262 token, non
2048**: `input_tokens_target` è il target e `usage.prompt_tokens`
è il conteggio autorevole.

Definizioni delle metriche (protocollo README): `output_tok_s` = token
dai campi `usage` / finestra delle richieste (dall'inizio della prima alla
fine dell'ultima, TTFT incluso); **TPOT** = (e2e − TTFT)/(completion_tokens − 1)
è la sola stima del decode puro; **ITL** misura l'intervallo tra chunk e
degenera a 0 su Pico (chunk SSE multi-token inviati a raffica). Non
confrontare ITL tra runtime. I token vengono sempre dai campi `usage`,
mai dal conteggio degli eventi SSE. Le mediane usano `statistics.median`.

## 5. Rigenerazione di tabelle, grafici e riepiloghi

Dalla radice del repository:

```bash
python3 -I scripts/jetson-bench-report-data.py       # genera reports/jetson-ai-lab-benchmark/data/
python3 -I scripts/jetson-bench-report-figures.py    # genera reports/jetson-ai-lab-benchmark/figures/
```

Entrambi gli script sono deterministici: a parità di campagna generano
file identici byte per byte, dunque un `git status` pulito dopo la
rigenerazione indica che nulla è cambiato. (Il timestamp di provenienza
della riconciliazione viene dal `finished_utc` della campagna, non
dall'orologio corrente.)

- `scripts/jetson-bench-report-data.py` riconcilia i risultati grezzi con la
  matrice aggregata (controlli R1–R8), ricalcola ogni delta, dispersione,
  rapporto e picco di risorse da JSONL, manifest e log di tegrastats,
  generando 12 file CSV/JSON. Esce con codice 1 in caso di fallimento; la
  prova registrata riporta **8 PASS / 0 FAIL**
  ([data/reconciliation.json](../reports/jetson-ai-lab-benchmark/data/reconciliation.json)).
- `scripts/jetson-bench-report-figures.py` genera quattro PNG usando
  soltanto quei CSV (nessun numero è trascritto manualmente). matplotlib
  3.6.3 con numpy 1.26.4 su Python 3.12.3; in assenza di matplotlib
  è sempre disponibile la vista tabellare CSV.

Grafici e relative condizioni:

| File | Contenuto |
|---|---|
| `figures/fig-throughput-speedbench.png` | output tok/s aggregati per throughput / writing / summarization a C1, C4, C8, con delta % per riga |
| `figures/fig-latency.png` | TTFT p50 (scala logaritmica), TPOT p50 ed E2E p50, un asse y per pannello |
| `figures/fig-longcontext.png` | TTFT e TPOT per dimensione del contesto e regime cold/warm |
| `figures/fig-stress-c4.png` | TTFT per sessione nello stress C4 a quattro sessioni (prefill sovrapposto vs serializzato) |

[table-throughput.csv](../reports/jetson-ai-lab-benchmark/data/table-throughput.csv),
[table-speedbench-writing.csv](../reports/jetson-ai-lab-benchmark/data/table-speedbench-writing.csv),
[table-speedbench-summarization.csv](../reports/jetson-ai-lab-benchmark/data/table-speedbench-summarization.csv),
[table-c4-default.csv](../reports/jetson-ai-lab-benchmark/data/table-c4-default.csv),
[table-longcontext.csv](../reports/jetson-ai-lab-benchmark/data/table-longcontext.csv),
[table-stress-c4.csv](../reports/jetson-ai-lab-benchmark/data/table-stress-c4.csv),
[table-resources.csv](../reports/jetson-ai-lab-benchmark/data/table-resources.csv),
[table-negative-runs.csv](../reports/jetson-ai-lab-benchmark/data/table-negative-runs.csv),
oltre a `summary-computed.json`, `published-values.json`,
`cache-and-spec-decode.json` and `reconciliation.json`.



Le tabelle CSV costituiscono la vista tabellare dei grafici.

## 6. Manifest e revisioni

Ogni directory di run contiene un `manifest.json` (schema, protocollo,
checksum dei workload, `protocol_hash`, `git_commit`, hostname, kernel,
Python, client) e un `summary.json` (`medians_by_unit`, note).
I dati grezzi sono in [benchmarks/results/20261227-t02-campaign/](../benchmarks/results/20261227-t02-campaign/)
(~27 MB, versionati), compresi gli esiti negativi `vllm-recipe` (invalido:
bug tuple del client, 978 HTTP 400, throughput gonfiato ~2x) e
`vllm-recipe-r2` (parziale: 18 errori longctx), conservati per provenienza.

Revisioni rilevanti:

| Fonte | Rev / digest |
|---|---|
| Immagine EfestoAI | `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8` (release 1.1.0) |
| Immagine NVIDIA vLLM | `xcesco/vllm-qwen4-thor:2026.12`, ImageID `sha256:0020f3d8a7169302312410a589dc5f02a2ec9df2f1d6acb8761096049a977d29`, build commit `f247de72ba79b767ef778ec3b8ae042f77f56c13` |
| Checkpoint | `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev `ec22828e5c35e505b43c195133deb49a97e1c851` |
| Catalogo Jetson AI Lab | rev `1291c46b741215d5e876cdc251d98f687218cb13` (2026-12-24), blob `e3f4a9d4a6acbb6dd67231df96c05d318bccc233` |



## 7. Procedura sicura ed evidenze del ripristino

1. Smoke test della produzione, poi `docker stop efestoai-qwen4`
   (produzione sospesa; lock GPU esclusivo).
2. `docker start qwen4`, eseguire suite vLLM, verifica `vllm bench serve`
   e stress C4 (warm, poi cold tramite `docker restart`).
3. `docker stop qwen4`; `docker start efestoai-qwen4`; eseguire
   le suite Pico (8 slot), ricreare con `PICO_MAX_SLOTS=4` per la
   valutazione a 4 slot, quindi ripristinare gli 8 slot.
4. Ripristino verificato **due volte** (post1 02:57:17Z, post2 03:39:12Z):
   health, smoke OpenAI, smoke Anthropic (end_turn + testo), controlli di
   identità (digest `e2592c0813f6…`, mount `:ro`, porta `0.0.0.0:8000`,
   RestartCount 0, `PICO_MAX_SLOTS=8`).

## 8. Limitazioni

1. Mediane prevalentemente a **cache calda**: i prompt congelati si ripetono
   tra repliche; solo probe-1 replica 0 della suite long-context è realmente
   cold (un campione). Cold e warm non vanno presentati come mediane
   affiancate senza questa precisazione.
2. vLLM **non espone `cached_tokens` per richiesta**: il riuso KV è riportato
   dalle metriche server cumulative (94,4% di baseline, inclusa la
   storia precedente alla campagna), non come hit rate per richiesta.
3. **ITL Pico degenera a 0** (chunk multi-token): usare TPOT per il decode.
4. Il limite di 256 token **tronca il reasoning** su SPEED-Bench writing
   (~254 token di reasoning per richiesta su entrambi): il confronto
   misura reasoning troncato, non una risposta completa.
5. C4 e C8 hanno **configurazioni diverse**: NVIDIA `max-num-seqs 4`
   ammette al massimo quattro sequenze (C8 accoda), mentre EfestoAI
   alloca 4 o 8 slot per sessione. Il delta è accompagnato da questa
   nota, non dichiarato a parità di configurazione. A C1 la concorrenza è uguale.
6. Il throughput aggregato **non equivale alla velocità di un singolo
   utente**, i tok/s E2E non sono puro decode; TPOT ne è una stima.
7. I profili differiscono per checkpoint, quantizzazione, decodifica
   speculativa (MTP vs DFlash2), abliteration, slot, sampling, cache e sistema:
   non si attribuiscono le differenze al solo motore.
8. Non esiste un valore NVIDIA pubblicato per questo checkpoint
   (sezione 1), quindi non è possibile verificare i valori assoluti
   tramite un benchmark pubblico corrispondente.
9. La suite long-context del protocollo congelato è solo C1; lo stress C4
   usa un protocollo adapter differente ed è etichettato come tale.
10. La sessione agente usa anch'essa `:8000` (~1 richiesta per turno,
    drift idle 0); non è stata rimossa dalle mediane.
