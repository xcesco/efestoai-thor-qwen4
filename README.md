# EfestoAI — Thor Qwen4

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/efestoai-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/efestoai-logo.png" />
    <img src="docs/assets/efestoai-logo.png" alt="EfestoAI logo" width="224" height="224" />
  </picture>
</p>

<p align="center">
  <b>English</b> · <a href="README.it.md">Italiano</a>
</p>

EfestoAI is a family of hardware-specific local AI inference deployments. Thor
Qwen4 is a containerized port of [Pico Thor](https://github.com/tu95/pico-thor)
for **NVIDIA Jetson AGX Thor T5000** (Blackwell SM110/SM110a, 128 GB unified
memory), optimized and validated for running Qwen4-35B-A3B locally.

- OpenAI-compatible Chat Completions and native Anthropic Messages APIs, with streaming and tool calling.
- Up to 262,144 tokens per session, configurable concurrency and native image input.
- NVFP4 model weights, FP8 dense weights and KV cache, DFlash2 speculative decoding and a LoRA-free rank-2 abliteration subspace by default.
- Built-in web console for monitoring the service.

**Current release:** [1.1.0](https://github.com/xcesco/efestoai-thor-qwen4/releases/tag/1.1.0) ·
**Docker image:** [`xcesco/efestoai-thor-qwen4:1.1.0`](https://hub.docker.com/r/xcesco/efestoai-thor-qwen4/tags) ·
**Engine:** Pico Thor v0.14.0 · **Architecture:** `linux/arm64` · **CUDA:** 13.5.1.

**Release 1.1.0** — Pico Thor **v0.14.0** engine: LoRA-free rank-2
abliteration subspace (416 KiB VRAM, knob `PICO_QWEN4_SUBSPACE=off`),
API key file with hot reload, web console v0.14 and gateway hardening.
Validated on Odino by an A/B campaign against the frozen 1.0.1
baseline: **+26.3% historical aggregate throughput** (8-slot parity), 14/18 workloads
faster, 16/18 within the 5% threshold, 0 critical functional
regressions. Final image built with the C04 pruning layout (static
link + nvprune sm_110/sm_110a + strip): 366 MiB compressed / 0.58 GiB
extracted — the same footprint as 1.0.1 — see
[release notes](reports/pico-v0.14.0/release-notes-1.1.0.md) and
[historical validation summary](docs/benchmark-history.en.md#release-110-ab-validation).

The current image occupies approximately 0.58 GiB when extracted, as recorded
in the release manifest. It contains the inference runtime and web console,
not the model weights. The installer downloads and verifies the required
checkpoints separately.

## Quick install

### Requirements

- NVIDIA Jetson AGX Thor T5000 with a working NVIDIA driver and GPU-enabled Docker runtime.
- Docker Engine, Docker Compose v2, `curl`, `openssl`, `sha256sum`, `flock`, `awk` and `sed`, plus either `jq` or Python 3.
- Internet access to GitHub, Docker Hub and Hugging Face.
- At least **53 GiB of free disk space** for the image, checkpoints and temporary files (manifest budget: 52.4 GiB). Sufficient unified memory must also be available.

### Install and start

Run this command from the directory in which you want to create your installation:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash
```

Alternatively, download and inspect the script before running it:

```bash
curl -fsSLo install.sh https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh
less install.sh
bash install.sh
```

The installer selects the stable release from [install-manifest.json](install-manifest.json),
pulls the digest-pinned image, downloads and verifies the model checkpoints,
creates a private `.env` file with an API key, starts the service and runs API
smoke tests. No source checkout or local build is required.

The first startup may take several minutes while the model loads. Ensure that
no other inference service competes for the same GPU memory or port.

### Verify the installation

```bash
cd efestoai-thor-qwen4
docker compose ps
curl -fsS http://127.0.0.1:8000/health
```

Open [http://127.0.0.1:8000/](http://127.0.0.1:8000/) on Thor, or
`http://<Thor-LAN-IP>:8000/` from another trusted device. The installer binds
to `0.0.0.0` by default (all IPv4 interfaces); use the actual IP address, not
`0.0.0.0`, in client URLs. The default model alias is `qwen4`. Your API key
is stored in the private `secrets/api-key` file (mode 0600); never commit
or share this file.
See [API usage](#api-usage) for client examples.

### Installer defaults

| Setting | Default |
| --- | --- |
| Installation directory | `./efestoai-thor-qwen4` |
| Container and Compose project name | `efestoai-qwen4` |
| Host bind / HTTP port | `0.0.0.0:8000` (all IPv4 interfaces) |
| Model alias | `qwen4` |
| Maximum context per session | 262,144 tokens |
| Concurrent sessions | 4 |
| DFlash2 drafter | `agentic-fp8` |
| Dense weights / KV cache | FP8 / FP8 |
| Vision / uncensored rank-2 abliteration | Enabled / enabled |

Choose 1, 2, 4 or 8 concurrent sessions according to available memory. Measured
GPU memory subtotals at startup for the reference configuration are 24.47,
27.59, 33.84 and 44.35 GiB, respectively. These account for weights and
per-slot KV cache, not total system unified-memory usage; additional headroom
is required.

### Update, reconfigure and manage the service

Run the following commands from the original parent directory, or pass
`--dir /path/to/installation` to target an existing installation explicitly:

```bash
# Update to the current stable release
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --update

# Change settings interactively
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --configure

# Check prerequisites and status without making changes
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --check
```

Updates and reconfiguration verify artifacts before stopping the service and
roll back automatically if startup or smoke tests fail. Unchanged model files
and the existing API key are preserved, as is the previously configured host
bind. To change an existing localhost-only installation to LAN access, use
`--configure --bind 0.0.0.0 --non-interactive -y`. For a localhost-only
installation, use `--bind 127.0.0.1`.
When upgrading from 1.0.x to 1.1.0,
the installer reuses the pinned base model and drafter, downloads the new
rank-2 asset and retains the former LoRA adapter for rollback. Use `--dry-run`
to preview a change.
For all options, including unattended installation, `--slots`, `--drafter`,
`--port`, `--bind` and `--version`, run:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --help
```

From the installation directory, use `docker compose logs -f` to follow logs,
`docker compose down` to stop the service and `docker compose up -d` to start it.

## Setup from source

Use this method to build or modify the engine, run development tests, or
reproduce a local deployment. Install Git and Make in addition to the
requirements above.

```bash
git clone --recurse-submodules https://github.com/xcesco/efestoai-thor-qwen4.git
cd efestoai-thor-qwen4

cp .env.example .env
chmod 600 .env

make doctor
make build
make models
make models-check
```

Review `.env` before starting. Set `PICO_API_KEY` to a private, randomly
generated key (for example, generate one with `openssl rand -hex 32` and save
it in `.env`). Set `PICO_MAX_SLOTS=4` to match the Quick Install default, or
leave the source checkout's validated 8-slot reference configuration.
The image is built locally as `efestoai-thor-qwen4:runtime` by default.

```bash
make up
make logs
```

Run `make up` only when a service change is intended: its GPU mutex stops a
legacy vLLM container named `qwen4` if one is running. Stop this deployment
with `make down`. Do not run installer-managed and source-built deployments
on the same port or with insufficient GPU memory.

### Build and test

```bash
make test-ci         # Static checks and installer/workflow tests (no GPU)
make test-engine     # Engine and kernel self-tests
make test-api        # Tests against the running service
make test-security   # API authentication and security tests
make help
```

The build uses pinned base images, a pinned Pico Thor submodule (v0.14.0,
`5a127b9`) and OCI metadata identifying the source revision. To preview
or perform an upstream engine update, use `make update-dry` or
`make update REF=<upstream-tag>`; the candidate is promoted only after the
configured regression gate passes. See [scripts/update.sh](scripts/update.sh).

## Configuration

Settings are stored in the local `.env` file. Deployment variables use
the `EFESTOAI_` prefix; engine variables use `PICO_`. There is a single
Compose service in each deployment, with no profiles.

| Variable | Purpose |
| --- | --- |
| `EFESTOAI_PORT` | Host HTTP port (default 8000) |
| `EFESTOAI_BIND` | Host bind address (installer default `0.0.0.0`; source Compose fallback `127.0.0.1`) |
| `EFESTOAI_CONTAINER_NAME` | Container name |
| `EFESTOAI_MODELS_DIR` | Host path to model files |
| `PICO_ALIAS` | Served model name |
| `PICO_MAX_SLOTS` | Maximum concurrent sessions |
| `PICO_MAX_CONTEXT` | Maximum context length per session |
| `PICO_DENSE_DTYPE` | Dense weight precision |
| `PICO_KV_DTYPE` | KV cache precision |
| `PICO_QWEN4_SUBSPACE` | Rank-2 abliteration: empty for auto-detection (default), `off` for the standard model, or an explicit asset path inside the container |
| `PICO_API_KEY` | API authentication key |

For installer-managed deployments, use `--configure` to update settings
transactionally. For a source checkout, use [.env.example](.env.example) as
the configuration reference. Deployment-only Compose configuration is in
[deploy/docker-compose.yml](deploy/docker-compose.yml); source builds use
[docker-compose.yml](docker-compose.yml).

New installer-managed deployments bind to all IPv4 interfaces (`0.0.0.0`)
by default and require an API key, generated automatically if not supplied.
Restrict access to a trusted LAN using the host/network firewall. For
localhost-only access, set `EFESTOAI_BIND=127.0.0.1` (or install with
`--bind 127.0.0.1`). A source checkout without installer-managed credentials
retains its localhost-only fallback; to enable trusted LAN access, explicitly
set `EFESTOAI_BIND=0.0.0.0` and configure a strong `PICO_API_KEY` before starting.
Public liveness and metrics endpoints do not require authentication. Do not
expose the service directly to the Internet.

## API usage

OpenAI-compatible and Anthropic clients use the same host and port.
For authenticated requests, set the shell variable `PICO_API_KEY` to the
key from your private configuration (installer-managed: `secrets/api-key`).
The examples below run on Thor itself. From a trusted LAN client, replace
`127.0.0.1` with Thor’s actual LAN IP. Adjust the port and model alias if you
changed them.

### OpenAI-compatible Chat Completions

```bash
curl -fsS http://127.0.0.1:8000/v1/chat/completions \
  -H "Authorization: Bearer $PICO_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Hello"}],"max_tokens":128}'
```

### Anthropic Messages

```bash
curl -fsS http://127.0.0.1:8000/v1/messages \
  -H "x-api-key: $PICO_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Hello"}],"max_tokens":128}'
```

### Claude Code

```bash
export ANTHROPIC_BASE_URL=http://127.0.0.1:8000/
export ANTHROPIC_AUTH_TOKEN="$PICO_API_KEY"
```

The model supports text and images as input and text as output. The engine
accepts up to 32 images per request; video can be submitted as a sequence of
images, but native video decoding and audio input are not supported.

## Benchmarks on Jetson AGX Thor

Measured on **2026-12-27** (campaign `20261227-t02-campaign`) on an NVIDIA
Jetson AGX Thor T5000 (JetPack R39.2.1, 128 GB unified memory, `nvpmodel`
120 W) with **EfestoAI Pico Thor v0.14.0** (release 1.1.0, image digest
`e2592c0813f6`) against the **official NVIDIA vLLM Qwen4-35B-A3B recipe**
(`max-num-seqs 4`, `gpu-memory-utilization 0.70`) in the same container host
under the same frozen protocol (temperature 0, seed 42, three replicates;
medians of replicates reported).

| Workload | Concurrency | EfestoAI Pico | NVIDIA vLLM recipe | Delta |
|---|---|---|---|---|
| Synthetic throughput (2048-in target / 128-out) | 1 | 112.4 tok/s | 83.8 tok/s | **+34.1%** |
| Synthetic throughput | 8 | 240.5 tok/s | 216.5 tok/s | **+11.1%** |
| SPEED-Bench writing | 1 | 128.5 tok/s | 78.2 tok/s | **+64.3%** |
| SPEED-Bench writing | 8 | 304.3 tok/s | 196.5 tok/s | **+54.8%** |
| SPEED-Bench summarization | 1 | 145.9 tok/s | 85.8 tok/s | **+70.0%** |
| SPEED-Bench summarization | 8 | 354.7 tok/s | 218.2 tok/s | **+62.5%** |

Aggregate output tokens per second over the whole request window (TTFT
included). Delta = (EfestoAI / NVIDIA − 1) × 100. C1 has matched concurrency; C4 and
C8 are *configuration-different* (NVIDIA `max-num-seqs 4` admits at most four
sequences, so C8 queues, while EfestoAI allocates 4 or 8 per-session slots)
and the C4 pairing is the closest recipe-exact one (4 slots vs
`max-num-seqs 4`). Where EfestoAI does **not** win: the recipe-exact C4
throughput case (194.0 vs 207.4 tok/s, −6.5%), the 4-session stress case
with NVIDIA's overlapped prefill (Pico TTFT grows ~12 s per session), and
warm TTFT on long contexts. Pico wins per-token decode (TPOT) at C1 and C4
and loses it at C8.

Full tables, charts, resource peaks, anomalies, limitations and the
repeatable procedure:
[reports/jetson-ai-lab-benchmark/REPORT.en.md](reports/jetson-ai-lab-benchmark/REPORT.en.md);
reproduction guide:
[docs/benchmarks-jetson-ai-lab.md](docs/benchmarks-jetson-ai-lab.md);
exported data (CSV/JSON):
[reports/jetson-ai-lab-benchmark/data/](reports/jetson-ai-lab-benchmark/data/).
The NVIDIA Jetson AI Lab catalog has **no published Qwen4-35B-A3B entry**, so
the local official-recipe measurement is the baseline (see the report).

## Models and validation

The default configuration uses these checkpoints:

- Base model: [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4).
- Drafter: [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent).
- Uncensored rank-2 abliteration: [qwen4-abliteration_edit.safetensors](https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors) (421 KiB on disk, approximately 416 KiB of GPU memory). The installer downloads it from the Pico Thor release, verifies its SHA-256 checksum against the manifest and saves it as `models/Qwen4-35B-A3B-NVFP4/abliteration_edit.safetensors` (relative to the default installation directory). Pico auto-detects the file at startup. The old 138 MB LoRA adapter is no longer required and remains on disk after an upgrade for rollback.

The installer supports other drafter variants; see the pinned revisions,
checksums and experimental status in [install-manifest.json](install-manifest.json).

The 8-slot reference profile was measured at **324.5 tokens/s aggregate**
in campaign 7UB-RIF on the Jetson AGX Thor T5000 (eight concurrent sessions,
64K-context test configuration). *Historical label:* that campaign predates
release 1.1.0 and used a different workload (64K-context, 7UB-RIF harness),
so it is neither comparable to the
[Benchmark on Jetson AGX Thor](#benchmarks-on-jetson-agx-thor) table nor a
single-session speed or a guarantee for every workload or release; it is
kept for provenance, not replaced without new evidence.
See the [historical benchmark summary and evidence](docs/benchmark-history.en.md).

## Documentation

- [Platform inventory](docs/platform-inventory.md) and [porting plan](docs/porting-plan.md)
- [Historical reference configuration (2026-12-21)](docs/config-production-20261221.md), [Pico v0.14 runtime contract](docs/contratto-runtime-v014-20261226.md) and [risk register](docs/risk-register.md)
- [Installer design and validation](reports/one-command-installer/REPORT.md)
- [Benchmark workloads](benchmarks/workloads/README.en.md) and [benchmark results](benchmarks/results/)
- [Jetson AI Lab benchmark guide](docs/benchmarks-jetson-ai-lab.md), [protocol](benchmarks/protocol/README.en.md) and [detailed report (English)](reports/jetson-ai-lab-benchmark/REPORT.en.md)
- [Project roadmap](ROADMAP.md), [changelog](CHANGELOG.md) and [GitHub releases](https://github.com/xcesco/efestoai-thor-qwen4/releases)
- [GitHub Agentic Workflow](docs/github-workflow.md)

The current benchmark guide, results and protocol are available in English
and [Italian](README.it.md). Historical technical reports and operating guides
are retained in their original language (mostly Italian), with an English
[benchmark history](docs/benchmark-history.en.md) linking to the original evidence.

## License and acknowledgments

The inference engine is based on [Pico Thor](https://github.com/tu95/pico-thor).
Its original license and third-party notices are preserved in the
[upstream submodule](upstream/pico-thor-qwen4). Model checkpoints are subject
to their respective Hugging Face licenses. Jetson-specific changes, when
needed, are maintained in [patches/jetson-thor](patches/jetson-thor).
