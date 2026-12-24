# Versione di riferimento del progetto — U-fp8 (7U-B/7UB-RIF) su immagine CUDA 13.5.1

**Data**: 2026-12-21 · **Stato**: designata versione di riferimento ufficiale ·
**Evidenze**: `benchmarks/results/7ub-ref-20261221/` (riferimento),
`benchmarks/results/7u-20261221/u-fp8-8slot/` (origine 7U-B),
`benchmarks/results/7e-20261221/`, `benchmarks/results/7g-20261221/`

---

## 1. Designazione

Su richiesta utente (2026-12-21), la configurazione **U-fp8** (campagna 7U-B) è
designata **versione di riferimento del progetto**. Poiché la matrice originale
7U-B era stata misurata sull'immagine precedente (CUDA 13.2.0, MoE prefill
mode 5), la campagna identica è stata rieseguita sull'immagine adottata come
default di produzione (CUDA 13.5.1, mode 9): la campagna di riferimento è
**7UB-RIF** (2026-12-21, finestra 20:23:19–20:26:35Z, rc=0).

| Elemento | Valore |
|---|---|
| Profilo compose | `production` (preset riproducibile, knob fissati) |
| Immagine | `pico-qwen4-jetson-thor:runtime` = `d88477b065d1` (CUDA 13.5.1, cuBLASLt 131100, MoE prefill mode 9) |
| Checkpoint | `RadixArk/Qwen4-35B-A3B-NVFP4` (rev `b5e5f10`) |
| Campagna di riferimento | `benchmarks/results/7ub-ref-20261221/` |
| Commit repo | `f628e77` · upstream `8368e68` (v0.10.0) |

## 2. Configurazione

Definizione completa in `docs/config-production-20261221.md`. Sintesi:

| Knob | Valore |
|---|---|
| `PICO_DENSE_DTYPE` | `fp8` |
| `PICO_KV_DTYPE` | `fp8` |
| `PICO_MAX_SLOTS` | `8` |
| `PICO_MAX_CONTEXT` | `262144` (profilo production); matrice misurata a `65536` come 7U-B |
| LoRA abliteration | `Qwen4-35B-A3B-Uncensored-LoRA` (rank-2, 26 layer, 416 KiB) |
| DFlash2-Agent drafter | attivo |
| Vision | on (ViT 27L bf16, 851.8 MiB); video = sequenza di frame; nessun audio (il checkpoint non ha torre audio) |
| Pesi su GPU | 21.34 GiB caricati in ~2.4–3.1 s |

## 3. Numeri di riferimento

### 3.1 Matrice di concorrenza (decode aggregato, tok/s)

Configurazione identica a 7U-B: 8 slot, ctx 64K, profilo uncensored, 3
repliche, `BENCH_FULL=1`, finestra dedicata con mutex GPU (qwen4 spento durante
la finestra, ripristinato a fine).

| Livello (sessioni concorrenti) | 7UB-RIF (mode 9, **riferimento**) | 7U-B (mode 5) | Δ |
|---|---|---|---|
| 1 | 104.13 | 111.70 | −6.8% |
| 2 | 159.00 | 158.91 | +0.1% |
| 3 | 200.58 | 188.49 | +6.4% |
| 4 | 217.25 | 221.58 | −2.0% |
| 5 | 260.43 | 256.84 | +1.4% |
| 6 | 279.05 | 292.97 | −4.8% |
| 7 | 299.46 | 295.10 | +1.5% |
| 8 | **324.46** | 321.99 | +0.8% |

- **L8 = 324.46 tok/s: valore massimo assoluto osservato nel progetto** (+0.8%
  rispetto al precedente record 322.0), ottenuto sull'immagine adottata.
- Le deviazioni per livello (−6.8%…+6.4%) sono entro la varianza nota della
  matrice (n=3 richieste per livello; varianza di campagna ±5–7% documentata in
  `docs/report-uncensored-20261221.md`): nessuna regressione.
- Riepilogo campagna: 18 workload misurati, 1 skip, **0 fallimenti**; mediana
  dell'aggregato 133.91 tok/s (+1.2% vs 132.29); potenza vdd_gpu media 28.0 W /
  picco 51.1 W (vs 28.5/50.7 W).

### 3.2 Mediana per workload (decode, tok/s, fase measure)

| Workload | 7UB-RIF | 7U-B | Δ |
|---|---|---|---|
| code-edit-python-01 | 241.55 | 234.74 | +2.9% |
| code-programming-cpp-01 | 206.75 | 188.58 | +9.6% |
| json-structured-01 | 157.99 | 145.87 | +8.3% |
| longctx-32k-seed7 | 52.13 | 50.50 | +3.2% |
| longctx-8k-seed7 | 51.65 | 50.59 | +2.1% |
| text-prose-it-01 | 108.32 | 105.49 | +2.7% |

Tutti e sei i workload migliorano: la varianza negativa della matrice (L1, L6)
è rumore di aggregazione, non regressione per workload.

### 3.3 Modalità sequenziale — profilo production a 256K (validazione 7E)

Numeri del profilo `production` (ctx 256K) sulla stessa immagine, finestra 7E
(A/B accoppiato mode 9 vs mode 5):

| Metrica | Valore (mode 9) |
|---|---|
| Prefill @24K / 131K / 256K | 9,704.4 / 9,269.3 / 8,935.0 tok/s |
| Decode (c=1, code-edit) | 300.4 tok/s |
| TTFT | 90.8 ms |
| Accepted length medio | 8.26 |
| Needle 256K / 128K | 29.18 s ✓ / 11.53 s ✓ (ZULU-7-7902699B corretto) |
| Decode a contesto pieno 256K | 120.8 tok/s |

## 4. Qualità e regressioni (gate)

- **7E** (immagine adottata): kernel 79 PASS / 0 FAIL; parità numerica
  bit-exact 3/3; riproduzione R-15 PASS sulla config originale del crash.
- **7G** (regressione sul profilo production): API 7/7, agentic 4/4,
  multimodali 3/3, uncensored 0/15 rifiuti e 0 errori.
- **7UB-RIF** (nella campagna di riferimento): suite API 7/7 PASS, suite
  agentic 4/4 PASS (exit 0 entrambe).
- La qualità non è stata sacrificata per il throughput: LoRA abliteration
  invariata, parità bit-exact verificata, needle test corretti a 256K.

## 5. Come lanciare

```bash
# Profilo production (riferimento): 8 slot x 256K, U-fp8 + LoRA
make up PROFILE=production        # oppure: docker compose --profile production up -d

# Riproduzione della campagna di riferimento (finestra dedicata, mutex GPU):
DEDICATED_WINDOW=1 F7_PROFILE=uncensored F7_DENSE_DTYPE=fp8 F7_SLOTS=8 \
F7_CTX=65536 F7_REPLICATES=3 F7_NO_PICO_RESTORE=1 \
./scripts/calib-7f.sh benchmarks/results/<out-dir>
```

Durante la finestra `scripts/gpu-mutex.sh` mantiene spento il servizio vLLM
esterno (`qwen4`) e lo ripristina a fine finestra; `make down` ripristina
l'assetto corrente.

**Dal cut-over del 2026-12-21 il profilo `production` è il servizio
permanente** sulla porta **8000** (stesso alias/token del `qwen4` ritirato;
Claude Code invariato) — `docs/switchover-qwen4-pico-20261221.md`. La porta è
letta da `.env` (`PICO_PORT`); `qwen4` è fermo con restart `no` (= rollback).

## 6. Buchi noti e limiti (onestà dei numeri)

- La matrice di concorrenza è misurata a **ctx 64K** (come 7U-B): l'aggregato a
  **8 paralleli con contesto pieno 256K non è mai stato misurato** (gap
  documentato in `docs/report-uncensored-20261221.md`).
- Livelli singoli della matrice: n=3 richieste per livello, varianza ±5–7%;
  il delta L1 (−6.8%) è rumore, non regressione (vedi §3.2: tutti i workload
  mediano in positivo).
- Memoria: 8 slot × 256K ≈ 45 GiB su 122.7 GiB unificati (KV 23.01 GiB +
  pesi 21.34 GiB + vision); oltre 8 slot la saturazione L6→L7 della matrice
  mode 5 (+0.7%) suggerisce margini limitati di scaling (non rimisurato in 7UB-RIF).
- Audio non supportato (il checkpoint non include torre audio); video solo
  come sequenza di frame immagine.
- L'immagine mode-5 precedente (`6c68290a6c59`, dangling) è conservata come
  rollback in attesa di decisione esplicita dell'utente.

## 7. Indice evidenze

| Percorso | Contenuto |
|---|---|
| `benchmarks/results/7ub-ref-20261221/` | Campagna di riferimento 7UB-RIF: matrice (bench/), suite (suites/), finestra (window.log), pre/post-state, snapshots boot |
| `benchmarks/results/7u-20261221/u-fp8-8slot/` | Campagna originale 7U-B (immagine mode 5) |
| `benchmarks/results/7e-20261221/` | Validazione 7E: A/B mode 9 vs mode 5, R-15, adozione immagine |
| `benchmarks/results/7g-20261221/` | Regressione 7G sul profilo production |
| `docs/report-uncensored-20261221.md` | Report campagna 7U (matrice L1–L8, analisi) |
| `docs/config-production-20261221.md` | Definizione completa del profilo production |
| `docs/report-7e-20261221.md`, `docs/report-7g-20261221.md` | Report 7E e 7G |
| `docs/dashboard.html` | Dashboard di consolidamento (rigenerabile con `make dashboard`) |
| `docs/switchover-qwen4-pico-20261221.md` + `benchmarks/results/switchover-pico-20261221/` | Cut-over di servizio: Pico sostituisce `qwen4` su :8000 (timeline, smoke 5/5, rollback) |