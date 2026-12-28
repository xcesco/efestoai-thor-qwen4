<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/efestoai-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/efestoai-logo.png" />
    <img src="docs/assets/efestoai-logo.png" alt="EfestoAI logo" width="224" height="224" />
  </picture>
</p>

# EfestoAI — Thor Qwen4

<p align="center">
  <b>English</b> · <a href="README.it.md">Italiano</a>
</p>

EfestoAI runs **Qwen4-35B-A3B NVFP4** with **DFlash2 Agentic FP8** on
NVIDIA Jetson AGX Thor T5000. It uses [Pico Thor](https://github.com/tu95/pico-thor)
in Docker and supports 256K contexts, image input, and OpenAI and Anthropic APIs.

With one request at a time, **EfestoAI 1.2.1 completed a summary in
1.535 s versus 2.795 s** for the [NVIDIA Jetson AI Lab vLLM recipe](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/).
On the writing task it delivered **128.5 versus 78.2 tokens/s**.
The Docker image is a **366 MiB** download, excluding model weights.

**Release:** [1.2.1](https://github.com/xcesco/efestoai-thor-qwen4/releases/tag/1.2.1) ·
**Engine:** Pico Thor v0.14.0 + 20-SM campaign patches ·
**Image:** [`xcesco/efestoai-thor-qwen4:1.2.1`](https://hub.docker.com/r/xcesco/efestoai-thor-qwen4/tags) ·
**Platform:** `linux/arm64`, CUDA 13.5.1

## Performance vs. the NVIDIA recipe

EfestoAI delivered higher throughput in **8 of 9 tests**, including every
SPEED-Bench writing and summarization test. The table shows results with
one request at a time, including time to first token.

| Test | EfestoAI (tok/s) | vLLM (tok/s) | Change | End-to-end time EfestoAI / vLLM |
|---|---:|---:|---:|---:|
| Writing | **128.5** | 78.2 | **+64.3%** | 2.025 / 3.252 s |
| Summarization | **145.0** | 85.8 | **+69.1%** | 1.535 / 2.795 s |
| Synthetic | **116.6** | 83.8 | **+39.2%** | 0.994 / 1.570 s |

![Aggregate throughput at 1, 4 and 8 concurrent requests. With 8 requests EfestoAI delivers 366.1 vs. 218.2 tok/s on summarization. It trails by 9.5% in the synthetic test with 4 requests.](docs/assets/throughput-1.2.1.en.svg)

C1, C4 and C8 mean 1, 4 and 8 concurrent requests. The chart shows **total**
output tokens per second. Values are medians of three runs after warmup on
the same T5000 at 120 W. The project measured both configurations in separate
sessions, with 8 slots for EfestoAI and up to 4 active sequences for vLLM.

**When is vLLM faster?** It returned the first token sooner in all three
single-request tests. It also won the C4 synthetic test (EfestoAI −9.5%)
and produced short answers faster on long, cached prompts. EfestoAI’s
C1 synthetic results ranged from 83.6 to 116.8 tok/s.

[Full comparison and methodology](reports/efestoai-1.2.1-vs-official-recipe/REPORT.en.md) ·
[Single-slot tests](reports/pico-v0.14.0/release-notes-1.2.1.md) ·
[Previous releases](docs/benchmark-history.en.md)

## Disk and memory requirements

| Resource | Footprint |
|---|---:|
| [Docker image 1.2.1](benchmarks/results/measure-121/measure.txt) | **366 MiB** compressed · **0.58 GiB** extracted · **1.01 GB** disk usage reported by Docker |
| [Model weights on disk](install-manifest.json) | 44.56 GiB · allow **53 GiB free** for installation |
| Engine unified memory · [4 slots](reports/issue37/evidence/memcheck-load.txt) (default) | **47.42 GiB** |
| Engine unified memory · [8 slots](reports/issue37/evidence/memcheck-8slot-load.txt) | **68.51 GiB** |

Engine allocations were measured on an [instrumented development build](https://github.com/xcesco/efestoai-thor-qwen4/issues/37)
and include weights, KV cache, slot state and workspace. Moving from 4 to
8 slots used about **21 GiB more**.

## Features

- Native image input, up to 262,144 tokens per session, configurable 1/2/4/8 sessions.
- OpenAI-compatible Chat Completions and native Anthropic Messages, streaming and tool calling.
- DFlash2 speculative decoding and rank-2 abliteration enabled by default.
- Web monitoring console and authenticated API.
- The default C04 profile statically links cuBLAS and cuBLASLt pruned for
  SM110 and SM110a. For dynamic linking, use the build arguments
  `LINK_MODE=dynamic`, `PRUNE_CUBLAS=none` and `PRUNE_LT=none`.

## Quick install

**Requirements:** Jetson AGX Thor T5000 with GPU-enabled Docker, Docker Compose
v2, `curl`, `openssl`, `sha256sum`, `flock`, `awk`, `sed`, and either
`jq` or Python 3; access to GitHub, Docker Hub and Hugging Face; at least
**53 GiB free disk space** and sufficient unified memory.

From the directory where you want to install:

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash
```

You can [inspect the installer](install.sh) before running it. It pulls the
digest-pinned stable image, downloads and verifies the checkpoints, generates
private configuration and an API key, starts the service and runs smoke tests.
No local build is required. Allow several minutes for initial startup and
ensure the GPU/port is not occupied by another inference service.

Open a terminal in the installation directory and check the service.
If you chose a different port, replace `8000` with that port.

```bash
docker compose ps
curl -fsS http://127.0.0.1:8000/health
```

**Web console:** [http://127.0.0.1:8000/](http://127.0.0.1:8000/) on Thor,
or `http://<Thor-LAN-IP>:8000/` from a trusted LAN device.

| Installer setting | Default |
|---|---|
| Container / Compose project | `efestoai-qwen4` |
| Bind / port | `0.0.0.0:8000` |
| Model alias | `qwen4` |
| Max context per session | 262,144 tokens |
| Concurrent sessions | 4 |
| Main model | Qwen4-35B-A3B **NVFP4** |
| Drafter | DFlash2 Agentic **FP8** (`agentic-fp8`) |
| KV cache | FP8 |
| Vision encoder | BF16 (enabled) |
| Rank-2 abliteration | Enabled |

[Component precision and configuration checks](docs/precision.en.md)

The API key is in `secrets/api-key` (mode 0600). Never commit or share it.
The installer binds to all IPv4 interfaces; restrict access to a trusted LAN
using a firewall. Liveness and metrics are unauthenticated. Do not expose
the service directly to the Internet. Use `--bind 127.0.0.1` for localhost only.

### Retrieve your API key

Run the following command from the installation directory.

```bash
cat secrets/api-key
```

The key is not in `.env`; inside the container it is mounted at `/run/secrets/api-key`. Newly generated keys are shown once on the interactive terminal after success; updates preserve existing keys. Never share the key.


### Update and configure

From the original parent directory (or specify `--dir /path/to/installation`):

```bash
# Update to the current stable release
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --update

# Change settings interactively
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --configure

# All options, including --check, --dry-run, --bind, --port and --slots
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-thor-qwen4/main/install.sh | bash -s -- --help
```

Updates and reconfiguration preserve unchanged model files, existing keys and
bind settings and roll back on startup or smoke-test failure. Use
`docker compose logs -f`, `docker compose down` or `docker compose up -d`
from the installation directory to manage the service.
See [installer design and validation (Italian)](reports/one-command-installer/REPORT.md).

## API usage

On Thor, from the installer-managed installation directory, load your
private key without printing it:

```bash
export PICO_API_KEY="$(cat secrets/api-key)"
```

For remote clients use Thor's LAN IP and configure the key securely.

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

Up to 32 images per request are supported; video can be submitted as frames.
Native video decoding and audio input are not supported.

## Web console

The built-in console shows live throughput, cache hit rate, memory, temperature
and per-slot context usage.

<p align="center">
  <img src="docs/assets/efestoai-web-console.webp" alt="Pico Thor web console showing the Qwen4 service on Thor, eight configured slots with one active, decode throughput and cache statistics" width="560" />
</p>

*Example console with 8 slots, one active. The installer defaults to 4 slots.*

## Setup from source

For development or local builds, install Git and Make in addition to the
Quick Install requirements.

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

Review `.env` and configure a private random `PICO_API_KEY` (generate one
with `openssl rand -hex 32`). `PICO_MAX_SLOTS=4` is the default.
Set `PICO_MAX_SLOTS=8` in `.env` for 8 concurrent sessions. Source Compose defaults to localhost; set
`EFESTOAI_BIND=0.0.0.0` and a strong key deliberately if LAN access is needed.

Two build notes: Compose resolves `image:` as `EFESTOAI_IMAGE` →
`PICO_IMAGE` → `efestoai-thor-qwen4:1.2.1`, so with a `.env` pinning
`PICO_IMAGE`, `make build` tags the freshly built image with that value —
tag a new release explicitly (`docker tag <image-id>
efestoai-thor-qwen4:<release>`). And changing the *value* of a Dockerfile
ARG (e.g. `LINK_MODE`) invalidates the builder cache downstream: expect a
full engine recompile.

```bash
make up
make logs
```

Only run `make up` when you intend to change the running service: its GPU
mutex stops a legacy vLLM container named `qwen4`. Do not run both
deployments on the same port or with insufficient GPU memory.
Use `make down` to stop, and `make test-ci`, `make test-engine`,
`make test-api`, `make test-security` and `make help` for testing.
See [.env.example](.env.example), [source Compose](docker-compose.yml)
and [deployment Compose](deploy/docker-compose.yml) for configuration.

## Models

- [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4) — base model.
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) — default drafter (FP8).
- [Rank-2 abliteration asset](https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors) — no LoRA required; ~416 KiB GPU memory; `PICO_QWEN4_SUBSPACE=off` disables it.

Model files are downloaded separately from the Docker image; pinned revisions,
checksums and alternate experimental drafters are in [install-manifest.json](install-manifest.json).

## Documentation

- [Benchmark protocol](benchmarks/protocol/README.en.md) · [Workloads](benchmarks/workloads/README.en.md)
- [Release 1.2.1 notes](reports/pico-v0.14.0/release-notes-1.2.1.md) · [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
- [GitHub agentic workflow (Italian)](docs/github-workflow.md) · [Italian documentation and technical archive](README.it.md)

## License and acknowledgments

Based on [Pico Thor](https://github.com/tu95/pico-thor); its license and
third-party notices are preserved in the [upstream submodule](upstream/pico-thor-qwen4).
Checkpoints are subject to their own Hugging Face licenses.
Jetson-specific patches, when needed, are kept in [patches/jetson-thor](patches/jetson-thor).
