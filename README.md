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
(submodule pin `6b747da`); the *project* releases are **1.0.1** and **1.0.0**
(image/release tag `xcesco/efestoai-thor-qwen4:<tag>`). The two numbers are
independent: both images ship engine v0.12.0. Historical benchmarks in
`benchmarks/results/` were measured on earlier images (CUDA 13.2/13.5.1,
engine v0.10.0–v0.12.0) and are cited with their run-id, not re-run.

**One-command install (issue #15).** `install.sh` installs the published image
on a fresh Jetson AGX Thor — no clone, no build, no global Python: it downloads
and verifies the image + checkpoints, writes `.env` (0600, generated 256-bit
token), brings the service up and smoke-tests it. Re-runs are idempotent;
`--update`/`--configure`/`--check`/`--dry-run` are transactional with automatic
rollback. See [Quick start](#quick-start) and
`reports/one-command-installer/REPORT.md` (Italian).

## Docker image

The runtime image is built from this repository (multi-stage `Dockerfile`,
CUDA 13.5.1, engine **v0.12.0**) and tagged with the release name used by the
**EfestoAI** stack:

| Tag | Image ID | Engine | Built | Hub status |
|---|---|---|---|---|
| **`xcesco/efestoai-thor-qwen4:1.0.1`** | `438b0a05…` | pico-thor-qwen4 v0.12.0 | 2026-12-24 | **published 2026-12-24** — CUDA library-pruning candidate C04 validated (issue #14; gate/parity green, sanity default reproduces B00); **live on Odino** (service recreated on 1.0.1, health ~6 s); rollback tag `:runtime` = 1.0.0 `edfc1d67` preserved |
| `xcesco/efestoai-thor-qwen4:1.0.0` *(previous release)* | `edfc1d670a40` | pico-thor-qwen4 v0.12.0 | 2026-12-23 | **published 2026-12-23** — `docker push` of the T12 candidate image (OCI labels `version=1.0.0`, `revision=2b0d0cf…`, `upstream-ref=v0.12.0`); the Hub repository was created that day (it returned 404 through T10/T11); digest verified with `docker pull` + `docker manifest inspect` |
| `xcesco/efestoai-thor:qwen4-v1.0.0` *(pre-release)* | `51d5b70672bb` | pico-thor-qwen4 v0.12.0 | 2026-12-23 | preserved on the Hub and locally as `efestoai-thor-qwen4:runtime-prev` (rollback) |

On Odino the service runs from this repository: container
`efestoai-thor-qwen4` (migrated 2026-12-23, task T06; the legacy `pico-qwen4`
container is gone) was **recreated 2026-12-24 from `:1.0.1` = `438b0a05`**
(issue #14 campaign) — health ~6 s warm, gauges 8 slots × 262144, and the API
key no longer appears in the PID1 argv (T07 entrypoint fix; evidence in
`benchmarks/results/t12-recreate-20261223-210607/` and the issue #14
changelog). Rollback paths intact: `:1.0.0` = `edfc1d67` stays on the host
(as `:runtime`), the release image `51d5b70672bb` stays as
`efestoai-thor-qwen4:runtime-prev` (promoted by T05), and the retired vLLM
`qwen4` container stays stopped as the second rollback path. On any other
machine:

```bash
docker pull xcesco/efestoai-thor-qwen4:1.0.1
```

To (re)build it from this repository instead:

```bash
make build    # builds the runtime image as efestoai-thor-qwen4:runtime
docker tag efestoai-thor-qwen4:runtime xcesco/efestoai-thor-qwen4:1.0.1
```

The image ships **only the engine** (binary + web console); all configuration
comes from `docker-compose.yml` + `.env` (next sections). The configuration
in use is the **production preset** (the retired `production` profile, now
the compose defaults): uncensored LoRA + U-fp8 (fp8 dense weights + fp8 KV
cache) + **8 slots × 262144 context**, vision on — the validated "uncensored
& optimized" setup (project record: **324.5 tok/s aggregate at 8 concurrent
sessions**, campaign 7UB-RIF).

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
2. `bash -n` on every shell script (incl. `install.sh` and the installer
   suite);
3. `shellcheck -S error` (host binary, else `koalaman/shellcheck:stable`
   via docker; warning-level findings are informational only);
4. `docker compose config -q` on the repo compose (with `.env.example`) and
   on `deploy/docker-compose.yml` (fail-closed: a missing required variable
   must fail the render);
5. the `install.sh` automated suite (`make test-installer`: mock HF registry /
   Docker / curl, compose-config gates, drafter menu, no-TTY,
   update/rollback/no-op/`--no-start`, collisions, disk, versions, python
   backend — no GPU);
6. the GitHub Agentic Workflow protocol tests (`make test-github-workflow`).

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
  preset)
- Native positional limit: 1,048,576 tokens; the production preset uses
  262,144 (engine default)
- **Native vision-language**: 27-layer BF16 ViT (temporal patch 2, spatial
  merge 2), up to 32 images per request; **audio: not supported** — the
  checkpoint ships no audio tower
- Reasoning-style model: the `max_tokens` budget includes reasoning tokens

**Speculative-decoding drafters (DFlash2**, 754 MB each**)**:

- [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2) (rev `162f0a55c9d0649a91eaf7d4514df15f6c5c95c8`)
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) (rev `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9`) — agentic variant
- [omkardamame/Qwen4-35B-A3B-DFlash2-v1](https://huggingface.co/omkardamame/Qwen4-35B-A3B-DFlash2-v1) (rev `f5d4c4809f8dd1afffdd0db4c2d8cf56771888f7`) — legacy v1, kept for historical benchmarks

**Uncensored LoRA** (on by default — the production preset):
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

On a fresh **Jetson AGX Thor** (aarch64, Docker + compose v2 + curl; NVIDIA
driver stack present) one command installs the published image and the
checkpoints — no clone, no build, no global Python:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash
```

The installer:

- reads the versioned release manifest (`install-manifest.json`: pinned image
  repo@digest, model revisions + per-file sha256, measured per-slot GPU memory,
  drafter variants);
- downloads and verifies everything (image pull + checkpoint sha256; resumable
  partial downloads), then writes `.env` (mode 0600) with a generated 256-bit
  API token — the token is never a command-line option (`--api-key-file`,
  `--api-key-stdin`, tty prompt or generation);
- starts the service (`docker compose up -d` from the install directory),
  waits for `/health`, and smoke-tests the OpenAI + Anthropic endpoints;
- is **idempotent**: re-running resyncs — unchanged weights and your token /
  customisations are preserved, and you are asked before the existing config
  is altered.

Unattended examples:

```bash
# defaults, no prompts, accept everything
curl -fsSL …/install.sh | bash -s -- --non-interactive -y

# pin a specific manifest release, 8 slots, LAN bind with a key from file
bash install.sh --version 1.0.0 --slots 8 --bind 0.0.0.0 --api-key-file key.txt

# transactional update to the stable release (backup + auto-rollback on failure)
./install.sh --update
# reconfigure an existing install (menu preselects current drafter/slots)
./install.sh --configure
# preflight + status report only / print the plan (both non-mutating)
./install.sh --check
./install.sh --update --dry-run
```

Inspectable alternative (clone the repo instead of the curl pipe): the same
`install.sh` runs from the checkout — `bash install.sh --source-dir .` uses the
local manifest + `deploy/docker-compose.yml` (useful offline / for testing).

Defaults and memory: the installer defaults to **4 slots** (menu shows measured
GPU-subtotal memory per option: 1/2/4/8 slots = 24.47/27.59/33.84/44.35 GiB on
the T5000) and container/project name `efestoai-qwen4`, port 8000, bind
127.0.0.1, drafter `agentic-fp8`. The **repo/Odino baseline keeps 8 slots**
(the validated production preset); `--slots 8` reproduces it.

Troubleshooting: every failure is explicit (download interrupted → partial
removed, re-run resumes; unknown release/variant → listed and refused, no
silent fallback; busy port/container owned by another project → named in the
error). `--check` is the first stop; install state is recorded in
`.installer-state` and each model dir carries `.installer-revision` /
`.installer-sha256` markers.

Rollback: `--version <older release>` (transactional, verified artifacts
before the service is stopped, automatic rollback on failure); the previous
image tag stays on the host.

### Development workflow (this repository)

```bash
make doctor          # platform inventory and prerequisite checks
make build           # build the Docker image (builder + runtime)
make test-engine     # kernel/engine self-tests without the model
make models          # download checkpoints (pinned revisions, idempotent)
make models-check    # verify local checkpoints (sha256, no download)
make models-list     # show installed model inventory and revision pins
make test-model      # inference validation (needs a dedicated memory window)
make up              # start the service (single service; profiles retired)
make test-api        # API / OpenAI / Anthropic tests
make test-installer  # install.sh automated suite (mocks + compose gates)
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

## Configuration (profiles retired, issue #15)

The historical `standard` / `uncensored` / `production` compose profiles are
**retired** (2026-12-24): one service `efestoai-thor-qwen4` whose **defaults
ARE the validated production preset** (campaign 7U: fp8 dense/kv + abliteration
LoRA, 8 slots × 262144 ctx, vision on; campaign 7U-B measured **322.0 tok/s
aggregate at 8 concurrent sessions** on the 64K matrix, and the reference
campaign 7UB-RIF measured **324.5 tok/s** — the project record). Every knob stays
env-overridable from the local `.env`, so the retired profiles are plain
variable combinations:

| Old profile | Equivalent now (in `.env` or environment) |
|---|---|
| `standard` | `PICO_LORA_DIR=` (empty, no LoRA) + fewer slots/context as desired |
| `uncensored` | the defaults as written (LoRA on) |
| **`production`** | the defaults as written — `make up` with no arguments |

`make up PROFILE=…` still parses (`PROFILE` is ignored); historical campaign
scripts that call `--profile` directly need adapting (listed in the compose
file header and `reports/one-command-installer/REPORT.md`).

The service supports context up to **262144 tokens**, **images**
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

Two compose files (issue #15):

- **`docker-compose.yml`** (repo checkout: dev + production) — ONE service
  `efestoai-thor-qwen4`, no profiles, no anchors. Deployment vars use nested
  `EFESTOAI_* :- PICO_* :- default` fallbacks so old `.env` files migrate
  without edits; the defaults ARE the validated production preset. Build
  context + traceable build args kept (T11).
- **`deploy/docker-compose.yml`** (release artifact, installed next to each
  generated `.env` by `install.sh`) — deploy-only: no build context, no
  profiles, **no defaults** (every variable is `:?required`), `env_file:
  .env`, host/internal port split (`EFESTOAI_PORT` vs `PICO_PORT`). Its
  sha256 is pinned in `install-manifest.json` (`compose_sha256`).

The essential shape (repo compose, abridged):

```yaml
name: ${EFESTOAI_PROJECT_NAME:-efestoai-thor-qwen4}
services:
  efestoai-thor-qwen4:
    image: ${EFESTOAI_IMAGE:-${PICO_IMAGE:-efestoai-thor-qwen4:runtime}}
    container_name: ${EFESTOAI_CONTAINER_NAME:-${PICO_CONTAINER_NAME:-efestoai-thor-qwen4}}
    restart: unless-stopped
    ports:
      - "${EFESTOAI_BIND:-${PICO_BIND:-127.0.0.1}}:${EFESTOAI_PORT:-${PICO_PORT:-8000}}:${EFESTOAI_PORT:-${PICO_PORT:-8000}}"
    volumes:
      - ${EFESTOAI_MODELS_DIR:-./models}:/models:ro   # checkpoints, read-only
    environment:
      PICO_MODEL_DIR: /models/${PICO_MODEL_NAME:-Qwen4-35B-A3B-NVFP4}
      PICO_DFLASH2_DIR: /models/${PICO_DFLASH2_NAME:-Qwen4-35B-A3B-DFlash2-Agent}
      PICO_LORA_DIR: /models/${PICO_LORA_NAME:-Qwen4-35B-A3B-Uncensored-LoRA}
      PICO_ALIAS: ${PICO_ALIAS:-qwen4}          # served model name
      PICO_MAX_SLOTS: ${PICO_MAX_SLOTS:-8}      # production preset default
      PICO_MAX_CONTEXT: ${PICO_MAX_CONTEXT:-262144}
      PICO_DENSE_DTYPE: ${PICO_DENSE_DTYPE:-fp8}
      PICO_KV_DTYPE: ${PICO_KV_DTYPE:-fp8}
      PICO_API_KEY: ${PICO_API_KEY:-}           # Bearer / x-api-key auth
      PICO_PLE_CACHE_MB: ${PICO_PLE_CACHE_MB:-2048}   # host-RAM cache (not VRAM)
      # ... plus the phase 6/6c/6d calibration knobs (see the file)
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: all
              capabilities: [gpu]
    healthcheck:
      test: ["CMD-SHELL", "curl -fsS http://127.0.0.1:${EFESTOAI_PORT:-${PICO_PORT:-8000}}/health || exit 1"]
      interval: ${EFESTOAI_HEALTH_INTERVAL:-60s}
      timeout: ${EFESTOAI_HEALTH_TIMEOUT:-5s}
      retries: ${EFESTOAI_HEALTH_RETRIES:-5}
      start_period: ${EFESTOAI_HEALTH_START_PERIOD:-480s}   # cold load ~6 min (T06); warm ~10-20 s
```

Start it with:

```bash
make up              # = docker compose up -d (gpu-mutex first)
# or, from an install.sh-generated directory:
docker compose up -d
```

## `.env` configuration

Copy `.env.example` to `.env` (local only — **never committed**, it holds the
API key). `install.sh` generates it per install (mode 0600). Two sections
(compose simplification, issue #15):

```bash
# --- deployment (EFESTOAI_*) -------------------------------------------------
# Written by install.sh; OPTIONAL overrides in a repo checkout (the compose
# file falls back EFESTOAI_* -> PICO_* -> built-in default, so legacy .env
# files keep working without edits).
#EFESTOAI_PROJECT_NAME=efestoai-thor-qwen4
#EFESTOAI_CONTAINER_NAME=efestoai-thor-qwen4
#EFESTOAI_IMAGE=xcesco/efestoai-thor-qwen4:1.0.1
#EFESTOAI_BIND=0.0.0.0        # 127.0.0.1 = localhost only; 0.0.0.0 authorized 2026-12-20
#EFESTOAI_PORT=8000           # client port since the 2026-12-21 switchover
#EFESTOAI_MODELS_DIR=./models
#EFESTOAI_RESTART_POLICY=unless-stopped
#EFESTOAI_HEALTH_INTERVAL=60s # installer defaults: 60s/5s/5/480s

# --- engine (PICO_*) ----------------------------------------------------------
PICO_ALIAS=qwen4          # served model name (same as the retired vLLM service)
PICO_MODEL_DIR=models/Qwen4-35B-A3B-NVFP4        # host-side paths (host scripts)
PICO_DFLASH2_DIR=models/Qwen4-35B-A3B-DFlash2-Agent

# Engine knobs: defaults = the validated production preset (compose defaults).
PICO_MAX_SLOTS=8           # installer default: 4 (menu shows measured memory)
PICO_MAX_CONTEXT=262144
PICO_DENSE_DTYPE=fp8       # bf16 or fp8 — both validated (fp8: ~1.7-1.9x faster decode)
PICO_KV_DTYPE=fp8
PICO_KV_RAM_CACHE_GB=0     # optional GPU-RAM prefix cache; 0 = disabled
PICO_PLE_CACHE_MB=512      # PLE userspace cache (host RAM, not VRAM); Odino pins 512
PICO_EXTRA_ARGS=

# --- auth ---------------------------------------------------------------------
# Bearer / x-api-key on every endpoint. install.sh generates a 256-bit token
# (openssl rand -hex 32) when absent and refuses a LAN bind without one. Same
# token the retired qwen4 service used, so Claude Code
# (~/.claude/settings.json -> ANTHROPIC_AUTH_TOKEN) keeps working unchanged.
# Never commit the value; empty = no auth.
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
- **Secrets**: the key lives only in `.env` (never committed; installer
  writes it mode 0600); it is never printed in container logs, and (since
  T07) it is not passed on the engine command line either — the engine reads
  `PICO_API_KEY` from the container environment when `--api-key` is absent
  (the fix is baked in the repo entrypoint; the live containers — 1.0.0/1.0.1
  images — include it; history: `reports/consolidation-1.0.0/T07.md`). It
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
├── install.sh             # one-command installer/updater (issue #15)
├── install-manifest.json  # versioned release manifest (image pins, models, slots memory)
├── docker-compose.yml     # repo checkout: single service on port 8000 (profiles retired)
├── deploy/                # release artifacts: deploy-only docker-compose.yml (pinned sha256)
├── .env.example           # configuration template (.env is local, never committed)
├── upstream/              # submodule pico-thor-qwen4 @ v0.12.0 (6b747da)
├── patches/jetson-thor/   # minimal Jetson-specific patches (quilt-style; empty since v0.12.0)
├── configs/               # execution configurations (engine-defaults.yaml = validated profile doc)
├── scripts/               # build/deploy/test/benchmark/update utilities
├── tests/                 # platform/ kernels/ inference/ api/ multimodal/ agentic/ stability/ github-workflow/ installer/
├── benchmarks/            # workloads/ runner/ results/<run-id>/
├── reports/               # consolidation-1.0.0/, one-command-installer/ — Italian reports
└── docs/                  # analysis, inventory, plan, risk register (Italian)
```

## Documentation

Most project docs are in Italian:

- `docs/platform-inventory.md` — measured inventory of Odino.
- `docs/upstream-analysis.md` — upstream engine v0.10.0 analysis (historical; the pinned engine is now v0.12.0).
- `docs/porting-plan.md` — DRIVE→Jetson porting strategy.
- `docs/risk-register.md` — risks and mitigations.
- `docs/config-production-20261221.md` — full production preset definition (U-fp8; now the single-service defaults).
- `docs/config-riferimento-7ub-20261221.md` — **project reference version** (matrix, gates, known gaps).
- `docs/switchover-qwen4-pico-20261221.md` — service switchover: Pico replaces vLLM `qwen4` on port 8000 (analysis, timeline, rollback).
- `docs/update-v012-20261223.md` — v0.11.0→v0.12.0 engine update, re-validation and known gaps.
- `docs/github-workflow.md` — the GitHub Agentic Workflow protocol guide (issues lifecycle, gate, labels).
- `reports/consolidation-1.0.0/` — Epic #1 consolidation reports (T01…T10 + independent verifications), Italian.
- `reports/one-command-installer/REPORT.md` — issue #15 report: installer design, release manifest schema, compose simplification, test evidence, limitations, Italian.
- `docs/dashboard.html` — project consolidation dashboard (regenerate with `make dashboard`).

## License and attributions

The upstream engine carries its own license (see
`upstream/pico-thor-qwen4/LICENSE` and `THIRD_PARTY_LICENSES`), preserved
intact. HF checkpoints belong to their respective authors/organizations (see
the licenses in the HF repositories). This orchestration repository adds no
proprietary code to the engine: Jetson-specific changes are minimal patches
tracked in `patches/jetson-thor/` and in `CHANGELOG.md` (the patch directory is
empty since the v0.12.0 update — no patches were needed).