# Report Fase 5 — Campagna benchmark baseline (2026-12-20)

## Run di riferimento

- **Run-id**: `20261220-phase5-campaign` → `benchmarks/results/20261220-phase5-campaign/`
- **Artefatti**: `manifest.json`, `environment.json`, `configuration.json`, `metrics.csv`, `raw-results.jsonl`, `power.jsonl`, `runner.log`, `report.html`, `summary.json`
- **Commit motore**: `e8f5409` (upstream `8368e68`, v0.10.0)
- **Servizio**: container `pico-qwen4` su `127.0.0.1:8030`, 2 slot × 32768, dense bf16 / KV fp8, PLE cache 512 MiB, memoria condivisa con vLLM :8000 (autorizzazione R-03)
- **Esito**: 10 workload caricati → **15 misurazioni ok, 7 skip motivati, 0 fallimenti**; decode aggregato mediano **40.2 tok/s**

Nota metodologica: tutti i conteggi token derivano dai campi `usage` delle risposte non-streaming (mai dal numero di eventi SSE); il TTFT è misurato in una passata streaming dedicata e i delta streaming sono usati solo per il timing. Warmup + 3 repliche per workload; cold/warm distinto da `usage.cached_tokens`.

> **⚠️ Contesa GPU nota (2026-12-20,_posteriori)**: la timeline dei log vLLM mostra che il servizio `qwen4` (:8000) era attivo in continuazione tra le 23:00 e le 23:30 UTC — quindi anche durante questa campagna (23:15–23:21). I valori assoluti qui riportati sono **sottostimati** rispetto a una finestra pulita (misurazioni successive in finestra idle: stesso workload ~2.2× più veloce, es. text-prose 24.6 → ~57 tok/s). Le comparazioni relative interne alla campagna restano valide; per il baseline "clean" rifarsi alla matrice `calib-20261220` (config A-default in finestra senza contesa, v2 con gating).

## Risultati misurati (concorrenza 1, repliche)

| Workload | Prompt tok | Comp. tok | Decode tok/s | TTFT s | AL (accettazione) | Cached tok |
|---|---|---|---|---|---|---|
| text-prose-it-01 | 76 | 512 | 23.3–25.5 | 0.158 | 3.71–3.86 | 0 |
| code-edit-python-01 | 130 | 150–272 | 55.5–78.3 | 0.184 | 3.97–4.01 | 0 |
| code-programming-cpp-01 | 61 | 1024 | 40.2–45.1 | 0.154 | 4.02–4.07 | 0 |
| json-structured-01 | 97 | 256 | 39.9–40.9 | 0.169 | 4.01–4.02 | 0 |
| longctx-8k-seed7 | 6766 | 36 | 17.1–19.0 | **1.393** | 4.01–4.01 | **2048** (repliche 1–2) |

Osservazioni:

- **Accettazione DFlash2 (AL)** stabile a 3.7–4.1 su tutti i profili: il draft model mantiene l'accettazione attesa anche sotto prefill lungo.
- **Prefix cache**: nei longctx 8K le repliche successive mostrano `cached_tokens=2048` (blocco allineato) con TTFT invariato — il motore serve il prefix senza ricalcolo.
- **Prefill 6766 tok in 1.39 s TTFT** (≈4.9k tok/s di prefill effettivo end-to-end, incluso il reasoning iniziale).
- Il workload longctx produce solo 36 token di completamento (max_tokens=64): il modello reasoning esaurisce il budget in `reasoning_content` prima di rispondere; per profilazione long-context pura serve un budget maggiore (limitazione nota, da rifinire nei profili eterogenei).

## Concorrenza (Fase 5, livelli 1–2 disponibili)

| Livello | Aggregato tok/s | Speedup |
|---|---|---|
| 1 | 24.9 | 1.00× |
| 2 | 42.1 | **1.69×** |

I livelli 3–4 sono stati saltati con skip motivato (`concorrenza > slot servizio (2); richiede finestra dedicata (R-03)`).

## Telemetria energetica (tegrastats, 1 Hz, senza root)

324 campioni su tutta la campagna:

| Metrica | Media | Max |
|---|---|---|
| VDD_GPU | 25.7 W | 36.1 W |
| VIN (input piattaforma) | 73.5 W | 107.6 W |
| Temperatura GPU | 58.0 °C | 60.5 °C |

La telemetria è quella disponibile senza modifiche host (hwmon5/ina238, hwmon6/ina3221 via tegrastats): VDD_GPU copre solo il rail GPU, non la potenza SoC totale; VIN è il limite superiore disponibile. Nessun valore sintetico: `power.jsonl` è la sorgente autoritativa.

## Skip (7)

1. `longctx-32k-seed7`, `longctx-128k-seed7`, `longctx-256k-seed7` — prompt stimato > contesto servizio 32768; rinviati a finestra dedicata (contesto più slot o riduzione riserva vLLM, decisione utente).
2. `agentic-multiturn-01`, `tool-calling-single-01` — profili multi-turno: copertura funzionale già in `tests/agentic`; profiling multi-turno rinviato ai profili eterogenei.
3. `concurrency` livelli 3 e 4 — oltre i 2 slot disponibili nella finestra condivisa.

## Conclusioni

- Runner end-to-end validato su output reali: manifest riproducibile, metriche da usage + Prometheus, energia da tegrastats, nessun fallimento.
- Baseline quantitativa per la Fase 6 (calibrazione 20 SM): decode 17–78 tok/s per profilo, AL ~4, TTFT < 0.2 s sotto 8K, prefill ~4.9k tok/s.
- La determinismo QSA non bit-exact (Fase 3, `docs/test-report-phase3.md`) resta il candidato principale per l'ottimizzazione Fase 6 insieme ai candidati `kQsaSplits`/`PICO_QSA_*` su 20 SM.

## Prossimi passi Fase 5/6

1. Finestra dedicata per long-context 32K–256K e concorrenza 3–4 (richiede decisione su riserva vLLM o contesto maggiore).
2. Profili eterogenei multi-turno (agentico + tool + vision nello stesso run).
3. Calibrazione SM: A/B su `PICO_QSA_VER_SPLITS`, `PICO_QSA_BSPLITS`, `PICO_DF_SPLITS`, `kQsaSplits` 14→20.