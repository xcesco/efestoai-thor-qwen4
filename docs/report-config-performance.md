# Report configurazioni eseguite e performance — pico-qwen4-jetson-thor

**Data**: 2026-12-20 · **Piattaforma**: Jetson AGX Thor T5000 ("Odino") · **Modello**: Qwen4-35B-A3B-NVFP4 + DFlash2-Agent

> Tutti i numeri di questo report derivano da output reali salvati in `benchmarks/results/`
> (regola 6 di AGENTS.md). Indicazione evidenza per sezione alla fine.
>
> **Nota aggiornativa (2026-12-21)**: il servizio è passato alla porta **8000** con
> **API key attiva** — Pico ha sostituito il vLLM `qwen4` (cut-over;
> `docs/switchover-qwen4-pico-20261221.md`). I riferimenti di questo report a :8030 e
> «senza API key» sono fotografici dello stato del 2026-12-20.

---

## 1. Piattaforma

| Componente | Valore |
|---|---|
| SoC | NVIDIA Jetson AGX Thor T5000 (teggra264, Blackwell SM110, **20 SM**) |
| Memoria | 122.7 GiB unificati (LPDDR5X) |
| Software | L4T R39.2.2, driver 595.113, CUDA 13.2 (host) |
| Energia | profilo **120W** (invariato su richiesta utente; nvpmodel = modifica host, non autorizzata) |
| Coesistenza | container vLLM `qwen4` (:8000) attivo per tutto il periodo (servizio Tantalo, **mai toccato**) |

## 2. Configurazioni eseguite

### 2.1 Profilo servizio corrente (in esecuzione)

```
pico-qwen4 --model /models/Qwen4-35B-A3B-NVFP4 \
  --dflash2 /models/Qwen4-35B-A3B-DFlash2-Agent \
  --dense-dtype bf16 --kv-dtype fp8 \
  --max-slots 1 --max-context 262144 \
  --serve-http --host 0.0.0.0 --port 8030 \
  --alias qwen4-35b-a3b --web-dir /opt/pico/web
```

| Parametro | Valore | Note |
|---|---|---|
| Slot / contesto | **1 × 262144** | profilo long-context (test 2026-12-20) |
| Slot VRAM | **3.13 GiB** | riportato dall'engine al boot |
| Bind | **0.0.0.0:8030** | autorizzazione esplicita utente 2026-12-20 (override regola 2 AGENTS.md); rollback: `PICO_BIND=127.0.0.1` in `.env` + recreate |
| API key | **assente** | rischio accettato e documentato (chiunque in LAN può usare GPU e console, incluso Unload) |
| dtype | dense=bf16, kv=fp8 | configurazione validata |
| PLE cache | 512 MiB (RAM host) | default 2048 ridotto per memoria condivisa (R-03) |
| DFlash2 | **attivo** (drafter nativo BF16, 754 MB) | DDTree auto (N=12 solo); AL 3.6–6.7 per workload |
| Knob runtime | tutti ai **default upstream** | esito negativo 6c/6d: nessuna ottimizzazione riproducibile (vedi §5) |

### 2.2 Profilo di produzione (configurazione validata in Fase 4–6, ripristinabile)

| Parametro | Valore |
|---|---|
| Slot / contesto | 2 × 32768 |
| Slot VRAM | 1.57 GiB |
| Bind | 127.0.0.1:8030 (originale) |

Reversibile in ~30 s: `PICO_MAX_SLOTS=2`, `PICO_MAX_CONTEXT=32768`, `PICO_BIND=127.0.0.1` in `.env` + `docker compose up -d --force-recreate pico`.

### 2.3 Artefatti

| Artefatto | Dimensione |
|---|---|
| Immagine runtime Docker | **1.35 GB** estratta (556 MB compressa), senza Python/PyTorch |
| Checkpoint NVFP4 (11 shard) | 44 GB su disco |
| Drafter DFlash2-Agent | 754 MB |
| Pesi a runtime (VRAM) | 23.71 GiB (load da safetensors in 2.6 s con page cache calda) |

## 3. Performance — baseline (finestra senza contesa, `calib-20261220-v2/A-default`)

**Aggregate: 91.0 tok/s** (mediana su 15 misurazioni, 0 fallimenti). Misurazioni pulite: vLLM idle ≥ 240 s.

| Workload | decode tok/s (mediana) | range 3 repliche | TTFT (s) | AL |
|---|---|---|---|---|
| code-edit-python-01 | **129.7** | 115.6–136.7 | 0.085 | 6.5–6.7 |
| code-programming-cpp-01 | 92.5 | 91.0–99.0 | 0.075 | 4.4–4.6 |
| json-structured-01 | 94.1 | 84.4–107.4 | 0.077 | 4.2–4.3 |
| text-prose-it-01 | 55.4 | 49.4–57.5 | 0.070 | 3.6–3.8 |
| longctx-8k-seed7 | 39.9* | 39.9 | 0.620 | 4.2 |

\* end-to-end su 36 token generati (prefill-dominato), non decode puro.

**Concorrenza** (text-prose-it-01, finestra senza contesa): c=1 → 57.1 tok/s; c=2 → **96.8 tok/s aggregati (1.69×)**, per-stream 48.4 / 54.1 tok/s.

**Banda di rumore** (quantificata in 6c con controllo A-vs-F): ±5% decode / fino +12% AL su 3 repliche → segnali sotto ~10% non risolvibili a N=3; le campagne ad alto N usano 9 repliche.

## 4. Performance — long-context 32K–256K (finestre quiet, 2026-12-20)

Profilo 1 slot × 262144 (slots 3.13 GiB). Dettaglio: `docs/test-report-longctx.md`.

| Profondità | prompt (tok, misurati dall'engine) | cold end-to-end | TTFT warm (cache ~97%) | decode stimato | needle |
|---|---|---|---|---|---|
| 32K | 26.882 | 3.75 s | 0.60 s | ~118 tok/s | — |
| 128K | 106.959 | 15.73 s | 0.42 s | ~116 tok/s | — |
| 213K | 212.945 | ~25.7 s | 0.94 s | ~70–81 tok/s | 4/4 |
| **256K** | **256.025** | **35.33 s** | **1.27 s** | **~85 tok/s** | **3/3 + warmup** |

- **Prefill quasi lineare** ~7–8.5K tok/s da 32K a 256K (nessuna esplosione quadratica: QSA sparsa + GDN lineare)
- **Prefix cache**: TTFT cold 256K ≈ 35 s → **1.27 s** a prompt ripetuto (96.8% cache hit)
- **Decode a profondità**: ~118 tok/s (≤128K) → ~85 tok/s (256K), degradazione ~1.4×
- **Needle recall 7/7**: codice esatto `ZULU-7-7902699B` a posizione 0.25, 256K di profondità
- **Calibrazione token**: euristica chars/4 sovrastima ~23%; fattore reale 4.93 chars/token per il filler (sonde in `longctx-calib-20261220/`)

## 5. Stabilità e funzionalità

| Test | Esito | Dettagli |
|---|---|---|
| API suite | **7/7 PASS** | `api-test-20261220-164605` |
| Agentiche (tool call, multi-turno) | **4/4 PASS** | `agentic-test-20261220-164610` |
| Multimodali (visione) | **3/3 PASS** | `vision-test-20261220-164622` |
| Soak #1 (150 req, finestra contesa) | **6/6 PASS** | 587 s, drift 1.03×, `stability-test-20261220-010700` |
| Soak #2 (150 req, **traffico vLLM reale**) | **6/6 PASS** | 600 s, 0 fallimenti, drift 1.03× (3.94→4.06 s), MemAvailable 31.86→31.99 GiB (nessun leak), `stability-test-20261220-164627` |
| Engine selftest | 79/79 PASS | antiloop 38/38, spec-tree PASS |

## 6. Energia (tegrastats, 1 Hz, senza root)

| Campaign | VDD_GPU med | VDD_GPU max | VIN max | GPU max |
|---|---|---|---|---|
| Baseline (10 workload) | ~21.4–22.0 W | 40.9 W | 105.9 W | 53.0 °C |
| Longctx #1 (32K/128K) | 41.7 W | 52.3 W | 116.5 W | 51.3 °C |
| Longctx #2 (213K/256K) | 48.6 W | 53.8 W | 169.2 W | 59.9 °C |

Nessuna differenza energetica rilevante tra configurazioni di knob (6c/6d): il carico è dettato dal workload, non dai knob runtime.

## 7. Ottimizzazioni provate ed escluse (Fasi 6c/6d — esiti negativi documentati)

Nessun knob runtime produce guadagno tok/s **riproducibile** su 20 SM; default upstream confermati ottimali.

| Knob | Esito | Evidenza |
|---|---|---|
| `PICO_DF_SPLITS`/`QSA_VER_SPLITS`/`QSA_BSPLITS` (Fase 6) | nessun effetto | `calib-20261220-v2/` |
| `PICO_DF2_NVFP4=1` (drafter NVFP4) | segnale B2 non riprodotto | `calib3-*` |
| `PICO_DDTREE=16` | AL +4.5–14% ma code-edit/cpp −6…−7% (verify cliff) | `calib3-*` (3 riproduzioni) |
| `PICO_MOE_FUSE_HC4=1` | nessun segnale | `calib3-*` |
| `PICO_PLE_CACHE_MB=2048` | nessun segnale (entro banda rumore) | `calib3-*` |
| Combo nvfp4+ddtree16 | **rigettata**: code-edit −53…−56% (2 run) | `calib3-*` |
| `PICO_L2_PIN_GDN`, `PICO_GDN_L2_OUTFP8`, `PICO_GDN_DEFER_M` (6d) | nessun segnale; anomalia +31.5% longctx respinta in replica | `calib3d-*`, `calib3e-*` |

## 8. Contesa GPU (R-13) e avvertenze

- Con vLLM `qwen4` attivo, i valori assoluti pico sono **pessimisti fino a ~2.2×** (misurato: stessa workload, finestra busy vs idle). La campagna Fase 5 (`20261220-phase5-campaign`, 17–78 tok/s) è sotto contesa: usare la baseline quiet §3 come riferimento.
- Tutte le campagne di questo report sono in **finestra senza contesa** verificata (gating `vllm_idle_secs` ≥ 240 s; `vllm-activity.txt` vuoto nelle evidenze).
- Servizio esposto su 0.0.0.0 **senza API key**: chiunque raggiunga :8030 da rete può consumare GPU e usare la console web (pulsante Unload incluso). *(superato dal cut-over 2026-12-21: API key attiva e porta 8000)*

## 9. Indice evidenze

| Contenuto | Percorso | Commit |
|---|---|---|
| Baseline quiet 91.0 tok/s | `benchmarks/results/calib-20261220-v2/A-default/` | `e7bf8d0` |
| Calibrazioni 6c (3 pass) | `benchmarks/results/calib3-20261220/`, `calib3-confirm-20261220/`, `calib3-highN-20261220/` | `a26fb41` |
| Calibrazioni 6d (sessione parallela) | `benchmarks/results/calib3d-20261220/`, `calib3e-20261220/` | `4132974`…`4c9db08` |
| Long-context 32K/128K | `benchmarks/results/longctx-20261220-171103/` | `02548ad` |
| Long-context 213K/256K | `benchmarks/results/longctx2-20261220-172219/` | `9cc2bdb` |
| Sonde calibrazione token | `benchmarks/results/longctx-calib-20261220/` | `52514b2` |
| Stabilità (2 soak) | `benchmarks/results/stability-test-20261220-*` | `9f1bbb3`, `ce8881d` |
| Ri-validazione post-6d sotto traffico | `benchmarks/results/{api,agentic,vision,stability}-test-20261220-16*` | `ce8881d` |
| Report dettagliati | `docs/test-report-phase{3,4,5,6,6c,6d}.md`, `docs/test-report-longctx.md`, `docs/test-report-stability.md` | — |

## 10. Aperti (decisioni utente)

1. Profilo servizio: mantenere 1×256K o tornare a 2×32K (o entrambi documentati)
2. API key per il servizio esposto su 0.0.0.0
3. Concorrenza 3–4 e profili multi-turno/eterogenei (richiede finestra dedicata, R-03)
4. Fase 7: confronto vLLM (richiede config KD03/R20 del progetto "Agentic LLM on Thor")
5. Profilo energetico >120W (modifica host, richiede autorizzazione esplicita)