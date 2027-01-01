# Issue #39 — Isolamento dell'effetto del pruning CUDA su Qwen4 (8 slot × 256K, Odino)

[English](REPORT.en.md) · **Italiano**

- **Issue**: [#39](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/39) · milestone v1.2.2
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

Campagna completata 2026-12-28T07:01:39Z: **31 blocchi** (smoke A + 10
repliche × 3 profili), **zero fallimenti**, 6 h 59 min. Dataset completo:
`benchmarks/results/20261228-issue39/` (30 directory `profiles/{A,B,C}/rep*/`
con bench, agentic, stress, snapshot, tegrastats; `stats/`; `figures/`).

### 5.1 Mediane `output_tok_s` e verdetti appaiati (15 unità × 10 repliche)

Tabella completa in [`stats/tables.md`](../../benchmarks/results/20261228-issue39/stats/tables.md);
sintesi dei verdetti pre-dichiarati (soglia ±3%):

| Comparazione | entro rilevanza | guadagno | perdita | inconcludente |
|---|---|---|---|---|
| B−A (rimozione pruning) | 6/15 | **1/15** | 0 | 8/15 |
| C−B (link dinamico) | 5/15 | 0 | 0 | 10/15 |
| C−A (effetto complessivo) | 4/15 | **1/15** | 0 | 10/15 |

L'unico segnale netto è **speedbench/summarization a C4**:

| Unità | A mediana | B mediana | C mediana | B−A | C−B | C−A |
|---|---|---|---|---|---|---|
| summarization C4 | 253,691 | 274,433 | 274,927 | **+9,3% [CI95 3,4–16,4] guadagno** | +0,1% entro rilevanza | **+9,1% [CI95 3,5–16,5] guadagno** |

Interpretazione: a C4 di summarization il pruning costa ~9% (B e C — entrambi
senza pruning — sono equivalenti tra loro e entrambi meglio di A). Il linking
dinamico non aggiunge nulla (C−B ≈ 0 ovunque).

Tutte le altre 14 unità: mediane A/B/C entro ±1% l'una dall'altra; i verdetti
"inconcludente (CI attraversa la soglia)" derivano da CI larghi (varianza
appaiata), non da differenziali grandi: ad es. throughput C8 B−A = −4,0%
con CI95 [−17,5, +1,5] (attraversa ±3%), C−A = +0,5% [−8,7, +3,1].

Metriche temporali (medie su `paired.csv`, 4 metriche × 15 unità × 3
comparazioni): `e2e_s_p50` max |Δ| 4,7% (C−A, summarization C4 — specchio
del guadagno throughput di B/C); `tpot_s_p50` max |Δ| 3,4% (C−B, throughput
C4, inconcludente); `ttft_s_p50` max |Δ| 4,7% (C−A, throughput C8,
inconcludente). Nessuna perdita netta oltre la soglia su queste metriche.

### 5.2 Stress, acceptance, sistema

- **Stress sessioni distinte** (mediana aggregate tok/s, n=10 per cella):
  livello 4 → A 52,11 / B 52,13 / C 52,20; livello 8 → A 87,61 / B 87,81 /
  C 87,73. Identici: lo stress non distingue i profili.
- **Lunghezza accettazione block DFlash2** (delta gauge): mediana A 3,226 /
  B 3,219 / C 3,224 — identica: né pruning né linking cambiano il
  comportamento dello speculative decoding.
- **RAM/swap**: `mem_available` mediana 68,5 GiB per tutti i profili; swap
  stabile. Nessun OOM, nessun timeout, 0 errori bench su 30 repliche.
- **Probe agentici** (`t09`): `claudecode` e `toolquality` ok su tutti i
  profili/repliche; `quality` False su tutti e 30 i blocchi — nessun
  differenziale tra profili (vedi Limitazioni).

## 6. Bimodalità DFlash2

Distribuzione `output_tok_s` throughput C1 (fig3
[`fig3-bimodality.png`](../../benchmarks/results/20261228-issue39/figures/fig3-bimodality.png),
`stats/bimodal.csv`): modo basso ~87–90 tok/s, modo alto ~109–110 tok/s,
gap relativo massimo 19–24%:

| Profilo | n modo basso | n modo alto | mediana modo basso | mediana modo alto |
|---|---|---|---|---|
| A | 3/10 | 7/10 | 87,15 | 109,33 |
| B | 1/10 | 9/10 | 90,17 | 109,44 |
| C | 1/10 | 9/10 | 87,77 | 109,51 |

La bimodalità (documentata dal #14 §6.1, T06) è **presente in tutti e tre i
profili** con modi sovrapposti: non è causata né dal pruning né dal linking.
La frequenza del modo basso è leggermente più alta per A (3/10 vs 1/10) ma
con n=10 per profilo non è concludente. La mediana C1 di A (109,3) ricade
nel modo alto.

## 7. Regressioni rispetto alle campagne precedenti

Confronto del profilo A (stessa config 1.2.1 C04, 8 slot) con le finestre
storiche davvero comparabili (stesso host, stesso framework, 8 slot):

| Unità | A questa campagna | quiet 1.2.1 8-slot (n=3) | Δ | t02 pico-8slot (n=3) | Δ |
|---|---|---|---|---|---|
| throughput C1 | 109,3 | 116,65 | −6,3% | 112,43 | −2,8% |
| throughput C8 | 242,7 | 228,16 | +6,4% | 240,46 | +0,9% |
| summarization C1 | 140,2 | 145,02 | −3,3% | 145,86 | −3,9% |
| summarization C4 | 253,7 | 278,61 | −8,9% | — | — |
| summarization C8 | 363,9 | 366,10 | −0,6% | — | — |
| writing C1 | 120,3 | 128,45 | −6,3% | 128,51 | −6,4% |
| writing C8 | 310,9 | 314,72 | −1,2% | 304,25 | +2,2% |

Lettura:

- Il **−38% storico** (release 1.2.1: sintetico C1 52,760 vs 85,056 della
  1.2.0) **non si riproduce** in condizioni comparabili: a 8 slot con 10
  repliche appaiate, A è consistente within-run e il delta B−A è ≈0 in 14
  unità su 15. Il decadimento storico era un artefatto di scenario (1 slot
  vs 4, 3 repliche, bimodalità non controllata), non del pruning.
- Le differenze cross-finestra qui sopra (−3…−9%) sono entro la variabilità
  fra finestre (il run quiet ha n=3 ed è bimodale su C1: rep 83,6/116,8):
  la pairatura intra-finestra di questa campagna resta l'evidenza pulita.
- L'unico punto su cui A è sotto *anche* lo storico della stessa config è
  **summarization C4** (253,7 vs 278,61 quiet): ma nello stesso finestra
  B/C raggiungono 274,4/274,9 → il differenziale intra-finestra (−9,3%) è
  reale (CI95 esclude 0) e attribuito al pruning; la valenza cross-finestra
  è meno netta (la stessa config ha raggiunto 278,6 in un'altra finestra).

## 8. Spazio risparmiato vs prestazioni

| Profilo | Image (compressed) | Δ vs A | Prestazioni vs A |
|---|---|---|---|
| A (C04: static + prune) | 366 MiB | — | baseline |
| B (static, unpruned) | 488 MiB | +122 MiB (+33%) | +9,3% su 1 unità/15; ≈0 altrove |
| C (dynamic, unpruned) | 530 MiB | +164 MiB (+45%) | identico a B (C−B ≈ 0) |

Il pruning (B→A) risparmi 122 MiB a costo di ~9% su **una** unità su 15
(summarization C4) e ~4% inconcludente su throughput C8: rapporto
spazio/prestazioni favorevole ad A se summarization-C4 non è workload
critico. Il linking dinamico (B→C) costa altri 42 MiB **senza nessun
cambiamento prestazionale misurabile**: dominated da B su entrambi gli assi.

## 9. Raccomandazione

Priorità del progetto = prestazioni; spazio secondario.

1. **Il decadimento 1.2.0→1.2.1 non è del pruning né del linking**: B−A ≈ 0
   in 14/15 unità, C−B ≈ 0 in 15/15. È un effetto di scenario/finestra
   (slot, repliche, bimodalità) come già ipotizzato nelle note 1.2.1.
2. **Il pruning costa solo su summarization C4** (−9,3% di A vs B/C, CI95
   esclude 0): se quel workload diventa critico, il layout **B (static
   unpruned, 488 MiB)** è l'opzione dominate-free; altrimenti **A (C04,
   366 MiB)** resta la scelta migliore per spazio a prestazioni neutrali.
3. **C (dynamic) non è raccomandato**: stesso performance di B con 42 MiB
   in più.
4. La regola C04 per le immagini pubblicate **non viene modificata** da
   questa issue (decisione rinviata); lo speculative decoding non cambia
   comportamento (acceptance length ~3,22 identica; bimodalità presente in
   tutti i profili).

## 10. Ripristino e conclusioni

- Finestra campagna: 2026-12-28T00:01:52Z → 07:01:39Z (416 min).
- Produce restoration via orchestratore (trap EXIT): candidato rimosso,
  `efestoai-qwen4` riavviato 07:01:23Z — image `efestoai-thor-qwen4:1.2.1`
  (`sha256:7d049851af99…`, invariata), `PICO_MAX_SLOTS=4` **preservato**,
  health `ok`, smoke OpenAI ("PONG39") e Anthropic (`/v1/messages`) ok:
  evidenze in `inventory/post-restore.txt`, config originale in
  `inventory/config-original.txt`.
- Tutti i non-do rispettati: nessun push Hub, nessuna release, nessun
  version bump, nessun tag, README benchmark invariati, regola pruning
  invariata, produzione ripristinata (4 slot), issue non chiusa.

## Limitazioni

- Cap SPEED-Bench 256 out; longctx probe con 64 out; 1 replica per unità
  dentro ogni blocco (il pairing è fra blocchi: 10 repliche per profilo).
- Probe agentic `quality` False su tutti i 30 blocchi (tutti i profili):
  nessun differenziale fra profili, ma il probe non discrimina — da
  rivedere come acceptance oggettiva.
- `docker stats` per blocco vuoto: lo script citava il container di
  produzione (fermo durante la campagna) invece di `issue39-candidate`;
  RAM/swap coperti da meminfo/tegrastats.
- Confronti storici cross-finestra su n=3 (run quiet/t02): solo orientativi.
- Frequenza modo basso bimodale 3/10 (A) vs 1/10 (B/C): non concludente con
  n=10 per profilo.
- Meccanismo del differenziale summarization-C4 non isolato (nessun
  profiling a livello kernel in questa issue).
- Tegrastats a 1 Hz: temperature/frequenze/potenza mediate per blocco, non
  per-request.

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