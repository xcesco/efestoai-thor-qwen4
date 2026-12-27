# EfestoAI Thor Qwen4 — 1.2.0

**Engine:** Pico Thor v0.14.0 + Epic #30 20-SM campaign patches (branch
`epic30/lab` @ `638188b`) · **Image:** `xcesco/efestoai-thor-qwen4:1.2.0`
· **Architecture:** `linux/arm64` · **Hardware:** NVIDIA Jetson AGX Thor
T5000 · **Date:** 2026-12-27

## Highlights

- **Native 20-SM re-optimization (Epic #30, issues #30–#36).** The upstream
  engine defaults are calibrated for the 14-SM DRIVE Thor; the Thor T5000
  exposes 20 SM. A dedicated kernel bench (`experiments/20sm/`, explicit GPU
  lock, raw results kept per run) measured each kernel family at 20 SM, then a
  same-day full-model A/B window ran a candidate container *beside* the
  production service (untouched during the window, shut down afterwards).
- **Verdict: PROMOTE** of the combined configuration on the clean
  concurrency-1 units (criteria fixed before the data, issue #36): 255K-context
  TPOT **−10.96% / −12.33%** (two clean reps), C1 output throughput **TPOT
  −6.45% / tok-s +10.86%** (clean reps 117.7/117.8 tok/s = +4.8% over the
  112.4 tok/s measured in the Jetson AI Lab campaign), TTFT flat
  (−0.05% … −1.79%, inside the ±2% noise band), the remaining clean C1 units
  within ±2.04%. Independent verification (agent ≠ implementer): 7/7 PASS.
- **Four engine patches** (submodule `5a127b9` → `638188b`, four commits on
  top of upstream v0.14.0): MoE decode/prefill (`ddf3b59`; kernel −8.90/−10.23%
  decode, −6.41…−16.58% prefill), LM head 4×SM → 80 CTAs (`ae5ad76`;
  −18.66…−18.94% at M=56), DFlash2 B-aware splitter (`fcb4430`; −22.63/−24.93%
  at B=1) and QSA (`638188b`; −9.43% at B=8). The full-model window measures
  the combined configuration, so the per-candidate attribution rests on the T05
  kernel deltas plus the absence of a full-model regression — table in report
  §4 (two `keep`-default candidates included: QSA `VER_SPLITS`, MoE
  `PCTAS_GU`).
- **The promoted values are the release defaults**: `PICO_DF_SPLITS=10`,
  `PICO_QSA_BSPLITS=10` (`PICO_QSA_VER_SPLITS` kept at 7),
  `PICO_GDN_OPT_MASK=240150335`, `PICO_MOE_PCTAS_DN=400`,
  `PICO_MOE_WARPS_DN=2`, `PICO_MOE_M9_TC_CTAS=20` in `docker-compose.yml`, and
  emitted by `install.sh` in the generated `.env` for releases ≥ 1.2.0 (the
  deploy-only compose has no defaults: `env_file` is the single runtime
  source).
- **Pins moved with the release**: `scripts/verify-pins.sh`, the Dockerfile
  ARGs / OCI labels and the compose build args now pin the campaign branch
  `epic30/lab @ 638188b` (`make verify-pins`: PASS=9 FAIL=0, WARN=2 on the
  moved `python:3.12-slim` tag — re-pin optional — and on the campaign branch
  being **local-only**, the `tu95/pico-thor` remote being read-only for the
  current account), and the release image is
  built with `IMAGE_VERSION=1.2.0` (the web console header shows the EfestoAI
  release next to the engine version).
- **Published on Docker Hub**: `xcesco/efestoai-thor-qwen4:1.2.0`, digest
  `sha256:74a978a6c9a1433c644dcc98544d9d6026354b0bed16ebd9a13717c9d5709d0b`
  (`linux/arm64`; single-arch build, so the remote index digest equals the
  local image ID), plus an annotated git tag `1.2.0` and a GitHub Release.
  Footprint: **530 MiB compressed / 0.77 GiB extracted** — the dynamic-link
  unpruned layout the window actually measured (`benchmarks/results/measure-120/`,
  +31.6% extracted vs the C04-pruned 1.1.0). The static C04-pruned rebuild of
  1.1.0/1.0.1 (~366 MiB / 0.58 GiB) stays available as a compose build-arg
  override (`LINK_MODE=static`, `PRUNE_CUBLAS=sm110`, `PRUNE_LT=sm110`).
- **Slots and unified memory**: the 4-slot default is kept (compose default
  and installer default). At 262144 ctx fp8 each slot costs ~3.1 GiB of the
  122.74 GiB unified memory (2-slot arena 6.25 GiB; 8-slot KV 23.01 GiB), so
  4 slots ≈ 11.5–12.5 GiB — about 11–12 GiB less than the 8-slot production
  preset. The window ran the candidate at 2 slots against 8 live slots, so the
  C4/C8 rows are a slot-queue confound rather than a configuration regression;
  the promote is meant to be accompanied by an explicit slot choice (report
  §5). At 4 slots the maximum batch is B=4, so the DFlash2 B=8/511 regression
  (+9.96% at B=8, B=4 unmeasured) cannot trigger.
- **Weights and drafters reused**: no re-download (checkpoint pins unchanged
  since 2026-12-23, subspace asset already installed by 1.1.0);
  `install-manifest.json` gains the 1.2.0 release entry and `stable: 1.2.0`.

## Known limitations

- **No hardware guard on the promoted knobs**: the engine reads them with
  plain `getenv` (the MoE knobs carry a `max(14, atoi(...))` floor), so a Thor
  with a different SM count must re-measure instead of inheriting them. Two of
  them would flip on an empty string (`atoi("")=0`), hence the always-non-empty
  defaults.
- **131K-context TPOT +5.88%** on the clean C1 join: QSA S=10 caveat at B=1,
  confirmed by two independent runs. Follow-up candidate: QSA S=28.
- **C4/C8 are not one-to-one comparable**: 2 candidate slots vs 8 live slots
  (aggregate tok/s −36…−41% is the slot queue, not the kernels).
- **DFlash2 B=8/511 +9.96%** (T05 kernel measurement): unreachable at 4 slots
  (max B=4); B=4 itself was not measured.
- **Inherited from the v0.14 engine** (unchanged by this release): prefix-cache
  reuse above ~242k tokens, `PICO_MAX_SSE_CLIENTS` not wired, lexical quality
  not re-measured.

## Validation summary

| Suite | Result |
|---|---|
| 20-SM kernel bench (T01–T05, `experiments/20sm/`) | per-family deltas; source of truth `docs/report-t05.md` |
| T06 full-model A/B window (12 protocol rows + C4 probe) | PROMOTE on clean C1 units; regressions documented, not mediated away |
| Independent verification (issue #36, verifier ≠ implementer) | 7/7 PASS → `ai:verified` |
| `make verify-pins` (campaign pins) | PASS=9 / FAIL=0 / WARN=2 (moved `python:3.12-slim` tag; `epic30/lab` local-only) |
| Engine self-tests in the release image | 82 PASS / 0 FAIL (`PICO_TEST_IMAGE=efestoai-thor-qwen4:1.2.0 ./scripts/test-engine.sh`) |
| Installer suite (`tests/installer/run-tests.sh`) | 228 PASS / 0 FAIL / 1 SKIP (shellcheck absent; includes the new S13 section for the ≥ 1.2.0 calibration gate) |
| Live cut-over smoke (health, OpenAI + Anthropic 200, wrong-key 401) | 5/5 as expected (health 200, OpenAI 200, Anthropic 200, wrong-key 401, console 200); downtime ~12 s (compose start 20:07:55Z → container started 20:08:06.99Z), engine ready 20:08:41Z — weights loaded in **7.95 s** from the warm page cache, `Engine ready: 4 slots x 262144 ctx … slots=12.50 GiB, GPU free=49.00 / 122.74 GiB`; evidence `benchmarks/results/cutover-120-20261227-2008/` |

Full report (Italian): `experiments/20sm/docs/report-t06.md`; English
synthesis: `experiments/20sm/docs/report-t06.en.md`; raw evidence under
`benchmarks/results/20261227-t06-*` (plus the window container logs in
`benchmarks/results/20261227-t06-window/`).

## Rollback

- Previous stable `1.1.0` (`xcesco/efestoai-thor-qwen4:1.1.0`,
  `sha256:e2592c0813f6…`) and `1.0.1` (`sha256:438b0a05…`) are kept locally
  and on Docker Hub; a `PICO_IMAGE` / `EFESTOAI_IMAGE` override in `.env`
  restores either without editing the compose file.
- Knob-level rollback without an image change (set the upstream values in
  `.env`): `PICO_DF_SPLITS=7`, `PICO_QSA_BSPLITS=7`,
  `PICO_GDN_OPT_MASK=240674623`, `PICO_MOE_PCTAS_DN=336`,
  `PICO_MOE_WARPS_DN=1`.
- Weights, drafters and the subspace asset are untouched (`models/` mounted
  read-only); the campaign branch `epic30/lab` stays published for
  traceability.