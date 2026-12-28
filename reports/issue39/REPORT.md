# Issue #39 — Isolamento dell'effetto del pruning CUDA su Qwen4 (8 slot × 256K, Odino)

[English](REPORT.en.md) · **Italiano**

- **Issue**: [#39](https://github.com/xcesco/efestoai-thor-qwen4/issues/39) · milestone v1.2.2
- **Branch**: `issue-39-pruning-isolation` · **Worktree**: `/home/odino/git/wt-issue39`
- **Data esecuzione**: 2026-12-28 (vedasi `campaign.log` per la finestra UTC)
- **Host**: NVIDIA Jetson AGX Thor T5000 (tegra264), JetPack R39.2.1, 128 GB RAM
  unificata, nvpmodel 120 W — nessun cambio host.
- **Run-id campagna**: `20261228-issue39` · **Directory**: `benchmarks/results/20261228-issue39/`
- **Piano pre-esecuzione**: [`experiments/issue39/PLAN.md`](../../experiments/issue39/PLAN.md)
  (soglia di rilevanza pratica **±3%** dichiarata prima dell'esecuzione).

## 1. Domanda e disegno

La release 1.2.1 (layout C04: link statico + `nvprune` sm_110/sm_110a su
cuBLAS e cuBLASLt, strip) riportava nelle note una mediana sintetica C1 di
52,760 vs 85,056 tok/s della 1.2.0 (−38%) e TPOT a 255K +11% — ma con 3
repliche, 1 slot contro 4, linking diverso e una bimodalità DFlash2
documentata (§6.1 dell'esperimento #14; T06). Sebbene la finestra A/B quiet
della 1.2.1 avesse poi mostrato longctx neutrali entro ±2,4%, la domanda
causale restava aperta: **il decadimento è del pruning, del linking statico,
o di altro (comportamento dello speculative decoding)?**

Tre build dello **stesso identico sorgente** della 1.2.1 (stesso checkout,
stesso submodule pin `epic30/lab @ 638188b`, stesso `IMAGE_VERSION=1.2.1`,
stessi digest di base, stessa toolchain CUDA 13.5.1, stessi knob 20 SM):

| Profilo | Tag locale | LINK_MODE | PRUNE_CUBLAS | PRUNE_LT | Image ID (immutabile) |
|---|---|---|---|---|---|
| A · baseline 1.2.1 (C04) | `dev-39-a` (+ `dev-39`) | static | sm110 | sm110 | `sha256:8ccea8eb4526…` |
| B · statico senza pruning | `dev-39-b` | static | none | none | `sha256:55a151446ac2…` |
| C · dinamico senza pruning (layout 1.2.0) | `dev-39-c` | dynamic | none | none | `sha256:2e99036edd9e…` |

Confronti separati: **B vs A** = effetto della rimozione del pruning (stesso
link); **C vs B** = effetto del solo linking dinamico; **C vs A** = effetto
complessivo. Manifesto completo: `experiments/issue39/images.json`; misure
omogenee (`scripts/exp-measure-image.sh`) in
`benchmarks/results/20261228-issue39/measurements/`.

**Evidenze di build** (log in `logs/issue39-build-{a,b,c}.log`, worktree):

- A: `nvprune` eseguito su entrambe le librerie (libcublas 125,485,776 →
  85,305,680 B; libcublasLt 929,233,282 → 800,123,218 B) per sm_110 e
  sm_110a; `LINK static: LT=/static/libcublasLt-pruned.a
  CU=/static/libcublas-pruned.a`; `ldd` senza `libcublas`/`libcublasLt`
  (solo `libcudart.so.13` + di sistema); strip eseguito.
- B: nessun `nvprune`; `LINK static: LT=/static/libcublasLt.a
  CU=/static/libcublas.a` (archivi pieni); `ldd` senza libcublas.
- C: `ldd` con `libcublas.so.13` e `libcublasLt.so.13` risolti; stage
  runtime con le due `.so` (layout B00 della 1.2.0).

**Dimensioni immagini** (compressed content store; estratte in
`measurements/*/measure-du.txt`): A 383,946,498 B (~366 MiB), B 511,654,639 B
(~488 MiB), C 555,707,854 B (~530 MiB) — coerenti con i livelli 1.2.1/1.2.0.

## 2. Configurazione comune (identica per A/B/C)

- 8 slot × 262144 token (`PICO_MAX_SLOTS=8`; preflight `/metrics` per ogni
  blocco: `max_slots=8`, `max_context_tokens=262144`).
- Qwen4-35B-A3B-NVFP4; DFlash2 Agent FP8; dense FP8; KV FP8; abliteration
  subspace rank-2; Vision on; `PICO_PLE_CACHE_MB=512`.
- Knob 20 SM promossi nella 1.2.1 invariati (default compose):
  `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_QSA_VER_SPLITS=7`,
  `PICO_GDN_OPT_MASK=240150335`, `PICO_MOE_PCTAS_DN=400`,
  `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20`.
- Parametri di inferenza congelati (protocollo #26): temp 0, seed 42,
  throughput 2048-in/128-out × 50 prompt, SPEED-Bench writing/summarization
  (80 sample congelati, cap 256 out), longctx 32K/131K/255K (probe-1 cold /
  probe-2 warm, 64 out), warm-up identico (10 req throughput, 2 speedbench).
- Un solo motore di inferenza attivo alla volta: produzione ferma durante
  tutta la campagna (container `efestoai-qwen4` fermato con `docker stop`,
  non rimosso → configurazione e 4 slot originali intatti); nessun altro
  carico agentico concorrente; container candidato `issue39-candidate`
  (progetto compose `efestoai-issue39`) con mount `models/` del checkout
  principale in `:ro`.

## 3. Matrice esecutiva e pairing

10 repliche appaiate per scenario e profilo (rep 01…10). Ordine dei profili
bilanciato per replica: `[(A,B,C), (B,C,A), (C,A,B)][(r-1) mod 3]` → ogni
profilo occupa ogni posizione 10 volte (4/3/3); la pairatura è per indice di
replica. Ogni blocco (profilo × replica), in ordine fisso:

1. preflight `/metrics` + gauge DFlash2 (`preflight-acceptance.txt`);
2. `jetson_bench.py` (client congelato #26): suite `throughput`,
   `speedbench` (writing+summarization), `longctx` (32K/131K/255K),
   concorrenza 1/4/8, 1 replica — 12 unità con warm-up escluso;
3. replay agentico riproducibile: `t09_probe.py quality/claudecode/toolquality`
   (1 replica ciascuno, esiti oggettivi);
4. stress a sessioni distinte: `t08_probe.py concurrency` livello 4 e 8
   (workload `longctx_32768`);
5. snapshot RAM/swap (`t08_probe.py snapshot`: meminfo, tegrastats),
   `docker stats`, metriche post (`after-acceptance.txt`).

Tra i blocchi: recreate del candidato con l'immagine del profilo e wait
health (timeout 25 min, un retry). Tegrastats a 1 Hz per tutta la durata di
ogni blocco (`tegrastats-block.log`). Nessuna misura lenta scartata; slot
sempre 8.

**Autonomia**: orchestratore `scripts/issue39-campaign.sh` (detached,
heartbeat `status.json`, timeout per block 45 min / health 25 min / globale
960 min, trap EXIT/TERM/INT → restore) + watchdog esterno
`scripts/issue39-watchdog.sh` (restore garantito anche a orchestratore
morto). Smoke iniziale ridotto sul profilo A prima delle 30 repliche
(`smoke/`).

## 4. Statistica (regole pre-dichiarate)

Per ogni (profilo, scenario, concorrenza, fase): n, mediana, media, deviazione
standard, min/max, p5/p95, CI95 = mean ± 1.96·SEM. Differenze **appaiate**
per replica: mediana %, media, CI95. Verdetto (soglia ±3%):

- *entro la rilevanza pratica* se |Δ mediano| < 3% e n_pairs ≥ 8 e intero
  CI95 dentro [−3%, +3%];
- *guadagno* se Δ ≥ +3% con CI95 > 0; *perdita* se Δ ≤ −3% con CI95 < 0;
- *inconcludente* se n_pairs < 8 o il CI95 attraversa la soglia
  (mai "equivalente" per difetto di evidenze).

Output: `stats/` (stats_units.csv, paired.csv, bimodal.csv, acceptance.csv,
stress.csv, agentic.csv, systems.csv, images.csv, tables.md, stats.json) —
generati da `scripts/issue39-stats.py`.

## 5. Risultati

<!-- RESULTS-TABLES -->

## 6. Bimodalità DFlash2

<!-- BIMODALITY -->

## 7. Regressioni rispetto alle campagne precedenti

<!-- REGRESSIONS -->

## 8. Spazio risparmiato vs prestazioni

<!-- SIZE-PERF -->

## 9. Raccomandazione

<!-- RECOMMENDATION -->

## 10. Ripristino e conclusioni

<!-- RESTORE -->

## Limitazioni

<!-- LIMITATIONS -->

## Riproducibilità

```sh
# build (dallo stesso checkout):
./scripts/issue39-build.sh
# misure immagini:
./scripts/exp-measure-image.sh efestoai-thor-qwen4:dev-39-{a,b,c} \
    benchmarks/results/20261228-issue39/measurements/dev-39-{a,b,c}
# campagna (produzione ferma durante l'intera finestra):
SMOKE=1 nohup ./scripts/issue39-campaign.sh > logs/issue39-campaign.log 2>&1 &
./scripts/issue39-watchdog.sh <campaign-pid> benchmarks/results/20261228-issue39 &
# statistica e figure:
python3 -I scripts/issue39-stats.py
python3 -I scripts/issue39-figures.py
```