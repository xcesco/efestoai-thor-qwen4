# Report dei test long-context (32K–256K) — 2026-12-20

## Obiettivo

Misurare prefill (TTFT) e decode a profondità 32K–256K su Jetson AGX Thor T5000,
chiudendo il residuo di Fase 5 ("long-context rinviato a finestra dedicata", R-03)
e rispondendo alla richiesta utente: è possibile testare con 256K di contesto?

## Configurazione

- Servizio: `1 slot × 262144 ctx`, kv=fp8, dense=bf16, DFlash2-Agent attivo (AL 5.3)
- Slot VRAM: **3.13 GiB** (riportato dall'engine al boot); MemAvailable host ~32.5 GiB
- Bind 0.0.0.0:8030 (autorizzazione utente 2026-12-20, commit `f68b387`)
- vLLM `qwen4` (:8000) **non toccato**; campagne in finestra senza contesa (R-13)

## Metodologia

Due campagne con gating quiet-window rigoroso (stessa metodologia di `calib-v3b/v3c`:
vLLM idle ≥ 240 s prima dell'avvio, abort se non raggiunta in 90 min):

1. `longctx-20261220-171103` — workload 32K e 128K (256K saltato dall'estimatore chars/4)
2. `longctx2-20261220-172219` — workload 213K (file `longctx_262144_seed7_p25`, conteggio reale)
   e 256K vero (nuovo `longctx_255000_seed7_p25`)

Entrambe con tag quiet iniziale/finale e `vllm-activity.txt` vuoto (0 righe di attività
vLLM nella finestra): **misurazioni pulite, non contese**.

Repliche: 1 warmup (cold) + 3 measure (warm, prefix cache) + 1 TTFT streaming per workload.
Generazione: 53–64 token, temperature=0, seed=7 (deterministico).

### Calibrazione conteggio token (sonde, `longctx-calib-20261220/`)

L'euristica chars/4 del generatore **sovrastima ~23%** per questo filler:

| Workload | caratteri | stima chars/4 | **token reali (usage engine)** |
|---|---|---|---|
| `longctx_262144_seed7_p25` | 1.049.066 | 262.266 | **212.945** |
| `longctx_255000_seed7_p25` (nuovo, cpt=4.93) | 1.260.277 | 255.634 | **256.025** |

`approx_tokens` dei workload corretti con i valori misurati; generatore con nuova opzione
`--chars-per-token` (default 4.0, calibrato 4.93 per questo filler). Il 256K vero
(256.025 + 64 gen + margine 8) rientra in 262.144 con ~6K di headroom.

## Risultati (finestra senza contesa)

| Profondità | prompt tok | cold end-to-end | TTFT warm (97% cache) | decode stimato* | needle |
|---|---|---|---|---|---|
| 32K | 26.882 | 3.75 s | 0.60 s | ~118 tok/s | — |
| 128K | 106.959 | 15.73 s | 0.42 s | ~116 tok/s | — |
| 213K | 212.945 | ~25.7 s† | 0.94 s | ~70–81 tok/s | 4/4 |
| **256K** | **256.025** | **35.33 s** | **1.27 s** | **~85 tok/s** | **3/3 + warmup** |

\* decode = (wall − TTFT)/(token−1) dalle righe measure/ttft; campione 53 token, approssimazione.
† warmup del workload 213K con prefix cache parziale (22.528 token condivisi col workload
precedente, stesso seed): cold puro stimato ~26–27 s.

### Prefill: quasi lineare, ~7–8.5K tok/s

Throughput cold calcolato per profondità: 32K ≈ 8.1K tok/s, 128K ≈ 7.0K, 256K ≈ 7.4K.
Nessuna esplosione quadratica: la scalatura lineare è coerente con QSA (attention sparsa
a indicizzazione) + GDN (RNN lineare). **TTFT cold a 256K ≈ 34–35 s**; con prefix cache
al 96.8% (prompt ripetuto) scende a **1.27 s**.

### Decode a profondità

Da ~116–118 tok/s a 32–128K a ~70–87 tok/s a 213–256K: degradazione ~1.4–1.6× alla
profondità massima (costo di indicizzazione QSA su KV più grande). 213K e 256K sono
internamente compatibili entro il rumore del campione (~0.6 s di decode per run).

### Correttezza funzionale

**Needle recall 7/7** su tutti i run con contenuto generato (codice esatto
`ZULU-7-7902699B`, needle in posizione relativa 0.25 a 256K di profondità): il modello
richiamà il segreto correttamente a piena profondità.

### Energia (telemetria tegrastats, campagna 2)

- VDD_GPU: media 48.6 W, max 53.8 W (vs ~21.5 W a riposo)
- VIN: media 97.5 W, max 169.2 W
- GPU: media 54.0 °C, max 59.9 °C

## Risposta alla domanda utente

**Sì**: 256K di contesto funziona, con questi numeri — TTFT cold ~35 s (1.3 s con cache),
decode ~85 tok/s, recall del needle 7/7, slot VRAM 3.13 GiB, nessuna pressione di memoria
ostativa (32.5 GiB liberi).

## Stato del servizio e rollback

Il servizio è lasciato in `1 slot × 262144` (`.env` locale). Per tornare al profilo
di produzione 2×32K: `PICO_MAX_SLOTS=2`, `PICO_MAX_CONTEXT=32768` in `.env` +
`docker compose up -d --force-recreate pico` (~30 s).

## Evidenze

- `benchmarks/results/longctx-20261220-171103/` (campagna 1: 32K/128K, quiet)
- `benchmarks/results/longctx2-20261220-172219/` (campagna 2: 213K/256K, quiet)
- `benchmarks/results/longctx-calib-20261220/` (sonde di calibrazione token)
- Commit: `a2ce774` (script), `52514b2` (calibrazione), `02548ad` (campagna 1)