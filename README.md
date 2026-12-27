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

## Performance on Jetson AGX Thor

On the same Thor T5000, EfestoAI delivered **+34.1% synthetic throughput,
+64.3% on SPEED-Bench writing and +70.0% on summarization** at concurrency 1
compared with the NVIDIA vLLM recipe run locally.

![C1 end-to-end output throughput: synthetic 112.4 vs 83.8 tok/s; writing 128.5 vs 78.2; summarization 145.9 vs 85.8.](docs/assets/benchmark-c1.en.png)

At C8, EfestoAI reached **354.7 tok/s aggregate** on summarization versus
218.2 tok/s (+62.5%), but the NVIDIA configuration admitted at most four
sequences and queued the others; this is not matched concurrency at the
server. At C4, NVIDIA led synthetic throughput (207.4 vs 194.0 tok/s, −6.5%
for EfestoAI), while EfestoAI led writing and summarization.
At the 255K prompt target, cold TTFT was 28.4 vs 46.7 s (one cold sample),
but NVIDIA had lower warm-context TTFT and better overlapped prefill under
four-session long-context stress. Pico's per-token decode was slower at C8.

*Method:* 2026-12-27, JetPack R39.2.1, 120 W, same device, frozen workload,
three replicates (warm-dominant medians). The synthetic input target was 2048 tokens
(~2262 measured); 128 output tokens. SPEED-Bench output cap 256 tokens
(truncates writing reasoning). Output tok/s includes TTFT and is not pure
decode speed. This compares two deployments with different checkpoints,
speculative decoding and settings, not isolated engines. No Qwen4 results
were published in the NVIDIA catalog at the time of the campaign.

[Full benchmark report, C1/C4/C8 and long context](reports/jetson-ai-lab-benchmark/REPORT.en.md) ·
[Reproduce the benchmark](docs/benchmarks-jetson-ai-lab.md) ·
[CSV/JSON results](reports/jetson-ai-lab-benchmark/data/) ·
[Benchmark release 1.2.1 (8 slots, C1/C4/C8) vs the official recipe](reports/efestoai-1.2.1-vs-official-recipe/REPORT.en.md)

*Note (release 1.2.0):* the figures above come from the 2026-12-27 Jetson AI
Lab campaign, measured on the **1.1.0** engine. Re-running the same protocol
on 1.2.0's promoted 20-SM configuration reached **117.7 / 117.8 tok/s** on the
clean concurrency-1 units (+4.8% over the 112.4 tok/s anchor) — see the 1.2.0
section below for the window method and the documented exceptions.

### 1.2.0 — native 20-SM configuration (Epic #30)

The upstream engine defaults are calibrated for the 14-SM DRIVE Thor, while the
Thor T5000 exposes 20 SM. The 1.2.0 campaign re-measured the kernels on a
dedicated 20-SM bench, then ran a same-day A/B window with a candidate container
beside the production service (untouched during the window, shut down after it).
Verdict on the clean concurrency-1 units: **parity or better** — 255K-context
TPOT **−11.0% to −12.3%**, C1 output throughput **+10.9%** (TPOT −6.5%), TTFT
flat (−0.05% to −1.8%, inside the ±2% noise band) and the remaining C1 units
within ±2.0%. Documented exceptions: 131K TPOT +5.9% (QSA split caveat,
follow-up QSA S=28) and C4/C8, which measure the slot queue (2 vs 8 slots)
rather than the configuration. The promoted values are the release defaults
(`PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_GDN_OPT_MASK`,
`PICO_MOE_PCTAS_DN`, `PICO_MOE_WARPS_DN`, `PICO_MOE_M9_TC_CTAS`); the engine
reads them without a hardware guard, so a Thor with a different SM count must
re-measure instead of inheriting them.

[T06 report (English synthesis)](experiments/20sm/docs/report-t06.en.md) ·
[T06 report (Italian, complete)](experiments/20sm/docs/report-t06.md) ·
[20-SM kernel bench](experiments/20sm/README.md)

### 1.2.1 — C04 pruned NVIDIA libraries as the default build

1.2.1 ships the **same campaign engine** as 1.2.0 (same patches, same
promoted knobs) with the **C04 layout** of experiment #14 as the build
default: cuBLAS and cuBLASLt statically linked and `nvprune`d to
sm_110/sm_110a, then stripped. The runtime image no longer carries the two
large cuBLAS shared libraries — only `libcudart.so.13` remains in
`/usr/local/cuda/lib64`. Footprint: **366 MiB compressed / 0.58 GiB
extracted** (−30.9% / −24.0% vs the 1.2.0 dynamic-link layout, and within
0.01% of the 1.1.0 C04 layout). Prune neutrality was proven in experiment
#14 (±4%) and re-confirmed on the campaign engine by a paired A/B window
(1.2.1 candidate beside the live 1.2.0, concurrency-1 protocol, three
replicates, both engines warmed first): all six long-context units within
±2.4% — numbers in the [release notes](reports/pico-v0.14.0/release-notes-1.2.1.md).
The 1.2.0 dynamic-link layout stays available as a compose build-arg
override (`LINK_MODE=dynamic PRUNE_CUBLAS=none PRUNE_LT=none`).

## Features

- Native image input, up to 262,144 tokens per session, configurable 1/2/4/8 sessions.
- OpenAI-compatible Chat Completions and native Anthropic Messages, streaming and tool calling.
- NVFP4 model, FP8 dense weights and KV cache, DFlash2 agentic speculative decoding; optional rank-2 abliteration (enabled by default).
- Web monitoring console and authenticated API.
- Compact Docker runtime: **366 MiB compressed / 0.58 GiB extracted** for 1.2.1
  (static + C04-pruned cuBLAS/cuBLASLt — the default build since 1.2.1),
  excluding model weights. 1.2.0 shipped the larger dynamic-link unpruned
  layout (530 MiB / 0.77 GiB — the exact layout the 20-SM campaign measured);
  it stays available as a compose build-arg override (`LINK_MODE=dynamic`,
  `PRUNE_CUBLAS=none`, `PRUNE_LT=none`), and the pruned layout can be
  re-selected explicitly (`LINK_MODE=static`, `PRUNE_CUBLAS=sm110`,
  `PRUNE_LT=sm110`).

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

*Live example captured at 8 configured slots (1 active) — the 1.2.0 cut-over
runs the service at 4 slots (see the release notes). Not the installer default
and not a controlled benchmark measurement.*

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

- [Benchmark protocol](benchmarks/protocol/README.en.md) · [Workloads](benchmarks/workloads/README.en.md) · [Historical benchmark evidence](docs/benchmark-history.en.md)
- [Release 1.2.1 notes](reports/pico-v0.14.0/release-notes-1.2.1.md) · [Release 1.2.0 notes](reports/pico-v0.14.0/release-notes-1.2.0.md) · [Release 1.1.0 notes](reports/pico-v0.14.0/release-notes-1.1.0.md) · [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
- [GitHub agentic workflow (Italian)](docs/github-workflow.md) · [Italian documentation and technical archive](README.it.md)

## License and acknowledgments

Based on [Pico Thor](https://github.com/tu95/pico-thor); its license and
third-party notices are preserved in the [upstream submodule](upstream/pico-thor-qwen4).
Checkpoints are subject to their own Hugging Face licenses.
Jetson-specific patches, when needed, are kept in [patches/jetson-thor](patches/jetson-thor).
