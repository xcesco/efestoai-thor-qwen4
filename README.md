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

## Performance on Jetson AGX Thor

### 1.1.0 — comparison with NVIDIA vLLM

On 27 December 2026 we compared EfestoAI **1.1.0** (8 slots at C1/C8, 4 at C4) with the NVIDIA
vLLM recipe on the same Thor T5000. With one request at a time (C1), output
throughput increased by **34.1%** on the synthetic test, **64.3%** on
SPEED-Bench writing and **70.0%** on summarization. Percentages use the CSV
medians before rounding for display in the chart.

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
[CSV/JSON results](reports/jetson-ai-lab-benchmark/data/)

### 1.2.0 — native 20-SM configuration (Epic #30)

T06 compared the configuration tuned for the T5000’s 20 SMs with the
reference settings calibrated for the 14-SM DRIVE Thor. Median synthetic
C1 throughput rose from **106.2 to 117.7 tok/s (+10.9%)** against the warmed
baseline in that test. The two uncontended replicates reached 117.7 and
117.8 tok/s. The first replicate ran alongside an active agent and reached
58.4 tok/s. The 112.4 tok/s in the chart comes from the earlier campaign.

Time per output token (TPOT) fell by 6.5% on synthetic C1 and by 11.0–12.3%
at 255K, but rose by 5.9% at 131,072 tokens. At C4 and C8, queueing due to
different slot counts (2 vs 8) prevents isolating the effect of tuning.

The release uses `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_GDN_OPT_MASK`,
`PICO_MOE_PCTAS_DN`, `PICO_MOE_WARPS_DN` and `PICO_MOE_M9_TC_CTAS`. The engine
does not check the SM count. Repeat the measurements on Thor devices with
a different number of SMs.

[T06 report (English synthesis)](experiments/20sm/docs/report-t06.en.md) ·
[T06 report (Italian, complete)](experiments/20sm/docs/report-t06.md) ·
[20-SM kernel bench](experiments/20sm/README.md)

### 1.2.1 — C04 pruning of NVIDIA libraries

1.2.1 keeps the 1.2.0 engine and settings. The C04 profile from experiment
#14 runs `nvprune` on cuBLAS and cuBLASLt for sm_110 and sm_110a, links them
statically and strips the binary. Only `libcudart.so.13` remains in
`/usr/local/cuda/lib64`. The image is **366 MiB compressed and 0.58 GiB
extracted** (−30.9% and −24.0% vs 1.2.0).

In the warmed C1 comparison with 1.2.0, throughput changes across the six
long-context tests ranged from **−2.4% to +1.9%**. At 255K, TPOT rose by
11.0%. Median synthetic throughput fell from **85.1 to 52.8 tok/s (−38.0%)**.
The three 1.2.1 replicates ranged from 52.7 to 100.9 tok/s. With this much
variation the test cannot isolate the effect of pruning. The
[release notes](reports/pico-v0.14.0/release-notes-1.2.1.md) list individual
replicates and discuss the role of DFlash2.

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

*Live session with 8 configured slots and 1 active. The 127.4 tok/s reading
shows decode speed at that instant. The C1 chart measures end-to-end
throughput including TTFT. The installer defaults to 4 slots.*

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
