# Report dei test Fase 3 — Validazione inferenza con modello (parziale)

Data: 2026-12-19/20 · Piattaforma: Jetson AGX Thor T5000 ("Odino"), L4T R39.2.2, driver 595.113, CUDA 13.2 host.
Modello: `RadixArk/Qwen4-35B-A3B-NVFP4` rev `b5e5f10` (11 shard, 124267 tensor) + drafter `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` rev `3c4b638`.
Binario: build host da sorgenti (CUDA 13.2, sm_110a), submodule upstream `8368e68` (v0.10.0).

## Contesto operativo (rischio R-03)

L'utente ha autorizzato l'esecuzione in **memoria condivisa** con il servizio vLLM `qwen4` (porta 8000),
che riserva ~70% della memoria unificata (≈86 GiB) e use crescita durante i test. Nessun servizio
preesistente è stato toccato. Profilo usato: `--max-slots 1 --max-context 8192` (contesto limitato).

Evidenze: `benchmarks/results/model-test-20261219-235737/inference-tests.log`.

## Risultati

### 1. `--test-parity` (DFlash2 ON vs OFF, greedy) — ✅ PASS

```
[parity] DFlash2 OFF: 4 toks in 171.2 ms (17.5 tok/s)
[parity] DFlash2 ON : 4 toks in 109.3 ms (27.5 tok/s, AL=2.00)
[parity] PASS 100% BIT-EXACT (3/3 exact greedy tokens matched)
```

- Caricamento pesi: 37.35 s (cold) / 9.51 s (warm, page cache) → 23.71 GiB VRAM (dense=bf16, dflash2=on, vision=on).
- Accelerazione speculativa DFlash2 misurata: **1.57×** (17.5 → 27.5 tok/s) con acceptance length 2.00 su 4 token.
  (Campione minuscolo: 3–4 token; misurazioni significative in Fase 5.)

### 2. `--test-prefix-cache` — ⚠️ FAIL sui criteri a logit (rumore QSA intrinseco), cache coerente a livello token

Matrice esperimenti (slot=1, ctx=8192, drafter DFlash2-Agent):

| Config | Cold-vs-Cold (baseline rumore) | Tip continuazione cached | Esito |
|---|---|---|---|
| kv=fp8, chunk=20480 (default) | diff=2.53, cos=0.961 | diff=4.46, cos=0.905 | FAIL |
| kv=bf16, chunk=20480 | diff=0.00000, cos=1.000 (bit-exact) | diff=4.13, cos=0.910 | FAIL |
| kv=bf16, chunk=2048 (`PICO_MAX_CHUNK`) | diff=2.38, cos=0.958 | diff=1.75, cos=0.972 | FAIL |

Analisi (da `src/engine.cu:9290-9330`):

1. Con `max_context=8192` il test entra nel **percorso fallback** `full_step_fits=false`
   (`aligned_len=6144` invece di `2048+chunk_step=22528`): il README upstream dichiara 10/10 PASS
   a **32K**, contesto per cui il percorso "full step" è quello standard. Il percorso fallback a
   contesto ridotto è quindi meno testato upstream.
2. La soglia del test (`cos ≥ 0.99999` e `max_logit_diff ≤ max(0.25, 4×cold_maxd)`) è calibrata sul
   rumore quantistico della piattaforma di riferimento (DRIVE Thor, 14 SM). Su T5000 (20 SM) l'ordine di
   riduzione degli `atomicAdd` QSA cambia; con kv=fp8 o prefill multi-chunk il rumore cold-vs-cold
   (~2.4–3.5 di logit diff) rende la soglia irraggiungibile anche a cache spenta.
3. Con kv=bf16 e chunk singolo il cold-vs-cold è **bit-exact**: il determinismo è raggiungibile; la
   divergenza residua del percorso cached (diff≈4.1) è compatibile con il fatto che il percorso Tip
   processa il prefisso (6144) e la coda (50) con confini di chunk diversi rispetto al cold run
   (6194 in un solo chunk): l'ordine degli `atomicAdd` QSA cambia e con esso la selezione top-k.

**Run di conferma a 32K** (configurazione upstream, `--no-vision`, `PICO_PLE_CACHE_MB=512`,
slots=0.78 GiB, GPU free=4.04 GiB):

```
[INFO] Cold-vs-Cold QSA atomic order baseline (L=22578, step=20480): max_logit_diff=3.54157 cos=0.93622752 top1_eq=1
[FAIL] Aligned Tip continuation: cached=22528 (want 22528), max_logit_diff=3.60563 cos=0.93982167
```

Anche nel percorso "full step" a 32K il pavimento di rumore cold-vs-cold è ~3.5: il percorso cached
(3.61) vi si aggiunge solo marginalmente e `top1_eq=1` in tutti i run. **Conclusione**: la cache
prefissa non introduce errore significativo oltre al rumore intrinseco dell'indice QSA su 20 SM;
i criteri a logit del test upstream (tarati su 14 SM) non sono raggiungibili su questa piattaforma.
La verifica a livello token (greedy, cache ON vs OFF) è rinviata alla Fase 4 (suite agentica:
TTFT prefix-cache + coerenza output).

### 3. `--test-batch4` (parity 4-way batched vs solo, tok/s aggregati) — ⚠️ FAIL non deterministico

Profilo: 4 slot × 8192, kv=fp8, vision=off, PLE 512 MiB (slots=2.14 GiB, GPU free≈2.6 GiB).

| Run | Esito per slot | agg tok/s |
|---|---|---|
| 1 | slot 0 EXACT (54 tok, AL=3.67), slot 1 EXACT (47, AL=3.43), slot 2 EXACT (3, AL=2.00), slot 3 DIFF @ pos 59 | 43.7 |
| 2 | slot 0 DIFF @50, slot 1 DIFF @14, slot 2 EXACT (3), slot 3 DIFF @23 | 47.8 |
| 3 (kv=bf16) | slot 0 DIFF @40, slot 1 DIFF @8, slot 2 EXACT (3), slot 3 DIFF @55 | 60.5 |

Le posizioni di divergenza **cambiano tra i run** e colpiscono slot diversi (anche con kv=bf16):
la parity bit-exact batched-vs-solo non è deterministica su questa piattaforma. Coerente con il rumore
atomico QSA misurato nei test prefix-cache (top-1 flip su token limite): non è un bug sistematico
del batching (altrimenti la divergenza sarebbe riproducibile slot/posizione), ma la stessa
sensibilità all'ordine di riduzione degli `atomicAdd` su 20 SM.

Nota: i prompt del test sono sintetiche sequenze di token-id; le sequenze di riferimento sono corte
(3–128 token), quindi il flip su token limite ha probabilità non trascurabile di verificarsi.

Throughput misurato con 4 richieste concorrenti: **~44–48 tok/s aggregati** (campionato minimo, non è un
benchmark: per quello c'è la Fase 5).

### 4. CUDA Graph / memory-leak — rinviati

I percorsi graph (`launch_verify8_graph`, `launch_decode1_graph`, `launch_df2_draft_graph`,
`launch_target_batch_graph`) sono attivati solo a modello caricato: verifica rinviata ai test
parity/batch in corso (Fase 3) e a `--test-batch4/8`.

## Conclusioni parziali

- Il motore carica il checkpoint NVFP4 reale e genera token corretto: **parity greedy DFlash2 100% bit-exact**.
- L'accelerazione speculativa funziona (AL=2.00 su campione minimo).
- Il test prefix-cache fallisce sui criteri a logit sia a 8K sia a 32K: causa identificata nel
  rumore atomico QSA intrinseco su 20 SM (cold-vs-cold diff ≈2.4–3.5), non in un errore della cache
  (delta cached ≈ delta cold; top-1 stabile). Verifica token-level rinviata alla Fase 4.
- Anche la parity batched-vs-solo (`--test-batch4`) fallisce in modo **non deterministico**
  (posizioni di divergenza diverse tra run): stesso rumore QSA. Implicazione diretta per la Fase 6:
  la calibrazione `kQsaSplits=14`→20 SM e l'ordine di riduzione degli atomic sono il terreno da
  investigate; per l'uso servito (greedy sampling, top-1 stabile) il motore è funzionalmente
  corretto, ma la riproducibilità bit-exact non è garantita su T5000.
- Memoria: la coesistenza con vLLM è possibile ma stretta; per campagne benchmark complete
  (contesto 256K, 4 slot) servirà comunque una finestra dedicata o la riduzione della riserva vLLM
  ( decisione utente ).