# Architettura del banco di misura — Epic #30 (20 SM)

Epic #30 / T01. Ramo `epic30/lab`. Data: 2026-12-27.

## 1. Principio

Il banco misura **singoli kernel** del modello (non il modello completo):
nessuna seconda istanza del modello, nessun riavvio del servizio live
(`efestoai-thor-qwen4:1.1.0`, 8 slot, 256K). Ogni TU del lab fa
`#include` del `.cu` della famiglia (accesso a template e statiche interne)
e linka gli `.o` delle dipendenze cross-TU (tipicamente `dense.o`).

## 2. Componenti

```
experiments/20sm/
  Makefile            build: *.o upstream (dense, hc4) + binari lab
  lab/lab_util.cuh    nucleo di misura (riusato da tutti i lab)
  lab/lab_df2.cu      banco DFlash2 (T04, già attivo: smoke T01)
  lab/lab_gdn.cu      banco GDN            (T02 — attivo)
  lab/lab_moe.cu      banco MoE            (T03 — attivo)
  lab/lab_qsa.cu      banco QSA            (T04 — attivo)
  lab/lab_lm.cu       banco LM Head        (T04 — attivo)
  runner/run_lab.sh   runner con lock GPU e monitoraggio servizio
  results/<RUN_ID>-<famiglia>/   CSV + manifest + log
  docs/kernel-inventory.md        mappa assunzioni 14 SM
  build/              artefatti (non tracciati)
```

### lab_util.cuh (namespace `lab`)

- `DeviceInfo` — `cudaGetDeviceProperties` + `cudaDeviceGetAttribute`
  (clock): hardware **misurato**, mai assunto.
- `gpu_warmup(ms)` — burn di banda (64 MiB) per il ramp-up del clock Thor
  (senza, la prima misura è ~3× più lenta: anomalia osservata nello smoke).
- `bench(fn, warmup, reps, ...)` — CUDA events per rep; mediana/mean/sd/cv;
  `cv_limit=0.10` marca `contaminato=true` se la varianza è alta (es.
  interferenza del servizio live).
- `ab_bench` — A/B in **ordine alternato** (inverso su rep dispari), delta
  delle mediane, equivalenza numerica A-vs-B con tolleranze esplicite.
- `compare_f32/bf16` vs riferimento host fp32 e tra varianti.
- `fill_f32/fill_bf16` (mt19937, seed fissi) — tensori deterministici.
- `mem_gate` — fail-closed: MemAvailable/SwapFree da `/proc/meminfo` +
  `cudaMemGetInfo`; esce con codice 3 se il budget è sotto soglia.
- `Csv` + `write_manifest` — CSV una riga per (variante, rep) con tag;
  manifest JSON con SHA ramo, pin upstream, proprietà device, versione nvcc.

### runner/run_lab.sh

`run_lab.sh <df2|gdn|moe|qsa|lm> [args...]`:

1. `flock` sul lock GPU (`.gpu-lock`) — serializzazione fra lab (exit 4).
2. Health check servizio prima/dopo + snapshot `pico_qwen4_requests_total`
   e gauge da `/metrics` (Bearer da `.env`): il monitoraggio usa lo stesso
   servizio che ospita questa sessione Claude Code.
3. Gate host (MinAvail ≥ 8 GiB, SwapFree ≥ 4 GiB → exit 3).
4. `make build` (log in `build.log`), poi binario con `--csv/--manifest/
   --sha/--branch`.
5. Campionatore in background: `/metrics` + `tegrastats` ogni 2 s
   (`activity.log`, `tegrastats.log`).
6. Output in `results/<RUN_ID>-<famiglia>/` (RUN_ID = timestamp UTC).

## 3. Protocollo di misura (contratto T02–T04)

1. **Riferimento di correttezza**: host fp32 che ricalcola il kernel
   (stessa semantica di maschera/finestra), tolleranze assolute+relative
   dichiarate e stampate nel CSV (`tol_ref_*`).
2. **A/B**: variante baseline (default v0.14.0) vs candidati; `--ab S1,S2`
   per ordine alternato; **≥ 5 rep valide** per configurazione (criterio
   epic: ≥ 5, default 7); scarto cv > 10% → run marcato contaminato.
3. **Candidato valido** ≥ **5% di miglioramento riproducibile** della
   componente (mediana A/B con ordine alternato, non un singolo rep).
4. **Precisione invariata**: nessuna modifica a dtype/accumulazione; la
   correttezza si verifica vs riferimento e vs baseline (tol `tol_ab_*`).
5. **Dati grezzi preservati**: CSV + manifest + log per ogni run; niente
   file sovrascritti (RUN_ID univoco).
6. Occupancy dichiarata via `--occupancy` (`cudaOccupancyMaxActiveBlocksPerMultiprocessor`),
   risorse da `build/ptxas/*.ptxas.log`.
7. **Recupero clock dopo il riferimento host** (lezione T04/qsa, 2026-12-27):
   il reference host fp32 lascia la GPU idle per secondi → il clock Thor
   cala → il bench (warm-up ~ms) misura a clock basso (shkv: 2.1× più lento
   con cv stretto, quindi non evidente dal solo cv). Fix in `lab_qsa.cu`:
   `lab::gpu_warmup(150)` dopo il ref e prima del loop di bench. Il regime
   warm è quello rappresentativo della produzione (i layer QSA seguono
   back-to-back nello step di verify). I run senza ref (tree, modalità A/B)
   non ne sono toccati — sempre validi; le run isolation che provano la
   diagnosi: `results/20261227T134715Z-qsa` (no-ref, 0.3187/0.3117 ms) vs
   `…134716Z` (con-ref, 0.6633/0.6479 ms).
8. **CSV: config pipe-separated**: le stringhe di configurazione nei CSV
   usano `|` come separatore interno (`surf=t1|B=8|pos0=4097|S=10`) per
   mantenere pulite le 15 colonne {family,config,variant,kind,rep,ms,
   median_ms,mean_ms,sd_ms,cv,min_ms,max_ms,reps_valid,reps_total,
   contaminated}; il precedent `lab_df2.cu`/`lab_lm.cu` usa virgole
   dentro config → colonne shiftate (estrazione awk più difensiva).
   Estrazione canonica qsa: `awk -F, '$4=="stats" && $3 ~ /^[0-9]+$/ {print $2,$3,$7,$10*100,$13,$14,$15}'`.
9. **Collisione RUN_ID** (fix `run_lab.sh`, 2026-12-27): RUN_ID ha
   risoluzione al secondo; due run consecutivi nello stesso secondo
   condividono il direttorio e il secondo troncava CSV/manifest del primo
   (campagna A/B qsa: 5 run → 4 direttori; il run t1 B=1/511 perse i
   propri dati, recuperati con re-run `…135751Z`). Fix: suffisso `r2`,
   `r3`, … se il direttorio esiste già.

## 4. Stato smoke (T01) — `results/smoke-t01/`

- lab-df2 buildato e PASS: B=1, pa=2047, blk=8, seed 42.
- S=7 (default batch) vs S=14: mediana 0.0431 vs 0.0373 ms (**−13.5%**);
  B=4 A/B: 0.0495 vs 0.0445 ms (−10.1%); B=8 A/B (5 rep): 0.0523 vs
  0.0519 ms (−0.8%, parità) — dati grezzi in `results/smoke-t01/` e
  `results/20261227T114813Z-df2/`.
- Correttezza vs riferimento host: PASS (max|Δ| = 1.95e-3 ≤ toll).
- Equivalenza varianti: PASS (max|Δ| = 9.8e-4).
- Occupancy: split1_batch 3 block/SM; split2 12 block/SM.
- Manifest con SHA ramo `epic30/lab` e pin upstream `5a127b9` (v0.14.0).

## 5. Contratto per i prossimi banchi

| Banco | Issue | Firma d'ingresso (dal codice upstream) | Knob da barrare |
|---|---|---|---|
| `lab_gdn.cu` | #32 | `run_gdn_chunk64_tiled(...)` (gdn.cu:9216+) con conv_w=nullptr | `PICO_GDN_OPT_MASK` 240674623 (wave1_2p5, 14 CTA) vs 240150335 (V2, 32 CTA); contesti 8K–256K via multi-chunk |
| `lab_moe.cu` | #34 | `k_moe_nvfp4_gate_up/down_nosmem_v8_persist` (moe_nvfp4.cu:3210+); prefill: `run_moe_prefill_tcgen05_nvfp4` mode 9 | `PICO_MOE_PCTAS_GU/DN` 280/336/400/480 + `PICO_MOE_WARPS_DN`; stage prefill `--prefill --pt 256,1024,2048 --pfctas 12,14,16,18,20` (router+topk preparati dal banco come in moe_forward; knob `g_moe_m9_*` in-process e `PICO_MOE_M9_TC_CTAS`) |
| `lab_qsa.cu` | #33 | path split t1 (qsa.cu:7701) e `PICO_QSA_VER_SPLITS` (qsa.cu:20880) | `kQsaSplits` 14→20; `kQsaSplitsT1` 28→40 (con coerenza whitelist/scratch) |
| `lab_lm.cu` | #33 | `k_fp8_lmhead_mma_n128<MT,EPI>` via `kLmPersistBlocks` (dense.cu:1727) | 56 vs 60/80 (stride+buffer+merge coerenti) |

Regole condivise: ogni banco esce con (a) CSV+manifest, (b) verdetto
per-kernel ≥ 5% / < 5%, (c) limitazioni esplicite (budget memoria, interferenza
servizio, cv), (d) riga nel report comparativo T05 (#35).

**Stato (2026-12-27): tutti e quattro i banchi attivi.** Esiti in
`kernel-inventory.md` §3.1–3.4. Run canonici QSA (reps 7, clock warm):
t1 `results/20261227T134953Z-qsa`, shkv `…134955Z-qsa`, tree `…134535Z-qsa`;
A/B (reps 9): `…134611Z`/`…134612Z`/`…134613Z`/`…134614Z` + `…135751Z`
(t1 B=1/511, re-run post-collisione RUN_ID); sanity post-patch `…135806Z`.
Run canonici LM head: sweep `…125744Z-lm`, A/B `…125830Z`, conferme 15-rep
`…125946Z`/`…125950Z`, default-rule/reduced `…130226Z`. Run isolation
clock-drop: `…134715Z`/`…134716Z`. I direttori superseded (low-clock
`…134240Z`/`…134529Z`/`…134530Z`) e smoke (`…133951Z`/`…134221Z`/
`…134231Z`) sono preservati per il protocollo dati grezzi ma non citati
negli esiti.