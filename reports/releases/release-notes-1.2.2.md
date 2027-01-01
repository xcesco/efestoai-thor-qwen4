# EfestoAI AGX Thor Qwen4 — 1.2.2

**Engine:** Pico Thor v0.14.0 + Epic #30 campaign patches (`epic30/lab` @
`638188b`) + the #37/#38 telemetry/dashboard work (`issue38-precision` @
`0fb6fe5`, i.e. `v0.14.0-11-g0fb6fe5`) — same promoted knobs and weights as
1.2.1 · **Image:** `xcesco/efestoai-agx-thor-qwen4:1.2.2`
(index digest `sha256:99b009e92d37ea18419bef0086a0e0db0be2e869e2b6a73ab85111ce99af7353`,
same image tested as `1.2.2-rc.1`, published without recompilation) ·
**Architecture:** `linux/arm64` · **Hardware:** NVIDIA Jetson AGX Thor T5000 ·
**Date:** 2027-01-01 · **Milestone:**
<https://github.com/xcesco/efestoai-agx-thor-qwen4/milestone/1>

## Highlights

- **Repository rename — the canonical name is now `efestoai-agx-thor-qwen4`.**
  GitHub redirects the old name (`xcesco/efestoai-thor-qwen4`); Docker Hub
  keeps the historical repository as a compatible reference (the five stable
  tags 1.0.0–1.2.1 are mirrored there and on the canonical repository with
  **identical digests**, copied without recompilation). 1.2.2 is the first
  stable published **only on the canonical repository**; the installer
  manifest (`image_repo`) moves to the canonical name. The service/container
  name (`efestoai-qwen4`), the API model alias (`qwen4`), the directories and
  the existing installs are untouched.
- **Web console — unified and engine memory (issue #37).** Two new sections
  in the Hardware tab: *Unified Memory — System* (Total/Used/Available/Free/
  Buffers-Cache/Swap from `/proc/meminfo`, consistent with `free`) and
  *Inference Engine — Memory* (per-component weights with MoE /
  Dense+Embedding / DFlash2 / Vision breakdown, KV arena allocated and
  occupied, CUDA used/free, OS & other processes). Backed by new engine
  telemetry (measured per-component memory + system RAM fields).
- **Web console — per-component precision (issue #38).** The dashboard shows
  the NVFP4/precision state of each Qwen4 component, including the MoE
  experts summary; the precision cell wraps instead of clipping. The engine
  pin of this release (`0fb6fe5`) carries the matching telemetry.
- **Installer hardening.** `--update`/`--configure` restore the recorded
  `MODELS_DIR` from `.installer-state` (no more 44 GiB re-download into the
  install directory when the checkpoints live in a shared models dir);
  `--update` from a state-only directory no longer exits silently with rc=2;
  the interactive installer shows errors after opening the terminal and asks
  for a new HTTP port when the chosen one is busy; the number of simultaneous
  sessions is asked directly; a newly generated API key is shown **once** on
  the interactive terminal and its retrieval is documented (issue #40).
- **Container name resolution.** The live tooling (`doctor.sh`,
  `benchmark-status.sh`, `test-uncensored.sh`, `test-security.sh`,
  `gpu-mutex.sh`, the mutex watcher) resolves the current container
  `efestoai-qwen4` through the shared resolver `scripts/project-container.sh`
  (explicit override > configured name > container discovery), preserving
  custom names and legacy installs; `make test-project-container` added and
  wired into `make test-ci`.
- **Same engine performance as the in-service 1.2.2-dev**: a clean smoke
  window measured the rename-verification build (same engine pin) against the
  live service within a few percent in both directions (throughput C1 146.0
  vs 144.7 tok/s; summarization 149.2 vs 143.9; writing 149.5 vs 145.2;
  longctx 255K within noise; 0 request errors) — no regression. The C04
  layout is unchanged: `/usr/local/cuda/lib64` ships only `libcudart.so.13`.

## Issue risolte

- [#37](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/37)
  **Unified RAM, CUDA memory and Pico allocations** — verified: the Hardware
  tab distinguishes Thor unified memory (`/proc/meminfo`), CUDA memory and
  the measured per-component engine allocations; `ai:verified`.
- [#38](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/38)
  **MoE experts NVFP4 and per-component precision** — verified: the dashboard
  reports the precision of each component and the MoE experts summary;
  `ai:verified`.
- [#39](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/39)
  **Isolate the CUDA pruning effect on 8×256K Qwen4** — result: the 1.2.1
  decay is **not** caused by pruning/linking; the only signal is the
  summarization C4 B−A +9.3%. *Note: `ai:completed` without independent
  verification (benchmark issue, no image change); accepted as-is for this
  release by user direction 2027-01-01.*
- [#40](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/40)
  **API key shown once in the interactive installer** — verified: a newly
  generated key is displayed once on the interactive terminal and retrieval
  (`secrets/api-key`, 0600) is documented; `ai:verified`.

## Validation summary

| Check | Result |
|---|---|
| `make test-ci` (candidate tree) | PASS=8 / FAIL=0 (pins, bash -n, shellcheck, compose config fail-closed, installer suite 246/0, `test-project-container`, ghw 96/0) |
| Engine gate in the release-candidate image (`scripts/test-engine.sh --docker`) | **79 PASS / 0 FAIL** (`benchmarks/results/engine-test-20270101-114424/`) |
| Engine gate host mode (`make test-engine`) | **82 PASS / 0 FAIL** (loader, antiloop, spec-tree, sm_110a kernels — `benchmarks/results/engine-test-20270101-114003/`) |
| C04 check (`ldd /opt/pico/bin/pico-qwen4` in the RC image) | No `libcublas` / `libcublasLt` dependency (static link, pruned); `/usr/local/cuda/lib64` = `libcudart.so.13` only (802,096 B); `libcuda.so.1` provided by the host nvidia runtime — compliant with the AGENTS.md C04 publication rule (`benchmarks/results/measure-122/`) |
| Footprint (`scripts/exp-measure-image.sh`, `benchmarks/results/measure-122/`) | **384,015,183 B compressed (0.36 GiB) / 626,769,920 B extracted rootfs (0.59 GiB)** — +68,688 B / +200,704 B vs 1.2.1 (+0.018% / +0.032%): the C04 layout is unchanged, the delta is the release-label/telemetry layers |
| Smoke window vs the in-service build (same engine pin) | dev ≈ live within a few %, 0 request errors (`benchmarks/results/rename-smoke-{dev,live}/`, `rename-stable-121-c1/`) |
| Suites on the verification build | api 7/7, multimodal 3/3, agentic 4/4, stability 7/7 (concurrency 4, burst 20 req, 0 errors), engine 89/0 (`benchmarks/results/*-test-20270101-*/`) |
| Update from the old GitHub URL (e2e) | 1.2.0 → 1.2.1 on a scratch install: smoke 4/4, `MODELS_DIR` reused from state, rc=0 |

## Known limitations

- **Inherited from 1.2.1** (unchanged by this release): no hardware guard on
  the promoted knobs (a Thor with a different SM count must re-measure);
  cold load unchanged (single-core dequant ~6 min; warm page-cache load
  seconds); v0.14 engine caveats (prefix-cache reuse above ~242k tokens,
  `PICO_MAX_SSE_CLIENTS` not wired, lexical quality not re-measured).
- **Dashboard telemetry is best-effort**: the engine-memory section samples
  CUDA state at poll time; the occupied-KV figure is estimated from context
  occupancy, slot state and workspace (documented in the console).
- **Issue #39** shipped without an independent verification pass (see above).

## Rollback

- **Image-level**: `PICO_IMAGE=efestoai-thor-qwen4:1.2.1`
  (`sha256:7d049851af99…`), `:1.2.0` (`sha256:74a978a6c9a1…`), `:1.1.0`
  (`sha256:e2592c0813f6…`) or `:1.0.1` (`sha256:438b0a05…`) — all kept
  locally and on Docker Hub (both repositories, identical digests for the
  mirrored tags); a `.env` override restores any of them without editing the
  compose file.
- **Weights, drafters and the subspace asset** untouched (`models/` mounted
  read-only; same pins as 1.0.1/1.2.0/1.2.1 since 2026-12-23).
- The historical Hub repository and the old GitHub name stay available as
  compatible references.