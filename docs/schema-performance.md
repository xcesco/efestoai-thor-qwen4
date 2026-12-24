# Schema delle performance ottenute

**Data:** 2026-12-22 · **Piattaforma:** Jetson AGX Thor T5000 (tegra264, Blackwell SM110, 128 GB LPDDR5X) ·
**Stack:** Pico v0.10.0 (submodule fissato al commit `8368e68` + patch `patches/jetson-thor/`) · Qwen4-35B-A3B NVFP4 ·
immagine `pico-qwen4-jetson-thor:runtime` (`d88477b065d1`, CUDA 13.5.1, cuBLAS 13) · L4T R39.2.2 · driver 595.113 ·
profilo energetico **120 W** (nvpmodel, scelto dall'utente) · servizio in produzione su porta **8000** (bind 0.0.0.0, profilo `production` 8 slot × 256K).

Tutti i valori sono **misurati** e salvati in `benchmarks/results/<run-id>/` (regola 6 di AGENTS.md):
run di riferimento **`7ub-ref-20261221`** (matrice di concorrenza e workload) e **`7e-20261221`** (profilo production).
Chart: `docs/assets/schema-performance-20261222.png`.

---

## 1. Numeri di punta (KPI)

| Metrica | Valore | Run / condizione |
|---|---|---|
| **Record assoluto aggregato** | **324.46 tok/s** | 7UB-RIF · 8 slot × 64K ctx · mediana n=3 |
| **Decode single-stream** | **300.4 tok/s** | 7E · c=1, prompt code, T=0, ctx 256K |
| **Prefill @ 24K token** | **9,704.4 tok/s** | 7E · profilo production |
| **TTFT decode c=1** | **90.8 ms** | 7E · profilo production |
| **Acceptance length (AL)** | **8.26** | 7E · MTP/speculative attiva |
| **Needle-in-haystack 256K** | **29.18 s** · risposta ✓ | 7E · `ZULU-7-7902699B` corretta |
| **Potenza vdd_gpu durante i benchmark** | **28.0 W media / 51.1 W picco** | 7UB-RIF |

## 2. Scaling di concorrenza (7UB-RIF, ctx 64K, mediana n=3, finestra quiete R-13)

| Slot (L) | tok/s aggregato | vs L1 | margine per slot aggiunto |
|---|---|---|---|
| 1 | 104.13 | ×1.00 | — |
| 2 | 159.00 | ×1.53 | +54.87 |
| 3 | 200.58 | ×1.93 | +41.58 |
| 4 | 217.25 | ×2.09 | +16.67 |
| 5 | 260.43 | ×2.50 | +43.18 |
| 6 | 279.05 | ×2.68 | +18.62 |
| 7 | 299.46 | ×2.88 | +20.41 |
| 8 | **324.46** | **×3.12** | +25.00 |

Scaling L1→L8 = **×3.12** (39% dell'ideale lineare ×8): saturazione progressiva della banda di memoria,
con curvatura netta dopo L5–L6. Il valore L8 è il massimo assoluto osservato nel progetto.

## 3. Decode per workload (7UB-RIF, mediana tok/s, batch 8 slot × 64K, profilo U-fp8)

| Workload | Mediana tok/s |
|---|---|
| code-edit-python-01 | 241.55 |
| code-programming-cpp-01 | 206.75 |
| json-structured-01 | 157.99 |
| text-prose-it-01 | 108.32 |
| longctx-32k-seed7 | 52.13 |
| longctx-8k-seed7 | 51.65 |

Mediana aggregata dei sei workload: **133.91 tok/s**. I workload long-context decodano a ~52 tok/s
per slot perché il contesto 32K domina il costo per token; in single-stream a ctx pieno il decode resta
**120.8 tok/s** (7E, needle 256K).

## 4. Prefill e latenza (7E, profilo production 8 slot × 256K, flush cache)

| Prompt | Prefill tok/s | TTFT |
|---|---|---|
| 24K token (23,845) | **9,704.4** | 2,462 ms |
| 131K token (127,308) | **9,269.3** | 13,740 ms |
| 256K token (254,502) | **8,935.0** | 28,489 ms |

Caduta di solo −8% tra 24K e 256K: il prefill resta banda-bound, non compute-bound.
A/B interno (7E): modo MoE 9 vs modo 5 → prefill +2.0%, decode +0.5% (300.4 vs 298.8), TTFT −4.4%, bit-exact 3/3.

## 5. Long-context e qualità

| Test | Esito |
|---|---|
| Needle-in-haystack 256K (256,025 tok) | **29.18 s**, 8,890.1 tok/s prompt, risposta ✓ (prod) · 29.64 s (base CUDA 13.2) |
| Needle-in-haystack 128K (106,959 tok) | **11.53 s**, 9,447.4 tok/s, risposta ✓ (prod) · 11.74 s (base) |
| Decode a ctx pieno 256K | 120.8 tok/s single-stream |

## 6. Thinking (verificato live il 2026-12-21, `benchmarks/results/thinking-check-20261221/`)

| Livello | Behavior misurato |
|---|---|
| default (senza flag) | thinking **ON** (1,875 caratteri di reasoning) |
| `off` / `enable_thinking=false` | 0 caratteri di reasoning, risposta sola |
| `low` | reasoning 627 caratteri |
| `high` (default) | reasoning 1,615 caratteri |
| `xhigh` | reasoning 1,369 caratteri (budget 32,768 token) |
| budget esplicito 200 token | rispettato (545 caratteri) |
| API Anthropic `/v1/messages` | blocca `thinking` nativo; budget ≤4096→low, ≤16384→high, >16384→xhigh |

Alias accettati: medium/med/default/auto→high, minimal/min→low, max/very_high→xhigh.

## 7. Comparazione (cfr. `docs/report-phase7bc.md` §4 e §8)

| Riferimento | tok/s | Note |
|---|---|---|
| **Questo progetto (classe 35B-A3B su Thor AGX)** | **300.4 single-stream · 324.46 aggregato** | misurati qui |
| Upstream DRIVE Thor (stesso codice, hot-state) | 417.9 `/api/bench` 261.8 | metodologia più favorevole, clock più alto |
| vllmthor — Qwen3.6-35B-A3B NVFP4 + DFlash (vLLM) | 116.5 media / 139.1 picco | peer più vicino in classe |
| vllmthor — Nemotron 3.5 Lightning (vLLM) | 123.0–138.0 | — |
| vllmthor — Gemma 4 26B-A4B + MTP (vLLM) | 50 (c=1) / 180 aggregato c=8 | — |
| patrickbdevaney — Qwen3-VL-8B NVFP4 + EAGLE-3 (TRT-Edge-LLM) | 67–92 (bs=1), TTFT 56–68 ms | classe 8B |
| Leibniz-HBI — Qwen3.8-Flash-Next-NVFP4 (vLLM) | ~9.5 → ~24 single-stream | classe MoE estrema |

Nessuna soluzione terza pubblicata su Jetson AGX Thor nella classe Qwen4-35B-A3B raggiunge o supera
i valori di questo progetto (§8 di `report-phase7bc.md`).

## 8. Leve residue (non adottate, in attesa di finestra/autorizzazione)

1. Profilo energetico **MAXN** (host-global, autorizzazione utente; oggi 120 W = 2° su 4).
2. A/B modi MoE **4 e 8** (mai testati; 7E ha coperto solo 9 vs 5).
3. **Retest knob** nel regime production (8×256K dedicato): i verdetti Phase 6d valgono per il regime 2×32K condiviso.
4. **KV RAM cache** (`PICO_KV_RAM_CACHE_GB` > 0, oggi 0).
5. **Hugepages** (`vm.nr_hugepages=21760`, host-global, autorizzazione; non provate su L4T).
6. **PDL=0** (marginale).

---

*Chart corrispondente: [`assets/schema-performance-20261222.png`](assets/schema-performance-20261222.png) —
evidenze: `benchmarks/results/7ub-ref-20261221/`, `benchmarks/results/7e-20261221/`,
`benchmarks/results/thinking-check-20261221/`.*