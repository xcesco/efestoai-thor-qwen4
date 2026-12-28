# Jetson AI Lab benchmark — EfestoAI Pico v0.14.0 (release 1.1.0) vs NVIDIA vLLM recipe for Qwen4-35B-A3B

**English** · [Italiano](REPORT.md)

Detailed report for campaign `20261227-t02-campaign` (issue #29, epic #26).
Execution record: [T02 (Italian)](../jetson-ai-lab/T02.md); frozen protocol and
client: [T01 (Italian)](../jetson-ai-lab/T01.md) and
[benchmark protocol](../../benchmarks/protocol/README.en.md).
[English reproduction guide](../../docs/benchmarks-jetson-ai-lab.md) ·
[project README](../../README.md).

This is the English counterpart of the original report, using the same measurements,
exports, and figures. **Every number is reproducible**: the
[data generator](../../scripts/jetson-bench-report-data.py) (reconciliation and CSV/JSON export)
and [figure generator](../../scripts/jetson-bench-report-figures.py) read the T02
raw results and write [data/](data/) and [figures/](figures/). No measurement
was rerun for this translation.

- **Execution date**: 2026-12-27, 00:26 → 03:51 UTC
- **Host**: NVIDIA Jetson AGX Thor T5000 (tegra264), JetPack R39.2.1, 128 GB
  unified RAM (tegrastats 125686 MB), SWAP 32768 MB, nvpmodel 120 W
- **Profile A (EfestoAI)**: Pico Thor v0.14.0, image `efestoai-thor-qwen4:1.1.0`,
  digest `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8`,
  `PICO_MAX_SLOTS=8` (+ 4-slot evaluation), `PICO_PLE_CACHE_MB=512`,
  DFlash2 speculative decoding, rank-2 abliteration subspace enabled
- **Profile B (NVIDIA)**: `xcesco/vllm-qwen4-thor:2026.12`, checkpoint
  `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev
  `ec22828e5c35e505b43c195133deb49a97e1c851`, official recipe as used
  (max-num-seqs 4, gpu-memory-utilization 0.70, kv-cache `fp8_e4m3`,
  max-num-batched-tokens 16384, MTP num-speculative-tokens 3, prefix caching)
- **Canonical runs**: `vllm-recipe-r3` (45 units, 0 errors), `pico-8slot`
  (36 units, 0 errors), `pico-4slot` (27 units, 0 errors). Negative outcomes
  retained: `vllm-recipe` (invalid), `vllm-recipe-r2` (partial) —
  [negative runs](data/table-negative-runs.csv).

## 1. Setup and recipe discrepancy

Issue #28 specified max-num-seqs **16** / gpu-memory-utilization **0.75**;
the Jetson AI Lab page and the host deployment specified **4 / 0.70** according
to the execution record. The host recipe was used, so the C4 pairing
(`pico-4slot` vs `vllm-recipe-r3` C4) matches the recipe's admitted sequence
count. The discrepancy is recorded in [T02 §3 (Italian)](../jetson-ai-lab/T02.md)
and exported in [published-values.json](data/published-values.json).

EfestoAI with 8 slots and vLLM with 4 sequences are not like-for-like in admission
mechanism (per-session slots vs continuous batching). Each exported row has a
`comparability` column: `like-for-like` at C1 (matched concurrency), and
`configuration-different` at C4 and C8, with notes. The delta is reported
without claiming an identical configuration or isolating the engine.

## 2. Commands actually executed

From branch `epic26/t02-execution`, worktree `/home/odino/git/wt-epic26/t02`,
as recorded in [T02 §14 (Italian)](../jetson-ai-lab/T02.md).
`D = benchmarks/results/20261227-t02-campaign`.

```bash
# Canonical vLLM run (r3) — qwen4 running on host port 8000:
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime vllm \
  --suites throughput,speedbench,longctx \
  --concurrency 1,4,8 --longctx-concurrency 1 --replicates 3 \
  --output-dir "$D/vllm-recipe-r3" > "$D/vllm-recipe-r3-nohup.log" 2>&1 &

# Pico 8 slots (production, after restore #1):
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime pico \
  --suites throughput,speedbench,longctx \
  --concurrency 1,8 --replicates 3 \
  --output-dir "$D/pico-8slot" > "$D/pico-8slot-nohup.log" 2>&1 &

# Pico 4 slots (phase-4slot-and-restore.sh, recreate with PICO_MAX_SLOTS=4):
./scripts/run-jetson-bench.sh "$D/pico-4slot" \
  --suites throughput,speedbench,longctx --concurrency 4 --replicates 3

# C4 multi-session stress (adapter, 3 variants):
PICO_API_KEY="$KEY" python3 -I "$D/adapters/longctx_c4_stress.py" \
  http://127.0.0.1:8000 <label> --sizes 32768,131072 --sessions 4 \
  --out "$D/stress/<file>.json"

# Cross-check with vllm bench serve (inside the qwen4 container):
docker exec qwen4 vllm bench serve --backend openai \
  --base-url http://127.0.0.1:8000 --model qwen4 \
  --tokenizer local-inference-lab/Qwen4-35B-A3B-NVFP4 \
  --endpoint /v1/completions --header "Authorization: Bearer $K" \
  --dataset-name random --random-input-len 2048 --random-output-len 128 \
  --num-prompts 50 --max-concurrency 1 --seed 42 \
  --percentile-metrics ttft,tpot,itl,e2el

# Campaign aggregation (outcomes matrix):
python3 "$D/aggregate_campaign.py" "$D"
```

Regenerate this report from the repository root:

```bash
python3 -I scripts/jetson-bench-report-data.py       # 8 check PASS, 12 file in data/
python3 -I scripts/jetson-bench-report-figures.py    # 4 PNG in figures/
```

The data generator exits with status 1 if any check fails; the latest runs
recorded **8 PASS / 0 FAIL** in
[data/reconciliation.json](data/reconciliation.json).


## 3. Datasets and sampling

| Suite | Workload | Requests | Concurrency | Replicates | Notes |
|---|---|---|---|---|---|
| `throughput` | random 2048-in target / 128-out, `ignore_eos` | 50 | 1, 4, 8 | 3 | 10 warmup requests per replicate, excluded from medians |
| `speedbench/writing` | 80 frozen samples, cap 256, natural EOS | 80 | 1, 4, 8 | 3 | reasoning truncated at ~254 tokens/request on both runtimes |
| `speedbench/summarization` | 80 frozen samples, cap 256, natural EOS | 80 | 1, 4, 8 | 3 | predominantly natural EOS |
| `longctx` | 32768 / 131072 / 255000 prompt tokens, cap 64 | 2 probes × 3 replicates | 1 | 3 | cold = probe-1 rep0 (one sample) |

Temperature 0, seed 42, timeout 300 s. Workload checksums match across the 5
manifests (throughput `9ddbf764…`, writing `48996d9f…`, summarization
`e1d3aa74…`; check R6). The throughput prompt tokenizes to **~2262 tokens**,
not 2048: `usage.prompt_tokens` is authoritative.

Metric definitions (binding; see [benchmark protocol](../../benchmarks/protocol/README.en.md)):
`output_tok_s` = `usage` tokens / request window (first request start to
last completion, TTFT included). **TPOT** = (e2e − TTFT)/(completion_tokens − 1)
is the estimate of pure decoding; **ITL** is inter-chunk and degenerates to
zero on Pico (multi-token chunks arrive in bursts), so it must not be used
to compare decoding across runtimes. Replicate medians use `statistics.median`;
dispersion is reported as min/max and percentage spread.

## 4. Reconciliation (checks R1–R8)

| Check | Result | Detail |
|---|---|---|
| R1 raw medians → outcomes matrix | PASS | 252 cells in 63 rows; 18 warmup groups skipped (client excludes them from `medians_by_unit`) |
| R2 token identity (usage sum, tok/window) | PASS | 162 unit summaries checked against request records |
| R3 error and unit count identity | PASS | 45 / 36 / 27 non-warmup units |
| R4 warmup retained in raw results, excluded from medians | PASS | no warmup key/value/replicate in `medians_by_unit` |
| R5 no truncated/failed unit in a delta | PASS | all canonical units complete |
| R6 identical workload and protocol checksums | PASS | 5 manifests |
| R7 measured build = release 1.1.0 digest | PASS | digest + restore to 8 slots + healthy |
| R8 resource peaks recomputed from tegrastats logs | PASS | see §8 (two scopes) |

R2 required particular attention: the client writes **one warmup pass per
replicate**, so the grouping key must include `replicate`. Otherwise 30
warmup requests collapse into one bucket and the usage sum does not match
(3840 vs 1280). The generator was corrected, not the data.

## 5. Synthetic throughput and SPEED-Bench

Sources: [throughput](data/table-throughput.csv), [writing](data/table-speedbench-writing.csv),
[summarization](data/table-speedbench-summarization.csv).
Delta = (EfestoAI / NVIDIA − 1) × 100. For latency ratios, E/N below 1 means
EfestoAI is faster.

| Suite | C | EfestoAI tok/s | NVIDIA tok/s | Delta | E dispersion (replicate min–max, %) | TTFT p50 E/N (ms, ratio) | TPOT p50 E/N (ms, ratio) |
|---|---|---|---|---|---|---|---|
| throughput | 1 | **112.427** | 83.825 | **+34.1%** | 88.267–112.498 (21.55%) | 296.6 / 57.5 (5.158) | 6.3 / 11.9 (0.529) |
| throughput | 4 | 194.017 | **207.403** | **−6.5%** | 98.737–195.927 (50.09%) | 443.3 / 132.2 (3.353) | 15.0 / 17.6 (0.852) |
| throughput | 8 | **240.455** | 216.469 | **+11.1%** | 238.676–240.628 (0.81%) | 598.6 / 2366.5 (0.253) | 24.8 / 17.5 (1.417) |
| writing | 1 | **128.508** | 78.198 | **+64.3%** | 124.226–128.768 (3.53%) | 109.8 / 58.5 (1.877) | 7.3 / 12.5 (0.584) |
| writing | 4 | **234.748** | 194.971 | **+20.4%** | 226.475–239.342 (5.48%) | 166.6 / 140.0 (1.190) | 16.1 / 19.7 (0.817) |
| writing | 8 | **304.255** | 196.506 | **+54.8%** | 300.725–308.125 (2.43%) | 204.6 / 5194.2 (0.039) | 25.2 / 19.6 (1.286) |
| summarization | 1 | **145.864** | 85.785 | **+70.0%** | 140.980–145.986 (3.43%) | 115.1 / 60.3 (1.909) | 6.2 / 11.3 (0.549) |
| summarization | 4 | **268.572** | 217.484 | **+23.5%** | 256.856–271.475 (5.44%) | 159.0 / 138.9 (1.145) | 13.9 / 17.6 (0.790) |
| summarization | 8 | **354.692** | 218.247 | **+62.5%** | 348.604–355.184 (1.86%) | 220.7 / 4221.4 (0.052) | 21.1 / 17.7 (1.192) |

Interpretation:

- At C1 EfestoAI leads on all three suites, primarily because of faster
  decoding (TPOT 6.2–7.3 ms vs 11.3–12.5 ms), while NVIDIA has lower TTFT.
- At recipe-matched C4, synthetic throughput is the **only case where NVIDIA
  leads** (−6.5%): 4 Pico slots vs 4 admitted sequences, but different
  mechanisms. EfestoAI still leads on SPEED-Bench (+20.4 / +23.5%).
- At C8 EfestoAI leads on aggregate throughput (+11.1 / +54.8 / +62.5%)
  but **loses on per-token decoding** (TPOT ratios 1.417 / 1.286 / 1.192):
  NVIDIA queues (TTFT p50 2.37–5.19 s); EfestoAI admits 8 sessions and pays
  in TPOT. Aggregate C8 throughput is not single-user speed.
- **Convention difference vs T02**: T02 §8.1/§8.7 reports “vLLM +6.9%” at
  C4 (reciprocal 207.403/194.017 − 1). The convention here
  (EfestoAI/NVIDIA − 1) gives **−6.5%**. Both are valid under their conventions.
- **Overstatement in T02 §8.7**: “Pico wins everywhere” on decoding is false
  at C8 (TPOT ratios 1.417 / 1.286 / 1.192 > 1). It holds at C1 and C4.

### 5.1 Chart

![Aggregate output throughput — EfestoAI Pico vs NVIDIA vLLM recipe](figures/fig-throughput-speedbench.png)

Panels show suites; rows show concurrency; bars are medians of 3 replicates.
Direct value labels are provided (two hues have contrast below 3:1 on white),
with delta % per row. Full conditions appear in the figure footer.

## 6. Latency

![Latency breakdown — TTFT, TPOT, E2E](figures/fig-latency.png)

Three panels, one y-axis each (no dual axis); TTFT uses a logarithmic scale
spanning two orders of magnitude. E2E is expressed in ms for consistent units.
The CSVs use `latency_direction`: “lower is better; ratio = EfestoAI / NVIDIA”.

## 7. Long context and C4 stress

Sources: [long context](data/table-longcontext.csv), [C4 stress](data/table-stress-c4.csv),
[default C4](data/table-c4-default.csv).

![Long context 32K/128K/255K](figures/fig-longcontext.png)

| Size | Regime | n | EfestoAI TTFT p50 (s) | NVIDIA TTFT p50 (s) | EfestoAI TPOT p50 (ms) | NVIDIA TPOT p50 (ms) |
|---|---|---|---|---|---|---|
| 32K | cold | 1 | **2.806** | 4.894 | **5.00** | 10.60 |
| 32K | warm | 5 | 0.521 | **0.082** | **4.90** | 10.60 |
| 128K | cold | 1 | **11.315** | 19.659 | **5.10** | 10.70 |
| 128K | warm | 5 | 0.372 | **0.164** | **5.10** | 10.70 |
| 255K | cold | 1 | **28.441** | 46.703 | **7.40** | 11.90 |
| 255K | warm | 5 | 1.101 | **0.253** | **7.30** | 12.90 |

Interpretation:

- **Cold prefill**: EfestoAI is 1.64–1.74x faster (4.894/2.806 = 1.744;
  19.659/11.315 = 1.737; 46.703/28.441 = 1.642).
- **Warm TTFT**: NVIDIA is 2–6x faster (0.082–0.253 s vs 0.372–1.101 s):
  block-cache hits near 100% versus Pico PLE 84–98%, with slower lookup.
- **Decoding (TPOT)**: EfestoAI is ~1.4–2.1x faster across sizes and regimes.
- At warm 128K EfestoAI TTFT (0.372 s) is **lower** than warm 32K (0.521 s)
  because the measured PLE hit rate is 98% at 128K versus 84% at 32K:
  more prompt tokens but less prefill.
- `pico-4slot` ≈ `pico-8slot` in warm C1 throughput (51.880 vs 51.849 at 32K;
  65.036 vs 65.378 at 128K; 26.342 vs 26.426 at 255K tok/s); the difference stays below 1% at all three sizes. The chart uses the 8-slot profile.
- vLLM does not expose per-request `cached_tokens`, so NVIDIA's warm rows
  are **inferred** from the drop in TTFT, not observed directly
  (`observed_cache` always `cold`).

### 7.1 C4 multi-session stress (adapter protocol, configuration-different)

![C4 stress — overlapped vs serialized prefill](figures/fig-stress-c4.png)

| Run | Regime | 32K wall / TTFT p50 / hit | 128K wall / TTFT p50 / hit | TTFT per session (128K) |
|---|---|---|---|---|
| vllm-recipe-r3 | warm | 0.95 s / 0.188 s / 100% | 1.29 s / 0.373 s / 100% | 0.370 / 0.371 / 0.375 / 0.373 |
| vllm-recipe-r3 | cold (post-restart) | 6.01 s / 5.296 s / 75% | 24.96 s / 19.964 s / 60.7% | 19.964 / 19.964 / 19.968 / 19.962 |
| pico-4slot | 32K warm from campaign, 128K evicted | 2.60 s / 1.833 s / 83.8% | 47.91 s / 36.710 s / **0%** | 12.580 / 24.634 / 36.710 / 47.694 |

At 128K EfestoAI TTFT grows by ~12 s per session (increments 12.054 / 12.077 /
10.984 s), indicating **serialized prefill across slots**, without
chunked-prefill overlap. The original report attributes the 0% hit rate
to eviction of 128K blocks from the 512 MB PLE by the campaign's 255K workload.
NVIDIA's prefill is overlapped. `/reset_prefix_cache` returns 404 on this
vLLM build; cold conditions were obtained using `docker restart qwen4`.
Pico does not expose `admission_rejections` (blank in the CSV, not zero).

### 7.2 Four-slot profile (installer default) vs NVIDIA recipe

Source: [table-c4-default.csv](data/table-c4-default.csv), containing full rows
with dispersion, TTFT p99, finish reasons and total tokens. Summary:
throughput −6.5%, writing +20.4%, summarization +23.5%; EfestoAI TPOT is lower
in all three (0.852 / 0.817 / 0.790); NVIDIA TTFT is lower in all three
(3.353 / 1.190 / 1.145). `latency_better = nvidia` on all three.

## 8. Host resources (tegrastats)

Source: [table-resources.csv](data/table-resources.csv). **Two scopes** are
reported because the vLLM RAM/VIN peaks in T02 §9 cannot be reproduced from
the declared primary log:

| Scope | Peak RAM (MB) | SWAP | tj max (°C) | CPU max (°C) | VDD_GPU max (mW) | VIN max (mW) |
|---|---|---|---|---|---|---|
| vLLM phase — primary log `tegrastats-vllm-phase2.log` (1 Hz) | 63525 / 125686 | 694 / 32768 | 70.093 | 65.843 | 56147 | 156094 |
| vLLM phase — scope T02 §9 (primary + secondary log 5 s) | 63690 / 125686 | 694 / 32768 | 70.093 | 65.843 | 56147 | 159342 |
| Pico phase — `tegrastats-pico-phase.log` (1 Hz) | 58821 / 125686 | 694 / 32768 | 67.531 | 63.000 | 55362 | 167628 |

- The vLLM RAM peak (03:53:36 CET = 02:53:36 UTC) is inside the declared
  window (00:54:32 → 02:56:10 UTC). The VIN peak in the T02 scope
  (03:56:31 CET = 02:56:31 UTC) is **21 s after** the end, during Pico
  restore. The other four vLLM measurements match across scopes.
- Pico peaks match T02 §9 exactly.
- Profile: nvpmodel 120 W; `jetson_clocks` could not run (root-only, no sudo),
  so frequencies were observed through tegrastats. No obvious thermal
  throttling (tj ≤ 70.1 °C).

## 9. Published NVIDIA values (N/A)

Source: `NVIDIA-AI-IOT/jetson-ai-lab`, `src/data/benchmarks.json`, rev
`1291c46b741215d5e876cdc251d98f687218cb13` (2026-12-24), blob
`e3f4a9d4a6acbb6dd67231df96c05d318bccc233`, last file change
`d6b39145653a` (2026-11-10). Re-verified during the campaign on 2026-12-27:
22 model keys, **no `qwen4-35b-a3b`** → **N/A**.

The baseline is therefore the official NVIDIA recipe measured **locally**
in the same campaign under the same frozen protocol. Qwen4 is not replaced
with other models. The sibling A3B checkpoints (`qwen3-5-35b-a3b`,
`qwen3-6-35b-a3b`) are listed in [published-values.json](data/published-values.json)
**only as context**, without calculated deltas.

## 10. Cache and speculative decoding

Source: [cache-and-spec-decode.json](data/cache-and-spec-decode.json).

- vLLM server, cumulative baseline: prefix cache 1994672/2113930 = **94.4%**
  (including pre-campaign history, not a per-request hit rate); speculative
  decoding drafts 6713 / draft tokens 20139.
- `vllm bench serve` acceptance: C1 32.31% (accepted length 1.97;
  per-position 52.51 / 28.36 / 16.06%), C8 34.34% (2.03; 55.67 / 30.15 /
  17.19%). One-sided cross-check (vLLM CLI; no Pico equivalent).
- Pico per-request `cached_tokens`: needle 83.8% / 97.7% / 96.8% at
  32K/128K/255K; campaign longctx 84% @32K and 98% @128K; stress 83.8% @32K
  and **0%** @128K (eviction).
- The final vLLM snapshot was taken after restart (counters reset), so it is
  not cumulative across the campaign; clean deltas are in the stress JSON.

## 11. Recorded anomalies

1. **tegrastats scope**: T02 §9 vLLM RAM/VIN peaks come from the secondary
   5 s log rather than the declared primary 1 Hz log; the T02-scope VIN
   peak falls 21 s outside the window. Both scopes are exported (§8).
2. **Delta convention**: T02 “+6.9%” (reciprocal) vs this report “−6.5%”
   (§5). Recorded without rewriting T02.
3. **T02 §8.7 overstatement**: “Pico wins everywhere” for decoding is
   false at C8 (§5).
4. **Cold-replicate-0 asymmetry**: `vllm-recipe-r3` ran
   `--concurrency 1,4,8` in one process, so at C4 the 50 prompts were
   already cached (rep0 C4 = 207.403 = median, spread 4.42%);
   `pico-4slot` ran `--concurrency 4` in a separate process after container
   recreation (rep0 C4 = 98.737 vs 194.017/195.927, spread **50.09%**,
   rep0 TTFT 0.978 s vs 0.443 s). EfestoAI's C4 median is replicate 1,
   a warm value; the asymmetry must be disclosed. The same applies to
   C1 (`pico-8slot` rep0 88.267 vs 112.498/112.427; spread 21.55%) and
   `vllm-recipe-r3` C1 (rep0 64.013, TTFT 7.9x the median).
   `pico-8slot` C8 spread is 0.81% (warm from C1).
5. **`pico-4slot@255000` lacks a cold sample**: probe-1 rep0 shows
   `observed_cache='warm'`, `cached_tokens=22528` (8.8% of 256025), and TTFT
   26.196 s, against the genuinely cold `pico-8slot` 28.441 s. Both runs
   execute longctx in the same order (32768 → 131072 → 255000, confirmed by
   `runner.log`): 32K blocks survive into the 255K probe only in the 4-slot
   profile. Mechanism unproven (PLE eviction / per-slot allocation).
6. **Non-deterministic vLLM completion length at 255K**: 54/56/64/64/56/64
   tokens across replicates despite temperature 0 and seed 42; Pico stays
   at 36. At 32K and 128K vLLM stays at 53. Reasoning fields differ
   (Pico `delta.reasoning_content`, vLLM `delta.reasoning`).
7. **vLLM `observed_cache` always “cold”** (no per-request `cached_tokens`);
   its cold/warm split is inferred from TTFT.
8. **Negative outcomes retained**: invalid `vllm-recipe` (client tuple bug,
   978 HTTP 400 errors, throughput inflated ~2x), and partial
   `vllm-recipe-r2` (18 longctx errors). Both are retained in
   `outcomes-matrix.csv` with provenance; the comparative results use
   only the three canonical runs.

## 12. Limitations

Inherited from [T02 §12 (Italian)](../jetson-ai-lab/T02.md): longctx C1-only
under the frozen protocol; warm-dominant medians (cold = a single replicate);
final vLLM metrics after restart; no `jetson_clocks`; 256-token cap truncates
writing; C8 exceeds max-num-seqs 4 and queues; agent-session interference
(~1 request/turn on :8000, idle drift 0, not removed from medians);
vLLM lacks per-request `cached_tokens`; throughput prompt ~2262 tokens;
tegrastats timestamps in local CET; longctx workloads excluded from checksums;
degenerate Pico ITL; one-sided bench serve cross-check; different needle
regimes; 4-slot profile tested at C4 plus longctx C1.

Report-specific limitations:

1. **No live measurements on :8000 during T03** to avoid agent interference;
   the report uses frozen T02 data, with at most read-only Docker inspections.
2. **No published NVIDIA value for Qwen4-35B-A3B** (§9), so the local
   recipe is the baseline; no deltas against sibling models.
3. **C4 and C8 configuration-different**: the delta is reported with a caveat
   and is not presented as a like-for-like test (§1).
4. **Deployment comparison, not solely engine performance**: checkpoint,
   NVFP4 quantization, MTP vs DFlash2, rank-2 abliteration, slots, sampling,
   cache and system configurations differ.
5. **No quality claim from tokens/s alone**: response correctness
   (needle, output form) is observed only where measured (T02 §8.6);
   it cannot be generalized.

## 13. Safe procedure and restore evidence

- Production `efestoai-qwen4` paused with `docker stop` (not `rm`) during
  the vLLM phase; exclusive GPU lock; pre-stop smoke `smoke/pico-pre.txt`.
- Restore verified **twice** (post1 02:57:17Z, post2 03:39:12Z): health,
  OpenAI smoke, Anthropic smoke (end_turn + text), digest identity
  `e2592c0813f6…`, mounts `:ro`, port `0.0.0.0:8000`, RestartCount 0,
  `PICO_MAX_SLOTS=8`. Generator check R7.
- Resume keyed by `protocol_hash` (includes `runtime_label` and concurrency,
  so checkpoints are not shared across runtimes); `--force` for full reruns;
  warmup retained in raw data but excluded from medians.
- Final tree clean; negative outcomes retained with `NEGATIVE-OUTCOME.txt`.

## 14. EfestoAI's position and recommendation

**Where EfestoAI leads** (medians of 3 replicates, same protocol):

- Lower TPOT at C1 and C4; at C1, 6.2–7.3 ms vs 11.3–12.5 ms across
  throughput/SPEED-Bench. Long-context TPOT is 4.9–7.4 ms vs 10.2–12.9 ms,
  or ~1.4–2.1x faster decoding. See §5 for the higher absolute C4 TPOT values.
- Cold long-context prefill: 1.64–1.74x (2.806 vs 4.894 s at 32K).
- End-to-end throughput at C1 (+34.1%) and C8 (+11.1%), and SPEED-Bench at
  C1/C4/C8 (+20.4% … +70.0%).
- Admission of 8 actual sessions where vLLM (max-num-seqs 4) queues:
  TTFT p50 0.20–0.60 s vs 2.37–5.19 s at C8.

**Where EfestoAI trails**:

- Recipe-matched synthetic throughput at C4 (−6.5%): 4 slots vs 4 admitted
  sequences, with different mechanisms.
- Warm long-context and C1 SPEED-Bench TTFT (0.37–1.10 s vs 0.08–0.25 s;
  110–115 ms vs 58–60 ms): vLLM block-cache hits near 100% and rapid lookup
  beat Pico PLE's 84–98%.
- C4 stress at 128K with NVIDIA overlapped prefill: EfestoAI TTFT grows
  ~12 s/session (serialized prefill, 0% hits).
- Per-token decoding at C8 (TPOT ratio 1.19–1.42), reflecting the cost of
  admitting 8 sessions.

**Relevance to agentic workloads**: agents make many short requests with
reused prompts (system prompt + history). At low-to-medium concurrency this
can be decode-bound, where EfestoAI leads on TPOT and C1 throughput. However,
reused history is served by PLE with 84–98% hits rather than the block cache's
near-100% hits; NVIDIA retains lower warm TTFT on long reused prompts.
For offline batches beyond four simultaneous sessions, EfestoAI has an
admission advantage in the tested setup; for a single session with a very
long warm prompt, NVIDIA prefills faster.

**No generalized quality claim**: tokens/s do not measure response quality.
Content correctness evidence is limited to the needle probe (T02 §8.6,
needle `ZULU-7-7902699B`, 3/3 on both runtimes, different regimes noted).

## 15. Direct references

| Source | Rev / digest | Date |
|---|---|---|
| `NVIDIA-AI-IOT/jetson-ai-lab` `src/data/benchmarks.json` | repo `1291c46b7412…`, blob `e3f4a9d4a6ac…` | 2026-12-24 (file: `d6b39145653a`, 2026-11-10) |
| Checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` | `ec22828e5c35e505b43c195133deb49a97e1c851` | — |
| Image `xcesco/vllm-qwen4-thor:2026.12` | ImageID `sha256:0020f3d8a716…`, build `f247de72ba79…` | — |
| Image `efestoai-thor-qwen4:1.1.0` | `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8` | — |
| NVIDIA tutorial `genai-benchmarking` / `benchmarks.ts` | frozen in T01 §3 | — |
| Campaign execution | [T02 (Italian)](../jetson-ai-lab/T02.md) (branch `epic26/t02-execution`) | 2026-12-27 |
| Protocol + client | [T01 (Italian)](../jetson-ai-lab/T01.md), [protocol/README.en.md](../../benchmarks/protocol/README.en.md) | 2026-12-26/27 |

## 16. Regeneration

```bash
python3 -I scripts/jetson-bench-report-data.py       # data/: 12 CSV/JSON, 8 PASS
python3 -I scripts/jetson-bench-report-figures.py    # figures/: 4 PNG
```

The two generators use stdlib + matplotlib 3.6.3 (numpy 1.26.4, Python
3.12.3) and read exclusively from `benchmarks/results/20261227-t02-campaign/`.
Chart palettes use categorical slots 1–3 from the reference dataviz instance,
validated on white (worst adjacent CVD Delta E 26.6; all-pairs 12.6 for three
series). Orange 2.88:1 and aqua 2.54:1 on white; direct labels are included
on every mark and CSVs provide the table view.
