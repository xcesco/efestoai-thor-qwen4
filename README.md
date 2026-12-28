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

EfestoAI Thor Qwen4 is a containerized port of [Pico Thor](https://github.com/tu95/pico-thor)
for **NVIDIA Jetson AGX Thor T5000** (Blackwell SM110/SM110a, 128 GB unified memory).
Its goal is to deliver faster local inference for Qwen4-35B-A3B than the
[NVIDIA Jetson AI Lab vLLM recipe](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/),
particularly for interactive and agentic workloads, while supporting long contexts,
images and both OpenAI and Anthropic APIs.

**Release:** [1.2.1](https://github.com/xcesco/efestoai-thor-qwen4/releases/tag/1.2.1) ·
**Engine:** Pico Thor v0.14.0 + 20-SM campaign patches ·
**Image:** [`xcesco/efestoai-thor-qwen4:1.2.1`](https://hub.docker.com/r/xcesco/efestoai-thor-qwen4/tags) ·
**Platform:** `linux/arm64`, CUDA 13.5.1

## EfestoAI 1.2.1 performance on Jetson AGX Thor

We tested the 1.2.1 release candidate on the T5000 with one slot and one
request at a time (C1). Each value is the median of three runs after warmup.
Output throughput includes time to first token.

| Test | Output (tok/s) |
|---|---:|
| Synthetic · 2,048 input tokens, 128 output tokens | 52.760 |
| 32K · probe 1 | 52.601 |
| 32K · probe 2 | 52.629 |
| 131K · probe 1 | 66.164 |
| 131K · probe 2 | 66.257 |
| 255K · probe 1 | 25.891 |
| 255K · probe 2 | 25.903 |

Synthetic throughput varied across runs (52.76, 52.66 and 100.89 tok/s).
The median alone therefore gives a limited picture of performance.

[1.2.1 methodology and full results](reports/pico-v0.14.0/release-notes-1.2.1.md) ·
[Benchmark release 1.2.1 (8 slots, C1/C4/C8) vs the official recipe](reports/efestoai-1.2.1-vs-official-recipe/REPORT.en.md) ·
**[Performance of previous releases](docs/benchmark-history.en.md)**

## Features

- Native image input, up to 262,144 tokens per session, configurable 1/2/4/8 sessions.
- OpenAI-compatible Chat Completions and native Anthropic Messages, streaming and tool calling.
- NVFP4 model, FP8 dense weights and KV cache, DFlash2 agentic speculative decoding; optional rank-2 abliteration (enabled by default).
- Web monitoring console and authenticated API.
- Docker image size of **366 MiB compressed and 0.58 GiB extracted**, excluding weights.
  The default C04 profile statically links cuBLAS and cuBLASLt pruned for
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

```bash
cd efestoai-thor-qwen4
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
| Drafter | `agentic-fp8` |
| Dense / KV precision | FP8 / FP8 |
| Vision / rank-2 abliteration | Enabled / enabled |

The API key is in `secrets/api-key` (mode 0600). Never commit or share it.
The installer binds to all IPv4 interfaces; restrict access to a trusted LAN
using a firewall. Liveness and metrics are unauthenticated. Do not expose
the service directly to the Internet. Use `--bind 127.0.0.1` for localhost only.

### Retrieve your API key

```bash
cd ~/git/efestoai-thor-qwen4
cat secrets/api-key
```

Use your chosen installation directory if different. The key is not in `.env`; inside the container it is mounted at `/run/secrets/api-key`. Newly generated keys are shown once on the interactive terminal after success; updates preserve existing keys. Never share the key.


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
with `openssl rand -hex 32`). `PICO_MAX_SLOTS=4` is the default in Compose,
in the entrypoint and in the installer: a slot is a parallel KV context
(~3.1 GiB each at 256K fp8, so 4 slots reserve 12.50 GiB). The validated
8-slot 1.0.x preset stays available as a `.env` override
(`PICO_MAX_SLOTS=8`). Source Compose defaults to localhost; set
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
