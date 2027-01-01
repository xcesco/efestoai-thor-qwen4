<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/efestoai-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/efestoai-logo.png" />
    <img src="docs/assets/efestoai-logo.png" alt="EfestoAI logo" width="224" height="224" />
  </picture>
</p>

# EfestoAI — AGX Thor Qwen4

<p align="center">
  <b>English</b> · <a href="README.it.md">Italiano</a>
</p>

I built **EfestoAI** to make it easy to run **Qwen4-35B-A3B NVFP4** on
**NVIDIA Jetson AGX Thor T5000**. One command downloads the models and
starts the service in Docker. You don’t need to compile the engine.

EfestoAI builds on the excellent work behind [Pico Thor](https://github.com/tu95/pico-thor),
the inference engine that runs Qwen4 with **DFlash2 Agentic FP8**.
EfestoAI handles configuration, generates an API key and tests the service.
The OpenAI and Anthropic APIs support images, tool calling, streaming and
256K tokens of context per session.

We compared response times on Thor with the
[NVIDIA Jetson AI Lab vLLM recipe](https://www.jetson-ai-lab.com/models/qwen4-35b-a3b/). In the single-request SPEED-Bench writing
test, EfestoAI 1.2.1 finished in **2.025 seconds** versus **3.252** for vLLM.
vLLM returned the first token sooner.

[Quick install](#quick-install) · [API and Claude Code](#api-and-claude-code) · [Build from source](#build-from-source) · [Release 1.2.2](https://github.com/xcesco/efestoai-agx-thor-qwen4/releases/tag/1.2.2)

> **Repository rename:** [`efestoai-agx-thor-qwen4`](https://github.com/xcesco/efestoai-agx-thor-qwen4) is the canonical name. The [previous GitHub URL](https://github.com/xcesco/efestoai-thor-qwen4) remains a redirect. Docker images exist under both names — `xcesco/efestoai-thor-qwen4` (historical; releases 1.0.0–1.2.1 were published there, and the five stable tags are mirrored on both repositories with identical digests) and `xcesco/efestoai-agx-thor-qwen4` (canonical; from release 1.2.2 the installer manifest references it); the Compose service/container `efestoai-qwen4` and API model alias `qwen4` are unchanged.

## Performance on Thor T5000

EfestoAI generated more tokens per second in **8 of 9 tests**. We used 8 slots for EfestoAI (4 by default) and up to 4 active sequences for vLLM.
The table shows one request at a time, including time to first token.

| Test | EfestoAI (tok/s) | vLLM (tok/s) | Change | Seconds (EfestoAI / vLLM) |
|---|---:|---:|---:|---:|
| Writing | **128.5** | 78.2 | **+64.3%** | 2.025 / 3.252 |
| Summarization | **145.0** | 85.8 | **+69.1%** | 1.535 / 2.795 |
| Synthetic | **116.6** | 83.8 | **+39.2%** | 0.994 / 1.570 |

![Aggregate throughput at 1, 4 and 8 concurrent requests. With 8 requests EfestoAI delivers 366.1 vs. 218.2 tok/s on summarization. It trails by 9.5% in the synthetic test with 4 requests.](docs/assets/throughput-1.2.1.en.svg)

The chart shows total throughput across 1, 4 and 8 concurrent requests (C1, C4, C8).
EfestoAI reached **366.1 tok/s** across eight summarization requests.
It trailed vLLM by 9.5% in the four-request synthetic test. vLLM also finished
short answers faster when long prompts were already cached.

<details>
<summary>How we measured performance</summary>

We ran each configuration separately on the same T5000 at 120 W. Values are
medians of three runs after warmup. EfestoAI ranged from 83.6 to 116.8 tok/s
in the C1 synthetic test.

[Protocol](benchmarks/protocol/README.en.md) · [Workloads](benchmarks/workloads/README.en.md) · [Single-slot tests](reports/pico-v0.14.0/release-notes-1.2.1.md)

</details>

[Full comparison with the NVIDIA recipe](reports/efestoai-1.2.1-vs-official-recipe/REPORT.en.md) · [Previous releases](docs/benchmark-history.en.md)

## Disk and memory

Allow **53 GiB of free disk space** for installation. The installer downloads model weights separately from the Docker image.

| Resource | Footprint |
|---|---:|
| [Docker image](benchmarks/results/measure-121/measure.txt) | **366 MiB** download · 0.58 GiB extracted |
| [Model weights on disk](install-manifest.json) | 44.56 GiB |
| Engine RAM with [4 slots](reports/issue37/evidence/memcheck-load.txt) (default) | **47.42 GiB** |
| Engine RAM with [8 slots](reports/issue37/evidence/memcheck-8slot-load.txt) | **68.51 GiB** |

Each slot supports one concurrent session with a 256K context. We measured
engine memory allocations using an [instrumented development build](https://github.com/xcesco/efestoai-agx-thor-qwen4/issues/37).

## Quick install

### Requirements

- Jetson AGX Thor T5000 running ARM64 Linux with **53 GiB of free disk space**.
- **Docker Engine** running and accessible to your user, with **Docker Compose v2**.
- **NVIDIA Container Toolkit** with the `nvidia` runtime registered in Docker.
- Access to GitHub, Docker Hub and Hugging Face to download the installer, image and models.

<details>
<summary>Check Docker and the NVIDIA runtime before installing</summary>

Run these commands on Thor as the user who will run the installer.

```bash
docker compose version
docker info --format '{{range $name, $_ := .Runtimes}}{{println $name}}{{end}}'
```

The first command should print the Compose version. The second should list
`nvidia` among the available runtimes. If it’s missing, configure NVIDIA
Container Toolkit for Docker before proceeding.

The [installer](install.sh) also uses `curl`, `openssl`, `sha256sum`, `flock`,
`awk`, `sed` and either `jq` or Python 3.

</details>

### Start the service

**Network access.** The installer defaults to `0.0.0.0:8000`. Restrict access
to a trusted LAN because health and metrics endpoints are public.
For local use only, enter `127.0.0.1` at the host bind prompt.

```bash
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash
```

The installer offers to create `efestoai-agx-thor-qwen4` in the current directory.
Existing installations in `efestoai-thor-qwen4` are reused when detected;
use `--dir` to select an installation explicitly (required if both directories contain an installation).
If the port is busy, it asks you to choose another one.

**Open the installation directory** before running the remaining commands.
If you chose a different port, replace `8000` throughout the examples.

```bash
docker compose ps
curl -fsS http://127.0.0.1:8000/health
```

Check that the container is `healthy` and `/health` returns `OK`.
If startup fails, run `docker compose logs --tail 50`.

<details>
<summary>Default settings and model precision</summary>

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

</details>

## API and Claude Code

The installer displays a newly generated key once. To view it again, run
`cat secrets/api-key`. Keep it private. To test the APIs on Thor, load the
key in your current shell without printing it.

```bash
export PICO_API_KEY="$(cat secrets/api-key)"
```

The examples use the default model alias `qwen4`. From another computer on your LAN, replace `127.0.0.1` with Thor’s address.

### OpenAI-compatible Chat Completions

```bash
curl -fsS http://127.0.0.1:8000/v1/chat/completions \
  -H "Authorization: Bearer $PICO_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4","messages":[{"role":"user","content":"Say hello."}],"max_tokens":128}'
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

Send up to 32 images per request. For video, extract frames first. The engine does not accept video or audio files directly.

## Web console

Open [the console on Thor](http://127.0.0.1:8000/) or `http://<Thor-IP>:8000/` on the LAN to monitor throughput, memory, cache hits and context usage per session.

<p align="center">
  <img src="docs/assets/efestoai-web-console.webp" alt="Pico Thor web console showing the Qwen4 service on Thor, eight configured slots with one active, decode throughput and cache statistics" width="560" />
</p>

*Example console with 8 slots, one active. The installer defaults to 4 slots.*

## Updates and configuration

From the installation directory, run the command you need.

```bash
# Update to the latest stable release
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash -s -- --dir "$PWD" --update
```

```bash
# Change the port, session count or drafter
curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash -s -- --dir "$PWD" --configure
```

Updates keep the API key and reuse unchanged model files. Stop and restart the service with `docker compose down` and `docker compose up -d`.

## Build from source

For an existing Git checkout, update the remote without recloning:

```bash
git remote set-url origin https://github.com/xcesco/efestoai-agx-thor-qwen4.git
```

To work on the engine, install Git and Make as well. The `main` branch may include changes made since the stable release.

```bash
git clone --recurse-submodules https://github.com/xcesco/efestoai-agx-thor-qwen4.git
cd efestoai-agx-thor-qwen4
cp .env.example .env
chmod 600 .env
make doctor
make build
make models
make models-check
```

Generate a key with `openssl rand -hex 32` and set `PICO_API_KEY` in `.env`.
The source build listens on localhost by default. For LAN access, also set
`EFESTOAI_BIND=0.0.0.0`.

> **Warning** — `make up` stops the legacy vLLM container `qwen4` if it is running.
> Check that the port is free and enough memory is available.

```bash
make up
make logs
```

Use `make down` to stop the service and `make help` to list the tests.

<details>
<summary>Build options and Compose files</summary>

The default build statically links cuBLAS and cuBLASLt and keeps only SM110 and SM110a code. For dynamic linking, set `LINK_MODE=dynamic`, `PRUNE_CUBLAS=none` and `PRUNE_LT=none`. Changing these arguments can trigger a full engine rebuild.

[Configuration](.env.example) · [Source Compose](docker-compose.yml) · [Installer Compose](deploy/docker-compose.yml)

</details>

## Models

- [RadixArk/Qwen4-35B-A3B-NVFP4](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4) — base model.
- [dari-ai/Qwen4-35B-A3B-DFlash2-Agent](https://huggingface.co/dari-ai/Qwen4-35B-A3B-DFlash2-Agent) — default drafter (FP8).
- [Rank-2 abliteration asset](https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors) — disable with `PICO_QWEN4_SUBSPACE=off`.

Model files are downloaded separately from the Docker image. Pinned revisions,
checksums and alternate experimental drafters are in [install-manifest.json](install-manifest.json).

## Documentation

- [Release 1.2.2 notes](reports/releases/release-notes-1.2.2.md) · [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
- [Installer](install.sh) · [Docker image](https://hub.docker.com/r/xcesco/efestoai-agx-thor-qwen4/tags)

<details>
<summary>Technical archive and GitHub workflow</summary>

- [GitHub agentic workflow (Italian)](docs/github-workflow.md) · [Italian documentation and technical archive](README.it.md)

</details>

## License and acknowledgments

The [Pico Thor submodule](upstream/pico-thor-qwen4) includes its license and third-party notices.
Checkpoints are subject to their own Hugging Face licenses.
Jetson-specific patches, when needed, are kept in [patches/jetson-thor](patches/jetson-thor).
