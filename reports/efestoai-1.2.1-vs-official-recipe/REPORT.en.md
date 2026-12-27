# EfestoAI Pico v0.14.0 (release 1.2.1, 8 slots) vs the NVIDIA vLLM official recipe for Qwen4-35B-A3B

**English** · [Italiano](REPORT.md)

Benchmark re-run for **release 1.2.1** of `efestoai-thor-qwen4`: the EfestoAI
service, recreated at **8 slots** so that every concurrency case of the frozen
protocol (C1 / C4 / C8) is covered natively, measured against the **official
NVIDIA vLLM recipe** for Qwen4-35B-A3B as declared by the
[Jetson AI Lab](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/).

The protocol, client, workloads and metric definitions are the ones frozen for
the [t02 campaign report](../jetson-ai-lab-benchmark/REPORT.en.md) (Epic #26,
issue #29). This report **re-measures the EfestoAI side only** and **carries**
the `vllm-recipe-r3` medians for the recipe side: same container, same image,
same checkpoint revision, unchanged since t02. Protocol and datasets:
[t02 §3](../jetson-ai-lab-benchmark/REPORT.en.md) and
[benchmarks/protocol](../../benchmarks/protocol/README.en.md).

- **Execution date**: 2026-12-27 — first (contended) run ~21:45 → 22:25 UTC;
  **quiet re-run 22:28 → 23:05 UTC**, the medians reported here; the live
  service was restored to the 4-slot production preset afterwards (23:09 UTC)
- **Host**: NVIDIA Jetson AGX Thor T5000 (tegra264), JetPack R39.2.1, 128 GB
  unified RAM, nvpmodel 120 W
- **Profile A (EfestoAI)**: Pico Thor v0.14.0, image
  `efestoai-thor-qwen4:1.2.1`, digest
  `sha256:7d049851af99416f76800acb4da5b51db27187373f932434622ca8c9dd8a4ffb`,
  `PICO_MAX_SLOTS=8` (recreated for this run; the production preset is 4 slots
  and was restored afterwards), `PICO_PLE_CACHE_MB=512`, DFlash2 speculative
  decoding, the promoted T06 knobs as release defaults
  (`PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_QSA_VER_SPLITS=7`,
  `PICO_GDN_OPT_MASK=240150335`, `PICO_MOE_PCTAS_DN=400`,
  `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20`), rank-2 abliteration
  subspace enabled
- **Profile B (NVIDIA official recipe)**: `xcesco/vllm-qwen4-thor:2026.12`,
  ImageID `sha256:0020f3d8a7169302312410a589dc5f02a2ec9df2f1d6acb8761096049a977d29`,
  checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev
  `ec22828e5c35e505b43c195133deb49a97e1c851`. Recipe as declared by the Jetson
  AI Lab page plus the host-only settings the page does not print
  (max-num-seqs 4, gpu-memory-utilization 0.70, kv-cache `fp8_e4m3`,
  max-num-batched-tokens 16384, MTP `num_speculative_tokens` 3, prefix caching)
- **Run directories**: headline =
  [`benchmarks/results/20261227-efestoai-8slot-quiet/`](../../benchmarks/results/20261227-efestoai-8slot-quiet/)
  (quiet window); the first, contended run is retained at
  [`benchmarks/results/20261227-efestoai-8slot-vs-jetsonlab/`](../../benchmarks/results/20261227-efestoai-8slot-vs-jetsonlab/)
  as bimodality evidence. Suites `throughput`, `speedbench` (writing +
  summarization), `longctx`; concurrency 1, 4, 8; 3 replicates; medians of
  the non-warmup replicates

**Headline — quiet window, 45/45 units measured, 0 request errors.** At
matched concurrency the EfestoAI 1.2.1 service beats the official-recipe vLLM
on **8 of the 9** synthetic/SPEED-Bench units: all six SPEED-Bench units
(+24.5% to +69.1%) and both remaining throughput units (C1 **+39.2%**, C8
+5.4%). The single regression is the C4 synthetic unit (−9.5%). Long context
is the mirror image: the recipe's prefix caching wins the warm short-output
units (−13.1% to −57.0% warm tok/s) while EfestoAI's cold prefill is
**1.64–1.75× faster** and its decode (TPOT) **1.6–2.1× faster**.

| Unit (median `output_tok_s`) | EfestoAI 1.2.1 (8 slot, quiet) | Recipe vLLM (`vllm-recipe-r3`) | Δ |
|---|---|---|---|
| throughput C1 | **116.646** | 83.825 | **+39.2%** ¹ |
| throughput C4 | 187.792 | 207.403 | −9.5% |
| throughput C8 | 228.165 | 216.469 | +5.4% |
| speedbench/writing C1 | 128.451 | 78.198 | +64.3% |
| speedbench/writing C4 | 242.686 | 194.971 | +24.5% |
| speedbench/writing C8 | 314.720 | 196.506 | +60.2% |
| speedbench/summarization C1 | 145.020 | 85.785 | +69.0% |
| speedbench/summarization C4 | 278.609 | 217.484 | +28.1% |
| speedbench/summarization C8 | 366.098 | 218.247 | +67.7% |

¹ The C1 median sits on the **high** DFlash2/DDTree acceptance mode; one
replicate fell to the low mode (replicate spread 28.45%). Against the low
mode the same unit would read −0.3%. Detail and per-unit dispersion: §4a.

Two runs were executed on 2026-12-27 against the same 8-slot recreation: a
first, **contended** run (agent-session turns overlapping the early units —
throughput C1 read 75.504 tok/s, the low mode) and a **quiet re-run** whose
medians are the reference numbers here. The contended run is retained as
evidence of the bimodality, not discarded.

## 1. The official recipe: declared, not published

The Jetson AI Lab model page declares the **recipe** but publishes **no
benchmark numbers** for Qwen4-35B-A3B: the catalog `src/data/benchmarks.json`
(rev `1291c46b7412…`, blob `e3f4a9d4a6ac…`, re-verified during the t02
campaign) has 22 model keys and **no `qwen4-35b-a3b`** entry. What the page
does declare:

| Item | Declared value |
|---|---|
| Checkpoint | `local-inference-lab/Qwen4-35B-A3B-NVFP4` (base `Qwen/Qwen4-35B-A3B`), NVFP4 |
| Serving | vLLM, OpenAI-compatible server, port 8000, `api_key="EMPTY"` |
| `--max-model-len` | 262144 (256K) default; up to 1M on Thor |
| `num_speculative_tokens` | 3 (2B MTP head); alternatives 1 / 2 / disable MTP |
| `gpu-memory-utilization` | 0.70 (Thor) / 0.75 (Orin) |
| Footprint | 42.5 GiB on disk, about 24 GiB of memory; the 19 GiB n-gram table stays on SSD |
| Model | 35B MoE, 3B active (+20B PLE), 2B MTP head |
| Prerequisites | Thor 128 GB or Orin 64 GB; JetPack 7.2.1 (R39.2.1); NVMe ≥ 85 GB free |
| Thinking | on by default, `reasoning_effort="high"` |

**Not printed by the page**: `max-num-seqs`, `kv-cache-dtype`,
`max-num-batched-tokens`, prefix caching, the checkpoint revision, the image
tag. The recipe side of this comparison is therefore the **local measurement**
`vllm-recipe-r3` (Epic #26 campaign, 2026-12-27, 00:26 → 03:51 UTC), executed
under the page-declared recipe plus the host settings listed above, with the
same frozen protocol and client. It is a measurement of the official recipe
**on this host**, not a published vendor number — the same baseline the t02
report uses ([§9](../jetson-ai-lab-benchmark/REPORT.en.md)).

The EfestoAI side is deliberately **not** recipe-equivalent: Pico Thor serves
the same checkpoint family with DFlash2 speculative decoding (not MTP), its
own KV/PLE cache layout, and per-session slots instead of vLLM's continuous
batching. The comparison is therefore EfestoAI-as-shipped vs the official
recipe-as-declared, with the comparability notes of §5 attached to every row.

## 2. Commands actually executed

From the repository root, on `main` at the 1.2.1 tag:

```bash
# Recreate the live service at 8 slots (the .env preset stays at 4; the shell
# override wins over it). Downtime of order a minute; the weights reload from
# the warm safetensors cache in ~2 s.
PICO_MAX_SLOTS=8 docker compose up -d --force-recreate
# -> [pico-qwen4] Engine ready: 8 slots x 262144 ctx (kv=fp8, vision=bf16-vit,
#    ckpts=1+1, slots=23.01 GiB, l2_ram=0.00 GiB), GPU free=33.34 / 122.74 GiB

# Full benchmark, every concurrency case, 3 replicates (quiet re-run; the
# first, contended run used the same command with a different output dir):
./scripts/run-jetson-bench.sh \
  benchmarks/results/20261227-efestoai-8slot-quiet \
  --suites throughput,speedbench,longctx \
  --concurrency 1,4,8 --replicates 3

# Restore the production preset (4 slots) after the run:
docker compose up -d --force-recreate
# -> Engine ready: 4 slots x 262144 ctx (..., slots=12.50 GiB, ...),
#    GPU free=43.91 / 122.74 GiB
```

The recipe-side numbers are not re-measured here; they are carried from
[`vllm-recipe-r3`](../../benchmarks/results/20261227-t02-campaign/vllm-recipe-r3/)
via the curated CSVs
([throughput](../jetson-ai-lab-benchmark/data/table-throughput.csv),
[writing](../jetson-ai-lab-benchmark/data/table-speedbench-writing.csv),
[summarization](../jetson-ai-lab-benchmark/data/table-speedbench-summarization.csv),
[long context](../jetson-ai-lab-benchmark/data/table-longcontext.csv)).

## 3. Protocol, datasets and metric definitions

Unchanged from t02 (§3 of the
[t02 report](../jetson-ai-lab-benchmark/REPORT.en.md)) and the
[benchmark protocol](../../benchmarks/protocol/README.en.md):

| Suite | Workload | Requests | Concurrency | Replicates |
|---|---|---|---|---|
| `throughput` | random 2048-in target / 128-out, `ignore_eos` | 50 | 1, 4, 8 | 3 |
| `speedbench/writing` | 80 frozen samples, cap 256, natural EOS | 80 | 1, 4, 8 | 3 |
| `speedbench/summarization` | 80 frozen samples, cap 256, natural EOS | 80 | 1, 4, 8 | 3 |
| `longctx` | 32768 / 131072 / 255000 prompt tokens, cap 64 | 2 probes × 3 replicates | 1 | 3 |

Temperature 0, seed 42, timeout 300 s; 10 warmup requests per throughput
replicate and 2 per speedbench replicate, excluded from the medians. Binding
metric definitions: `output_tok_s` = usage tokens over the request window
(TTFT included); **TPOT** = (e2e − TTFT)/(completion_tokens − 1); **ITL**
degenerates to zero on Pico (bursty multi-token chunks) and is never compared
across runtimes. Medians use `statistics.median` over the non-warmup
replicates; dispersion is reported as the replicate min–max spread.

## 4. Results

### 4a. Synthetic throughput and SPEED-Bench

| Suite | C | EfestoAI tok/s | Recipe tok/s | Δ | Dispersion E | TTFT p50 E / N (ms) | TPOT p50 E / N (ms) | E2E p50 E / N (s) |
|---|---|---|---|---|---|---|---|---|
| throughput | 1 | **116.646** | 83.825 | **+39.2%** | 28.45% ¹ | 295.3 / 57.5 | 5.60 / 11.9 | 0.994 / 1.570 |
| throughput | 4 | 187.792 | 207.403 | −9.5% | 0.80% | 408.3 / 132.2 | 16.30 / 17.6 | 2.463 / 2.375 |
| throughput | 8 | 228.165 | 216.469 | +5.4% | 5.41% | 552.4 / 2366.5 | 24.30 / 17.5 | 3.830 / 4.645 |
| speedbench/writing | 1 | 128.451 | 78.198 | +64.3% | 1.73% | 108.7 / 58.5 | 7.40 / 12.5 | 2.025 / 3.252 |
| speedbench/writing | 4 | 242.686 | 194.971 | +24.5% | 1.64% | 163.2 / 140.0 | 15.80 / 19.7 | 4.230 / 5.168 |
| speedbench/writing | 8 | 314.720 | 196.506 | +60.2% | 0.84% | 196.2 / 5194.2 | 24.10 / 19.6 | 6.438 / 10.181 |
| speedbench/summarization | 1 | 145.020 | 85.785 | +69.0% | 2.33% | 114.6 / 60.3 | 6.20 / 11.3 | 1.535 / 2.795 |
| speedbench/summarization | 4 | 278.609 | 217.484 | +28.1% | 0.92% | 158.1 / 138.9 | 13.20 / 17.6 | 3.131 / 4.326 |
| speedbench/summarization | 8 | 366.098 | 218.247 | +67.7% | 0.83% | 216.7 / 4221.4 | 20.30 / 17.7 | 4.905 / 8.119 |

E = EfestoAI 1.2.1, 8 slots, quiet run (`20261227-efestoai-8slot-quiet`);
N = recipe vLLM (`vllm-recipe-r3`, carried from t02). Dispersion is the
EfestoAI-side replicate spread (max−min)/median over the 3 non-warmup
replicates; the recipe side carries its own t02-era spreads. E2E p50 is
faster on the EfestoAI side for **8 of these 9 rows** (the exception is
throughput C4, 2.463 s vs 2.375 s).

¹ **Bimodality disclosure (throughput C1).** Replicates
[83.590, 116.773, 116.646] tok/s: the median lands on the **high**
DFlash2/DDTree acceptance mode — 116.6–116.8 tok/s, consistent with the
117.7/117.8 tok/s clean-C1 anchor measured for the promoted configuration
(README benchmark notes) — while one replicate fell to the low mode
(83.590). The same binary swung 54.29 → 117.73 tok/s (2.17×) in the T06
quiet window ([release notes 1.2.1](../pico-v0.14.0/release-notes-1.2.1.md)).
Against the low mode this unit would read −0.3%; the +39.2% headline is
mode-dependent and is reported as such. Every other unit has spread ≤ 5.41%.

Per-row reading:

- **throughput C1 (+39.2%)** — the like-for-like unit: single request, no
  queueing, identical frozen workload and metric definitions. EfestoAI
  decodes at 5.60 ms/token vs 11.9 ms (2.1× faster) and closes the
  128-token window in 0.994 s vs 1.570 s. The TTFT column (295.3 vs
  57.5 ms) is the prefix-cache effect of §5: vLLM serves warm repeats from
  its prefix cache; the random 2048-token prompts share no prefix beyond
  the system prompt, so the wall clock is decode-dominated on both sides.
- **throughput C4 (−9.5%)** — the one regression, and the one
  configuration-different throughput row (§5): 8 EfestoAI slots vs 4 vLLM
  admissions. EfestoAI TPOT is still better (16.30 vs 17.6 ms) but its TTFT
  is 3.1× worse (408.3 vs 132.2 ms), and with 128-token outputs the window
  is TTFT-dominated. The t02 `pico-4slot` profile measured 194.017 tok/s
  (−6.5%): the 8-slot recreation does not change the picture materially.
- **throughput C8 (+5.4%)** — 8 native EfestoAI sessions vs a
  `max-num-seqs 4` vLLM that queues: TTFT p50 552.4 vs 2366.5 ms (0.23×)
  for +5.4% aggregate throughput. TPOT is worse (24.30 vs 17.5 ms) — eight
  concurrent contexts split the SMs — yet the end-to-end window is 3.830 s
  vs 4.645 s.
- **speedbench, all six units (+24.5% to +69.1%)** — natural-EOS workloads
  over 80 frozen samples: the largest and most consistent margin of the
  report. At C1/C4 the TTFT ratios (1.14–1.90×) again show the prefix-cache
  effect while TPOT is 0.55–0.80× (EfestoAI decodes faster); at C8 the
  queueing effect inverts the TTFT ratio (0.04–0.05×). EfestoAI finishes
  **every** SPEED-Bench unit faster end-to-end (writing 2.025/4.230/6.438 s
  vs 3.252/5.168/10.181 s; summarization 1.535/3.131/4.905 s vs
  2.795/4.326/8.119 s).

### 4b. Long context — cold prefill vs warm-dominant

| Size | Regime | n | EfestoAI TTFT p50 (s) | Recipe TTFT p50 (s) | EfestoAI TPOT p50 (ms) | Recipe TPOT p50 (ms) | EfestoAI tok/s | Recipe tok/s | EfestoAI E2E p50 (s) | Recipe E2E p50 (s) |
|---|---|---|---|---|---|---|---|---|---|---|
| 32768 | cold | 1 | **2.7941** | 4.8940 | 5.1 | 10.6 | 12.111 | 9.732 | 2.971 | 5.445 |
| 32768 | warm-dominant | 3 | 0.5184 | 0.0853 | 5.0 | 10.6 | 51.876 | 79.915 | 0.693 | 0.662 |
| 131072 | cold | 1 | **11.3317** | 19.6587 | 5.1 | 10.7 | 3.127 | 2.621 | 11.511 | 20.215 |
| 131072 | warm-dominant | 3 | 0.3702 | 0.1748 | 5.1 | 10.2 | 65.318 | 75.152 | 0.549 | 0.703 |
| 255000 | cold | 1 | **28.5127** | 46.7028 | 7.4 | 11.9 | 1.251 | 1.141 | 28.772 | 47.333 |
| 255000 | warm-dominant | 3 | 1.1023 | 0.2555 | 7.4 | 11.9 | 26.378 | 61.307 | 1.360 | 1.040 |

Regimes: *cold* = probe-1 replicate 0, a single sample (KV/PLE cache miss);
*warm-dominant* = the median of the 3 probe-1 replicates — the same
construction as the recipe side (the `warm-dominant-matrix` row of the t02
CSVs). For tok/s and TTFT the median lands on a warm value. Probe-2
(all-warm) medians — 51.923 / 65.265 / 26.452 tok/s — agree with the
warm-dominant medians within 0.1–0.3%.

- **Cold prefill favors EfestoAI 1.64–1.75×** (2.794 vs 4.894 s; 11.332 vs
  19.659 s; 28.513 vs 46.703 s) and reproduces the t02 `pico-8slot` cold
  TTFTs (2.806 / 11.315 / 28.441 s) within 0.3%. Cold tok/s is also ahead
  (+24.4% / +19.3% / +9.6%).
- **Warm TTFT favors the recipe** (0.085–0.256 s vs 0.370–1.102 s): vLLM
  prefix caching vs the 512 MB PLE cache — a cache policy/capacity
  difference, not a prefill-speed difference (the cold rows above).
- **Warm TPOT favors EfestoAI 1.6–2.1× at every size** (5.0–7.4 vs
  10.2–11.9 ms).
- **Warm tok/s favors the recipe** (−35.1% / −13.1% / −57.0%): with cap-64
  outputs the request window is TTFT-dominated, so the prefix-cache TTFT
  advantage dominates the metric. End-to-end is mixed: a wash at 32K
  (0.693 vs 0.662 s), EfestoAI −21.9% at 128K (0.549 vs 0.703 s), +30.8%
  at 255K (1.360 vs 1.040 s).

## 5. Comparability and caveats

- **C1 is like-for-like**: matched concurrency, identical frozen workload,
  identical metric definitions.
- **C4 is configuration-different**: vLLM admits up to 4 sequences inside one
  continuous-batching scheduler (`max-num-seqs 4`); EfestoAI allocates 4
  per-session slots. The delta is reported, not claimed as like-for-like.
- **C8 is configuration-different with queueing**: 8 concurrent EfestoAI
  sessions vs 8 requests admitted by a `max-num-seqs 4` vLLM, which queues
  (high TTFT p50). Aggregate C8 throughput is not single-user speed.
- **Contention**: the live service also serves the agent session that drives
  this benchmark (~1 request per turn, idle drift 0); the runner's warmup
  absorbs first-hit effects and the medians average 3 replicates, but the
  caveat is inherited from the t02 limitations and the 1.2.1 A/B quiet-window
  precedent.
- **DFlash2/DDTree bimodality**: the throughput unit can swing on the same
  binary (T06 precedent, ~2.17×); medians alone are not interpretable, hence
  the spread column.
- **Long context is warm-dominant**: cold = a single sample (probe-1 rep0);
  the reported matrix is the warm-dominant median of 3 replicates, with the
  cold single-sample row disclosed separately.

**Long-context comparability notes.** (i) The warm-dominant median includes
the cold replicate; for tok/s and TTFT the median of 3 lands on a warm value
(probe-2 confirms), so the row is readable as "warm" — but n=3 with one cold
member is thinner than the recipe's n=5 warm row, which the t02 CSVs also
carry (83.739 / 74.476 / 61.969 tok/s). (ii) The recipe's prefix caching is
a deployment feature (the system prompt is shared across replicates of the
same frozen sample); EfestoAI's PLE cache (512 MB) is a capacity/policy
difference, and the cold rows show the underlying prefill is faster on the
EfestoAI side. (iii) `output_tok_s` counts completion tokens over a window
that includes TTFT; at temperature 0 the two engines can still produce
different completion lengths on the same prompt, so the long-context tok/s
ratios are indicative rather than exact — the E2E and TTFT/TPOT columns are
the robust ones.

## 6. Host resources

One `tegrastats` log at 1 Hz covering the quiet run: 2206 lines,
22:28 → 23:05 UTC (23:28 → 00:05 local CET; tegrastats timestamps are
local).

| Scope | Peak RAM (MB) | SWAP (MB) | tj max (°C) | CPU max (°C) | VDD_GPU max (mW) | VIN max (mW) |
|---|---|---|---|---|---|---|
| 8-slot quiet run — `tegrastats.log` (1 Hz) | 84509 / 125686 | 690 / 32768 | 68.406 | 64.031 | 55339 | 159934 |

- **Thermals**: tj peaked at 68.4 °C, below the 70.1 °C ceiling observed in
  the t02 campaign; CPU 64.0 °C. No thermal throttling during the run.
- **Power**: VDD_GPU peaked at 55339 mW vs 55362 mW in the t02 pico phase
  (−0.04%) — the same ~55 W GPU power envelope under nvpmodel 120 W. VIN
  peak 159934 mW vs 167628 mW in t02.
- **RAM**: 84509 of 125686 MB (67%), SWAP untouched (690/32768 MB). The
  peak is above the t02 pico-phase peak (58821 MB) on the same tool; the
  delta is not isolated here — this window also carries the agent session
  and the co-resident containers, and the promoted-knob workspaces (DFlash2
  splits, DDTREE) are part of the 1.2.1 footprint. Both figures are
  window-scoped system-wide readings, not per-process isolations.
- **Engine-side headroom** (the authoritative slot-capacity number): the
  engine's own `cudaMemGetInfo` boot line at 8 slots — slot arena 23.01 GiB,
  `GPU free=33.34 / 122.74 GiB` after weights, slot arena, DFlash2 workspace
  and cuBLASLt warmup (`nvidia-smi` returns N/A on this Tegra host).

## 7. Limitations

Inherited from t02 (§12) and specific to this re-run:

1. **The recipe side is carried, not re-measured.** `vllm-recipe-r3` ran in
   the t02 campaign on the same host with the same image and checkpoint; its
   container is now stopped. The deltas therefore compare a fresh EfestoAI
   1.2.1 measurement against a t02-era vLLM measurement.
2. **The EfestoAI side ran on the live service recreated at 8 slots.** The
   production preset is 4 slots (restored after the run); C4 results here are
   therefore *not* the production-preset C4 numbers (the t02 `pico-4slot`
   profile remains the reference for that).
3. **Agent-session contention** (§5) is not removed from the medians.
4. **8-slot memory headroom** is reported from the engine's own
   `cudaMemGetInfo` line (`nvidia-smi` returns N/A on this Tegra host);
   the `tegrastats` peaks (§6) are window-scoped system-wide readings.
5. **No published NVIDIA number for Qwen4-35B-A3B** exists, so the local
   recipe measurement is the baseline; no deltas against sibling models.
6. **Deployment comparison, not solely engine performance**: checkpoint
   quantization, speculative decoding (DFlash2 vs MTP), cache layout, slots
   and admission all differ.

## 8. Safe procedure and restore evidence

- The live `efestoai-qwen4` container was recreated in place
  (`--force-recreate`) with `PICO_MAX_SLOTS=8`; the `.env` file was **not**
  modified (the shell override wins over it), so the production preset stays
  documented at 4 slots.
- Engine-ready evidence captured from `docker logs`: 8 slots × 262144 ctx,
  slot arena 23.01 GiB, `GPU free=33.34 / 122.74 GiB` after all allocations
  (weights, slot arena, DFlash2 workspace, cuBLASLt warmup).
- After the run: force-recreate without the override (back to 4 slots) and a
  smoke check — `Engine ready: 4 slots x 262144 ctx (…, slots=12.50 GiB,
  l2_ram=0.00 GiB), GPU free=43.91 / 122.74 GiB` at 23:09:15 UTC, container
  healthy, and a chat completion served in 0.13 s wall (31-token prompt;
  `fin=length` on the 16-token cap, a reasoning-model artifact). The clean
  4-slot `GPU free=43.91` line also supersedes the earlier contaminated
  4-slot reading (14.29 GiB, taken while the A/B candidate was still up).

## 9. Direct references

| Source | Rev / digest | Date |
|---|---|---|
| Image `efestoai-thor-qwen4:1.2.1` | `sha256:7d049851af99416f76800acb4da5b51db27187373f932434622ca8c9dd8a4ffb` | 2026-12-27 |
| Image `xcesco/vllm-qwen4-thor:2026.12` | ImageID `sha256:0020f3d8a716…`, build `f247de72ba79…` | — |
| Checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` | `ec22828e5c35e505b43c195133deb49a97e1c851` | — |
| `NVIDIA-AI-IOT/jetson-ai-lab` `src/data/benchmarks.json` | repo `1291c46b7412…`, blob `e3f4a9d4a6ac…` | 2026-12-24 |
| Jetson AI Lab Qwen4-35B-A3B page (recipe) | https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/ | — |
| Recipe-side measurement `vllm-recipe-r3` | [t02 campaign](../../benchmarks/results/20261227-t02-campaign/vllm-recipe-r3/) | 2026-12-27 |
| EfestoAI-side runs | headline [`20261227-efestoai-8slot-quiet`](../../benchmarks/results/20261227-efestoai-8slot-quiet/); contended [`20261227-efestoai-8slot-vs-jetsonlab`](../../benchmarks/results/20261227-efestoai-8slot-vs-jetsonlab/) | 2026-12-27 |
| Protocol + client | [t01](../jetson-ai-lab/T01.md), [protocol/README.en.md](../../benchmarks/protocol/README.en.md) | 2026-12-26/27 |

## 10. Reproduction

```bash
# EfestoAI side (this report):
PICO_MAX_SLOTS=8 docker compose up -d --force-recreate
./scripts/run-jetson-bench.sh benchmarks/results/20261227-efestoai-8slot-quiet \
  --suites throughput,speedbench,longctx --concurrency 1,4,8 --replicates 3
# medians:
python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d['medians_by_unit'], indent=1))" \
  benchmarks/results/20261227-efestoai-8slot-quiet/summary.json
```

The runner resumes from `checkpoints.json` when the same command and output
directory are repeated (warmup passes are retained in the raw results and
excluded from `medians_by_unit`). The recipe side is reproduced by the t02
campaign generators
([data](../../scripts/jetson-bench-report-data.py),
[figures](../../scripts/jetson-bench-report-figures.py)).