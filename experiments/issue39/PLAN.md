# Issue #39 — Piano sperimentale (scrittura PRE-esecuzione)

Data: 2026-12-28 · Branch: `issue-39-pruning-isolation` · Worktree:
`/home/odino/git/wt-issue39` · Milestone v1.2.2.

## Domanda

La release 1.2.1 (layout C04: link statico + `nvprune` sm_110/sm_110a su
cuBLAS e cuBLASLt) mostra un decadimento prestazionale rispetto alla 1.2.0
(mediana sintetica C1 52,760 vs 85,056 tok/s, −38%; TPOT a 255K +11%) ma le
evidenze della 1.2.1 erano 3 repliche, 1 slot vs 4 slot, linking diverso e
una bimodalità DFlash2 documentata. Isolare:

1. **B vs A** — effetto della sola rimozione del pruning (stesso link statico);
2. **C vs B** — effetto del solo cambio a link dinamico (stesso "niente prune");
3. **C vs A** — effetto complessivo layout 1.2.0-style vs 1.2.1 C04.

## Build (stesso sorgente per tutti i profili)

Stesso checkout, stesso submodule pin `epic30/lab @ 638188b`, stesso
`IMAGE_VERSION=1.2.1`, stessi digest di base, stessa toolchain CUDA 13.5.1:

| Profilo | Tag locale | LINK_MODE | PRUNE_CUBLAS | PRUNE_LT | Corrisponde a |
|---|---|---|---|---|---|
| A | `dev-39-a` | static | sm110 | sm110 | baseline 1.2.1 (C04) |
| B | `dev-39-b` | static | none | none | 1.2.1 senza nvprune |
| C | `dev-39-c` | dynamic | none | none | layout 1.2.0 (B00) |

Il tag `dev-39` viene ri-puntato su A a fine build; gli **ID immutabili**
delle tre immagini sono registrata in `experiments/issue39/images.json`
(+ `images.tsv`). Misure omogenee con `scripts/exp-measure-image.sh`
(size compressa/estratta, `ldd`). Verifica nei log di build che A e B
eseguano `nvprune` per sm_110/sm_110a e che il linker usi gli archivi
ridotti (regola AGENTS.md).

## Configurazione comune (identica per A/B/C)

- 8 slot × 262144 token (`PICO_MAX_SLOTS=8`, verificato via `/metrics`).
- Qwen4-35B-A3B-NVFP4, DFlash2 Agent FP8, dense FP8, KV FP8,
  abliteration subspace rank-2, Vision on, `PICO_PLE_CACHE_MB=512`.
- Knob 20 SM promossi nella 1.2.1 invariati (default compose:
  `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_QSA_VER_SPLITS=7`,
  `PICO_GDN_OPT_MASK=240150335`, `PICO_MOE_PCTAS_DN=400`,
  `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20`).
- Parametri di inferenza congelati dal protocollo #26: temp 0, seed 42,
  throughput 2048-in/128-out × 50 prompt, SPEED-Bench writing/summarization
  (80 sample congelati, cap 256 out), longctx 32K/131K/255K (probe-1 cold /
  probe-2 warm, 64 out), warm-up identico (10 req throughput, 2 speedbench).
- Hardware: stessa macchina Odino, nvpmodel 120 W, nessun cambio host; un solo motore
  di inferenza attivo alla volta (produzione ferma); nessun altro carico.

## Matrice esecutiva

- **10 repliche appaiate** per scenario e profilo (rep 01…10).
- Ordine dei profili **bilanciato per replica**: rep r esegue i profili
  nell'ordine `[(A,B,C), (B,C,A), (C,A,B)][(r-1) mod 3]` → ogni profilo
  occupa ogni posizione 10 volte; la pairatura è per indice di replica
  (stessa finestra temporale relativa).
- Ogni blocco (profilo × replica) contiene, in ordine fisso:
  1. preflight `/metrics` (max_slots=8, ctx=262144, gauge DFlash2);
  2. `jetson_bench.py` — suite `throughput,speedbench,longctx`,
     concorrenza **1,4,8** (12 unità; longctx a C1 con probe cold/warm);
  3. replay agentico riproducibile — `t09_probe.py quality/claudecode/toolquality`
     (1 replica ciascuno);
  4. stress — `t08_probe.py concurrency` a **livello 4 e 8** (sessioni
     distinte, workload `longctx_32768`);
  5. snapshot RAM/swap/tegrastats + `docker stats` + metriche post (delta
     acceptance length DFlash2, prefix hit ratio).
- Tra i blocchi: recreate del container candidato con l'immagine del
  profilo (stesso compose, progetto `efestoai-issue39`, container
  `issue39-candidate`, porta 8000) e wait health con timeout.
- Smoke iniziale (1 blocco ridotto sul profilo A) prima delle 30 repliche.

## Soglia di rilevanza pratica (dichiarata PRIMA dell'esecuzione)

**Δ% appaiato mediano < 3%** tra due profili → "entro la rilevanza pratica"
per lo scenario considerato. Regole di dichiarazione:

- equivalence dichiarata solo se |Δ mediano appaiato| < 3% **e** n_pairs ≥ 8
  e l'intero CI 95% delle differenze appaiate è contenuto in [−3%, +3%];
- altrimenti Δ ≥ +3% → guadagno; Δ ≤ −3% → perdita;
- n_pairs < 8 o CI 95% che attraversa ±3% → **inconcludente**
  (mai "equivalente" per difetto di evidenze).

Statistiche per scenario/profifo/concorrenza: n, mediana, media, deviazione
standard, min/max, p5/p50/p95, CI 95% (mean ± 1.96·SEM), differenze
appaiate per rep con mediana e CI 95%. Nessuna misura lenta scartata; gli
slot restano 8.

## Bimodalità DFlash2

Per lo scenario throughput C1 (e in generale dove emerge): distribuzione
delle repliche per profilo, individuazione dei modi (gap massimo fra valori
ordinati), acceptance length per blocco dai gauge
`pico_qwen4_decode_verify_steps_total` /
`pico_qwen4_decode_tokens_per_step_avg` (Δ tokens-per-step per blocco).
Le repliche lente restano nella distribuzione.

## Metriche raccolte

Output tok/s end-to-end (unità e per-sessione via stress), throughput
aggregato, TTFT/TPOT/ITL/E2E p50/p95/p99, acceptance rate e mean acceptance
length DFlash2 (gauge + delta per blocco), prefix cache hit ratio
(gauge + cached_tokens per richiesta), RAM/swap (meminfo + swap nel
snapshot), CPU (docker stats), temperature/frequenze/potenza (tegrastats
per blocco), dimensioni immagini (compressa/estratta), errori/timeout/OOM
(n_error, exit code, docker events, OOM killer nel log di blocco).

## Autonomia e watchdog

- `scripts/issue39-campaign.sh`: orchestratore indipendente dall'LLM
  (nohup, detached); heartbeat in `status.json`; timeout per block
  (45 min), per health (25 min, un retry), globale (960 min); trap
  EXIT/TERM/INT → restore produzione.
- `scripts/issue39-watchdog.sh`: processo esterno che rileva la morte
  dell'orchestratore e garantisce il restore (down candidato + start
  produzione + health + smoke) anche se l'orchestratore muore.
- Restore: `docker start efestoai-qwen4` (container di produzione fermato,
  non rimosso → configurazione e 4 slot originali intatti) + health +
  smoke OpenAI/Anthropic + evidence in `inventory/`.
- La sessione Claude Code gira SU questo servizio: durante la campagna il
  modello è irraggiungibile finché l'orchestratore non ripristina.

## Output attesi

- `benchmarks/results/20261228-issue39/` (grezzi: summary.csv/json,
  raw-results.jsonl, probe, snapshot, tegrastats, metriche, inventory).
- `scripts/issue39-stats.py` → tabelle/statistiche CSV+JSON+MD.
- Figure (matplotlib) e report `reports/issue39/REPORT.md` + `REPORT.en.md`.
- Nessun cambio di default, nessun push immagine, nessuna release, issue
  non chiusa (verifica indipendente separata).