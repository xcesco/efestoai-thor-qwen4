# T05 comparative report — Epic #30 «Native 20-SM optimization for Jetson AGX Thor T5000» (English synthesis)

Date: 2026-12-27. Branch: `epic30/lab`. Issue #35 (T05); dependencies #31–#34
all `ai:verified`. Implementer agent: `epic30-main`. Live service
`efestoai-qwen4` (image `efestoai-thor-qwen4:1.1.0`) **active and unchanged**
throughout the campaign (11:46–14:05 UTC): `Up` since 2026-12-27T03:39:01Z,
`RestartCount=0`, `healthy`. Full Italian report: `report-t05.md`.

## Verdict

Five kernel families re-classified from 14 SM to 20 SM. Candidates win at the
microbenchmark — GDN −4.7…−7.3% (kernel), MoE decode DN −8.4…−10.9%, MoE
prefill −5.7…−16.6% (T≥1024), LM head −14.8…−18.9% (M≥24), QSA t1 −9.4%
(B≥2 sparse), DFlash2 −22.6…−24.9% (B=1) — but the theoretical Amdahl ceiling
on the decode step (B=1, TPOT 6.2–7.3 ms from #26) is **~1–3%**, consistent
with the negative end-to-end result of Phase 6. The most promising levers are
**prefill/TTFT** (MoE prefill, GDN path) and DFlash2 single-slot acceptance.
Recommendation: seven candidates behind feature flags with runtime hardware
detection and upstream fallback; no default promoted without an authorized
full-model A/B window.

## Reconciliation highlights (criterion a)

- Submodule pin `5a127b9` = v0.14.0 in every manifest; campaign patches
  committed in the submodule on top of it: `ddf3b59` (MoE) → `ae5ad76` (LM
  head) → `fcb4430` (DFlash2) → `638188b` (QSA); final pin `638188b`.
- Build: `nvcc -O3 -std=c++20 -gencode arch=compute_110a,code=sm_110a
  --use_fast_math`, CUDA 13.2; seed 42; family-specific fp32 tolerances;
  A/B order alternated; clock 1048.58 MHz warm.
- Every canonical dir keeps CSV + manifest.json + activity.log +
  tgrastats.log + runner.log + stdout.log + build.log + git-sha/branch +
  runner.env. Excluded: lock aborts (2), build fail (1), pre-fix harness
  runs (2), smokes (5), superseded low-clock/variable-iteration runs (7).
- Contaminated rows excluded from verdicts (cv>10%): LM epi1-M7 full (cv
  37–50%), QSA 134612Z, MoE T=8/T=1, DFlash2 S=14 at B=8/511.
- Non-equivalent comparisons excluded: absolute medians drift ~8% between
  runs (clock/service state) → the A/B median delta is the robust statistic;
  full-plan and reduced-plan LM head never mixed in one conclusion.
- Contention documented: `activity.log` shows `requests_in_flight=1,
  decoding=1` during the canonical MoE decode run. Power: single rail, 1–5
  samples/run (VDD_GPU 22.8–24.4 W in the longest run) → not per-kernel
  attributable (explicit missing metric).

## Results summary (criterion b)

Figures: `assets/fig-t05-candidates.png` (delta per phase) and
`assets/fig-t05-amdahl.png` (theoretical Amdahl). Per-kernel tables with
medians, cv, absolute and % deltas, extra memory and dirs are in
`report-t05.md` §2.

| Family | Candidate | Best measured delta | Notes |
|---|---|---|---|
| GDN (30 layers) | `PICO_GDN_OPT_MASK=240150335` (V2, 32 CTA; env-only, zero code) | kernel −4.67% (nc=4) / −6.83% (nc=10); path −2.64% (T=8K) / −0.93% (T=32K) | bit-exact; extra memory 0 (SMEM/CTA 216.1→80.06 KiB) |
| MoE decode (40 layers) | `PICO_MOE_PCTAS_DN=400` (env) and/or `PICO_MOE_WARPS_DN=2` (patch) | DN alone −8.4…−10.9% (T=16/64, 2 runs × 31 reps); pair w2 −6.1…−6.7% (T=64) | GU neutral (stays 336); pair w1 only −4.1% (overlap erodes gain); T=1 unusable |
| MoE prefill mode 9 | `PICO_MOE_M9_TC_CTAS=20` (patch) | −6.4/−8.9% (T=1024), −16.6/−16.0% (T=2048); T=256 neutral | tcgen05 CTA count matters, not overlap (20-ov ≈ serial at T=2048); +0.9 MiB dynamic SMEM |
| LM head | runtime rule 4×SM = 80 CTA (patch `ae5ad76`, fallback 56) | −14.8…−18.9% (M≥24); EPI0-M16 +3.87% regression | bit-exact; live decode path is EPI1 M=7 → parity band → ~0% decode e2e; reduced plan favors 56 |
| QSA (10 layers) | `PICO_QSA_VER_SPLITS=10` / `PICO_QSA_BSPLITS=10` (patch, defaults unchanged) | t1 B≥2 sparse −9.43%; verify −1.86/−2.61% (<5%); t1 B=8 dense +2.94% (contaminated) | S=14 worst fallback; S=28 confirmed B=1 long-context; extra memory 0 |
| DFlash2 (5 layers) | `PICO_DF_SPLITS=10` (patch, default 7) | B=1 −22.63% (A/B) / −24.93% (sweep); B=8/2047 −3.8…−5.0%; B=8/511 +9.96% regression | B-dependent; extra memory 0; use for single-slot/low-B full window |

## Dominant causes (criterion c)

GDN: wave balance / geometry — not occupancy (2 CTA/SM hypothesis refuted by
the API; residency ratio t32/t20 = 1.82 ≈ 2 waves). MoE decode: load balance
— 336 = 24×14 gives a 336/20 = 16.8-wave tail, 400 = 20×20 exact waves. MoE
prefill: tcgen05 CTA count (1 CTA/SM, TMEM-saturating), not overlap. LM head:
wave quantization — 56 = 4×14 → 2.8 waves on 20 SM (0.8-wave tail) vs 80 =
4×20 exact. QSA t1: wave quantization at B≥2 (grid 2·S·B CTA, 80-CTA wave;
S=7 → 1.4 waves, S=10 → 2.0 exact). QSA verify: merge vs parallelism (small
grids, not wave-bound). DFlash2: B-dependent wave/merge trade-off (split1
3 CTA/SM → under-filled at B=1).

Amdahl on the decode step (TPOT 6.2–7.3 ms): LM head ~0% (parity at M≤16),
MoE ~1.0–2.0%, DFlash2 ~0.7%, QSA ~0.2–0.5% → **~1–3% total**, matching the
Phase 6 null end-to-end. Prefill/TTFT levers are larger but their end-to-end
share is not profiled (#26 denominators: C1 TTFT 109.8–296.6 ms; longctx
warm TTFT 0.372–1.101 s).

## Recommendations (criterion d)

Common T5000 variant schema: runtime detection (`cudaDeviceGetAttribute` →
`multiProcessorCount`) + upstream fallback (bit-a-bit v0.14.0) + feature flag
(env/patch; default = v0.14.0 unless stated). Lab-branch-only integration
(`epic30/lab`); no merge/deploy without authorization.

1. GDN mask — **proposed** (flag; kernel ≥5%, path <5% → modest e2e expectation, low risk).
2. MoE DN P=400 — **proposed** (≥5% at T≥8; use together with w2).
3. MoE DN w2 — **proposed** (pair −6.1…−6.7% at T=64, ≥5% reproducible);
   DN400+w2 together not yet tested → validate in A/B.
4. MoE prefill 20 CTA — **proposed** (−5.7…−16.6% at T≥1024; acts on TTFT).
5. LM head 4×SM — **proposed** for verify/logit batch (M≥24); decode live
   unchanged (M=7 parity); caveat: reduced plan favors 56; monitor EPI0-M16.
6. QSA S=10 — **proposed conditionally** (t1 sparse ≥5%; verify <5% →
   default unchanged pending A/B).
7. DFlash2 S=10 — **proposed** for single-slot/low-B full window; keep 7 at
   B=8/511.

Kept-default cases (no gain): LM head decode M≤16 (parity), QSA verify
(<5%), DFlash2 B=8/511 (+10% regression), MoE GU (neutral), MoE prefill
T=256 (neutral). v0.14.0 remains the fallback path in all of them.

## Next: full-model A/B validation plan (criterion e)

Separately authorized maintenance window (service restart with candidate
build; no auto-promote). Workloads: C1/C4/C8 + longctx 32K/128K/255K warm +
vision + quality/tool calling. Metrics: TTFT p50/p95, TPOT p50, decode
tok/s, DFlash2 acceptance, quality/tool-call regression vs #26. Baseline
reference: #26 (C1 TPOT p50 6.2–7.3 ms, TTFT 109.8–296.6 ms; longctx warm
TPOT 4.90–7.30 ms, warm TTFT 0.372–1.101 s). Promote if TPOT/TTFT improve
≥2% without quality regression (honest expectation: decode ~1–3% per Amdahl;
TTFT/prefill and acceptance are the real levers). Rollback: image `1.0.1`
(frozen baseline). Suggested order: (1) MoE prefill 20 CTA + DN P=400/w2,
(2) DFlash2 S=10 single-slot, (3) LM head 4×SM, (4) QSA S=10 + GDN mask.

## Limitations

Microbench-only (not end-to-end); bench-filled unions (no builder
hist/topk) → residual fp32 accumulation-order noise absorbed by tolerance;
MoE T=1 unusable (30–60 µs + service contention), scaling of deltas from
T=16/64 unverified; LM epi1-M7/epi2-M16 cv 37–50% → parity band, not a
measured zero; bench max_ctx 4608 vs 256K service; GDN decode recurrence +
HC4 + sampler + engine glue (~2–3 ms/step) unmeasured; prefill/TTFT share
not profiled end-to-end; power single-rail and coarse; cache/bandwidth not
measured; clock drift ~8% between runs → A/B median deltas are the robust
statistic; QSA/DFlash2/LM-head candidates validated at kernel level only —
the Phase 6 tension (end-to-end null) stays open until the A/B window.

## Reproduction and artifacts

Commands per family: `experiments/20sm/README.md` §riproduzione and
`report-t05.md` §7. Figures: `fig/gen_t05_figs.py` →
`docs/assets/fig-t05-candidates.png` + `fig-t05-amdahl.png` (palette
validated: dataviz reference blue/red pair, CVD/contrast gates ported to
python — no node on Odino). Raw CSV/JSON per dir under `experiments/20sm/
results/20261227T*-<family>/`. Branch/commit: `epic30/lab`; submodule pin
`638188b` (patches `ddf3b59`/`ae5ad76`/`fcb4430`/`638188b` on v0.14.0
`5a127b9`). Issues: #31–#34 `ai:verified`; #35 this report; epic #30.