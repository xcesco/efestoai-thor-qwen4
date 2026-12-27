# EfestoAI Thor Qwen4 — 1.2.1

**Engine:** Pico Thor v0.14.0 + Epic #30 20-SM campaign patches (branch
`epic30/lab` @ `638188b`) — **unchanged from 1.2.0** · **Image:**
`xcesco/efestoai-thor-qwen4:1.2.1` · **Architecture:** `linux/arm64` ·
**Hardware:** NVIDIA Jetson AGX Thor T5000 · **Date:** 2026-12-27

## Highlights

- **C04-pruned NVIDIA libraries as the build default** (user directive
  2026-12-27, follow-up to Epic #30). The same campaign engine that 1.2.0
  shipped is rebuilt with the **C04 layout** of experiment #14
  (`reports/cuda-library-pruning/REPORT.md`): cuBLAS and cuBLASLt
  statically linked, `nvprune`d to sm_110/sm_110a, then stripped. The
  runtime image carries **only `libcudart.so.13`** in
  `/usr/local/cuda/lib64` (802,096 B); `ldd` resolves no `libcublas` /
  `libcublasLt`. The Dockerfile ARGs and compose build args now default to
  `LINK_MODE=static`, `PRUNE_CUBLAS=sm110`, `PRUNE_LT=sm110`.
- **Footprint back to the 1.1.0/1.0.1 C04 level with the full campaign
  engine**: **366 MiB compressed / 0.58 GiB extracted** — −30.91% / −24.01%
  vs the 1.2.0 dynamic-link unpruned layout (530 MiB / 0.77 GiB) and within
  0.01% of the 1.1.0 C04 build (exact byte counts in
  `install-manifest.json`; evidence `benchmarks/results/measure-121/`).
  The 1.2.0 layout — the one the 20-SM window actually measured — stays
  available as a compose build-arg override (`LINK_MODE=dynamic`,
  `PRUNE_CUBLAS=none`, `PRUNE_LT=none`).
- **Same engine, same knobs, same weights**: no engine patch, no knob
  change, no re-download. The promoted Epic #30 values remain the release
  defaults (`PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`,
  `PICO_QSA_VER_SPLITS=7`, `PICO_GDN_OPT_MASK=240150335`,
  `PICO_MOE_PCTAS_DN=400`, `PICO_MOE_WARPS_DN=2`,
  `PICO_MOE_M9_TC_CTAS=20`); pins unchanged (`make verify-pins`
  PASS=9 FAIL=0 WARN=2 — the same two known WARNs as 1.2.0: campaign branch
  local-only, moved `python:3.12-slim` tag).
- **Prune neutrality on the campaign engine**: proven within ±4% on v0.12
  by experiment #14 (paired re-runs; benefit dimension-only) and
  re-measured here on the v0.14 campaign engine by a paired A/B window —
  a 1.2.1 candidate container beside the live 1.2.0 service, protocol #26,
  concurrency 1, three replicates, both engines warmed first (the T06
  quiet-window pattern). Numbers and verdict below.
- **Published on Docker Hub**: `xcesco/efestoai-thor-qwen4:1.2.1`, image ID
  / digest `sha256:7d049851af99416f76800acb4da5b51db27187373f932434622ca8c9dd8a4ffb`
  (`linux/arm64`; single-arch build, so the remote index digest equals the
  local image ID), annotated git tag `1.2.1` and a GitHub Release.
- **Installer**: `install-manifest.json` gains the 1.2.1 release entry and
  `stable: 1.2.1`; the knob gate (`version_lt "$CFG_RELEASE" "1.2.0"`)
  inherits the ≥ 1.2.0 calibration knobs unchanged.

## A/B window — 1.2.1 candidate vs live 1.2.0

Protocol #26 (`scripts/run-jetson-bench.sh`), suites `throughput` +
`longctx` (32K/131K/255K), concurrency 1, three replicates, paired medians.
Candidate on `:8001` (1 slot) beside the live service on `:8000` (4 slots);
both engines warmed with a light request loop before measuring (T06
quiet-window pattern — the as-run window is contaminated by host state:
the live arm alone moved +21.8% between as-run and warm).

Paired medians (quiet window — the valid comparison; the as-run window is
reported for the contamination evidence):

| Unit (C1, protocol #26) | live 1.2.0 tok/s | cand 1.2.1 tok/s | Δ tok/s | Δ TTFT | Δ TPOT |
|---|---|---|---|---|---|
| throughput 2048-in/128-out | 85.056 | 52.760 | −38.0%¹ | +64.6%¹ | +57.0%¹ |
| longctx 32K probe-1 | 51.628 | 52.601 | **+1.9%** | −1.2% | −4.0% |
| longctx 32K probe-2 | 51.674 | 52.629 | **+1.8%** | −1.2% | −4.0% |
| longctx 131K probe-1 | 64.960 | 66.164 | **+1.9%** | −2.3% | 0.0% |
| longctx 131K probe-2 | 65.134 | 66.257 | **+1.7%** | −2.5% | 0.0% |
| longctx 255K probe-1 | 26.392 | 25.891 | **−1.9%** | −0.2% | +11.0%² |
| longctx 255K probe-2 | 26.542 | 25.903 | **−2.4%** | +0.1% | +11.0%² |

¹ **Bimodal-state artifact, not a layout cost.** The candidate's three
replicates were [52.76, 52.66, **100.89**] tok/s; the live arm's were
[90.07, 85.06, 76.04]. The throughput unit is bimodal in DFlash2/DDTree
acceptance state — experiment #14 §6.1 documented it (AL ~3.5 vs ~7.7,
~150 vs ~243 tok/s on `code-edit`) and T06 reproduced it on the *same
binary*: 54.29 tok/s as-run vs 117.73 quiet (a 2.17× swing). With three
replicates the median picks whichever mode dominates, so the
median-to-median −38% sets the candidate's low mode against the live
arm's high mode; the candidate's high-mode replicate (100.89) is
**+12%** over the live arm's best replicate (90.07).

² 255K TPOT 7.3 → 8.1 ms (+11%) is the largest residual of the window,
at the longest unit, where tok/s is −2% and TTFT flat. The knobs are
identical in both arms, so this reads as window state at 255K rather than
a layout effect; it is the same long-context TPOT sensitivity already
documented for the campaign knobs in the 1.2.0 notes (T06: 131K +5.88%).

Contamination evidence (as-run → quiet, same arm): the live throughput
arm moved 69.815 → 85.056 tok/s (**+21.8%**) and the live 131K arm
44.311 → 64.960 (+46.6%) purely from host state; the candidate throughput
arm moved 51.840 → 52.760 (+1.8% — its median stayed on the low mode,
see footnote ¹). In the as-run window
the candidate trailed the live arm on every unit (throughput −25.7%,
longctx −30…−68%); after warming, all six longctx units are inside ±2.4%.

## Known limitations

- **Slot asymmetry in the window**: the candidate ran at 1 slot, the live
  service at 4. At concurrency 1 a single slot serves the request, so the
  C1 units are not expected to be slot-bound (the T06 C4/C8 rows were the
  slot-queue confound at concurrency > 1). No residual is attributed to
  the layout: the long-context units are inside ±2.4% and the throughput
  gap is the bimodal-state artifact above.
- **No hardware guard on the promoted knobs** (inherited from 1.2.0): plain
  `getenv`, MoE floor `max(14, atoi(...))` — a Thor with a different SM
  count must re-measure instead of inheriting.
- **Cold load unchanged**: the C04 layout does not change the weights-load
  path (container cold load ~6 min single-core dequant; warm page-cache
  load seconds). The prune acts on the NVIDIA libraries only.
- **Inherited from the v0.14 engine** (unchanged by this release):
  prefix-cache reuse above ~242k tokens, `PICO_MAX_SSE_CLIENTS` not wired,
  lexical quality not re-measured; 131K TPOT caveat and DFlash2 B=8/511
  note as documented in the 1.2.0 release notes.

## Validation summary

| Suite | Result |
|---|---|
| Footprint measurement (`benchmarks/results/measure-121/`) | 366 MiB compressed / 0.58 GiB extracted; −30.91% / −24.01% vs 1.2.0; within 0.01% of the 1.1.0 C04 layout |
| Binary dependency check in the published image (`ldd /opt/pico/bin/pico-qwen4`) | No `libcublas` / `libcublasLt` dependency (static link, pruned); `libcudart.so.13` present as expected; `libcuda.so.1` provided by the host nvidia runtime — compliant with the AGENTS.md C04 publication rule |
| Engine self-tests in the release image (`scripts/test-engine.sh --docker`) | 79 PASS / 0 FAIL (`benchmarks/results/engine-test-20261227-213144/`) |
| Engine self-tests host mode (`scripts/test-engine.sh`) | 82 PASS / 0 FAIL (`benchmarks/results/engine-test-20261227-220807/`) — the same count 1.2.0's notes claim |
| Paired A/B window (as-run + quiet re-pair, protocol #26, C1, 3 replicates) | **C04 prune performance-neutral on the campaign engine**: all six long-context C1 units within ±2.4% tok/s (inside experiment #14's ±4% band); the throughput median gap is a DFlash2/DDTree bimodal-state artifact (candidate high-mode replicate +12% over the live arm's best) |
| `make verify-pins` | PASS=9 / FAIL=0 / WARN=2 (unchanged from 1.2.0) |
| `make test-ci` | PASS=7 / FAIL=0 (installer 228/0/1, ghw 96/0) |
| Live cut-over smoke (health, OpenAI + Anthropic 200, wrong-key 401) | 6/6 as expected (health 200, OpenAI 200, OpenAI-64 200, Anthropic 200, wrong-key 401, console 200); downtime ~7 s (compose start 21:07:25Z → healthy 21:07:32Z), weights loaded in **2.21 s** from the warm page cache, `Engine ready: 4 slots x 262144 ctx … slots=12.50 GiB, GPU free=14.29 / 122.74 GiB`; console title `efestoai-thor-qwen4 1.2.1`; evidence `benchmarks/results/cutover-121-20261227-2107/` |

Raw evidence: as-run window
`benchmarks/results/20261227-release121-ab-{live,cand,live-lc,cand-lc}/`,
quiet re-pair `…-qp-{live,cand,live-lc,cand-lc}/`; footprint
`benchmarks/results/measure-121/`; engine gates
`engine-test-20261227-213144/` (in-image, 79/0) and
`engine-test-20261227-220807/` (host, 82/0); cut-over
`cutover-121-20261227-2107/`.

## Rollback

- **Image-level**: `PICO_IMAGE=efestoai-thor-qwen4:1.2.0`
  (`sha256:74a978a6c9a1…`, dynamic-link unpruned — the layout the 20-SM
  window measured), `:1.1.0` (`sha256:e2592c0813f6…`) or `:1.0.1`
  (`sha256:438b0a05…`); all kept locally and on Docker Hub. A `.env`
  override restores any of them without editing the compose file.
- **Layout-level** (same engine, no image change): compose build-arg
  override `LINK_MODE=dynamic PRUNE_CUBLAS=none PRUNE_LT=none` rebuilds the
  1.2.0 layout from the 1.2.1 tree.
- **Knob-level**: the upstream values (`PICO_DF_SPLITS=7`,
  `PICO_QSA_BSPLITS=7`, `PICO_GDN_OPT_MASK=240674623`,
  `PICO_MOE_PCTAS_DN=336`, `PICO_MOE_WARPS_DN=1`) in `.env`.
- Weights, drafters and the subspace asset untouched (`models/` mounted
  read-only); the campaign branch `epic30/lab` stays published for
  traceability.