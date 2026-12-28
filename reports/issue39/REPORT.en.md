# Issue #39 — Isolating the CUDA pruning effect on Qwen4 (8 slots × 256K, Odino)

**English** · [Italiano](REPORT.md)

- **Issue**: [#39](https://github.com/xcesco/efestoai-thor-qwen4/issues/39) · milestone v1.2.2
- **Branch**: `issue-39-pruning-isolation` · **Worktree**: `/home/odino/git/wt-issue39`
- **Execution date**: 2026-12-28 (see `campaign.log` for the UTC window)
- **Host**: NVIDIA Jetson AGX Thor T5000 (tegra264), JetPack R39.2.1, 128 GB
  unified RAM, nvpmodel 120 W — no host changes.
- **Campaign run-id**: `20261228-issue39` · **Directory**: `benchmarks/results/20261228-issue39/`
- **Pre-execution plan**: [`experiments/issue39/PLAN.md`](../../experiments/issue39/PLAN.md)
  (practical-relevance threshold **±3%** declared before execution).

## 1. Question and design

Release 1.2.1 (C04 layout: static linking + `nvprune` sm_110/sm_110a on
cuBLAS and cuBLASLt, strip) reported in its notes a synthetic C1 median of
52.760 vs 85.056 tok/s for 1.2.0 (−38%) and +11% TPOT at 255K — but with 3
replicates, 1 slot vs 4, different linking, and the DFlash2 bimodality
documented in experiment #14 (§6.1; T06). Although the quiet A/B window of
1.2.1 later showed longctx neutral within ±2.4%, the causal question stayed
open: **is the decay caused by the pruning, by static linking, or by
something else (speculative-decoding behaviour)?**

Three builds of the **identical 1.2.1 source** (same checkout, same submodule
pin `epic30/lab @ 638188b`, same `IMAGE_VERSION=1.2.1`, same base digests,
same CUDA 13.5.1 toolchain, same 20-SM knobs):

| Profile | Local tag | LINK_MODE | PRUNE_CUBLAS | PRUNE_LT | Image ID (immutable) |
|---|---|---|---|---|---|
| A · 1.2.1 baseline (C04) | `dev-39-a` (+ `dev-39`) | static | sm110 | sm110 | `sha256:8ccea8eb4526…` |
| B · static, unpruned | `dev-39-b` | static | none | none | `sha256:55a151446ac2…` |
| C · dynamic, unpruned (1.2.0 layout) | `dev-39-c` | dynamic | none | none | `sha256:2e99036edd9e…` |

Separate comparisons: **B vs A** = effect of removing pruning (same link);
**C vs B** = effect of dynamic linking alone; **C vs A** = overall effect.
Full manifest: `experiments/issue39/images.json`; homogeneous measurements
(`scripts/exp-measure-image.sh`) in
`benchmarks/results/20261228-issue39/measurements/`.

**Build evidence** (logs in `logs/issue39-build-{a,b,c}.log`, worktree):

- A: `nvprune` run on both libraries (libcublas 125,485,776 → 85,305,680 B;
  libcublasLt 929,233,282 → 800,123,218 B) for sm_110 and sm_110a;
  `LINK static: LT=/static/libcublasLt-pruned.a
  CU=/static/libcublas-pruned.a`; `ldd` without `libcublas`/`libcublasLt`
  (only `libcudart.so.13` + system libs); strip done.
- B: no `nvprune`; `LINK static: LT=/static/libcublasLt.a
  CU=/static/libcublas.a` (full archives); `ldd` without libcublas.
- C: `ldd` resolves `libcublas.so.13` and `libcublasLt.so.13`; runtime stage
  carries both `.so` (1.2.0 B00 layout).

**Image sizes** (compressed content store; extracted in
`measurements/*/measure-du.txt`): A 383,946,498 B (~366 MiB), B 511,654,639 B
(~488 MiB), C 555,707,854 B (~530 MiB) — consistent with the published
1.2.1/1.2.0 figures.

## 2. Common configuration (identical for A/B/C)

- 8 slots × 262144 tokens (`PICO_MAX_SLOTS=8`; `/metrics` preflight in every
  block: `max_slots=8`, `max_context_tokens=262144`).
- Qwen4-35B-A3B-NVFP4; DFlash2 Agent FP8; dense FP8; KV FP8; abliteration
  rank-2 subspace; Vision on; `PICO_PLE_CACHE_MB=512`.
- Promoted 20-SM knobs unchanged (compose defaults): `PICO_DF_SPLITS=10`,
  `PICO_QSA_BSPLITS=10`, `PICO_QSA_VER_SPLITS=7`, `PICO_GDN_OPT_MASK=240150335`,
  `PICO_MOE_PCTAS_DN=400`, `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20`.
- Frozen inference parameters (protocol #26): temp 0, seed 42, throughput
  2048-in/128-out × 50 prompts, SPEED-Bench writing/summarization (80 frozen
  samples, cap 256 out), longctx 32K/131K/255K (probe-1 cold / probe-2 warm,
  64 out), identical warm-up (10 throughput reqs, 2 speedbench).
- One inference engine active at a time: production stopped for the whole
  campaign (container `efestoai-qwen4` with `docker stop`, not removed →
  original config and 4 slots preserved); no other agentic load; candidate
  container `issue39-candidate` (compose project `efestoai-issue39`) with the
  main checkout's `models/` mounted `:ro`.

## 3. Execution matrix and pairing

10 paired replicates per scenario and profile (rep 01…10). Balanced profile
order per replicate: `[(A,B,C), (B,C,A), (C,A,B)][(r-1) mod 3]` → each
profile occupies each position 10 times (4/3/3); pairing is by replicate
index. Each block (profile × replicate), fixed order:

1. `/metrics` preflight + DFlash2 gauges (`preflight-acceptance.txt`);
2. `jetson_bench.py` (frozen #26 client): suites `throughput`, `speedbench`
   (writing+summarization), `longctx` (32K/131K/255K), concurrency 1/4/8,
   1 replicate — 12 units with warm-up excluded;
3. reproducible agentic replay: `t09_probe.py
   quality/claudecode/toolquality` (1 replicate each, objective outcomes);
4. distinct-session stress: `t08_probe.py concurrency` level 4 and 8
   (`longctx_32768` workload);
5. RAM/swap snapshot (`t08_probe.py snapshot`: meminfo, tegrastats),
   `docker stats`, post metrics (`after-acceptance.txt`).

Between blocks: recreate the candidate with the profile's image and wait
health (timeout 25 min, one retry). Tegrastats at 1 Hz for each block's
whole duration (`tegrastats-block.log`). No slow measurement discarded;
slots always 8.

**Autonomy**: orchestrator `scripts/issue39-campaign.sh` (detached,
heartbeat `status.json`, per-block timeout 45 min / health 25 min / global
960 min, EXIT/TERM/INT traps → restore) + external watchdog
`scripts/issue39-watchdog.sh` (restore guaranteed even if the orchestrator
dies). Initial reduced smoke on profile A before the 30 replicate blocks
(`smoke/`).

## 4. Statistics (pre-declared rules)

For each (profile, scenario, concurrency, phase): n, median, mean, standard
deviation, min/max, p5/p95, CI95 = mean ± 1.96·SEM. **Paired** per-replicate
differences: median %, mean, CI95. Verdict (±3% threshold):

- *within practical relevance* if |paired median Δ| < 3% and n_pairs ≥ 8 and
  the whole CI95 lies inside [−3%, +3%];
- *gain* if Δ ≥ +3% with CI95 > 0; *loss* if Δ ≤ −3% with CI95 < 0;
- *inconclusive* if n_pairs < 8 or the CI95 crosses the threshold (never
  "equivalent" for lack of evidence).

Output: `stats/` (stats_units.csv, paired.csv, bimodal.csv, acceptance.csv,
stress.csv, agentic.csv, systems.csv, images.csv, tables.md, stats.json) —
produced by `scripts/issue39-stats.py`.

## 5. Results

<!-- RESULTS-TABLES -->

## 6. DFlash2 bimodality

<!-- BIMODALITY -->

## 7. Regressions vs previous campaigns

<!-- REGRESSIONS -->

## 8. Space saved vs performance

<!-- SIZE-PERF -->

## 9. Recommendation

<!-- RECOMMENDATION -->

## 10. Restore and conclusions

<!-- RESTORE -->

## Limitations

<!-- LIMITATIONS -->

## Reproducibility

```sh
# build (from the same checkout):
./scripts/issue39-build.sh
# image measurements:
./scripts/exp-measure-image.sh efestoai-thor-qwen4:dev-39-{a,b,c} \
    benchmarks/results/20261228-issue39/measurements/dev-39-{a,b,c}
# campaign (production down for the whole window):
SMOKE=1 nohup ./scripts/issue39-campaign.sh > logs/issue39-campaign.log 2>&1 &
./scripts/issue39-watchdog.sh <campaign-pid> benchmarks/results/20261228-issue39 &
# statistics and figures:
python3 -I scripts/issue39-stats.py
python3 -I scripts/issue39-figures.py
```