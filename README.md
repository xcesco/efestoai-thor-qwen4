# EfestoAI — Thor Qwen4

**EfestoAI** is the family of hardware-specific local AI inference deployments.
**Thor Qwen4** is its NVIDIA Jetson AGX Thor T5000 implementation for Qwen4-35B-A3B
(repository, Docker image and default container identifier: `efestoai-thor-qwen4`).

This project is a reproducible, containerized, optimized and experimentally validated
port of the Qwen4 inference engine from [Pico Thor](https://github.com/tu95/pico-thor)
(formerly `pico-thor-qwen4`), pinned to **v0.12.0** (submodule commit `6b747da`),
for **NVIDIA Jetson AGX Thor T5000** (Blackwell SM110/SM110a, 128 GB unified memory,
20 SMs).

The upstream engine targets NVIDIA DRIVE Thor; this line adapts it to Jetson AGX
Thor, preserving its optimizations and validating correctness experimentally. It
is part of the larger *Agentic LLM on Thor* effort and backs the *Tantalo*
agentic system. Since the 2026-12-21 switchover, Pico **replaced** the external
vLLM `qwen4` service on port **8000** (same served-model name, same API token),
so existing clients — including Claude Code — keep working unchanged.

**Versioning: engine vs project.** The upstream engine version is **v0.12.0**
(submodule pin `6b747da`); the *project* release is **1.0.0** (image/release
tag `xcesco/efestoai-thor-qwen4:1.0.0`). The two numbers are independent: the
`1.0.0` image ships engine v0.12.0. Historical benchmarks in
`benchmarks/results/` were measured on earlier images (CUDA 13.2/13.5.1,
engine v0.10.0–v0.12.0) and are cited with their run-id, not re-run.

## Docker image

The runtime image is built from this repository (multi-stage `Dockerfile`,
CUDA 13.5.1, engine **v0.12.0**) and tagged with the release name used by the
**EfestoAI** stack:

| Tag | Image ID | Engine | Built | Hub status |
|---|---|---|---|---|
| **`xcesco/efestoai-thor-qwen4:1.0.0`** | `edfc1d670a40` | pico-thor-qwen4 v0.12.0 | 2026-12-23 | **published 2026-12-23** — `docker push` of the T12 candidate image (OCI labels `version=1.0.0`, `revision=2b0d0cf…`, `upstream-ref=v0.12.0`); the Hub repository was created that day (it returned 404 through T10/T11); digest verified with `docker pull` + `docker manifest inspect` |
| `xcesco/efestoai-thor:qwen4-v1.0.0` *(previous release)* | `51d5b70672bb` | pico-thor-qwen4 v0.12.0 | 2026-12-23 | preserved on the Hub and locally as `efestoai-thor-qwen4:runtime-prev` (rollback) |

On Odino the service runs from this repository: container
`efestoai-thor-qwen4` (migrated 2026-12-23, task T06; the legacy `pico-qwen4`
container is gone) was **recreated 2026-12-23 from `:runtime` = `edfc1d67`**
(the published `1.0.0` image) via `make up PROFILE=production` — 12 s
downtime, `/health` ok, gauges 8 slots × 262144, and the API key no longer
appears in the PID1 argv (T07 entrypoint fix; evidence in
`benchmarks/results/t12-recreate-20261223-210607/`). The T06-era image
`d87d8b4b39ba` was garbage-collected during that recreate (its ID is kept in
the evidence). Rollback paths intact: the release image `51d5b70672bb` stays
on the host as `efestoai-thor-qwen4:runtime-prev` (promoted by T05), and the
retired vLLM `qwen4` container stays stopped as the second rollback path. On
any other machine:

```bash
docker pull xcesco/efestoai-thor-qwen4:1.0.0
```

To (re)build it from this repository instead:

```bash
make build    # builds the runtime image as efestoai-thor-qwen4:runtime
docker tag efestoai-thor-qwen4:runtime xcesco/efestoai-thor-qwen4:1.0.0
```

The image ships **only the engine** (binary + web console); all configuration
comes from `docker-compose.yml` + `.env` (next sections). The configuration
actually in use is the **`production` profile**: uncensored LoRA + U-fp8
(fp8 dense weights + fp8 KV cache) + **8 slots × 262144 context**, vision on —
the validated "uncensored & optimized" setup (project record: **324.5 tok/s
aggregate at 8 concurrent sessions**, campaign 7UB-RIF).

Validation of the v0.12.0 image (evidence in
`benchmarks/results/v012-update-20261223/`): kernel gate host **PASS=82
FAIL=0**, kernel gate docker **PASS=79 FAIL=0**, API/agentic/multimodal/
uncensored suites all green, cut-over to `production` on port 8000 clean.

## Reproducible build & CI

The build is **traceable** (T11, issue #12):

- **Pinned base images** — every `FROM` carries a manifest digest
  (`nvcr.io/nvidia/cuda:13.5.1-devel-ubuntu24.04@sha256:eb219cfc…`,
  `ubuntu:24.04@sha256:541f4bc6…`, `python:3.12-slim@sha256:d3483490…`).
- **Verified upstream pin** — the superproject gitlink of
  `upstream/pico-thor-qwen4` (`6b747da` = tag **v0.12.0**) is checked
  against the `Dockerfile` `ARG PICO_REF` default by
  `scripts/verify-pins.sh`, which `make build` runs *before* building.
- **OCI metadata** — the runtime image carries
  `org.opencontainers.image.*` labels (title, source, version `1.0.0`,
  `revision` = the checkout SHA injected at build time) plus
  `io.efestoai.pico.upstream-ref` / `upstream-revision`. Inspect with:

  ```bash
  docker image inspect efestoai-thor-qwen4:runtime \
    --format '{{json .Config.Labels}}' | python3 -m json.tool
  ```

- **Remote manifest digest ≠ local image ID** — the published release
  (`xcesco/efestoai-thor:qwen4-v1.0.0`) has index digest
  `sha256:51d5b706…` and an arm64 platform manifest
  `sha256:32eb41bc…`; locally the same release is the image ID
  `sha256:51d5b706…` (containerd image store: pulled images carry the
  index digest as ID) while a fresh T11 build gets its own ID
  (`sha256:931aa9bf…`, 2026-12-23). Evidence:
  `benchmarks/results/t11-*/remote-vs-local-digest.txt`.
- **The `1.0.0` release tag** — `xcesco/efestoai-thor-qwen4:1.0.0` (pushed
  2026-12-23) resolves to index digest `sha256:edfc1d67…`, identical to the
  local image ID (containerd image store), with arm64 platform manifest
  `sha256:8a6b0f49…`. Evidence:
  `benchmarks/results/t12-recreate-20261223-210607/hub-manifest.json`.

Static CI (no GPU, no service, no model) — `make test-ci`:

1. `scripts/verify-pins.sh` (pins above; `--offline` skips the registry
   re-resolution);
2. `bash -n` on every shell script;
3. `shellcheck -S error` (host binary, else `koalaman/shellcheck:stable`
   via docker; warning-level findings are informational only);
4. `docker compose config -q` per profile (standard / uncensored /
   production);
5. the GitHub Agentic Workflow protocol tests (`make test-github-workflow`).

`make build` additionally exports the real `PICO_SHA` / `BUILD_SHA` of the
checkout into the image labels (via docker-compose build args).

## Model

**Main checkpoint**: [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4)
(rev `b5e5f103d0413640b83981af5b9cb932fd0e6d53`, 44 GB over 11 safetensors
shards, Apache 2.0). Safetensors are loaded directly, with no format
conversion. **NVFP4** quantization: 4-bit floats in groups of 16, applied to
the MoE experts (see `quantization_config` in the checkpoint `config.json`).

**Architecture** (verified from the checkpoint `config.json`,
`Qwen4MoeForConditionalGeneration`):

- MoE: 40 layers, hidden 2048, vocabulary 248,320; **256 experts per layer
  with top-8 routing** + shared expert
- **Hybrid attention**: 30 linear-attention layers (Gated DeltaNet, recurrent
  state) + 10 full-attention layers (QSA, FP8 KV cache in the production
  profile)
- Native positional limit: 1,048,576 tokens; the production profile uses
  262,144 (engine default)
- **Native vision-language**: 27-layer BF16 ViT (temporal patch 2, spatial
  merge 2), up to 32 images per request; **audio: not supported** — the
  checkpoint ships no audio tower
- Reasoning-style model: the `max_tokens` budget includes reasoning tokens

**Speculative-decoding drafters (DFlash2**, 754 MB each**)**:

- [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2) (rev `162f0a55c9d0649a91eaf7d4514df15f6c5c95c8`)
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) (rev `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9`) — agentic variant
- [omkardamame/Qwen4-35B-A3B-DFlash2-v1](https://huggingface.co/omkardamame/Qwen4-35B-A3B-DFlash2-v1) (rev `f5d4c4809f8dd1afffdd0db4c2d8cf56771888f7`) — legacy v1, kept for historical benchmarks

**Uncensored LoRA** (`uncensored` and `production` profiles):
[OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA](https://huggingface.co/OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA)
(rev `9ee1c4d4a1857b24a48693361224671d3b54e30c`, 132 MB, Apache 2.0) —
rank-2 abliteration over 26 layers; the engine applies the projection on the
aggregated MoE output, which is **exactly equivalent** to per-expert
application (verified in `docs/phase7a-uncensored.md` §3).

**On-disk layout**: `./models/` (~46 GB total), mounted read-only into the
container and **not included in the Docker image**. Idempotent download with
pinned revisions via `make models` (re-runs skip models already at the pinned
revision); inventory with repository/revision/per-file sha256 in
`models/MANIFEST.json`; `make models-check` re-verifies the install (sha256 +
shard completeness) without downloading.

## Quick start

```bash
make doctor          # platform inventory and prerequisite checks
make build           # build the Docker image (builder + runtime)
make test-engine     # kernel/engine self-tests without the model
make models          # download checkpoints (pinned revisions, idempotent)
make models-check    # verify local checkpoints (sha256, no download)
make models-list     # show installed model inventory and revision pins
make test-model      # inference validation (needs a dedicated memory window)
make up                      # start the service (production profile = default since T02)
make test-api        # API / OpenAI / Anthropic tests
make benchmark       # benchmark campaign (background, resumable)
make report          # HTML report
make validate        # full campaign
```

See also `make help`.

## Transactional update

`make update` (or `./scripts/update.sh <ref>`) updates the upstream engine
submodule **transactionally** (T05):

1. **fetch + checkout verified** — the new ref must resolve to a commit and
   `HEAD` must equal it after checkout;
2. **candidate image** — built with a temporary tag
   (`efestoai-thor-qwen4:runtime-candidate`); in worktrees where the Docker
   build context is incomplete (`patches/jetson-thor` untracked) the
   candidate can be tagged from the existing image instead
   (`UPDATE_SKIP_BUILD=1`);
3. **regression gate** — `test-engine.sh --docker` against the candidate
   (default; `UPDATE_GATE=engine+model` adds the model test);
4. **promotion only after PASS** — the previous image is preserved as
   `efestoai-thor-qwen4:runtime-prev`, the new image takes
   `efestoai-thor-qwen4:runtime`, and the submodule bump can be committed
   (`UPDATE_COMMIT=1`). Configuration (`docker-compose.yml` + `.env`) and
   the image digest are recorded in `.update-state` and never rewritten.

On build or gate failure the submodule is checked out back to the previous
ref, the candidate tag is removed and the runtime image stays untouched —
the rollback is verified in the run log (`benchmarks/results/update-*/`).
`make update-dry` (or `UPDATE_DRY_RUN=1`) prints the plan without changing
anything; `UPDATE_FAIL_BUILD=1` / `UPDATE_FAIL_TESTS=1` simulate the failure
paths. Exit codes: 0 promoted, 1 failed with rollback verified, 2 usage.

## Profiles

Three mutually exclusive profiles (same container `efestoai-thor-qwen4`, same port —
**8000 since the 2026-12-21 switchover**, defined in `.env` — same weights;
switch with `make down` + `make up PROFILE=…`). Since T02 (2026-12-23)
`make up` with no `PROFILE=` defaults to **production**:

| Profile | Command | Description |
|---|---|---|
| `standard` | `make up PROFILE=standard` | Phase 4–6 experimental reference, no LoRA |
| `uncensored` | `make up PROFILE=uncensored` | + OpenUncensored abliteration LoRA (rank-2, 26 layers) |
| **`production`** | `make up PROFILE=production` | **Project reference** — U-fp8: fp8 dense + kv-fp8 + uncensored LoRA, **8 slots × 256K context**, vision on. Project record: **324.5 tok/s aggregate at 8 sessions** (64K matrix, campaign 7UB-RIF), 241.6 tok/s single-session code-edit, best TTFT. Knobs pinned in the compose file (reproducible) — details: `docs/config-riferimento-7ub-20261221.md` |

The `production` profile supports context up to **262144 tokens**, **images**
(up to 32 parts/request; base64, data-URL, `http://`, `file://` with
`PICO_ALLOW_LOCAL_IMAGE_PATHS`), and **video as a frame sequence** sent as
multiple `image` parts (the engine has no video decoder). **Audio: not
supported** — the checkpoint ships no audio tower. Details and evidence:
`docs/config-production-20261221.md`.

The GPU mutex (`scripts/gpu-mutex.sh`) guarantees `efestoai-thor-qwen4` and the vLLM
`qwen4` service never run together: `make up` stops `qwen4` before bring-up.
The persistent `pico-mutex` watcher (reverse direction) was **removed post
switchover** (user decision, 2026-12-21); the infrastructure remains and
reinstalls with `make mutex-install` (status: `make mutex-status`). Restore
vLLM with `make vllm-restore` (stops pico and restarts `qwen4` — the reverse
direction is manual since then).

`qwen4` stays stopped (restart policy `no`, container and image intact) as
rollback; the switchover is reproducible via `scripts/switchover-pico.sh` and
documented in `docs/switchover-qwen4-pico-20261221.md`.

## Docker Compose configuration

The authoritative file is `docker-compose.yml` (three profile services sharing
one base; compose project name `efestoai-thor-qwen4`). The essential shape —
production profile, image `xcesco/efestoai-thor-qwen4:1.0.0`:

```yaml
name: efestoai-thor-qwen4
services:
  pico-production:
    image: xcesco/efestoai-thor-qwen4:1.0.0   # = ${PICO_IMAGE:-efestoai-thor-qwen4:runtime}
    container_name: efestoai-thor-qwen4
    restart: unless-stopped
    profiles: ["production"]
    ports:
      - "${PICO_BIND:-127.0.0.1}:${PICO_PORT:-8000}:${PICO_PORT:-8000}"
    volumes:
      - ./models:/models:ro               # checkpoints, read-only
    environment:
      PICO_MODEL_DIR: /models/Qwen4-35B-A3B-NVFP4
      PICO_DFLASH2_DIR: /models/Qwen4-35B-A3B-DFlash2-Agent
      PICO_ALIAS: qwen4                   # served model name
      PICO_LORA_DIR: /models/Qwen4-35B-A3B-Uncensored-LoRA   # uncensored LoRA
      PICO_MAX_SLOTS: 8                   # pinned by the production profile
      PICO_MAX_CONTEXT: 262144
      PICO_DENSE_DTYPE: fp8
      PICO_KV_DTYPE: fp8
      PICO_API_KEY: ${PICO_API_KEY:-}     # Bearer / x-api-key auth
      PICO_PLE_CACHE_MB: ${PICO_PLE_CACHE_MB:-2048}   # host-RAM cache (not VRAM); the Odino .env pins 512 (memory-tight shared mode)
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: all
              capabilities: [gpu]
    healthcheck:
      test: ["CMD-SHELL", "curl -fsS http://127.0.0.1:${PICO_PORT}/health || exit 1"]
      interval: 30s
      timeout: 5s
      retries: 5
      start_period: 480s   # cold model load ~6 min (T06 measurement); warm load ~10-20 s
```

Start it with:

```bash
docker compose --profile production up -d     # or: make up PROFILE=production
```

The `standard` / `uncensored` profiles differ only in `PICO_LORA_DIR` (empty /
set) and read the runtime knobs from `.env` instead of pinning them; the
production profile pins slots/context/dtypes in the compose file so the
reference configuration is reproducible without `.env`.

## `.env` configuration

Copy `.env.example` to `.env` (local only — **never committed**, it holds the
API key). Working example on Odino:

```bash
# --- service exposure ---------------------------------------------------
PICO_PORT=8000            # client port since the 2026-12-21 switchover
PICO_BIND=0.0.0.0         # 127.0.0.1 = localhost only; 0.0.0.0 authorized 2026-12-20
PICO_ALIAS=qwen4          # served model name (same as the retired vLLM service)

# --- image (optional) ----------------------------------------------------
# PICO_IMAGE=xcesco/efestoai-thor-qwen4:1.0.0   # default: efestoai-thor-qwen4:runtime

# --- engine knobs (used by standard/uncensored; production pins its own) --
PICO_MAX_SLOTS=8
PICO_MAX_CONTEXT=262144
PICO_DENSE_DTYPE=fp8      # bf16 or fp8 — both validated (fp8: ~1.7-1.9x faster decode)
PICO_KV_DTYPE=fp8
PICO_KV_RAM_CACHE_GB=0    # optional GPU-RAM prefix cache; 0 = disabled
PICO_PLE_CACHE_MB=512     # PLE userspace cache (host RAM, not VRAM)
PICO_EXTRA_ARGS=

# --- auth -----------------------------------------------------------------
# Bearer / x-api-key on every endpoint. Same token the retired qwen4 service
# used, so Claude Code (~/.claude/settings.json -> ANTHROPIC_AUTH_TOKEN)
# keeps working unchanged. Never commit the value; empty = no auth.
PICO_API_KEY=<token>
```

### Security defaults

- **Safe defaults**: without a local `.env`, compose binds `127.0.0.1:8000`
  (localhost only) and `PICO_API_KEY` is empty — the engine then disables
  authentication. Loopback-only by default (AGENTS.md rule 2); the shipped
  `.env.example` keeps `PICO_BIND` commented out so a copy of it starts in the
  same safe posture.
- **Explicit LAN config**: `PICO_BIND=0.0.0.0` (authorized 2026-12-20) plus
  `PICO_API_KEY=<token>` in `.env`: API + web console reachable on all
  interfaces, and every inference/admin endpoint requires `Authorization:
  Bearer …` or `x-api-key: …`. The container entrypoint warns when the bind
  is non-loopback and no key is set.
- **Secrets**: the key lives only in `.env` (never committed); it is never
  printed in container logs, and (since T07) it is not passed on the engine
  command line either — the engine reads `PICO_API_KEY` from the container
  environment when `--api-key` is absent (the fix is baked in the repo
  entrypoint and takes effect on the next image rebuild; the container
  currently running on Odino predates it and still passes the key via argv —
  same effective behaviour, see `reports/consolidation-1.0.0/T07.md`). It
  remains visible via `docker inspect` (container env), which is
  host-administrator surface only.
- **Admin surface**: `/status`, `/slots`, `/get_model_info`,
  `/get_server_info`, `/api/logs`, `/flush_cache`, `/tokenize`,
  `/detokenize` require the key; `/health`, `/api/health`, `/metrics`,
  `/api/hello` are public (liveness/observability). The engine is a
  single-model dedicated server: there is no `/v1/unload` (or `/v1/load`)
  route — the model stays resident and the console hides the Unload button.
- **Reproduce**: `make test-security` runs the auth matrix (positive /
  negative / wrong key on Bearer and `x-api-key`), streaming SSE, Claude
  Code compatibility, secrets-in-logs and defaults-vs-LAN checks; evidence
  lands in `benchmarks/results/t07-security-<ts>/`.

Model directory names default in the compose file
(`Qwen4-35B-A3B-NVFP4`, `Qwen4-35B-A3B-DFlash2-Agent`,
`Qwen4-35B-A3B-Uncensored-LoRA` under `./models/`); override with
`PICO_MODEL_NAME` / `PICO_DFLASH2_NAME` / `PICO_LORA_NAME` only if needed.

## API usage

Pico exposes the **Anthropic Messages API** natively (`/v1/messages`, tools +
streaming) plus **OpenAI-compatible** endpoints, and a web console on the same
port. Authentication: `Authorization: Bearer …` or `x-api-key: …`
(`PICO_API_KEY`).

```bash
# OpenAI-compatible
curl -s http://127.0.0.1:8000/v1/chat/completions \
  -H "Authorization: Bearer $PICO_API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Hello"}],"max_tokens":128}'

# Anthropic Messages
curl -s http://127.0.0.1:8000/v1/messages \
  -H "x-api-key: $PICO_API_KEY" -H "Content-Type: application/json" \
  -d '{"model":"qwen4","max_tokens":128,"messages":[{"role":"user","content":"Hello"}]}'
```

With Claude Code:

```bash
export ANTHROPIC_BASE_URL=http://127.0.0.1:8000/
export ANTHROPIC_AUTH_TOKEN=$PICO_API_KEY
```

## Layout

```
efestoai-thor-qwen4/
├── AGENTS.md              # operating rules for agents
├── ROADMAP.md             # phase status and completion criteria
├── CHANGELOG.md
├── Makefile               # operational commands
├── Dockerfile             # multi-stage: builder / runtime / benchmark
├── docker-compose.yml     # service on port 8000 (profiles standard/uncensored/production)
├── .env.example           # configuration template (.env is local, never committed)
├── upstream/              # submodule pico-thor-qwen4 @ v0.12.0 (6b747da)
├── patches/jetson-thor/   # minimal Jetson-specific patches (quilt-style; empty since v0.12.0)
├── configs/               # execution configurations (engine-defaults.yaml = validated profile doc)
├── scripts/               # build/deploy/test/benchmark/update utilities
├── tests/                 # platform/ kernels/ inference/ api/ multimodal/ agentic/ stability/ github-workflow/
├── benchmarks/            # workloads/ runner/ results/<run-id>/
├── reports/               # consolidation-1.0.0/ — Epic #1 reports (Italian)
└── docs/                  # analysis, inventory, plan, risk register (Italian)
```

## Documentation

Most project docs are in Italian:

- `docs/platform-inventory.md` — measured inventory of Odino.
- `docs/upstream-analysis.md` — upstream engine v0.10.0 analysis (historical; the pinned engine is now v0.12.0).
- `docs/porting-plan.md` — DRIVE→Jetson porting strategy.
- `docs/risk-register.md` — risks and mitigations.
- `docs/config-production-20261221.md` — full `production` profile definition (U-fp8).
- `docs/config-riferimento-7ub-20261221.md` — **project reference version** (matrix, gates, known gaps).
- `docs/switchover-qwen4-pico-20261221.md` — service switchover: Pico replaces vLLM `qwen4` on port 8000 (analysis, timeline, rollback).
- `docs/update-v012-20261223.md` — v0.11.0→v0.12.0 engine update, re-validation and known gaps.
- `docs/github-workflow.md` — the GitHub Agentic Workflow protocol guide (issues lifecycle, gate, labels).
- `reports/consolidation-1.0.0/` — Epic #1 consolidation reports (T01…T10 + independent verifications), Italian.
- `docs/dashboard.html` — project consolidation dashboard (regenerate with `make dashboard`).

## License and attributions

The upstream engine carries its own license (see
`upstream/pico-thor-qwen4/LICENSE` and `THIRD_PARTY_LICENSES`), preserved
intact. HF checkpoints belong to their respective authors/organizations (see
the licenses in the HF repositories). This orchestration repository adds no
proprietary code to the engine: Jetson-specific changes are minimal patches
tracked in `patches/jetson-thor/` and in `CHANGELOG.md` (the patch directory is
empty since the v0.12.0 update — no patches were needed).