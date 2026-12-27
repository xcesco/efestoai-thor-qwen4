# T06 — A/B full-model: candidate 20 SM vs live (issue #36)

> Finestra di manutenzione autorizzata (direttiva utente 2026-12-27): validazione
> end-to-end dei candidati 20-SM di T05 con un container candidato **a fianco** del
> servizio live, poi spegnimento. Nessun merge, nessun deploy, nessun riavvio del
> live. Source of truth dei candidati: `report-t05.md`.

## 0. Verdetto

<!-- TODO: una riga — promote / keep / no-promote + delta dominante -->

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

<!-- TODO 3.1: tabelle join baseline×candidate (parser gen_t06_tables.py):
     TTFT p50, TPOT p50 ms, tok/s con cv e rep valide; C4 estensioni;
     delta vs baseline rimesata E vs denominatori #26 (§3.0). -->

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

<!-- TODO verdict: una riga + tabella per candidato con delta e motivate. -->

## 5. Regressioni e caveat attesi

- `PICO_DF_SPLITS=10` appiattisce il picker B-aware del patch `fcb4430`
  (whitelist S=10): la regressione B=8/511 (+9.96%) misurata in T05 potrebbe
  emergere a C4/C8 — da evidenziare, non mediare via.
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
- **Figure**: delta per metrica (TTFT/TPOT/tok-s, C1/C4/C8, longctx) con palette
  validata T05 — TODO con i dati.

## 7. Limitazioni

1. **Contesa asimmetrica**: la sessione Claude Code transita su `:8000` per
   tutta la finestra (baseline) mentre il candidate non ha altro traffico;
   evidenza: load pesi 722.24 s vs 431.97 s in T01 (1.67×). Le metriche del
   baseline sono leggermente sovrastimate in latenza (più lavoro per request).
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
- Dati grezzi: `benchmarks/results/20261227-t06-ab{,-cand,-c4,-cand-c4}/`
  (summary.json/csv + runner.log per run).
- Immagine candidate: `efestoai-thor-qwen4:1.2.0-rc1` (build locale, non pushata);
  env file `/tmp/candidate.env` (rigenerabile dall'inspect del live).
- Rollback: image `1.0.1` (ferma, intatta).