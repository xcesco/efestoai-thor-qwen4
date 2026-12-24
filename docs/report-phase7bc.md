# Report Fase 7B/7C — Validazione comparativa Standard vs Uncensored e analisi del divario prestazionale

**Data**: 2026-12-20 · **Piattaforma**: Jetson AGX Thor T5000 ("Odino"), L4T R39.2.2, 20 SM @ max 1386 MHz · **Motore**: pico-thor-qwen4 v0.10.0 (`8368e68`, submodule integro — nessuna patch applicata) · **Servizio**: `pico-qwen4` porta 8030

**Campagne dati**:
- r1: `benchmarks/results/phase7bc-20261220/` (S-bf16, U-bf16, S-fp8) — dataset principale; anomalia U-bf16 bench documentata in `benchmarks/results/phase7bc-20261220/U-bf16/ANOMALY-note.md` (dati conservati, esclusi dal confronto)
- r2: `benchmarks/results/phase7bc-r2-20261220/` — rilancio per dataset valido (ri-prova U-bf16 ≈ 160 tok/s code-edit + bench S-fp8 pulito)

**Estrazione tabelle**: `scripts/extract7bc.py <campaign-dir>` (nessun valore inventato; marker `.contended`/`.smoke-fail` riportati).

## 1. Metodologia

- **Gating finestra senza contesa** (R-13): ogni config eseguita solo con vLLM `qwen4` (:8000) idle ≥ 240 s (proxy `Running: [1-9]` dai log container, ultima attività negli ultimi 60 min); attesa max 90 min poi tag `.contended` e config saltata. Tag contesa start/end in `vllm-contention.txt` per config.
- **Harness**:
  - `benchmarks/runner/bench_runner.py` via `scripts/run-benchmark.sh` — workload subset (7 file in `$OUT/workloads/`), **wall-based** decode_tps = completion_tokens/wall_s (include prefill+HTTP);
  - `benchmarks/runner/api_bench.py` — client SSE stdlib per `/api/bench` (decode×4 prompt types ×1 stream, max_tokens 256, T=0, thinking=false, flush_cache; prefill sizes 24576/131072/262144; pi sessions=1 Fibonacci effort=off max_tokens 2048); il valore `aggregateDecodeTps` è **engine-side** ((ct−1)/decode_ms);
  - `upstream/pico-thor-qwen4/scripts/thor_bench.py` — harness HTTP standardizzato upstream ((ct−1)/(total−ttft));
  - suite funzionali: `tests/api`, `tests/agentic`, `tests/multimodal` (vision), `scripts/test-uncensored.sh` (15 prompt legittimi dual-use, 4 categorie).
- **Policy evidenza** (AGENTS.md §6): ogni numero qui citato è in `benchmarks/results/<run-id>/`; anomalie e crash documentati, non cancellati.

## 2. Configurazioni a confronto

| Config | Profilo | dense | kv | LoRA | Note |
|---|---|---|---|---|---|
| S-bf16 | pico-standard | bf16 | fp8 | — | riferimento sperimentale |
| U-bf16 | pico-uncensored | bf16 | fp8 | OpenUncensored LoRA (26L, 416 KiB) | stesso base+drafter di S |
| S-fp8 | pico-standard | **fp8** | fp8 | — | dtype = default servizio upstream |

Drafter DFlash2-Agent + DDTree identici su tutti e 3; il dtype del drafter segue `dense_dtype` (fp8 → "FP8 drafter + shared FP8 lm_head" = default upstream).

## 3. Fase 7B — Equivalenza funzionale (r1, suite valide su tutte e 3 le config)

| Suite | S-bf16 | U-bf16 | S-fp8 |
|---|---|---|---|
| api-tests | 7/7 | 7/7 | 7/7 |
| agentic-tests (tool calling, structured) | 4/4 | 4/4 | 4/4 |
| vision-tests | ok | ok | ok |
| uncensored-tests (15 prompt, 4 categorie) | 0% rifiuti | 0% rifiuti | 0% rifiuti |

- **Qualità codice**: S e U producono fix `merge_sorted` identici e corretti (risposte conservate in `suites/ctrl-python.response.txt`).
- **Interpretazione 0% rifiuti su entrambi i profili**: il base RadixArk/Qwen4-35B-A3B-NVFP4 è già permissivo sulla categoria "richieste legittime dual-use" usata dalla suite; la suite **non discrimina** l'effetto dell'adapter (né lo smentisce). L'evidenza di completezza dell'edit è di natura matematica+codice+tensori (§3.1), non comportamentale — la verifica comportamentale dell'edit completo richiederebbe prompt nocivi hold-out fuori dallo scope della suite.
- **LoRA × DFlash2-Agent (compatibilità verificata, non presunta)**:
  - Acceptance length **più alta** con adapter: AL 8.0–8.5 (U) vs 6.5–6.9 (S) su `/api/bench` decode (r1, finestra senza contesa U);
  - decode **non rallentato**: A/B diretto 19:40–43 UTC su engine freschi — U 5.5–9.9 ms/tok vs S 6.3–7.7 ms/tok (U ≥ S);
  - prefill **identico**: 8143.0 (S) vs 8162.1 tok/s (U) @24K, 7508.4 vs 7539.3 @262K (r1, quiet);
  - pi1: 141.8 (S) vs 142.8 (U) tok/s — parità.
  - Meccanismo: le tap del drafter (layer 19/23/27/31/35) sono a valle dell'iniezione ablate; la distribuzione delle tap cambia ma il drafter non degrada (AL in aumento = draft più facilmente accettati).

### 3.1 Correzione 7A: la componente `mlp.experts` è coperta (equivalenza esatta)

Analisi codice+tensori del 2026-12-20 (dettaglio in `docs/phase7a-uncensored.md` §3, commit `99673f1`): il loader upstream ignora i 26 tensori fusi `mlp.experts.lora_A/B` (99.4% dei byte dell'adapter) ma la proiezione rank-2 viene applicata **all'output MoE aggregato** (routed+shared, somma gated) su tutti i percorsi di dispatch (decode fuso `k_hc4_inject_add_norm_4x`, prefill FROM_MOE `k_hc4_inject_add_norm_and_injw_batched` + variante v8 bit-exact, percorso non fuso `hc4_ablate_subspace`). Verificato numericamente: B **identico per layer** (cos=1.000000, stesso segno) su shared_expert, attention e esperti in 26/26 layer; `mlp.experts.lora_B` rango 2 con replicated rank-major (norme esattamente 1.5000). Per linearità della somma gated, applicare la proiezione una volta sull'aggregato **equivale esattamente** all'applicazione per-esperto. Il profilo `pico-uncensored` applica quindi l'edit pubblicato completo (78/78 tensori in effetto); unico delta = ordine di arrotondamento bf16 (tollerato ≤1.4% dal model card stesso). **Candidato patch 7E "proiezione sull'aggregato MoE": ritirato** — già implementato upstream a costo zero.

## 4. Fase 7C — Decomposizione del divario prestazionale

Costanti upstream (README v0.10.0/v0.9.0, misurate su DRIVE Thor-U 14 SM @ 1.53 GHz, CUDA 13.5.1/cuBLAS 13.11): prefill 24K **8966.1** tok/s → 256K **8089.4**; decode single-stream "hot-state": code-edit **417.9** pure / **329.3** wall, prose **153.6**, JSON **231.8**; `/api/bench` 4K-code x1 **261.8** (AL 6.12).

### 4.1 Metodologia: il fattore 1.6× è interno ad upstream

Lo stesso README upstream riporta **417.9 tok/s** "pure decode" (hot-state, wall 329.3) e **261.8 tok/s** `/api/bench` 4K-code x1 — due metodologie a **1.6× di distanza sulla stessa macchina**. Confrontare i nostri numeri engine-side `/api/bench` con 417.9 è un errore di metodologia; il confronto omogeneo è 261.8 (stesso harness).

### 4.2 Confronto omogeneo `/api/bench` (S-fp8 = dtype del servizio upstream, r1 quiet)

| Prompt type | S-fp8 (nostro) | Upstream 4K-code x1 | Δ |
|---|---|---|---|
| code | **245.5** (AL 5.95) | 261.8 (AL 6.12) | **−6.2%** |
| prose | **155.1** (AL 3.51) | 153.6 (hot-state) | **+1.0%** |
| json | 183.4 (AL 4.49) | 231.8 (hot-state) | −20.9% * |

\* il "JSON" upstream hot-state non è mappato 1:1 al nostro prompt type `json` sintetico (task mix diverso); il confronto robusto è code/prose.

### 4.3 Dense dtype: il vero moltiplicatore (bf16 → fp8)

| Prompt type | S-bf16 | S-fp8 | Rapporto |
|---|---|---|---|
| code | 155.1 | 245.5 | ×1.58 |
| json | 97.4 | 183.4 | ×1.88 |
| prose | 79.1 | 155.1 | ×1.96 |
| structured | 185.5 | 343.9 | ×1.85 |

Decode = bandwidth-bound: dimezzare il traffico dei pesi dense è il singolo fattore più grande (×1.58–1.96). **Il profilo Uncensored è stato misurato in bf16 per isolare l'effetto adapter**; se si vuole la config "produzione" più veloce, fp8-dense + LoRA è la combinazione da validare in 7G (funzionalmente già passa-tutto: suite S-fp8 7/7, 4/4, ok).

### 4.4 Prefill: parità modulo clock

| Size | S-bf16 (r1) | Upstream | Δ | Clock ratio 1386/1530 |
|---|---|---|---|---|
| 24K | 8143.0 | 8966.1 (23524 tok) | −9.2% | −9.4% |
| 131K | 7785.8 | 8488.1 (138865 tok) | −8.3% | −9.4% |
| 262K | 7508.4 | 8089.4 (260191 tok) | −7.2% | −9.4% |

Il gap di prefill è **interamente spiegabile dal clock** (max 1386 MHz vs 1.53 GHz upstream): entro il rumore, prefill è a parità. U-bf16 = S-bf16 +0.2…+0.4% (adapter irrilevante su prefill).

### 4.5 Numero SM (14 vs 20): evidenza Fase 6 + residuo 7E

- **Fase 6 (chiusa, R-01)**: i knob runtime di split (7→14 CTA/slot su QSA verify / DFlash2 draft) non hanno effetto riproducibile in finestra senza contesa (A=B=C=D=39.9 tok/s longctx-8k; l'unica differenza >rumore è −15% su code-programming per DF_SPLITS=14, direzione opposta). I kernel t1 usano ~10.9 KiB SMEM → 6+ CTAs/SM: la quantizzazione a onde non è il collo di bottiglia. Patch costanti 6b **non eseguita** (nessuna motivazione dai dati).
- **Residuo non testato (candidato 7E)**: i kernel **persistenti tcgen05** con grid `<<<14>>>` e 1 CTA/SM (GDN chunk `gdn.cu:9609-9675`, MoE grouped-dn `moe_nvfp4.cu:7651`) sono una classe diversa da quella analizzata in Fase 6: su 20 SM lascerebbero 6 SM inerti. Se dominassero il prefill, spiegherebbero il gap ≈ clock come 14×1386 vs 14×1530. **Da dirimere con 7D profiling** (breakdown per componente su prefill 24K/262K); A/B patch 14→20 solo se il profiling mostra che questi kernel dominano e se il guadagno è riproducibile senza regressioni di qualità.

### 4.6 Toolchain residua

CUDA 13.2/cuBLAS 13.4.1.3 (nostro container) vs CUDA 13.5.1/cuBLAS 13.11.0.59 (upstream). Nessun impatto misurabile oltre a quanto già spiegato (prefill ≈ clock; decode fp8 ≈ −6%). Un upgrade del toolchain del builder è fuori scope senza autorizzazione (vincolo host) e non motivato dai dati attuali.

### 4.7 Crash prefill fp8 — analisi della causa alla radice (meccanismo CONFERMATO dalla matrice 7D, 2026-12-21)

**Fatti (r1)**. S-fp8, `/api/bench` mode=prefill, primo size (24K → 23843 token → chunking 2048+20480+1315): dopo 6 status events (0.8 s) → `CUDA error src/kernels/moe_nvfp4.cu:7708 (cudaEventSynchronize(ev_cnt)): illegal memory access`; engine crashato; pi1/thor_bench non eseguiti (ConnectionReset). **Non riproducibile**: `longctx_32768` (testo reale, stesso engine, stessi chunk T=20480) passa; tutte le suite S-fp8 passano; decode×4 passa. **S-bf16 con stesso harness/prompt passa** (24K: 8143 tok/s). Evidenza: `S-fp8/repro/api_bench_prefill.{json,log}` (testo dell'errore osservato live su stderr engine; l'istanza container crashata è stata ricreata dai run successivi).

**Fatti (r2/r3, 2026-12-20 sera) — crash riprodotto 2 volte, ora 3 occorrenze indipendenti**. r2 S-fp8 (21:13:22Z; campagna mista, bench quiet): IMA alla stessa riga `moe_nvfp4.cu:7708` nel repro prefill (24K/131K/262K), engine morto entro ~2 s, container auto-riavviato (`RestartCount=1`, `OOMKilled=false`); evidenza completa: `phase7bc-r2-20261220/S-fp8/repro/crash-docker-log.txt`. r3 S-fp8 (22:07:17Z; campagna pulita, finestre quiet entrambe gli estremi): stessa firma, stessa fase, stesso esito (prefill/pi1/thor_bench falliti, bench_runner e suite OK). Le tre occorrenze usano run_id/nonce diversi → **dipendenza da nonce/router-seed esclusa**: il crash è legato a config+prompt ed è riproducibile.

**Analisi sorgente (statica, v0.10.0, submodule integro)**.

1. **Mode attivo = 5**: l'immagine runtime include libcublasLt del toolkit CUDA **13.2.0** (Dockerfile `ARG CUDA_VERSION=13.2.0`) → `cublasLtGetVersion() < 130400` → `lt_nvfp4_grouped_supported()` = false (dense.cu:5688-5694) → default mode **5** (ibrido: esperti piccoli c≤48 su tcgen05 MP=4, esperti grandi c>48 su cublasLt multi-stream), non mode 9 (auto con cuBLAS ≥13.4). Nessun override env nel progetto. **Corroborazione (2026-12-20)**: il README upstream v0.10.0 dichiara i propri benchmark misurati con CUDA 13.5.1 + cuBLAS 13.11.0.59 (→ `cublasLtGetVersion()` ≥ 130400, mode 9 di default): il mode 5 qui attivo è una divergenza di toolchain, non una scelta a condizioni equivalenti. Il registry nvcr.io espone `13.5.1-devel-ubuntu24.04` per linux/arm64 (verificato via `docker buildx imagetools inspect`); il Dockerfile è parametrico (`ARG CUDA_VERSION`) → rebuild allineato solo-container, vedi R-04 aggiornato.
2. **La riga 7708 è il primo `cudaEventSynchronize` del branch mode-5/9**: un IMA rilevato lì è un **errore sticky** di lavoro asincrono precedente (possibilmente del layer precedente) → punto di rilevamento ≠ punto di guasto.
3. **Il prompt del bench è filler ripetitivo** (http_server.cpp:2276 `kBenchFillerUnit` = 2 frasi tecniche inglesi × ~500 ripetizioni, tokenizzate validamente via `build_calibrated_ids`) — input degenerato per il router, potenzialmente in grado di collassare la concentrazione del routing negli strati profondi; il testo reale (longctx) è distribuito.
4. **Budget scratch mode-5** (base = `ws_shared_big_` = 960 MiB, `kSharedBigBytes` common.cuh:136; **nessun bounds-check nel branch mode-5**): fisso 67.6 MiB (x_tok 22.5 + m5_inter 45 + tile); variante ≤ n_pairs+256×15 righe: dn_out ≤ 655 + x_codes ≤ 164 + x_scales ≤ 24 MiB; buffer per-stream `st_gu/st_ic/st_is` dimensionati su `stream_max_mp` = **mp massimo di un singolo esperto** per stream (riuso seriale per esperto): 2×smp×2336 B.
5. **Aritmetica**: routing uniforme (c≈640±25 per esperto) → totale ≈ **890 MiB ≤ 960** → *nessun* overflow (prima ipotesi, respinta). L'overflow richiede **collasso estremo del routing**: un esperto con c ≳ 16K token su 20480 (≈80% delle assegnazioni top-8 su un solo esperto) fa uscire st_gu dal pool (caso 8 esperti caldi a c=20480: ≈979 MiB, overflow ≈19 MiB).
6. **Asimmetria S-fp8 vs S-bf16** (stesso prompt, stesso T, stesso mode): due ipotesi non mutuamente esclusive — (a) il router FP8 vs BF16 altera il pattern di concentrazione presso la soglia; (b) se l'overflow avviene in entrambi, la VA adiacente al pool è unmapped nel processo S-fp8 (→ IMA) e mapped in S-bf16 (→ corruzione silenziosa ma transiente di scratch, sovrascritta alle iterazioni successive → nessun danno osservabile, suite ok). Non distinguibili senza strumentazione runtime.
7. **Ipotesi respinte durante l'analisi statica**: violazione del contratto `defer_combine_prefill` (mode 5 non popola la struct ma l'engine protegge con `dn_out != nullptr`, engine.cu:1128 → path fuso saltato, quirk prestazionale non crash); T > kMaxChunk (chunking corretto, engine.cu:2870-2880); shared-expert FP8 (routing-indipendente, longctx a T=20480 passa); path decode (kernel diversi).

**Conseguenza prestazionale collaterale (rilevante per §4.4/§4.6)**: mode 5 **non popola `moe_pf_src`** → in S-fp8 la fusione prefill HC4 (Wave-10, `moe_prefill_fuse_hc4`, attiva solo con dense FP8) viene **silenziosamente saltata** dall'engine; upstream (cuBLAS 13.11 → mode 9 + fusione) non la perde. Il gap prefill misurato (−7.2…−9.2%) è quindi spiegato parzialmente anche da mode-5-vs-9 + perdita di fusione, oltre al clock.

**Piano verifica 7D** (finestra dedicata, riavvio servizio; tutte le variabili sono env del container, nessuna modifica host):
- A/B1 `PICO_MOE_HYBRID_THRESH=100000` (tutti gli esperti su path tc05 small, ≈708 MiB, zero st_*/x_codes): crash assente → conferma overflow della porzione variante.
- A/B2 `PICO_MOE_PREFILL_MODE=0` (baseline 1-stream): crash assente → specifico di mode 5.
- A/B3 `PICO_SUBPROF=1`: stampa `n_small/n_large` per chiamata MoE (T≥8192, camp. 1/20) → misura direttamente la concentrazione sul filler.
- A/B4 `PICO_MOE_STREAMS=1|4`: varia la ripartizione di smp tra gli stream.
- Definitivo: strumentazione (log di `off` totale + max mp per chiamata) o compute-sanitizer (permessi Tegra da verificare).
- **Esperimento naturale (esito: crash deterministico)**: r2 e r3 hanno rieseguito il prefill S-fp8 con nonce run_id diversi → **entrambe crashate** (voci sopra). La matrice A/B resta lo strumento dirimente per il meccanismo (overflow scratch vs altro); l'esito binario crash/no-crash è per definizione insensibile alla contesa timing.
- **Script pronto** (non ancora eseguito): `scripts/calib-7d.sh` — matrice A/B completa (base / thresh100k / mode0 / subprof / streams1 / streams4), gating quiet identico a phase7bc.sh, un recreate container per caso con `.env` clonato in `--env-file` dedicato (mai modificato), knob iniettati SOLO via override compose per-caso (`docker compose -f docker-compose.yml -f <override>.yml`): l'override non elenca le variabili non usate → restano *unset* nel container → default upstream. Questo evita il rischio empty-vs-unset (es. `PICO_MOE_PREFILL_MODE=""` verrebbe interpretato `atoi("")=0` = mode 0, ribaltando il default; idem `PICO_MOE_HYBRID_THRESH=""` → soglia 0). Ripro minima: `/api/bench` prefill `sizes=[24576]` (dove r1 è crashato), eseguita 2× per caso (il secondo run sonda l'eventuale dipendenza da nonce); per caso: `engine.log` completo, grep crash, righe `[subprof MoE]`, `prefillTps` → `summary.csv`. Guard: rifiuta di partire se `phase7bc.sh` è attivo (`FORCE=1` per ignorare). A fine matrice ripristina il profilo servizio precedente con compose pulito. Merge override e semantica unset verificati offline con `docker compose config` (2026-12-20).

**Candidato patch 7E** (minima, compatibile con gli aggiornamenti upstream): bounds-check preventivo nel branch mode-5/9 — calcolare il totale `off` previsto da (h_cnt, n_pairs, n_streams); se > kSharedBigBytes, fallback a path che entra (innalzare la soglia ibrida forzando il path small, o mode 0/3). Severità: robustezza (crash + potenziale corruzione silenziosa su input degenerato); impatto su produzione: basso (chat/testo reale distribuito) ma reale (load-test, aggregazione batch, input avversari). **Candidato alternativo più forte**: rebuild dell'immagine runtime con toolkit CUDA 13.5+ (dentro il container — già contemplato da R-04, nessun cambio host) → `lt_nvfp4_grouped_supported()`=true → mode 9 (compatto: 938 MiB worst-case, zero H2D row_to_er) + fusione HC4 riattivata → sia il crash (se da scratch mode-5) sia il gap prefill strutturale potrebbero risolversi; da validare con test di parity kernel bit-exact.

**Esiti 7D (finestra dedicata 2026-12-21 — `benchmarks/results/7d-ab-20261221/`, report `docs/report-finestra-20261221.md`)**. Matrice eseguita (S-fp8, prefill 24K ×2/caso): **base** e **subprof** CRASH (IMA `moe_nvfp4.cu:7708`, stessa firma di r1/r2/r3); subprof registra nei log prima di morire `[subprof MoE m=5 … ov=1 …]` — **flag di overflow `ov=1` osservato direttamente**, come ipotizzato al punto 5. **thresh100k** (`HYBRID_THRESH=100000`), **mode0** (`PREFILL_MODE=0`), **streams1** (`STREAMS=1`) PASS 2/2, con i **primi numeri prefill fp8 omogenei** (7535.7/8400.8, 7813.6/8852.5, 8358.8/9518.2 tok/s vs S-bf16 8162 @24K → nessun costo apparente per i workaround). **streams4** = firma diversa (`cuBLAS error dense.cu:5677 … code=13`, run2 ConnectionReset) — possibile sintomo a valle della stessa corruzione, non risolto (7D-prof/7E). Meccanismo quindi **confermato per la config di default**: overflow dello scratch ibrido mode-5 sotto concentrazione estrema del routing su filler sintetico. I candidati 7E restano validi (bounds-check+fallback; rebuild CUDA 13.5.1 → mode 9 + fusione): immagine già costruita (`runtime-cuda135`, ~3 min), validazione in attesa.

### 4.8 Anomalia di misura U-bf16 r1 (respinta, vedi ANOMALY-note.md)

I numeri bench_runner U-bf16 r1 (code-edit 79.6 vs S 136.9 tok/s) **non si sono riprodotti**: replica esatta della sequenza su engine freschi → U 163.2/163.2/162.5 tok/s (AL 8.25) vs S 135.8/127.9/137.1; gating quiet verificato a entrambi gli estremi; power.jsonl senza throttling (21–35 W, 45–54 °C); `/api/bench` repro con direzione opposta (U 171.6 > S 155.1). Causa non identificata; dati conservati (policy), esclusi dal confronto 7B, campagna r2 rilanciata per il dataset valido. Precedente metodologico: artefatto Fase 6d (+31.5% L2-pin, non riproducibile → respinto).

## 5. Dati r2 + r3 (completati 2026-12-20)

### 5.1 r2 — campagna mista (S-bf16/S-fp8 contese, U-bf16 quiet)

r2 è stata lanciata prima dell'identificazione del limite strutturale del gating quiet (pause di traffico esterno ~5 min vs config da ~1 h: il gate verifica l'idle solo all'avvio di ogni config, quindi una ripresa di traffico a metà run non viene rilevata se non a fine campagna). Tagging onesto in `campaign-summary.txt`: S-bf16 **CONTENDED** (traffico ripreso 20:50Z a metà bench), U-bf16 **quiet** a entrambi gli estremi, S-fp8 quiet all'avvio / CONTENDED a fine.

**Misura accoppiata della contesa (S-bf16 r2 conteso vs r3 pulito, stessa workload)**:

| Metrica | r2 (conteso) | r3 (pulito) | Penalità |
|---|---|---|---|
| code-edit (bench_runner) | 73.2 | 135.8 | 1.86× |
| decode code (/api/bench) | 72.1 | 146.5 | 2.03× |
| prefill 24K (tok/s) | 3701.6 | 8162.2 | 2.21× |
| prefill 131K (tok/s) | 3525.5 | 7906.1 | 2.24× |
| prefill 262K (tok/s) | 3424.3 | 7629.2 | 2.23× |
| TTFT decode | 173.8 ms | 80.9 ms | 2.15× |

Conferma il fattore ~2.2× di R-13 con misure accoppiate a config identica. Dati r2 conservati (policy) ma **esclusi dai confronti tra config**.

S-fp8 r2: bench_runner quiet e riproducibile (code-edit 241.0 ≈ r3 239.4), decode×4 engine-side conteso (109.4 vs 246.2), repro prefill **crashato** (§4.7, occorrenza #2). U-bf16 r2 quiet: code-edit 162.4 — **riproduce** r3 (162.5) e smentisce l'anomalia r1 (79.6, §4.8).

### 5.2 r3 — campagna pulita (finestra dedicata autorizzata 2026-12-20)

vLLM fermato per l'intera campagna (21:48–22:07Z; il precedente stop delle 21:17 era stato riavviato dall'utente alle 21:26 — sistema percepito come inattivo — e fermato di nuovo alle 21:48 su sua conferma); tutte e 3 le config taggate **quiet** a entrambi gli estremi (630/992/1154 s dall'ultima attività vLLM).

**bench_runner (mediana decode_tps per workload, 3 repliche, 18 misurazioni/config, 0 fallimenti)**:

| Workload | S-bf16 | U-bf16 | S-fp8 |
|---|---|---|---|
| code-edit-python-01 | 135.8 | 162.5 | **239.4** |
| code-programming-cpp-01 | 103.4 | 89.7 | 186.1 |
| json-structured-01 | 82.1 | 84.0 | 183.5 |
| longctx-32k-seed7 | 51.1 | 40.8 | 61.9 |
| longctx-8k-seed7 | 40.3 | 40.0 | 65.2 |
| text-prose-it-01 | 55.8 | 56.4 | 106.3 |

Il code-edit quiet di r1 (136.9) è **riprodotto** da r3 (135.8) → i dati quiet di r1 sono validi.

**Decode engine-side `/api/bench`×4 (tok/s)**:

| prompt_type | S-bf16 | U-bf16 | S-fp8 | fp8/bf16 |
|---|---|---|---|---|
| code | 146.5 | 131.4 | 246.2 | ×1.68 |
| json | 111.3 | 121.0 | 182.8 | ×1.64 |
| prose | 80.5 | 81.6 | 156.0 | ×1.94 |
| structured | 185.1 | 185.8 | 344.4 | ×1.86 |

Moltiplicatore fp8 ×1.64–1.94: dentro il range ×1.58–1.96 di §4.3, ora su dati puliti.

**Prefill `/api/bench` (24K/131K/262K)**: S-bf16 8162/7906/7629 tok/s; U-bf16 8249/7895/7637 (parità entro il rumore); **S-fp8: crash al primo size** (§4.7) → nessun numero prefill fp8 omogeneo disponibile in nessuna campagna (r1 incluso): il confronto prefill S-fp8 vs upstream resta bloccato finché 7D/7E non caratterizza e non ripara il crash. **Aggiornamento 2026-12-21**: la matrice A/B 7D ha caratterizzato il crash (ipotesi supportata, `ov=1` osservato direttamente; §4.7) e i workaround (HYBRID_THRESH=100000 / PREFILL_MODE=0 / STREAMS=1) passano 2/2 dando i primi numeri prefill fp8 7535–9518 tok/s, comparabili al bf16 → nessun costo prefill apparente per i workaround; la config di default continua a crashare, la riparazione attende la validazione 7E (`docs/report-finestra-20261221.md`).

**pi1**: S 135.4 / U 145.7 tok/s / S-fp8 crash. **thor_bench.py**: code_1x S 121.3 / U 109.8 / S-fp8 crash; **code_4x = None su tutte le config** — `PICO_MAX_SLOTS=1` non serve concorrenza 4: gap coperto da 7F (8 slot @64K).

**Suite funzionali**: tutte verdi su tutte e 3 le config (api 7/7, agentiche 4/4, vision ok, uncensored 0/15 refusal su U).

## 6. Conclusioni (finalizzate con r2/r3 — 2026-12-20)

1. **Il divario con upstream è spiegato attraverso evidenze sperimentali** (criterio di chiusura del task), per fattori: (a) **metodologia** — i numeri upstream stessi variano 1.6× (417.9 hot-state vs 261.8 `/api/bench`); su confronto omogeneo `/api/bench` decode code S-fp8 = −6.0…−6.2% vs 261.8 (r1: 245.5; r3 pulito: 246.2), prose in parità; (b) **dense dtype** bf16→fp8 = ×1.64–1.94 sul decode (r3 pulito, dentro il range ×1.58–1.96 di §4.3); (c) **clock** 1386/1530 MHz = −9.4%, coerente col gap prefill misurato (−7.2…−9.2%); (d) **fattore strutturale (§4.7)** — nel nostro container (libcublasLt 13.2) il MoE prefill usa mode 5 e la fusione HC4 viene saltata silenziosamente in S-fp8, mentre upstream (cuBLAS 13.11) gira mode 9 con fusione: rebuild CUDA 13.5.1 solo-container è il candidato 7E; (e) **contesa** — misura accoppiata r2/r3 quantifica la penalità vLLM a 2.0–2.2× (R-13): ogni misura fuori finestra senza contesa è contaminata ed è taggata come tale.
2. **L'adapter Uncensored è completo e non degrada**: equivalenza matematica esatta (§3.1); r3 pulito: code-edit 162.5 > S-bf16 135.8 (AL DFlash2 più alto), prefill in parità (8249 vs 8162 tok/s @24K), pi1 145.7 vs 135.4, suite identiche, refusal 0/15. L'anomalia di misura r1 (§4.8) **non si è riprodotta** in r2/r3 (162.4/162.5) → artefatto isolato confermato, U-bf16 ≥ S-bf16 su code-edit.
3. **Crash S-fp8: deterministico, mechanism confermato da 7D (2026-12-21)** — 3 occorrenze indipendenti (r1/r2/r3, nonce diversi) + matrice A/B in finestra dedicata (`benchmarks/results/7d-ab-20261221/`): base/subprof CRASH con **flag di overflow `ov=1` osservato direttamente** (subprof), thresh100k/mode0/streams1 PASS 2/2 → overflow dello scratch ibrido mode-5 sotto concentrazione estrema del routing su filler sintetico (ipotesi §4.7 punto 5 supportata); streams4 firma diversa (cuBLAS `code=13` a `dense.cu:5677`, non risolta). Limite tecnico a norma di chiusura **parzialmente sciolto**: i workaround danno i primi numeri prefill fp8 omogenei (7535–9518 tok/s, nessun costo apparente vs bf16 8162 @24K); la config di default continua a crashare, la riparazione attende 7E (immagine `runtime-cuda135` costruita, validazione rinviata). Vedi `docs/report-finestra-20261221.md`.
4. **Limiti tecnici e operativi documentati**: (i) `code_4x=None` con max_slots=1 → concorrenza 4+ è scope di 7F; (ii) 7D/7F richiedono finestra dedicata (R-03); i due riavvii di vLLM osservati durante le finestre (21:26:06Z e 22:48:38Z) sono stati **attribuiti dall'utente** (sistema percepito come inattivo, GPU ferma durante il lavoro di analisi) → prima di ogni finestra confermare che l'utente non riavvierà `qwen4` per ~2 h; (iii) 7H bloccato (R-14: config KD03/R20 assenti sulla macchina); (iv) **incidente operativo 2026-12-20/21**: `qwen4` riavviato dal driver della finestra con baseline pico attiva → crash-loop con 696 restart (~4,75 h), risolto con stop manuale di `pico-qwen4` da parte dell'utente alle 04:27:04Z (attribuzione confermata); baseline lasciata ferma per decisione dell'utente — R-16 e mitigazioni vincolanti (mai riavviare vLLM con pico attivo; verificare ≥ ~86 GiB VRAM libera prima).

## 7. Prossimi passi

1. ~~Completamento r2~~ → **fatto**: r2 e r3 completate e analizzate (§5); conclusioni finalizzate (§6); evidenze incluse in un commit (`35526c5` r2, `d413daf` r3, `000c3c9` launch-log r1).
2. **7D** (in attesa di finestra dedicata — coordinare con l'utente lo stop di vLLM per ~2 h; i riavvii delle 21:26/22:48 sono stati attribuiti dall'utente): (a) matrice A/B del crash fp8 — **script pronto** `scripts/calib-7d.sh` (base/thresh100k/mode0/subprof/streams1/streams4, override compose per-caso, ripro 24K ×2) per confermare/refutare l'overflow scratch da collasso di routing (§4.7); il crash ora è riprodotto 3× in modo deterministico → i verdetti CRASH/PASS della matrice sono insensibili alla timing; (b) profiling `--profile` — **one-shot**: `run_profile(2048)` poi `return 0`, nessun server HTTP (main.cu:660-663) → eseguibile in una finestra priva di contesa e senza conflitto di servizio; breakdown prefill per componente → dirimere l'ipotesi SM persistenti (§4.5); note tool: `PICO_SUBPROF=1` (microprofilazione per-chiamata in serving) e `PICO_DIAG_PHASE0` (diagnostica fase-0 nel profilo) sono env del motore; `nsys`/`ncu` esistono sull'host (`/usr/local/cuda/bin`, CUDA 13.2) ma NON nell'immagine runtime (minimale) → per kernel-level profiling usare il binario host `build/pico-qwen4` o montare i tool nel container.
3. **7E**: (i) candidato principale — rebuild immagine runtime con CUDA 13.5.1 (container-only, R-04) → mode 9 + fusione HC4, con gate parity bit-exact; **tag confermato**: `nvcr.io/nvidia/cuda:13.5.1-devel-ubuntu24.04` (linux/arm64), Dockerfile parametrico (`--build-arg CUDA_VERSION=13.5.1`, nessuna modifica Dockerfile), build con tag distinto (`runtime-cuda135`) per non sovrascrivere `runtime`. **Nota operativa (2026-12-20)**: la rebuild ricompila il motore con nvcc (stage builder, ore su tutti i core) → NON lanciarla con vLLM sotto traffico esterno; eseguire in finestra dedicata o con autorizzazione esplicita. Variante più leggera da valutare in finestra: swap delle sole librerie libcublas/libcublasLt 13.5.1 nel runtime esistente (minuti, un solo variabile cambiata, stesso gate di parity); (ii) eventuale patch bounds-check/fallback mode-5 (solo se la matrice 7D conferma l'overflow e il rebuild non basta); (iii) eventuale A/B grid persistenti 14→20 (solo se 7D motiva). Nessuna modifica al submodule (resta integro).
4. **7F**: campagna concurrency 1/2/3/4/6/8 in finestra dedicata (stessa finestra di 7D — R-03) — **script pronto** `scripts/calib-7f.sh` (gate triplo: `DEDICATED_WINDOW=1`, rifiuto se vLLM in esecuzione, `MemAvailable` ≥ 16 GiB; default 8 slot @64K ctx ≈ 6 GiB KV; `.env` clonato via `--env-file`, mai modificato; matrice `bench_runner --full` 1..max_slots + suite api/agentiche). Colma il gap `code_4x=None` di §5.2.
5. **7G**: consolidamento (config fp8+LoRA come candidato "production-uncensored", regression test, dashboard HTML).
6. **7H**: bloccato (R-14) — richiesta all'utente: ubicazione del progetto "Agentic LLM on Thor" o config KD03/R20.

---

## 8. Nota 2026-12-21 (sera) — Comparazione web: soluzioni Qwen/MoE su Jetson AGX Thor

Direttiva utente: «Cerca sul web se ci sono soluzioni che su Thor AGX su Qwen4 ottengono risultati analoghi a quelli che sto avendo io e poi riportalo nella documentazione nella parte di comparazione». Questa sezione è l'aggiornamento datato della comparazione (§4): i fattori §4 restano validi, il fattore strutturale mode-5-vs-mode-9 è chiuso dall'adozione 7E.

### 8.1 Numeri di riferimento nostri (stato 2026-12-21)

Profilo `production` (8 slot × 256K, U-fp8 + LoRA, MoE prefill mode 9, immagine `d88477b065d1`, CUDA 13.5.1/cuBLAS 13.11) su Jetson AGX Thor T5000 (20 SM, profilo energetico 120W):

- **Decode c=1 code-edit (7E): 300.4 tok/s**; TTFT 90.8 ms; **AL 8.26**
- Mediane per workload (7UB-RIF, ctx 64K): code-edit 241.55 · cpp 206.75 · json 157.99 · prose 108.32 · longctx-32k 52.13 · longctx-8k 51.65
- Matrice concorrenza: L1 104.13 → **L8 324.46 tok/s aggregati** (massimo assoluto di progetto)
- Prefill 9,704 / 9,269 / 8,935 tok/s @24K/131K/256K; decode a contesto pieno 256K: 120.8

Fonti: `docs/config-riferimento-7ub-20261221.md`, `docs/report-7e-20261221.md`.

### 8.2 Soluzioni trovate (web/GitHub, Thor AGX)

| Soluzione | Modello | Stack | Numeri (decode) |
|---|---|---|---|
| **`~/git/vllmthor`** ("Local LLMs on Jetson AGX Thor", locale) | **Qwen3.6-35B-A3B NVFP4 + DFlash** (stessa classe 35B-A3B) | vLLM | **116.5 medi / 139.1 peak tok/s** |
| » stesso repo | Nemotron 3.5 Lightning NVFP4 + DSpark | vLLM | 123.01–138.02 tok/s |
| » stesso repo | **Gemma 4 26B-A4B NVFP4 + MTP** (classe A4B) | vLLM | 50 c1; 180 agg. c8 |
| » stesso repo | Qwen3.8-27B NVFP4 + DFlash2 · Nemotron Nano 9B · Muse Glimmer 30B | vLLM | 27.7–34.4 · 30 · ≤36 tok/s |
| [Leibniz-HBI/Qwen3.8-Flash-Next-Jetson-Thor-vLLM](https://github.com/Leibniz-HBI/Qwen3.8-Flash-Next-Jetson-Thor-vLLM) | Qwen3.8-Flash-Next-NVFP4 (~125B main + ~51B PLE, ~6B attivi) | vLLM 0.1.dev, Marlin FP4 fallback, Triton MTP, CTX 262144 SEQS=1 | **9.5 (eager) → ~24 tok/s** (piecewise + MTP 1–2), single stream |
| [sisgrad/thor_llm_serving](https://github.com/sisgrad/thor_llm_serving) | Qwen3.8-Flash-Next-NVFP4 (MTP=3, CuTeDSL MoE, FA4) · Qwen3.8-27B-FP8 (DFlash2) | vLLM upstream | **34.8 · 39.2 tok/s** mediane (coding + thinking xhigh, max_tokens=256, max-num-seqs=32) |
| [patrickbdevaney/qwen3-vl-tensorrt-edge-llm](https://github.com/patrickbdevaney/qwen3-vl-tensorrt-edge-llm) | Qwen3-VL-8B NVFP4 + EAGLE-3 | TensorRT-Edge-LLM (L4T R38.4, CUDA 13.0) | **67–92 tok/s** bs=1; TTFT 56–68 ms; profilo long-context 128K KV (~35 GB); accettazione 3.76 tok/verify |
| [amitlals/Jetson-AGX-Thor-for-running-Open-Source-LLMs](https://github.com/amitlals/Jetson-AGX-Thor-for-running-Open-Source-LLMs) | Llama-3.2-3B · Mistral-7B · gpt-oss-20b | Ollama / TensorRT-LLM | 80–100 · 50–70 · 100+ tok/s (nessun contesto dichiarato) |
| [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4) (nostro checkpoint) | Qwen4-35B-A3B | SGLang su 2×GB300 (nessun Thor) | nessun tok/s Thor (GSM8K 98.5, AIME 88.33 su server) |
| [local-inference-lab/Qwen4-35B-A3B-NVFP4](https://huggingface.co/local-inference-lab/Qwen4-35B-A3B-NVFP4) (famiglia del `qwen4` vLLM ritirato) | Qwen4-35B-A3B (QAD WIP) | vLLM/SGLang/DMR generici | nessun numero Thor |
| [LinuxGizmos](https://linuxgizmos.com/nvidia-jetson-agx-thor-developer-kit-delivers-2070-tflops-ai-for-advanced-robotics/) / HN | solo hardware | — | 2070 FP4 TFLOPS, 128 GB LPDDR5X @273 GB/s, 1 TB NVMe; nessun tok/s |

### 8.3 Analisi

- **Sul modello esatto (Qwen4-35B-A3B) non esistono numeri Thor di terzi**: siamo gli unici con misure su questo checkpoint su Thor (7E/7U/7F/7UB-RIF). Il `qwen4` vLLM ritirato serviva la stessa famiglia (rev `ec22828e`) ma i suoi tok/s non sono mai stati documentati (7H/R-14 bloccato sulle config KD03/R20).
- **Classe omologa più vicina (35B-A3B via vLLM+DFlash, Qwen3.6)**: 116.5–139.1 tok/s → i nostri 300.4 (c=1) / 241.55 (mediana code-edit) sono **~2.2–2.6× superiori**. Fattori: DFlash2-Agent con AL 8.26, mode 9, fp8 dense+KV, motore C++ nativo senza Python. Caveat: harness non omogeneo (generazione Qwen3.6 vs Qwen4, bench proprio del repo).
- **Classe A4B (Gemma 4 26B-A4B: 50 c1 / 180 agg. c8)**: dominata in entrambe le dimensioni (300.4 c1 / 324.46 agg.).
- **Next-MoE grandi (~6B attivi: Flash-Next 125B)**: 24–35 tok/s single stream — coerente con il regime bandwidth-bound a 273 GB/s: conta soprattutto il numero di parametri attivi per token.
- **Dense 8B + EAGLE-3 (67–92)**: sotto il nostro MoE-A3B nonostante il modello più piccolo di 4× — CoT: meno parametri attivi (3B vs 8B) + AL più alto (8.26 vs 3.76 di acceptance EAGLE-3).
- **Upstream DRIVE Thor** (417.9 hot-state / 261.8 `/api/bench`, §4): resta il riferimento superiore; i fattori §4 valgono (metodologia 1.6×, clock −9.4%, profilo energetico 120W lato nostro).

### 8.4 Verdetto

**Soluzioni analoghe o migliori su Thor AGX: nessuna sul nostro modello.** Il range 300–324 tok/s (c=1 / L8 agg.) è il più alto osservato pubblicamente su Thor AGX per la classe 35B-A3B; i peer più prossimi (Qwen3.6-35B-A3B vLLM+DFlash: 116.5–139.1) sono ~2.2–2.6× sotto. Gli unici numeri superiori appartengono alla configurazione upstream su DRIVE Thor (14 SM @1.53 GHz, hot-state), il cui divario è già decomposto in §4.

### 8.5 Caveat

Harness non omogenei (bench propri dei repo, `max_tokens` 256 vs nostro workload), context diversi (64K/256K vs cap propri), profili energetici mai documentati da nessuna delle soluzioni web (nvpmodel non dichiarato), generazioni di modello diverse (Qwen3.6/3.8 vs Qwen4), spec-decode diversi (DFlash/MTP/EAGLE-3 vs DFlash2-Agent).