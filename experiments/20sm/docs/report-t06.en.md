# T06 full-model A/B report — Epic #30 «Native 20-SM optimization for Jetson AGX Thor T5000» (English synthesis)

Date: 2026-12-27. Branch: `epic30/lab`. Issue #36 (T06); dependency #35
(`ai:verified`). Implementer agent: `epic30-main`. Authorized maintenance
window (user directive 2026-12-27): candidate container
`efestoai-candidate` (`127.0.0.1:8001`, 2 slots × 262144, image
`efestoai-thor-qwen4:1.2.0-rc1` built from submodule `638188b`) **alongside**
the live `efestoai-qwen4` (`:8000`, image `1.1.0`, up since 03:39:01Z,
untouched), protocol #26 unchanged on both endpoints, candidate stopped at
window end. Full Italian report: `report-t06.md`.

## Verdict

**PROMOTE** of the combined candidate configuration on clean C1 units:
longctx 255K TPOT **−10.96/−12.33%** (QSA long-context win), throughput c1
TPOT −6.45% / aggregate tok-s **+10.86%** (clean reps 117.7/117.8 tok/s =
+4.8% vs the #26 canonical run), every other C1 unit within ±2.04%
(parity-or-better). Regressions documented, not averaged away: longctx 131K
TPOT **+5.88%** (QSA S=10 caveat at B=1; confirmed by two independent
candidate measurements) and C4/C8 = **slot-count confound** (2 vs 8 slots),
not kernel. Rollback = image `1.0.1` (frozen, intact); no deploy in this
window; the slot count is a deployment choice, not a kernel verdict.

## Design

- Candidate knobs (§1.2 of the Italian report): `PICO_GDN_OPT_MASK=240150335`,
  `PICO_MOE_PCTAS_DN=400`, `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20`,
  `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, plus the LM-head patch inside
  the image; `QSA VER_SPLITS=7` and `MOE_PCTAS_GU=336` kept-default (T05
  <2%). Kept-default cases stay v0.14.0-equivalent.
- Protocol #26 unchanged: frozen workloads + checksums, same client, medians;
  longctx runs at C1 only; #26 denominators are context, not threshold.
- Three baselines: baseline-v1 (cold-start artifact: idle ~11.6 h → clock
  ramp on the first ~17 min), **baseline-warm** (clean primary baseline),
  candidate as-run (contended) and **candidate-quiet** (clean candidate).
- Contention mapped from docker logs of both containers: every contaminated
  window traced to an agent-loop turn on `:8000` (as-run 21 requests incl. a
  134 s decode; candquiet throughput rep0; candquiet 255K inside a 106 s
  compaction decode; the targeted cand-lc re-run fully overlapped by five
  back-to-back turns → kept as the contention-quantification artifact).
  Contention factor quantified via 255K cold prefill: 26.4 s (clean as-run)
  / 28.5 s (warm) / 41.6 s (partial) / 57.2 s (continuous) ≈ **2.2×**.
- Primary join = **candidate-quiet × baseline-warm**, with the longctx rows
  sourced from the clean as-run (`--longctx-from`; its 255K unit ran with the
  agent loop quiet, docker-verified: 32K decode ≈ warm, 255K 6.3 ms/tok vs
  7.3 live).

## Results (primary join, full protocol)

cv dominated by the protocol's rep0-low artifact on longctx probe-1 (present
in #26 too); medians robust. n=3 replicates per unit, 0 errors both sides.

| unit | TTFT p50 Δ | TPOT p50 Δ | tok/s Δ |
|---|---|---|---|
| `throughput/-/c1` | −1.45% | −6.45% | **+10.86%** |
| `throughput/-/c8` | +781.95% (slot queue) | −62.75% | −36.47% |
| `speedbench/writing/c1` | −0.73% | 0.00% | −0.22% |
| `speedbench/writing/c8` | +4126.85% (slot queue) | −58.66% | −40.79% |
| `speedbench/summarization/c1` | −1.12% | −1.59% | +0.34% |
| `speedbench/summarization/c8` | +2843.28% (slot queue) | −57.08% | −41.38% |
| `longctx/32768/c1` (p1/p2) | ±0.83% | −2.00/−2.04% | +0.20/+1.09% |
| `longctx/131072/c1` (p1/p2) | −0.49/−1.79% | **+5.88/+5.88%** | −1.16/−0.42% |
| `longctx/255000/c1` (p1/p2) | ±0.19% | **−10.96/−12.33%** | +2.13/+1.95% |

C4 extension (in-window, both endpoints): `throughput/-/c4` TTFT +306.59%
(slot queue at 2 vs 8 slots), TPOT −42.42%, tok-s −23.80% — same slot
confound; the #26 4-slot anchor (194.0 tok/s) is external context (the
in-window baseline-c4 sits −22% below it from engine/clock state, not kernel).

Figure: `docs/assets/fig-t06-ab-delta.png` (`fig/gen_t06_figs.py`, same
inputs + `--longctx-from`): per-metric deltas, bars clipped at panel caps
(▸) with real values labeled; blue = candidate better, gray = worse.

## Per-candidate verdicts

Honest attribution: the full model measures the **combined** configuration,
not isolated knobs; per-candidate verdicts rest on the T05 kernel deltas
(source of truth) plus absence of full-model regression.

| Candidate | T05 kernel delta | T06 full-model (clean C1) | Verdict |
|---|---|---|---|
| GDN mask `240150335` | −4.67/−6.83% | no C1 regression (≤±2%) | **promote** |
| MoE DN `PCTAS_DN=400` | −8.90/−10.23% | idem; throughput c1 consistent | **promote** |
| MoE DN `WARPS_DN=2` | −6.09…−6.29% | idem | **promote** |
| MoE prefill `M9_TC_CTAS=20` | −6.41…−16.58% | TTFT c1 −1.45% | **promote** |
| LM head 4×SM→80 (patch) | −18.66…−18.94% (M=56) | inside TTFT/prefill wins | **promote** |
| QSA `BSPLITS=10` | −9.43% (t1 B=8) | 255K −11.0/−12.3%; **131K +5.9%**; 32K parity | **promote, caveat 131K** |
| DFlash2 `DF_SPLITS=10` | B=1 −22.63/−24.93%; B=8/511 +9.96% | decode c1 parity; B=8 not isolable (slots) | **promote B=1, caveat B=8** |
| QSA `VER_SPLITS=7` (kept) | −1.86/−2.61% (<2%) | — | keep (kept-default) |
| `PCTAS_GU` 336 (kept) | <2% | — | keep (kept-default) |

The 131K +5.88% regression was **not predicted** by the T05 kernel deltas
(QSA S=10 indicated a B=1 long-context win) → a new full-model observation,
with QSA S=10 the main non-isolated contributor; 255K wins −11…−12%, so the
net is positive. Follow-up candidate: QSA S=28 (wins long-context in T05).

## Limitations

- Slot confound at C4/C8 (candidate 2 slots vs live 8): aggregate tok-s and
  TTFT queue measure the slot count, not the kernels; the clean comparison is
  C1 (incl. longctx C1).
- Asymmetric contention: the Claude Code session transits `:8000` for the
  whole window (baseline) while the candidate has no other traffic; measured
  factors up to 2.2× (§Design). Residual episodes inside the join: throughput
  c1 rep0 and candquiet 255K → longctx sourced from the as-run.
- Single window (~4–5 h): no long-period data, no thermal/clock drift beyond
  it; median+warm convention as in #26.
- Candidate ephemeral: image `1.2.0-rc1` local-only, env file in `/tmp`
  (regenerable), stopped at window end — nothing persists in the container.
- Quality proxy = frozen workloads only (writing/summarization/throughput/
  longctx); DFlash2 acceptance indirect via bench metrics.
- Cross-campaign vs #26: warm-median caveats; the #26 C4 anchor is at 4 slots
  (different from live 8 and candidate 2); the in-window baseline is primary.
- Cold-start residual: the candidate is a **fresh** engine (first run, idle
  ~45 min post-load) vs a warm baseline engine — possible transient on the
  candidate's first unit, flagged not averaged away.
- Power single-rail coarse (as in T01–T05); `nvidia-smi` clocks N/A on Tegra.

## Reproduction and artifacts

Full command chain, cold-start diagnosis and contention episodes:
`report-t06.md` §2/§3.0/§6. Raw data (7 dirs, summary.json/csv + manifest +
runner.log + raw-results.jsonl per run): `benchmarks/results/20261227-t06-ab{,
-cand,-c4,-cand-c4,-warm,-cand-quiet,-cand-lc}/`. Tooling:
`runner/gen_t06_tables.py` (join → markdown tables, `--longctx-from` for the
sourced longctx rows, `--c4-base`/`--c4-cand` for the C4 extension) and
`fig/gen_t06_figs.py` (delta figure). Contention evidence captured before
stopping the candidate: `benchmarks/results/20261227-t06-window/` (candidate
full log; live log filtered to the window). Branch `epic30/lab`;
submodule pin `638188b`. Issues #31–#35 `ai:verified`; #36 this report;
epic #30 (open, closing separate/authorized).