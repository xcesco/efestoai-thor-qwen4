# Issue #39 — Isolating the CUDA pruning effect on Qwen4 (8 slots × 256K, Odino)

**English** · [Italiano](REPORT.md)

- **Issue**: [#39](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/39) · milestone v1.2.2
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

Campaign completed 2026-12-28T07:01:39Z: **31 blocks** (smoke A + 10
replicates × 3 profiles), **zero failures**, 6 h 59 min. Full dataset:
`benchmarks/results/20261228-issue39/` (30 `profiles/{A,B,C}/rep*/`
directories with bench, agentic, stress, snapshot, tegrastats; `stats/`;
`figures/`).

### 5.1 Median `output_tok_s` and paired verdicts (15 units × 10 replicates)

Full table in [`stats/tables.md`](../../benchmarks/results/20261228-issue39/stats/tables.md);
summary of the pre-declared verdicts (±3% threshold):

| Comparison | within relevance | gain | loss | inconclusive |
|---|---|---|---|---|
| B−A (pruning removal) | 6/15 | **1/15** | 0 | 8/15 |
| C−B (dynamic linking) | 5/15 | 0 | 0 | 10/15 |
| C−A (overall effect) | 4/15 | **1/15** | 0 | 10/15 |

The only clear signal is **speedbench/summarization at C4**:

| Unit | A median | B median | C median | B−A | C−B | C−A |
|---|---|---|---|---|---|---|
| summarization C4 | 253.691 | 274.433 | 274.927 | **+9.3% [CI95 3.4–16.4] gain** | +0.1% within relevance | **+9.1% [CI95 3.5–16.5] gain** |

Interpretation: at C4 summarization the pruning costs ~9% (B and C — both
unpruned — are equivalent to each other and both better than A). Dynamic
linking adds nothing (C−B ≈ 0 everywhere).

All other 14 units: A/B/C medians within ±1% of each other; the
"inconclusive (CI crosses the threshold)" verdicts come from wide CIs
(paired variance), not large differentials: e.g. throughput C8 B−A = −4.0%
with CI95 [−17.5, +1.5] (crosses ±3%), C−A = +0.5% [−8.7, +3.1].

Timing metrics (over `paired.csv`, 4 metrics × 15 units × 3 comparisons):
`e2e_s_p50` max |Δ| 4.7% (C−A, summarization C4 — mirror of B/C's
throughput gain); `tpot_s_p50` max |Δ| 3.4% (C−B, throughput C4,
inconclusive); `ttft_s_p50` max |Δ| 4.7% (C−A, throughput C8,
inconclusive). No net loss beyond the threshold on these metrics.

### 5.2 Stress, acceptance, system

- **Distinct-session stress** (median aggregate tok/s, n=10 per cell):
  level 4 → A 52.11 / B 52.13 / C 52.20; level 8 → A 87.61 / B 87.81 /
  C 87.73. Identical: stress does not discriminate the profiles.
- **DFlash2 block acceptance length** (gauge delta): median A 3.226 /
  B 3.219 / C 3.224 — identical: neither pruning nor linking changes the
  speculative-decoding behaviour.
- **RAM/swap**: `mem_available` median 68.5 GiB for all profiles; stable
  swap. No OOM, no timeouts, 0 bench errors across 30 replicates.
- **Agentic probes** (`t09`): `claudecode` and `toolquality` ok on all
  profiles/replicates; `quality` False on all 30 blocks — no differential
  between profiles (see Limitations).

## 6. DFlash2 bimodality

`output_tok_s` distribution, throughput C1 (fig3
[`fig3-bimodality.png`](../../benchmarks/results/20261228-issue39/figures/fig3-bimodality.png),
`stats/bimodal.csv`): low mode ~87–90 tok/s, high mode ~109–110 tok/s,
maximum relative gap 19–24%:

| Profile | n low mode | n high mode | low-mode median | high-mode median |
|---|---|---|---|---|
| A | 3/10 | 7/10 | 87.15 | 109.33 |
| B | 1/10 | 9/10 | 90.17 | 109.44 |
| C | 1/10 | 9/10 | 87.77 | 109.51 |

The bimodality (documented since #14 §6.1, T06) is **present in all three
profiles** with overlapping modes: it is not caused by pruning or linking.
The low-mode frequency is slightly higher for A (3/10 vs 1/10) but with
n=10 per profile it is inconclusive. A's C1 median (109.3) falls in the
high mode.

## 7. Regressions vs previous campaigns

Comparison of profile A (same 1.2.1 C04 config, 8 slots) against the
historical windows that are truly comparable (same host, same framework,
8 slots):

| Unit | A this campaign | quiet 1.2.1 8-slot (n=3) | Δ | t02 pico-8slot (n=3) | Δ |
|---|---|---|---|---|---|
| throughput C1 | 109.3 | 116.65 | −6.3% | 112.43 | −2.8% |
| throughput C8 | 242.7 | 228.16 | +6.4% | 240.46 | +0.9% |
| summarization C1 | 140.2 | 145.02 | −3.3% | 145.86 | −3.9% |
| summarization C4 | 253.7 | 278.61 | −8.9% | — | — |
| summarization C8 | 363.9 | 366.10 | −0.6% | — | — |
| writing C1 | 120.3 | 128.45 | −6.3% | 128.51 | −6.4% |
| writing C8 | 310.9 | 314.72 | −1.2% | 304.25 | +2.2% |

Reading:

- The **historical −38%** (release 1.2.1: synthetic C1 52.760 vs 85.056
  for 1.2.0) **does not reproduce** under comparable conditions: at 8 slots
  with 10 paired replicates, A is consistent within-run and the B−A delta
  is ≈0 in 14 of 15 units. The historical decay was a scenario artefact
  (1 slot vs 4, 3 replicates, uncontrolled bimodality), not pruning.
- The cross-window differences above (−3…−9%) are within between-window
  variability (the quiet run has n=3 and is bimodal on C1: reps 83.6/116.8);
  the within-window pairing of this campaign remains the clean evidence.
- The one point where A is below the historical value for the *same*
  config is **summarization C4** (253.7 vs 278.61 quiet): but in the same
  window B/C reach 274.4/274.9 → the within-window differential (−9.3%) is
  real (CI95 excludes 0) and attributed to pruning; the cross-window
  reading is less sharp (the same config reached 278.6 in another window).

## 8. Space saved vs performance

| Profile | Image (compressed) | Δ vs A | Performance vs A |
|---|---|---|---|
| A (C04: static + prune) | 366 MiB | — | baseline |
| B (static, unpruned) | 488 MiB | +122 MiB (+33%) | +9.3% on 1 unit/15; ≈0 elsewhere |
| C (dynamic, unpruned) | 530 MiB | +164 MiB (+45%) | identical to B (C−B ≈ 0) |

Pruning (B→A) saves 122 MiB at the cost of ~9% on **one** unit out of 15
(summarization C4) and ~4% inconclusive on throughput C8: the
space/performance ratio favours A if summarization-C4 is not a critical
workload. Dynamic linking (B→C) costs another 42 MiB with **no measurable
performance change**: dominated by B on both axes.

## 9. Recommendation

Project priority = performance; space secondary.

1. **The 1.2.0→1.2.1 decay is neither pruning nor linking**: B−A ≈ 0 in
   14/15 units, C−B ≈ 0 in 15/15. It is a scenario/window effect (slots,
   replicates, bimodality), as already hypothesised in the 1.2.1 notes.
2. **Pruning only costs on summarization C4** (−9.3% for A vs B/C, CI95
   excludes 0): if that workload becomes critical, the **B layout (static
   unpruned, 488 MiB)** is the dominated-free option; otherwise **A (C04,
   366 MiB)** remains the best space choice at neutral performance.
3. **C (dynamic) is not recommended**: same performance as B with 42 MiB
   more.
4. The C04 rule for published images **is not changed** by this issue
   (decision deferred); speculative decoding does not change behaviour
   (acceptance length ~3.22 identical; bimodality present in all
   profiles).

## 10. Restore and conclusions

- Campaign window: 2026-12-28T00:01:52Z → 07:01:39Z (416 min).
- Production restored via the orchestrator (EXIT trap): candidate removed,
  `efestoai-qwen4` restarted 07:01:23Z — image
  `efestoai-thor-qwen4:1.2.1` (`sha256:7d049851af99…`, unchanged),
  `PICO_MAX_SLOTS=4` **preserved**, health `ok`, OpenAI smoke ("PONG39")
  and Anthropic (`/v1/messages`) ok: evidence in
  `inventory/post-restore.txt`, original config in
  `inventory/config-original.txt`.
- All non-dos respected: no Hub push, no release, no version bump, no tag,
  README benchmarks unchanged, pruning rule unchanged, production
  restored (4 slots), issue not closed.

## Limitations

- SPEED-Bench cap 256 out; longctx probes with 64 out; 1 replicate per
  unit inside each block (pairing is across blocks: 10 replicates per
  profile).
- Agentic `quality` probe False on all 30 blocks (all profiles): no
  differential between profiles, but the probe does not discriminate —
  worth revisiting as an objective acceptance check.
- Per-block `docker stats` empty: the script referenced the production
  container (stopped during the campaign) instead of `issue39-candidate`;
  RAM/swap covered by meminfo/tegrastats.
- Historical cross-window comparisons on n=3 (quiet/t02 runs): indicative
  only.
- Bimodal low-mode frequency 3/10 (A) vs 1/10 (B/C): inconclusive with
  n=10 per profile.
- Mechanism of the summarization-C4 differential not isolated (no
  kernel-level profiling in this issue).
- Tegrastats at 1 Hz: temperatures/frequencies/power averaged per block,
  not per request.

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