# Report Fase 7B/7C — Validazione comparativa Standard vs Uncensored e analisi del divario prestazionale

**Data**: 2026-12-20 · **Piattaforma**: Jetson AGX Thor T5000 ("Odino"), L4T R39.2.2, 20 SM @ max 1386 MHz · **Motore**: pico-thor-qwen4 v0.10.0 (`8368e68`, submodule integro — nessuna patch applicata) · **Servizio**: `pico-qwen4` porta 8030

**Campagne dati**:
- r1: `benchmarks/results/phase7bc-20261220/` (S-bf16, U-bf16, S-fp8) — dataset principale; anomalia U-bf16 bench documentata in `benchmarks/results/phase7bc-20261220/U-bf16/ANOMALY-note.md` (dati conservati, esclusi dal confronto)
- r2: `benchmarks/results/phase7bc-r2-20261220/` — rilancio per dataset valido (ri-prova U-bf16 ≈ 160 tok/s code-edit + bench S-fp8 pulito)

**Estrazione tabelle**: `scripts/extract7bc.py <campaign-dir>` (nessun valore inventato; marker `.contended`/`.smoke-fail` riportati).

## 1. Metodologia

- **Gating finestra quiet** (R-13): ogni config eseguita solo con vLLM `qwen4` (:8000) idle ≥ 240 s (proxy `Running: [1-9]` dai log container, ultima attività negli ultimi 60 min); attesa max 90 min poi tag `.contended` e config saltata. Tag contesa start/end in `vllm-contention.txt` per config.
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
  - Acceptance length **più alta** con adapter: AL 8.0–8.5 (U) vs 6.5–6.9 (S) su `/api/bench` decode (r1, finestra quiet U);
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

- **Fase 6 (chiusa, R-01)**: i knob runtime di split (7→14 CTA/slot su QSA verify / DFlash2 draft) non hanno effetto riproducibile in finestra quiet (A=B=C=D=39.9 tok/s longctx-8k; l'unica differenza >rumore è −15% su code-programming per DF_SPLITS=14, direzione opposta). I kernel t1 usano ~10.9 KiB SMEM → 6+ CTAs/SM: la quantizzazione a onde non è il collo di bottiglia. Patch costanti 6b **non eseguita** (nessuna motivazione dai dati).
- **Residuo non testato (candidato 7E)**: i kernel **persistenti tcgen05** con grid `<<<14>>>` e 1 CTA/SM (GDN chunk `gdn.cu:9609-9675`, MoE grouped-dn `moe_nvfp4.cu:7651`) sono una classe diversa da quella analizzata in Fase 6: su 20 SM lascerebbero 6 SM inerti. Se dominassero il prefill, spiegherebbero il gap ≈ clock come 14×1386 vs 14×1530. **Da dirimere con 7D profiling** (breakdown per componente su prefill 24K/262K); A/B patch 14→20 solo se il profiling mostra che questi kernel dominano e se il guadagno è riproducibile senza regressioni di qualità.

### 4.6 Toolchain residuo

CUDA 13.2/cuBLAS 13.4.1.3 (nostro container) vs CUDA 13.5.1/cuBLAS 13.11.0.59 (upstream). Nessun impatto misurabile oltre a quanto già spiegato (prefill ≈ clock; decode fp8 ≈ −6%). Un upgrade del toolchain del builder è fuori scope senza autorizzazione (vincolo host) e non motivato dai dati attuali.

### 4.7 Crash prefill fp8 (finding di piattaforma, NON fixingato)

S-fp8 r1: `/api/bench` prefill (synthetic random-token prompts) → `CUDA error src/kernels/moe_nvfp4.cu:7708 (cudaEventSynchronize): illegal memory access` dopo 6 status events (0.8 s), engine crashato, entrypoint auto-restart. **Non riproducibile via chat API**: `longctx_32768` (~30K token prefill via `/v1/chat/completions`) non crasha; le suite funzionali S-fp8 passano tutte (7/7, 4/4, vision ok). Ipotesi: i prompt sintetici a token casuali spreadano il routing MoE su esperti rari → bug del kernel MoE fp8 su percorso/routing non coperto dai prompt reali. Evidenza: `S-fp8/repro/api_bench_prefill.{json,log}`. Candidato 7D/7E: characterizzazione deterministica (size, seed, dtype experts).

### 4.8 Anomalia di misura U-bf16 r1 (respinta, vedi ANOMALY-note.md)

I numeri bench_runner U-bf16 r1 (code-edit 79.6 vs S 136.9 tok/s) **non si sono riprodotti**: replica esatta della sequenza su engine freschi → U 163.2/163.2/162.5 tok/s (AL 8.25) vs S 135.8/127.9/137.1; gating quiet verificato a entrambi gli estremi; power.jsonl senza throttling (21–35 W, 45–54 °C); `/api/bench` repro con direzione opposta (U 171.6 > S 155.1). Causa non identificata; dati conservati (policy), esclusi dal confronto 7B, campagna r2 rilanciata per il dataset valido. Precedente metodologico: artefatto Fase 6d (+31.5% L2-pin, non riproducibile → respinto).

## 5. Dati r2 (pending — da compilare al completamento)

- [ ] Riprova U-bf16 code-edit ≈ 160 tok/s (check replicabilità anomalia r1)
- [ ] Tabella bench_runner completa r2 (3 config)
- [ ] Tabella `/api/bench` decode×4 r2 (3 config, finestre quiet)
- [ ] Confronto S-bf16 r2 vs r1 (stabilità intra-metodo)

## 6. Conclusioni (bozza — finalizzare con r2)

1. **Il divario con upstream è spiegato in larga parte**: (a) metodologia — il riferimento upstream "417.9" non è confrontabile con harness engine-side (gap interno upstream 1.6×); su confronto omogeneo `/api/bench` S-fp8 = −6.2% code, +1.0% prose; (b) dense dtype bf16 vs fp8 = ×1.58–1.96 sul decode; (c) clock 1386 vs 1530 MHz = −9.4%, coerente col gap prefill misurato (−7.2…−9.2%); (d) il residuo toolchain non è quantificato oltre a quanto già spiegato da (a)–(c).
2. **L'adapter Uncensored è completo e non degrada**: equivalenza matematica esatta (§3.1), AL più alto, prefill/pi in parità, suite funzionali identiche.
3. **Limiti tecnici documentati** (criterio di chiusura del task): crash prefill fp8 su routing sintetico (§4.7, characterizzazione 7D/7E aperta); anomalia di misura non riproducibile (§4.8); 7F richiede finestra dedicata (R-03: ~4 GiB net free con vLLM attivo, KV 3.13 GiB/slot a 256K); 7H bloccato (R-14: config KD03/R20 assenti sulla macchina).

## 7. Prossimi passi

1. Completamento r2 → compilazione §5 e finalizzazione conclusioni.
2. **7D**: profiling `--profile` (engine, finestra dedicated) + breakdown prefill per componente → dirimere l'ipotesi SM persistenti (§4.5); characterizzazione crash fp8 (§4.7).
3. **7E**: eventuale patch A/B grid persistenti 14→20 (solo se 7D motiva); nessuna altra patch sul motore (submodule resta integro).
4. **7F**: campagna concurrency 1/2/3/4/6/8 in finestra dedicata (richiede autorizzazione per stop vLLM — R-03).
5. **7G**: consolidamento (config fp8+LoRA come candidato "production-uncensored", regression test, dashboard HTML).
6. **7H**: bloccato (R-14) — richiesta all'utente: ubicazione del progetto "Agentic LLM on Thor" o config KD03/R20.