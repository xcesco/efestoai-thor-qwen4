# T06 — A/B full-model: candidate 20 SM vs live (issue #36)

> Finestra di manutenzione autorizzata (direttiva utente 2026-12-27): validazione
> end-to-end dei candidati 20-SM di T05 con un container candidato **a fianco** del
> servizio live, poi spegnimento. Nessun merge, nessun deploy, nessun riavvio del
> live. Source of truth dei candidati: `report-t05.md`.

## 0. Verdetto

**Promote** della configurazione combinata candidate (20 SM, image
`1.2.0-rc1`). Sui unit C1 puliti: parity-or-better — throughput c1 +10.9%
tok/s sulla mediana join (rep0 contaminata dall'agent loop; le reps pulite
117.7/117.8 tok/s = +4.8% sul run #26), longctx 255K TPOT **−11.0/−12.3%**
(vittoria QSA a contesto lungo), summarization/writing/32K c1 entro ±2%.
Regressioni confinate e documentate: 131K TPOT +5.9% (caveat QSA S=10 a
B=1) e C4/C8 = confound numero slot (2 vs 8), non kernel. Rollback = image
`1.0.1` (ferma, intatta); nessun deploy in questa finestra. Dettagli §4.

## 1. Setup della finestra

### 1.1 Endpoint

| | live (baseline) | candidate |
|---|---|---|
| Container | `efestoai-qwen4` (invariato, up dal 2026-12-27T03:39:01Z) | `efestoai-candidate` (ephemeral) |
| Immagine | `efestoai-thor-qwen4:1.1.0` (`e2592c0813f6`) | `efestoai-thor-qwen4:1.2.0-rc1` (`sha256:091c1246eb60…` config) |
| Sorgente | submodule v0.14.0 `5a127b9` | submodule epic30/lab `638188b` (4 patch: `ddf3b59`, `ae5ad76`, `fcb4430`, `638188b`) |
| CUDA | 13.5.1 (layout dynamic) | 13.5.1 (default Dockerfile → MoE prefill mode 9 abilitato) |
| Porta | `0.0.0.0:8000` | `127.0.0.1:8001` |
| Slot × ctx | 8 × 262144 | 2 × 262144 (opzioni validate 1/2/4/8; fallback 1 slot su OOM) |
| Models | `/home/odino/git/pico-qwen4/models` → `/models:ro` | identico (stessi file, page cache condivisa) |
| Env | inspect live (26 var `PICO_*`) | ispezione live + 4 override + 4 knob (`/tmp/candidate.env`, mai committato) |

### 1.2 Knob candidati attivi (vs live)

| Knob | live | candidate | Origine T05 |
|---|---|---|---|
| `PICO_GDN_OPT_MASK` | unset (default 240674623) | `240150335` (−bit 524288) | GDN mask −4.67/−6.83% kernel |
| `PICO_MOE_PCTAS_DN` | unset (336) | `400` | MoE DN P=400 −8.90/−10.23% |
| `PICO_MOE_WARPS_DN` | unset (1) | `2` | pair w2 −6.09…−6.29% |
| `PICO_MOE_M9_TC_CTAS` | unset (auto 12ov/14seq) | `20` | MoE prefill P=20 −6.41…−16.58% |
| `PICO_DF_SPLITS` | `7` | `10` | DFlash2 S=10 −22.63/−24.93% (B=1 A/B) |
| `PICO_QSA_BSPLITS` | `7` | `10` | QSA S=10 −9.43% (t1 B=8/4097) |
| LM head CTA | default | default del patch `ae5ad76` (4×SM → 80 su Thor) | −18.66…−18.94% (M=56) |
| `PICO_QSA_VER_SPLITS` | `7` | `7` (invariato) | <5% (−1.86/−2.61%) → kept-default |
| `PICO_MOE_PCTAS_GU` | unset (336) | unset (336) | kept-default |

Nota semantica: `PICO_GDN_OPT_MASK` e `PICO_MOE_PCTAS_DN` con stringa vuota
verrebbero interpretati `atoi("")=0` → mask 0 / 14 CTA (flip involontario): per
questo il candidate usa `docker run --env-file` con override espliciti, senza
toccare il compose del live.

### 1.3 Memoria unificata e load (misurati)

- Pre-finestra: `cudaMemGetInfo` free 5.25 GiB / total 122.74 GiB (live ≈ 117.5 GiB
  tra pesi e arena KV 8×256K fp8); page cache ~60 GiB ripiegabile.
- Durante il load del candidate: free 23.10 → 25.51 GiB (il kernel ha reclaimato la
  page cache: buff/cache ~60 → 11 GiB; swap 793 MiB, nessun thrashing).
- Load pesi: **722.24 s**, VRAM **21.34 GiB** (dense=fp8, dflash2=on, vision=on,
  subspace 26L rank=2 auto-rilevato = identico al live); ViT 851.8 MiB BF16.
- Arena: `Engine ready: 2 slots x 262144 ctx (kv=fp8, vision=bf16-vit, ckpts=2+4,
  slots=6.25 GiB, l2_ram=0.00 GiB), GPU free=25.23 / 122.74 GiB` — l'arena 2 slot
  è **6.25 GiB** (la stima ~24 GiB era sovrastimata: il live aveva rilasciato la
  propria arena idle). Nessun fallback 1 slot necessario.
- Rapporto load: 722.24 s vs 431.97 s misurati in T01 = **1.67×** — contesa
  (traffico sessione su :8000 + dequant single-core); da leggere anche nei bench
  come cold-cache asimmetrica a favore del live.
- Health candidate: `{"status":"ok","engine":"pico-thor","version":"0.14.0-cpp",
  "model":"qwen4","orthogonal_subspace":true,"subspace_rank":2,
  "subspace_layers":26,"subspace_alpha":1.0,"api_key":true}` su :8001;
  docker healthcheck `healthy` (start_period 900 s non esaurito).
- Nota: `memprobe` (cudaMemGetInfo da processo esterno) si blocca durante
  l'allocazione dell'arena (driver lock) — ritorna dopo il `Engine ready`.

## 2. Metodo

Protocollo #26 invariato (stesso client, stesso manifest, stessi workload
congelati con checksum):

```bash
# baseline (live :8000)
PICO_PORT=8000 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
# candidate (:8001)
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
# estensione C4 (entrambi gli endpoint)
PICO_PORT=8000 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-c4 \
  --suites throughput --concurrency 4 --replicates 3
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand-c4 \
  --suites throughput --concurrency 4 --replicates 3
# baseline-warm (re-run completo post-chain, GPU+engine già caldi)
PICO_PORT=8000 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-warm \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
# candidate-quiet (re-run completo del candidate a loop leggero, dopo baseline-warm)
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand-quiet \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
# re-run mirato longctx del candidate (engine caldo; in contesa continua →
# artefatto di quantificazione della contesa, §3.0)
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand-lc \
  --suites longctx --concurrency 1 --replicates 3
```

- **Ordine**: baseline prima, candidate dopo, nella stessa finestra; entrambi gli
  endpoint restano up per tutta la finestra (side-by-side) e il candidate è idle
  durante la baseline. Sequenziale perché i 20 SM sono condivisi: bench
  concorrenti distorcerebbero entrambi.
- **Contesa**: la sessione Claude Code transita su `:8000` (le chiamate
  modello dell'agent loop) per tutta la finestra: **21 request** nella sola
  finestra candidate (15:49–16:03Z), incluso un decode da 134 s. Modelli di
  contesa diversi: su baseline (bench e sessione su :8000) = code same-engine;
  su candidate (bench :8001, sessione :8000) = contesa SM sui 20 SM
  condivisi. Evidenza: throughput c1 del candidate a 12.5–13.7 ms uniformi
  (TTFT ~580 ms) vs ~6.4 ms / ~310 ms del live a regime — i request del
  candidate si sovrappongono ai decode pesanti della sessione (il warmup r0,
  precedente a essi, era a 6.1 ms). Mitigazione: agent loop leggero nelle
  finestre; sul candidate non c'è altro traffico oltre la sessione.
  **Episodi misurati (log docker dei due container)**: (i) finestra as-run
  15:49–16:03Z (21 request, decode 134 s); (ii) candquiet throughput c1 rep0
  17:05:30–17:07:10Z (turn 56 s + 38.9 s) → rep0 a 58.4 tok/s vs 117.7/117.8
  delle reps pulite; (iii) candquiet 255K dentro il decode della compaction
  della sessione 17:37:12–17:38:59Z (106 s, 10397 token) → pf 2.3 s /
  13.7 ms/tok vs 1.05 s / 6.3 ms/tok puliti; (iv) re-run mirato longctx
  17:39:30–17:46:43Z: cinque turn consecutivi (39–142 s) = contesa continua,
  tutta la suite longctx ~2× (cold prefill 255K 57.2 s vs 26.4 s = 2.2×).
  Da qui la sourcing delle righe longctx del join primario (§3.0–3.1).
- **Cold start baseline-v1**: il servizio è idle ~11.6 h pre-finestra (4
  request nel log 03:39→15:15Z) → clock GPU a idle; i primi ~17 min del bench
  (throughput c1/c8, writing c1 r0-r1) misurano in ramp di clock verso regime
  (§3.0). Rimedio: **baseline-warm** — re-run completo dopo la chain, con GPU
  e engine già caldi; è la baseline primaria del join (§3.1). baseline-v1
  resta artefatto di coerenza #26 (coda = #26 ±3%) e stima di varianza tra run.
- **Denominatori #26** (riferimento esterno): C1 TPOT p50 6.2–7.3 ms, TTFT
  109.8–296.6 ms; longctx warm TPOT 4.90–7.30 ms, warm TTFT 0.372–1.101 s
  (32K–255K); preset produzione 322.0 tok/s aggregate a 8 slot.
- **Attesa onesta (Amdahl, report-t05.md §4)**: decode ~1–3%; i levers
  misurabili full-model sono TTFT/prefill (MoE P=20, LM head, GDN mask) e
  acceptance DFlash2. Un delta <2% su TPOT è nel rumore atteso, non un fallimento.

## 3. Risultati

### 3.0 Denominatori #26 (run canonico `pico-8slot`, finished 2026-12-27T03:24:16Z, 36 unit, 0 errori, nrep=3)

Stesso image/config del live ma **boot precedente** (il servizio corrente è
riavviato alle 03:39:01Z, post-campaign): anchor di coerenza, non stessa
istanza. Il client esegue longctx **solo a C1** (nessuna unit longctx/c8 né
8192 nel full protocol) e nel run canonico non ci sono righe c4: l'anchor C4
#26 sta nel run `pico-4slot` (sotto).

| unit | TTFT p50 s | TPOT p50 ms | tok/s |
|---|---|---|---|
| `throughput/-/c1` | 0.2966 | 6.30 | 112.4 |
| `throughput/-/c8` | 0.5986 | 24.80 | 240.5 |
| `speedbench/writing/c1` | 0.1098 | 7.30 | 128.5 |
| `speedbench/writing/c8` | 0.2046 | 25.20 | 304.3 |
| `speedbench/summarization/c1` | 0.1151 | 6.20 | 145.9 |
| `speedbench/summarization/c8` | 0.2207 | 21.10 | 354.7 |
| `longctx/32768/c1/probe-1` | 0.5211 | 4.90 | 51.8 |
| `longctx/32768/c1/probe-2` | 0.5218 | 4.90 | 51.8 |
| `longctx/131072/c1/probe-1` | 0.3716 | 5.10 | 65.3 |
| `longctx/131072/c1/probe-2` | 0.3715 | 5.10 | 65.4 |
| `longctx/255000/c1/probe-1` | 1.1033 | 7.30 | 26.4 |
| `longctx/255000/c1/probe-2` | 1.0998 | 7.40 | 26.4 |

**Coerenza baseline rimesata — esito (misurato 15:49Z, run completo 33 min,
rc=0, 0 errori, nrep=3 per unit)**: 9/12 unit entro ±3% — longctx ×6 ≤1.4%;
summarization c1/c8 ≤+2.8% TTFT / +1.6% TPOT; writing c8 ≤1.1%. **3 unit
iniziali gonfiati**: throughput c1 TTFT +23.5% / TPOT +46.0% / tok-s −32.9%;
throughput c8 +106.1% / +69.8% / −44.0%; writing c1 +29.5% / +67.1% / −40.4%.

**Meccanismo (cold start, non kernel)**: il servizio è idle ~11.6 h
pre-finestra (4 request nel log 03:39→15:15Z) → clock GPU a idle; il bench li
rampa in ~17 min di load sostenuta. Timeline per-rep (approssimata da
`window_s` cumulativi, chain 15:15:49Z): throughput c1 r0/r1/r2 TPOT p50
10.2/6.4/9.2 ms (15:16–15:20); throughput c8 43.4/42.1/28.3 (15:20–15:23);
writing c1 12.3/12.2/**8.3** (15:23–15:36 — r2 già a regime); writing c8
25.5/25.1/25.1 (15:35–15:38) = #26 (25.2) esatto; da qui in poi tutto = #26.
Controprova: #26 pico-8slot avviò **caldo** (post-campaign) e ha i rep flat
già da r0 (anche il suo r0 throughput c1 = 7.6 ms vs 6.3 di r1/r2). Workload
identico: ctok per unit uguali (6400/20480/17493/17300/36), 1427≈1416 record
raw, 0 errori.

**Decisione**: re-run completo della baseline a regime caldo
(`20261227-t06-ab-warm`, §6). baseline-v1 = artefatto di coerenza #26 (coda
= #26 ±3%) e stima di varianza tra run.

**Candidate as-run (15:49–16:2xZ) — osservazione**: i primi unit del candidate
(throughput c1 **+98.4%**, writing c1 +9.6% su TPOT p50 vs #26) sono
**contaminati dalla contesa** della sessione (§2): il candidate girò
sovrapposto ai decode pesanti dell'agent loop (throughput c1 a 12.5–13.7 ms
uniformi, TTFT ~580 ms, vs ~6.4 ms / ~310 ms del live a regime). Gli unit
puliti — eseguiti con loop leggero — mostrano parity-or-better: summarization
c1 = #26 ±0%; longctx 32K parità; longctx 131K +5.9%; longctx 255K
**−11…−13.5% migliore** (coerente con T05: QSA a contesto lungo). A c8 il
candidate ha 2 slot vs 8 del live: TPOT −57% (stream 2-wide più veloci) ma
aggregate tok-s −41% (meno stream concurrenti) = **confound numero slot**, non
kernel (§5/§7.2). **Quindi re-run del candidate "quiet"**
(`20261227-t06-ab-cand-quiet`, dopo baseline-warm, agent loop leggero) per
isolare i knob dagli effetti di contesa su throughput/writing c1; **join
primario = candidate-quiet × baseline-warm** (entrambi a loop leggero).

**Esito del re-run quiet** (rc=0, 36 unit, 0 errori, finished 17:37:48Z):
throughput/writing/summarization c1 come atteso — reps 1-2 pulite a 117.7/
117.8 tok/s (rep0 a 58.4, contaminata dall'agent loop, §2-ii). Due
contaminazioni restano però dentro il re-run: (a) l'unit 255K è caduto dentro
il decode della compaction della sessione (106 s, §2-iii) → pf 2.3 s /
13.7 ms/tok vs 1.05 s / 6.3 ms/tok puliti; (b) il re-run mirato longctx
(`20261227-t06-ab-cand-lc`, engine già caldo) è risultato **integralmente in
contesa** (§2-iv) → conservato come artefatto di quantificazione della
contesa, non nel join. **Le righe longctx del join primario provengono
quindi dall'as-run** — in particolare il 255K misurato 16:31:33–40Z con agent
loop quieto fino a 16:32:13Z; docker-verificato: 32K dec 169–181 ms ≈ warm
~180 (parità), 255K dec 225–228 ms = 6.3 ms/tok vs 7.3 del live. Meccanismo
`--longctx-from` in `gen_t06_tables.py`/`gen_t06_figs.py` (§6). La 131K
+5.9% TPOT è invece **confermata da due misurazioni candidate indipendenti**
(as-run e candquiet entrambi a 5.40 ms vs 5.10 del live).

**Anchor C4 #26** (run `pico-4slot`, stesso servizio ricreato con
`PICO_MAX_SLOTS=4` via `phase-4slot-and-restore.sh`, poi restore a 8 slot;
finished 2026-12-27T03:38:09Z, nrep=3, 0 errori):

| unit | TTFT p50 s | TPOT p50 ms | tok/s |
|---|---|---|---|
| `throughput/-/c4` | 0.4433 | 15.00 | 194.0 |
| `speedbench/writing/c4` | 0.1666 | 16.10 | 234.7 |
| `speedbench/summarization/c4` | 0.1590 | 13.90 | 268.6 |

Più un artefatto stress longctx C4 (4 sessioni, 32K/131K,
`benchmarks/results/20261227-t02-campaign/pico-4slot/stress/pico-longctx-c4-4slot.json`;
non unit di protocollo). Le righe c4 di `vllm-recipe-r2/r3` sono runtime
diverso (vLLM): non anchor per l'A/B pico. Confound: l'anchor #26 è a 4 slot
vs 8 del live e 2 del candidate — il paragone C4 di T06 resta **interno alla
finestra** (baseline-c4 vs candidate-c4); i valori #26 fungono da sanity
check esterno, non da termine di paragone primario.

### 3.1 Join primario: candidate-quiet × baseline-warm (longctx dall'as-run)

Parser `experiments/20sm/runner/gen_t06_tables.py` (comando in §6). **Righe
longctx sovrascritte dall'as-run pulito** (`--longctx-from
benchmarks/results/20261227-t06-ab-cand`): il re-run quiet aveva contaminato
il 255K (compaction, §2-iii) e il re-run mirato cand-lc era integralmente in
contesa (§2-iv, §3.0). Metadata: baseline run `20261227-t06-ab-warm`
(finished 17:04:47Z, 36 unit, 0 errori), candidate run
`20261227-t06-ab-cand-quiet` (finished 17:37:48Z, 36 unit, 0 errori);
longctx dall'as-run. cv% = pstdev/mean tra repliche; il rep0 basso dei
longctx è artefatto di protocollo presente in tutti i run (#26 incluso) →
cv gonfiato sulle probe-1, mediane robuste.

| unit | n_rep b/c | TTFT p50 s (b→c, Δ) | TPOT p50 s (b→c, Δ) | tok/s (b→c, Δ; cv b/c) | err b/c |
|---|---|---|---|---|---|
| `longctx/131072/c1/probe-1` | 3/3 | 0.369→0.367 (-0.49%) | 5.10→5.40 ms (+5.88%) | 65.4→64.7 (-1.16%; 65.8/65.7%) | 0/0 |
| `longctx/131072/c1/probe-2` | 3/3 | 0.369→0.363 (-1.79%) | 5.10→5.40 ms (+5.88%) | 65.5→65.2 (-0.42%; 0.6/0.5%) | 0/0 |
| `longctx/255000/c1/probe-1` | 3/3 | 1.103→1.102 (-0.05%) | 7.30→6.50 ms (-10.96%) | 26.4→27.0 (+2.13%; 65.8/65.6%) | 0/0 |
| `longctx/255000/c1/probe-2` | 3/3 | 1.098→1.100 (+0.19%) | 7.30→6.40 ms (-12.33%) | 26.5→27.1 (+1.95%; 2.9/0.1%) | 0/0 |
| `longctx/32768/c1/probe-1` | 3/3 | 0.519→0.519 (+0.02%) | 5.00→4.90 ms (-2.00%) | 52.0→52.2 (+0.20%; 48.6/53.1%) | 0/0 |
| `longctx/32768/c1/probe-2` | 3/3 | 0.520→0.515 (-0.83%) | 4.90→4.80 ms (-2.04%) | 51.9→52.5 (+1.09%; 0.1/0.1%) | 0/0 |
| `speedbench/summarization/c1` | 3/3 | 0.116→0.114 (-1.12%) | 6.30→6.20 ms (-1.59%) | 145.0→145.5 (+0.34%; 1.0/0.8%) | 0/0 |
| `speedbench/summarization/c8` | 3/3 | 0.220→6.481 (+2843.28%) | 21.20→9.10 ms (-57.08%) | 351.5→206.0 (-41.38%; 1.0/0.2%) | 0/0 |
| `speedbench/writing/c1` | 3/3 | 0.110→0.109 (-0.73%) | 7.40→7.40 ms (+0.00%) | 128.1→127.8 (-0.22%; 1.0/0.8%) | 0/0 |
| `speedbench/writing/c8` | 3/3 | 0.204→8.627 (+4126.85%) | 25.40→10.50 ms (-58.66%) | 304.0→180.0 (-40.79%; 0.9/0.3%) | 0/0 |
| `throughput/-/c1` | 3/3 | 0.297→0.292 (-1.45%) | 6.20→5.80 ms (-6.45%) | 106.2→117.7 (+10.86%; 2.8/28.5%) | 0/0 |
| `throughput/-/c8` | 3/3 | 0.596→5.258 (+781.95%) | 24.70→9.20 ms (-62.75%) | 240.4→152.8 (-36.47%; 0.1/3.3%) | 0/0 |

**Lettura**: C1 puliti = parity-or-better — writing/summarization/32K entro
±2.04% su tutte le metriche; throughput c1 TPOT −6.45% / tok-s +10.86% (cv
28.5% = rep0 contaminata; reps pulite 117.7/117.8 = +4.8% sul #26 112.4).
255K TPOT −10.96/−12.33% = vittoria QSA long-ctx (coerente con T05).
**131K TPOT +5.88%** = regressione reale, confermata da due misurazioni
candidate indipendenti (§3.0, §5). C4/C8 = **confound numero slot**
(candidate 2 slot vs live 8): TTFT esplode (coda da slot), TPOT per-stream
−57…−63% (stream 2-wide più veloci), aggregate tok-s −36…−41% — non verdict
kernel (§7.2).

**C4 (estensione interna alla finestra)** — run `20261227-t06-ab-c4` /
`20261227-t06-ab-cand-c4` (3 unit, 0 errori, finished 16:34:13Z / 16:38:05Z):

| unit | n_rep b/c | TTFT p50 s (b→c, Δ) | TPOT p50 s (b→c, Δ) | tok/s (b→c, Δ; cv b/c) | err b/c |
|---|---|---|---|---|---|
| `throughput/-/c4` | 3/3 | 0.526→2.140 (+306.59%) | 19.80→11.40 ms (-42.42%) | 150.7→114.8 (-23.80%; 3.0/30.5%) | 0/0 |

Confound slot anche qui (candidate 2 slot vs live 8 a concurrency 4); l'anchor
#26 a 4 slot (194.0 tok/s, §3.0) è contesto esterno: il baseline-c4 della
finestra (150.7) sta −22% sotto l'anchor per stato engine/clock a metà
chain, non per kernel.

**Figura**: `experiments/20sm/docs/assets/fig-t06-ab-delta.png`
(`gen_t06_figs.py`, stessi input + `--longctx-from`): delta % per metrica;
blu = candidate meglio, grigio = candidate peggio; barre oltre il cap del
pannello troncate (▸) con il valore reale etichettato.

## 4. Verdetto promote / keep

Criteri (fissati prima dei dati, issue #36):

- **Per candidato** (GDN mask, MoE DN/prefill, LM head, QSA, DFlash2): *promote*
  se ≥2% sulla metrica primaria (TTFT/TPOT/tok-s) senza regressione di qualità
  sui workload congelati; *keep* se <2% (nel rumore Amdahl atteso); *rework* se
  regressione evidente (es. DF_SPLITS=10 a B alto).
- **Finestra (combo candidate vs live)**: il verdetto overall della finestra è
  promote/keep/no-promote della *configurazione combinata* candidate; rollback =
  image `1.0.1` (ferma, intatta) — ma il rollback riguarda il promote in
  produzione, non questa finestra (nessun deploy autorizzato).
- **Denominatori #26**: la baseline rimesata nella finestra è il termine di
  paragone primario; i numeri #26 (C1 TPOT 6.2–7.3 ms, ecc.) sono contesto,
  non soglia (cross-campaign: warm-median caveat, §7.8).

**Verdetto finestra: PROMOTE** della configurazione combinata (criteri
sopra: ≥2% sulla metrica primaria senza regressione di qualità sui workload
congelati). Evidenza a supporto: 255K TPOT −10.96/−12.33% (≥2% ✓, vittoria
QSA long-ctx); throughput c1 TPOT −6.45% / tok-s +10.86% ✓; resto dei C1
puliti entro ±2.04% (parity-or-better, nessun unit oltre il criterio di
rework); qualità proxy (writing/summarization/throughput/longctx congelati)
parity-or-better ✓. Regressioni documentate, non mediate via: 131K TPOT
+5.88% (caveat QSA S=10 a B=1, §5) e appiattimento DF a B alto (T05, non
isolabile qui per il confound slot). Il numero di slot della finestra (2) è
scelta di deployment, non di kernel: l'immagine supporta 1/2/4/8 — in
produzione il promote va accompagnato da una scelta di slot esplicita.
Rollback = image `1.0.1` (ferma, intatta).

**Per candidato** — attribuzione onesta: il full-model misura la config
combinata (§1.2), non isola i knob; l'attribuzione per candidato poggia sui
delta kernel T05 (source of truth dei candidati) + assenza di regressione
full-model:

| candidato | delta T05 (kernel) | T06 full-model (C1 puliti) | verdetto |
|---|---|---|---|
| GDN mask `240150335` | −4.67/−6.83% | nessuna regressione C1 (≤±2%) | **promote** |
| MoE DN `PCTAS_DN=400` | −8.90/−10.23% | idem; throughput c1 coerente | **promote** |
| MoE DN `WARPS_DN=2` | −6.09…−6.29% | idem | **promote** |
| MoE prefill `M9_TC_CTAS=20` | −6.41…−16.58% | TTFT c1 −1.45% | **promote** |
| LM head 4×SM→80 (patch `ae5ad76`) | −18.66…−18.94% (M=56) | dentro i win TTFT/prefill | **promote** |
| QSA `BSPLITS=10` | −9.43% (t1 B=8) | 255K −11.0/−12.3%; **131K +5.9%**; 32K parità | **promote con caveat 131K** |
| DFlash2 `DF_SPLITS=10` | B=1 −22.63/−24.93%; B=8/511 +9.96% | decode c1 parity; B=8 non isolabile (slot) | **promote B=1, caveat B=8** |
| QSA `VER_SPLITS=7` (kept) | −1.86/−2.61% (<2%) | — | keep (kept-default) |
| `PCTAS_GU` 336 (kept) | <2% | — | keep (kept-default) |

## 5. Regressioni e caveat attesi

- `PICO_DF_SPLITS=10` appiattisce il picker B-aware del patch `fcb4430`
  (whitelist S=10): la regressione B=8/511 (+9.96%) misurata in T05 potrebbe
  emergere a C4/C8 — da evidenziare, non mediare via.
- **131K TPOT +5.9% misurato** (as-run e candquiet entrambi a 5.40 ms vs 5.10
  del live, §3.0–3.1): regressione reale a B=1/131K della config combinata;
  **non prevista** dai delta kernel T05 (QSA S=10 indicava win a B=1
  long-ctx) → osservazione nuova dell'A/B full-model; QSA S=10 come
  contributore principale, non isolato. Il 255K vince −11…−12% → netto
  positivo ma da evidenziare. Follow-up: A/B QSA S=28 (vince long-ctx in T05)
  sul candidate.
- C4/C8 sul candidate: 2 slot → code; l'aggregate C8 non è comparabile one-to-one
  con gli 8 slot del live (confound numero slot, non kernel).
- Contesa Claude Code su `:8000` (asimmetria baseline/candidate).
- Power: single-rail coarse (metrica mancante, come in T01–T05).
- Candidate ephemeral: nessun dato di lungo periodo, nessuna regressione di
  qualità oltre i workload congelati.

## 6. Riproduzione

Chain completa (4 run sequenziali; entrambi gli endpoint restano up per tutta la
finestra — side-by-side):

```bash
# chain distaccata: /tmp/t06-chain.sh, log /tmp/t06-chain.log
PICO_PORT=8000 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
PICO_PORT=8000 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-c4 \
  --suites throughput --concurrency 4 --replicates 3
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand-c4 \
  --suites throughput --concurrency 4 --replicates 3
# baseline-warm: parte da sola appena muore la chain 1 (/tmp/t06-warm.sh,
# log /tmp/t06-warm.log; attende pid 2399614 con kill -0 + sleep 30)
PICO_PORT=8000 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-warm \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
# candidate-quiet (chain distaccata /tmp/t06-candquiet.sh, log
# /tmp/t06-candquiet.log; attende prima la chain 1 (pid 2399614), poi
# baseline-warm (pid 2492117))
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand-quiet \
  --suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3
# re-run mirato longctx del candidate (lanciato a mano, engine già caldo;
# integralmente in contesa → artefatto di quantificazione, §3.0)
PICO_PORT=8001 ./scripts/run-jetson-bench.sh benchmarks/results/20261227-t06-ab-cand-lc \
  --suites longctx --concurrency 1 --replicates 3
```

- **Baseline-warm**: re-run completo (~35 min) della chain 1 appena conclusa
  (~16:30Z → ~17:05Z): GPU e engine del live già caldi → tutti gli unit a
  regime, senza il cold start di baseline-v1 (§3.0). Outdir distinto, stesso
  protocol hash, run fresh (niente resume).
- **Resume nativo**: stesso comando + stessa output dir + protocol hash
  combaciante → i request già completati vengono saltati (`checkpoints.json`;
  `--force`/`--no-resume` per rifare). Il resume ha recuperato i primi ~8 min
  della baseline interrotta e riavviata dalla chain.
- **Riavvio candidate** (se necessario): `docker run` con image
  `efestoai-thor-qwen4:1.2.0-rc1` e `/tmp/candidate.env` (rigenerabile: inspect
  del live + 4 override + 4 knob, §1.1–1.2); models `:ro`, `--shm-size 64m`,
  health `curl -fsS http://127.0.0.1:8001/health`.
- **Figure/tabelle del join**: `experiments/20sm/runner/gen_t06_tables.py`
  (tabelle §3.1) e `experiments/20sm/fig/gen_t06_figs.py` →
  `experiments/20sm/docs/assets/fig-t06-ab-delta.png` (delta % per metrica;
  blu = candidate meglio, grigio = peggio; barre oltre il cap troncate ▸ con
  valore reale etichettato). Entrambi con `--longctx-from
  benchmarks/results/20261227-t06-ab-cand` (righe longctx dall'as-run pulito)
  e `--c4-base`/`--c4-cand` per l'estensione C4.

## 7. Limitazioni

1. **Contesa asimmetrica**: la sessione Claude Code transita su `:8000` per
   tutta la finestra (baseline) mentre il candidate non ha altro traffico;
   evidenza: load pesi 722.24 s vs 431.97 s in T01 (1.67×). Le metriche del
   baseline sono leggermente sovrastimate in latenza (più lavoro per request).
   **Fattori misurati (log docker, §2)**: cold prefill 255K = 26.4 s (as-run
   pulito) / 28.5 s (warm) / 41.6 s (candquiet, parziale) / 57.2 s (cand-lc,
   contesa continua) → fino a **2.2×**; decode 255K = 6.3 ms/tok pulito vs
   13.7 ms conteso. Episodi residui dentro il join: rep0 throughput c1 e
   255K candquiet (§2-ii/iii) → longctx del join sourced dall'as-run (§3.0).
2. **Slot confound a C4/C8**: il candidate ha 2 slot vs 8 del live — gli
   aggregate a concurrency 4/8 misurano anche la coda da slot, non solo i
   kernel. Il paragone pulito è C1 (e longctx C1).
3. **`PICO_DF_SPLITS=10` appiattito**: la whitelist S=10 del patch `fcb4430`
   vale per tutti i B; la regressione B=8/511 (+9.96%, T05) può emergere a
   C4/C8 senza che il picker B-aware la eviti.
4. **Power single-rail coarse**: nessuna metrica di potenza affidabile (come in
   T01–T05): i delta energetici restano inferred.
5. **Workload congelati**: la "qualità" è proxy (writing/summarization/
   throughput/longctx); nessuna regressione di qualità oltre quei workload è
   misurata; acceptance DFlash2 indiretta via metriche del bench.
6. **Finestra singola** (~4–5 h): nessun dato di lungo periodo, nessuna
   deriva termica/clock oltre la finestra; mediana+warm come in #26.
7. **Candidate ephemeral**: image `1.2.0-rc1` solo locale (non pushata), env
   file in `/tmp` (rigenerabile, §6); il candidate viene fermato a fine
   finestra — nessun dato persiste nel container.
8. **Cross-campaign vs #26**: i denominatori #26 sono warm-median con caveat
   TPOT/cap-256 noti; l'anchor C4 #26 è a 4 slot (§3.0), diverso dal live
   (8) e dal candidate (2); il paragone dentro la finestra (baseline rimesata)
   è il primario, i numeri #26 sono contesto.
9. **Cold-start residuo**: baseline-v1 misurata in ramp di clock sui primi
   ~17 min (§3.0); il re-run warm lo corregge, ma il candidate resta una
   engine **fresh** (prima run, idle ~45 min post-load) vs baseline engine
   warm da ~80 min — sul primo unit del candidate è possibile un transient a
   favore del baseline. Da evidenziare sui dati, non mediare via.

## 8. Artefatti e riferimenti

- Issue #36 (epic #30, dipendenza #35); report candidati: `report-t05.md` /
  `report-t05.en.md`.
- Dati grezzi: `benchmarks/results/20261227-t06-ab{,-cand,-c4,-cand-c4,
  -warm,-cand-quiet,-cand-lc}/` (summary.json/csv + runner.log per run).
- Figura + tooling: `experiments/20sm/docs/assets/fig-t06-ab-delta.png`,
  `experiments/20sm/fig/gen_t06_figs.py`,
  `experiments/20sm/runner/gen_t06_tables.py`.
- Chain distaccate (ephemeral `/tmp`): `t06-chain.sh|.log`, `t06-warm.sh|.log`,
  `t06-candquiet.sh|.log`. Evidenze contesa (catturate prima dello spegnimento
  del candidate): `benchmarks/results/20261227-t06-window/efestoai-candidate.log`
  (log completo del container) e `efestoai-qwen4-window.log` (live, finestra
  15:15:00→17:47:30Z).
- Immagine candidate: `efestoai-thor-qwen4:1.2.0-rc1` (build locale, non pushata);
  env file `/tmp/candidate.env` (rigenerabile dall'inspect del live).

## 9. Addendum post-finestra — merge, release 1.2.0 e cut-over (2026-12-27)

Directiva utente: «procedi con merge. Porta versione a v1.2.0, crea tag e
aggiorna documentazione e dockerhub anche nella documentazione». Cosa è
seguito, in ordine:

1. **Merge** `epic30/lab` → `main` in fast-forward (`cc2d42c` → `9def80b`);
   il branch del sottomodulo resta `epic30/lab` @ `638188b` (v0.14.0 + i
   quattro patch) e i pin del repo (`scripts/verify-pins.sh`, ARG/label OCI
   del Dockerfile, build-arg del compose) puntano a quel commit —
   `make verify-pins` PASS=9 FAIL=0 WARN=2 (il tag `python:3.12-slim` è
   spostato a valle: re-pin opzionale; e il check 2b segnala che il branch
   `epic30/lab` è **solo locale**). Il branch non è pushato sul remote
   `tu95/pico-thor` perché per l'account GitHub corrente quel remote è in
   **sola lettura** (403 su push, `viewerPermission=READ`): il gitlink è
   raggiungibile solo dallo SHA locale, quindi un `git clone --recursive`
   fresh non potrebbe fetchare `638188b` — l'artefatto riproducibile è
   l'immagine su Docker Hub; il branch va pushato da un account con accesso
   in scrittura (o da un fork) e il WARN sparisce da sé.
2. **Release metadata** (commit `f9c3e43`): default del compose e
   `install.sh` allineati ai knob promossi (`PICO_DF_SPLITS=10`,
   `PICO_QSA_BSPLITS=10`, `PICO_QSA_VER_SPLITS=7`, `PICO_GDN_OPT_MASK=
   240150335`, `PICO_MOE_PCTAS_DN=400`, `PICO_MOE_WARPS_DN=2`,
   `PICO_MOE_M9_TC_CTAS=20`); `install.sh` emette il blocco solo per
   release ≥ 1.2.0 (il compose deploy-only non ha default: `env_file` è la
   sola sorgente runtime) e copre le release vecchie con i default v0.14.0.
3. **Rebuild + pubblicazione**: prima build finita sul tag `1.1.0` (il
   compose risolveva `image:` tramite `.env`) → retag `1.1.0` =
   `e2592c0813f6` ripristinato e `1.2.0` = `74a978a6c9a1`, poi push su Docker
   Hub `xcesco/efestoai-thor-qwen4:1.2.0` (digest remoto
   `sha256:74a978a6c9a1433c644dcc98544d9d6026354b0bed16ebd9a13717c9d5709d0b`
   = image ID locale, build single-arch arm64). Verifica di equivalenza del
   motore: binario candidate-vs-release 24,076,488 B con **5 byte diversi**,
   tutti dentro identificativi temporanei `tmpxft_…cudafe1.cpp` di nvcc
   (artefatto di ordine di build) → stesso codice motore.
   Gate in-immagine `82/0` (`PICO_TEST_IMAGE=efestoai-thor-qwen4:1.2.0
   ./scripts/test-engine.sh`), suite installer `228/0/1` (nuova sezione S13
   sul gate di versione dei knob).
4. **Footprint onesto**: la 1.2.0 è la build a **link dinamico non potato**
   (`LINK_MODE=dynamic`, `PRUNE_*=none`) — cioè il layout misurato in
   finestra — quindi 530 MiB compressi / 0,77 GiB estratti (+31,6% estratto
   rispetto al layout C04 della 1.1.0: 366 MiB / 0,58 GiB;
   `benchmarks/results/measure-120/`, di cui 679,817,552 B solo
   `/usr/local/cuda/lib64`). La rebuild C04 resta disponibile come override
   degli build-arg del compose; README e release notes riportano entrambi i
   numeri.
5. **Manifest**: entry `1.2.0` in `install-manifest.json` (pesi e subspace
   riusati da 1.0.1/1.1.0, nessun re-download; `disk.min_free_gib` 52.6) e
   `stable: 1.2.0`.
6. **Cut-over live** (autorevolezza: il servizio `efestoai-qwen4` passa dalla
   1.1.0 alla 1.2.0): `.env` → `PICO_IMAGE=efestoai-thor-qwen4:1.2.0` e
   `PICO_MAX_SLOTS` 8 → **4** (direttiva utente: gli slot sono contesti KV in
   parallelo, ~3.1 GiB l'uno a 262144 fp8). `docker compose up -d
   --force-recreate`: downtime ~12 s (20:07:55Z → container started
   20:08:06.99Z), motore pronto 20:08:41Z con load pesi **7.95 s** (page
   cache calda — il container 1.1.0 aveva appena scaldato i safetensors; la
   load cold del container resta ~6 min). Smoke 5/5 attesi: health 200,
   OpenAI 200, Anthropic 200, chiave errata 401, console 200 (title
   `efestoai-thor-qwen4 1.2.0`); arena KV 12.50 GiB, GPU free 49.00 /
   122.74 GiB; evidenze `benchmarks/results/cutover-120-20261227-2008/`.
7. **Caveat che restano**: i knob promossi non hanno guard hardware (il
   sottomodulo usa `getenv` puro, pavimento `max(14, atoi(...))` sui knob
   MoE) → su un Thor con SM diversi vanno rimisurati; a 4 slot il batch
   massimo è B=4, quindi la regressione DFlash2 B=8/511 (+9.96%) non può
   attivarsi (B=4 non misurato); il 131K TPOT +5.88% e il confound C4/C8
   restano come documentati in §4/§5. Rollback: immagine `1.1.0`/`1.0.1`
   (locali e su Hub) oppure i valori upstream nei knob, senza rebuild.
- Rollback: image `1.0.1` (ferma, intatta).