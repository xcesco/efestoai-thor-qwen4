# Finestra dedicata 2026-12-21 — matrice 7D A/B, campagna 7F, build 7E (+ incidente vLLM)

**Date**: finestra 2026-12-20T23:27:41Z → 23:42:20Z (~15 min); incidente evolutosi fino al 2026-12-21T04:27Z.
**Autorizzazione**: utente («Sì, apri ora») — stop di `qwen4` per la durata della finestra, riavvio a fine finestra. Decisioni successive dell'utente: stop manuale di `pico-qwen4` alle 04:27Z attribuito a sé («Sì, era io — lascialo fermo») e rinvio di 7D-prof e validazione 7E («Non ora»).
**Evidenze**: `benchmarks/results/7d-ab-20261221/`, `benchmarks/results/phase7f-20261221/`, `benchmarks/results/window-7def-launch.log` (commit `da44819`); fix script `6022a2e`. Driver `/tmp/run-window-7def.sh` (usa-e-getta, non incluso in un commit).
**Report collegati**: `docs/report-phase7bc.md` §4.7 (analisi causa radice), `docs/risk-register.md` (R-04, R-13, R-15, R-16).

## 1. Timeline (UTC)

| Ora | Evento |
|---|---|
| 23:27:41 | Inizio della finestra; MemAvailable 31 GiB (`qwen4` + baseline pico entrambi attivi) |
| 23:27:43 | `qwen4` fermato (autorizzazione utente) |
| 23:27:43–23:33:56 | **7D** matrice A/B (6 casi; il primo caso attende ~4 min che l'idle vLLM maturi ≥240 s, i seguenti immediati); exit=0 |
| 23:33:56 | **7D-prof** abortito subito, exit=3 — guard di liveness che intercetta il nome del proprio script (bug, corretto in `6022a2e`); profiling rinviato dall'utente |
| 23:33:56–23:38:47 | **7F** campagna (8 slot @64K): bench 23:34:21→23:38:34, suite api/agentiche verdi; exit=0 |
| 23:38:47–23:41:49 | **7E** build `runtime-cuda135` (nvcc reale, ~3 min); exit=0 |
| 23:41:49–23:42:20 | riavvio `qwen4` → **crash-loop** (§5); il driver registra nei log `running` + pico health OK, `=== WINDOW DONE ===` 23:42:20Z |
| 23:42:20 → 04:27 | 696 restart automatici di `qwen4` (~4,75 h) — servizio vLLM esterno in crash-loop (§5) |
| 04:27:04.93 | **Stop manuale di `pico-qwen4` da parte dell'utente** (exit 0, OOMKilled=false, RestartCount=0 → `docker stop`, non un crash; attribuzione confermata) |
| 04:27:05.24 | `qwen4` riparte e resta stabile (serve ~74 tok/s alle 06:25Z) |

Nessun reboot dell'host (uptime host: 2026-12-19T23:20:28). Stato attuale verificato (2026-12-21T06:47Z): `qwen4` running da 04:27:05Z con RestartCount=696; `pico-qwen4` exited (exit=0) — **lasciato fermo per decisione dell'utente**; MemAvailable 62 GiB.

## 2. 7D — matrice A/B del crash prefill fp8 (R-15): ipotesi SUPPORTATA

Config: S-fp8 (dense=fp8), `/api/bench` prefill 24K (ripro del crash r1/r2/r3) ×2 per caso; container ricreato per caso; knob solo via override compose per-caso (`.env` mai modificato). Evidenze: `benchmarks/results/7d-ab-20261221/<case>/{engine.log, verdict.txt, override.yml, case.env, api_bench_prefill_*}` + `summary.csv` (rigenerato con logica corretta — §6).

| Caso | Knob | Verdetto | Prefill tok/s (run1; run2) | Note |
|---|---|---|---|---|
| base | — | **CRASH** | — | IMA `moe_nvfp4.cu:7708` subito dopo `Server-side prefill bench started: points=1` (engine.log:16) |
| thresh100k | `PICO_MOE_HYBRID_THRESH=100000` | **PASS** ×2 | 7535.7; 8400.8 | tutti gli esperti sul path tcgen05 small |
| mode0 | `PICO_MOE_PREFILL_MODE=0` | **PASS** ×2 | 7813.6; 8852.5 | path baseline single-stream |
| subprof | `PICO_SUBPROF=1` | **CRASH** | — | stessa IMA; prima di morire registra nei log `ov=1` (§2.1) |
| streams1 | `PICO_MOE_STREAMS=1` | **PASS** ×2 | 8358.8; 9518.2 | |
| streams4 | `PICO_MOE_STREAMS=4` | CHECK* | — | *seconda firma di guasto: `cuBLAS error dense.cu:5677 … code=13` (§2.3) |

### 2.1 Evidenza diretta dell'overflow: `ov=1`

Il caso subprof registra nei log la chiamata MoE mode-5 con **flag di overflow attivo** prima dell'IMA:

```
[subprof MoE m=5 th=48 ex=7 ov=1 (tc05_v2_mp4 sm=124 lg=59 st=4) x40] total=132.26ms | prep=42.11 (cs=0.73 qx=0.90 shgu=38.37 shsi=0.50 shdn=0.00 shgs=0.00 h2d=1.62) | gath=5.38 gu+dn=67.45 (cpu_launch=33.70) comb=17.33
```

`ov=1` = overflow dello scratch nel path ibrido mode-5, come ipotizzato in §4.7 punto 5 (pool 960 MiB, nessun bounds-check, collasso estremo del routing sul prompt filler sintetico). I tre casi sopravvissuti sono esattamente quelli che evitano o riducono la porzione variante che tracima: `thresh100k` (soglia 100000 → nessun esperto sopra c=48 → nessun buffer `st_*`), `mode0` (path baseline single-stream), `streams1` (ripartizione stream ridotta).

### 2.2 Primi numeri prefill fp8 omogenei

I PASS coi workaround danno al progetto i **primi numeri di prefill fp8** (prima bloccati dal crash): 7535–9518 tok/s contro S-bf16 r3 8162 tok/s @24K → **nessun costo prefill apparente per i workaround** (entro il rumore). Il limite «nessun numero prefill S-fp8 omogeneo disponibile» (§6 concl. 3 di report-phase7bc) è quindi sollevato per le configurazioni con knob; la config di default continua a crashare.

### 2.3 streams4: seconda firma di guasto (non risolta)

Con `PICO_MOE_STREAMS=4` (non-default per chunk grandi: auto = 2 stream per T≥3072, moe_nvfp4.cu:6853) il motore muore nello stesso prefill con firma **diversa**:

```
[pico-qwen4] cuBLAS error src/kernels/dense.cu:5677 (cublasLtMatmul( m.ctx.handle, desc, &alpha, W_codes, p.A, X_codes, p.B, &beta, Y_bf16, p.C, Y_bf16, p.C, &p.algo, ws_ptr, LtManager::kNvfp4SlotWs, stream)): code=13
```

(`code=13` = `CUBLAS_STATUS_EXECUTION_FAILED`, path denso NVFP4 via cublasLt — non MoE). Run 2: `ConnectionResetError` (motore già morto). Ipotesi (non verificata): sintomo a valle della stessa corruzione (errore sticky che emerge nella chiamata cublasLt successiva) plutôt che bug indipendente; da dirimere con 7D-prof/7E. **Nota di detection**: il verdict.txt di questo caso registra `crash_in_engine_log: no` → CHECK, perché il pattern dell'epoca non includeva `cuBLAS error` (nessuna riga «illegal memory access»); lo script corretto (`6022a2e`) lo classificherebbe CRASH. Le evidenze in campo non sono state ritoccate (policy: nessuna cancellazione/alterazione retroattiva).

### 2.4 Determinismo

I casi CRASH si riproducono al primo tentativo (coerente con r1/r2/r3: 3 occorrenze indipendenti precedenti); i PASS sono 2/2. Nessuna dipendenza da nonce/router-seed (già esclusa in r2/r3).

## 3. 7F — campagna multi-agente 8 slot

Config: `PICO_MAX_SLOTS=8`, `PICO_MAX_CONTEXT=65536`, dense=bf16, kv=fp8 (clone di `.env` via `--env-file`, `.env` mai modificato). Evidenze: `benchmarks/results/phase7f-20261221/`.

### 3.1 Boot e memoria

- `Engine ready: 8 slots x 65536 ctx`, `max_slots=8` (`snapshots/engine-log-boot.txt`); pesi 23.71 GiB VRAM (caricamento 2.26 s), slot 7.43 GiB.
- MemAvailable al gate: 118 GiB (`qwen4` fermato).

### 3.2 Scaling di concorrenza (text-prose-it-01, `bench_runner --full`)

Ogni livello L = L richieste concorrenti (una riga per richiesta in `metrics.csv`, phase=concurrency); l'aggregato è quello calcolato dal runner (nota `agg=` in `metrics.csv`, di riferimento — la somma delle `decode_tps` sovrastima leggermente perché ignora che le richieste condividono la wall-time del batch).

| Livello | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| Aggregato tok/s | 48.9 | 93.1 | 131.0 | 146.0 | 162.8 | 174.9 | 199.3 | 215.0 |
| Decode mediano per richiesta tok/s | 48.9 | 49.6 | 44.8 | 38.7 | 34.0 | 30.4 | 29.9 | 27.8 |

**4.40× a 8 slot = 55% di efficienza parallela**; crescita quasi lineare fino a L3 (2.68×), rendimenti decrescenti oltre; il decode per richiesta si dimezza da L1 a L8 (48.9→27.8).

### 3.3 Misure sequenziali: nessuna regressione da config 8 slot

Mediane (n=3, phase=measure) contro r3 S-bf16 1 slot (primo dataset pulito):

| Workload | 7F (8 slot) | r3 S-bf16 (1 slot) |
|---|---|---|
| code-edit-python-01 | **134.0** [133.3, 134.0, 134.1] | 135.8 |
| code-programming-cpp-01 | 83.6 [76.3, 83.6, 95.3] | — |
| json-structured-01 | 95.1 [88.9, 95.1, 99.0] | — |
| longctx-32k-seed7 | 50.5 [20.3\*, 50.5, 50.6] | 51.1 |
| longctx-8k-seed7 | 39.8 [39.7, 39.8, 39.9] | 40.3 |
| text-prose-it-01 | 51.7 [51.0, 51.7, 58.9] | — |

\* rep0 longctx-32k = 20.3 tok/s: outlier (cold), la mediana è robusta. TTFT: 0.072–0.085 s (workload corti), 0.60–0.62 s (longctx 8K/32K). **Conclusione**: i valori sequenziali riproducono r3 entro il rumore → la config 8 slot @64K non introduce regressione sequenziale misurabile; il gap `code_4x=None` (max_slots=1) è colmato.

### 3.4 Suite e summary

`summary.json`: n_measured=18, n_skips=1 (tool-calling multi-turno → coperto dalla suite agentic), n_failures=0, mediana decode aggregato 67.6 tok/s. Suite sotto config a 8 slot: api exit=0 (7/7, incluse anthropic_messages, tool_calling, structured_output, session_isolation, prefix_cache_ttft), agentiche exit=0. Nota: il messaggio finale di `calib-7f.sh` puntava a `bench/results.csv` (inesistente; bug cosmetico, corretto) — i dati di concorrenza sono in `bench/metrics.csv` (phase=concurrency).

## 4. 7E — build immagine CUDA 13.5.1 (validazione rinviata)

- **Comando**: `docker build --target runtime --build-arg CUDA_VERSION=13.5.1 -t pico-qwen4-jetson-thor:runtime-cuda135 .` — il tag `:runtime` (13.2.0) **non è stato sovrascritto**.
- **Base verificato per digest**: `FROM nvcr.io/nvidia/cuda:13.5.1-devel-ubuntu24.04@sha256:eb219cfc50a7073426a21de46fdd8756394ca71ed115b6a33963536ceb199971` (coincide col digest già pullato, linux/arm64).
- **Compilazione nvcc reale** (non da cache): 11 unità di traduzione (weights.cu, kernels/{dense,hc4,ple,gdn,qsa,moe_nvfp4,dflash2,vision}.cu, kv_l2_cache.cu, engine.cu) con `-O3 -std=c++20 -gencode arch=compute_110a,code=sm_110a --use_fast_math -lineinfo`.
- **Durata: ~3 minuti** (23:38:47→23:41:49Z, export 41 s incluse) — la stima precedente «ore, tutti i core» (R-11/ROADMAP) era **sbagliata**: poche TU e molti core su T5000.
- **Librerie verificati diversi dall'immagine 13.2.0** (size in byte, ispezione in-container): libcublasLt.so.13 619,653,896 B (vs 577,280,512), libcublas.so.13 59,361,560 B (vs 61,914,312), libcudart.so.13 802,096 B (vs 773,384); binario `/opt/pico/bin/pico-qwen4` 29,855,752 B. Immagine: `37c70c5dfaa9`, 1.4 GB.
- Caveat Tegra (`NVIDIA_REQUIRE_CUDA` col runtime nvidia) non incidente per la build: il builder gira con runc; lo stage runtime è ubuntu:24.04 nudo → il servizio non è toccato.
- **Validazione in attesa (rinviata dall'utente — «Non ora»)**: `--test-kernels` 79/79 + `--test-parity` bit-exact, versione cuBLAS in-container (atteso `cublasLtGetVersion()` ≥ 130400), **selezione mode 9 al boot** e fusione HC4 riattivata; suite funzionali (api/agentiche). Se la validazione passa: A/B S-fp8 in mode 9 (il crash dovrebbe sparire se origine dallo scratch mode-5; il gap prefill collaterale §4.7 dovrebbe ridursi).

## 5. Incidente: crash-loop `qwen4` (696 restart, 23:42Z→04:27Z)

**Causa (errore operativo della finestra)**: il driver ha riavviato `qwen4` alle 23:41:49Z mentre la baseline `pico-qwen4` era attiva (ripristinata a fine 7F, ~38 GiB di memoria unificata occupati). vLLM richiede **85.92 GiB** all'avvio (`gpu_memory_utilization=0.7` × 122.74 GiB); liberi solo ~84.3 GiB → errore di startup «Free memory … on startup is less than desired GPU memory utilization (0.7, 85.92 GiB)» → policy `unless-stopped` → **696 restart automatici** da 23:42Z a 04:27Z (~4,75 h, ~24.7 s/tentativo; `RestartCount=696` verificato con `docker inspect`; 3480 righe di errore e 1392 occorrenze di «most recent call last» = 696×2 in `docker logs qwen4`). Dal punto di vista di Docker il container risultava `running` (i restart avvengono dentro il container).

**Risoluzione**: alle **04:27:04.93Z l'utente ha fermato manualmente `pico-qwen4`** (exit 0, OOMKilled=false, RestartCount=0 → `docker stop`, non un crash); `qwen4` è ripartito alle 04:27:05.24Z (1 s dopo) ed è **stabile da allora** (~74 tok/s serviti alle 06:25Z). **Attribuzione confermata dall'utente** («Sì, era io»). Nessun reboot host; nessun altro servizio toccato.

**Lezioni (vincolanti → R-16)**:
1. Mai riavviare/avviare `qwen4` con la baseline pico attiva.
2. Prima di `docker start qwen4`: verificare VRAM GPU libera ≥ ~86 GiB (MemAvailable + footprint pico).
3. Ordine corretto di coesistenza: vLLM per primo (prende 85.92 GiB), poi pico (~25 GiB entrano nei ~37 GiB residui) — stato r2/r3.
4. Se una finestra deve finire con pico attivo, lasciare `qwen4` fermo e avvisare l'utente (non affidarsi alla policy `unless-stopped`).

**Stato attuale (decisione utente)**: baseline `pico-qwen4` **lasciata ferma** («Sì, era io — lascialo fermo») — non riavviare; `qwen4` in esecuzione (servizio utente, non toccato).

## 6. Fix degli script e integrità delle evidenze

Durante la finestra `calib-7d.sh` ha avuto tre bug (tutti corretti in `6022a2e`, evidenze in campo non modificate):
1. **Verdetto calcolato prima del grep crash**: i casi CRASH (base/subprof) erano finiti in summary.csv come CHECK a fine finestra → ordine corretto; summary.csv **rigenerato con logica corretta dai verdict.txt** (evidenze di riferimento).
2. **Detection che mancava `cuBLAS error … code=13`** (streams4): pattern esteso a `illegal memory access|CUDA error|device-side assert|unspecified launch failure|cuBLAS error`.
3. **Estrazione `prefillTps`**: schema JSON fragile → estrazione da `"prefillTps":` nelle righe `[result]` dei log bench (2 valori per caso, uniti con `;`).

Inoltre `calib-7d-prof.sh`: guard di liveness che intercetta il nome del proprio script (`pgrep -f "phase7bc.sh|calib-7"` matcha il nome del proprio script → exit 3 sempre) → pattern esplicito `calib-7d\.sh|calib-7f\.sh` (stesso commit). `calib-7f.sh`: messaggio finale `results.csv` → `metrics.csv`.

summary.csv rigenerato (`7d-ab-20261221/summary.csv`):

```
case,verdict,bench_rc,prefill_tps,subprof_lines
base,CRASH,rc1,"",0
thresh100k,PASS,rc0,"7535.7;8400.8",0
mode0,PASS,rc0,"7813.6;8852.5",0
subprof,CRASH,rc1,"",1
streams1,PASS,rc0,"8358.8;9518.2",0
streams4,CHECK,rc1,"",0
```

(streams4 = CHECK perché il verdict.txt è stato scritto in campo dallo script vecchio; con la detection corretta sarebbe CRASH — §2.3.)

## 7. Rinvii e prossimi passi

1. **7D-prof** (profiling one-shot): rinviato dall'utente; richiede finestra senza contesa ~20–40 min con vLLM fermo/idle. Utile per dirimere streams4 (§2.3) e quantificare la concentrazione di routing mode-5.
2. **Validazione 7E**: kernel/parity bit-exact + cuBLAS in-container + mode 9 al boot; potrebbe girare senza una finestra priva di contesa se la memoria lo consente, ma la baseline pico è volutamente ferma: la validazione richiede un avvio container (immagine `runtime-cuda135`, run diretto o `make up`).
3. **7G** consolidamento: candidato «production-uncensored» fp8+LoRA, test di regressione, dashboard HTML.
4. **7H** bloccato (R-14: config KD03/R20 assenti sulla macchina).
5. Decisione utente sulla baseline `pico-qwen4`: resta ferma; riavvio quando l'utente lo dispone (o dopo la validazione 7E).

## 8. Indice evidenze

| Percorso | Contenuto | Commit |
|---|---|---|
| `benchmarks/results/7d-ab-20261221/` | matrice 7D: per-caso (engine.log, verdict.txt, override.yml, case.env, api_bench_prefill_*), summary.csv rigenerato | `da44819` (+ fix `6022a2e`) |
| `benchmarks/results/phase7f-20261221/` | 7F: bench/{metrics.csv, raw-results.jsonl, summary.json, runner.log, manifest/environment/configuration/checkpoints}, suites/, snapshots/, workloads/ | `da44819` |
| `benchmarks/results/window-7def-launch.log` | timeline completa finestra (5062 righe): 7D/7D-prof/7F/7E + riavvio qwen4 + health | `da44819` |
| `benchmarks/results/7d-prof-20261221-002741/` | vuota (abortita al guard) | `da44819` |
| immagine docker `pico-qwen4-jetson-thor:runtime-cuda135` | build 7E (`37c70c5dfaa9`, 1.4 GB; tag locale, non in git) | — |