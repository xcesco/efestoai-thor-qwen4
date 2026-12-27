# Jetson AI Lab benchmark protocol (T01, Epic #26)

**English** · [Italiano](README.md)

A single client, `benchmarks/runner/jetson_bench.py`, for both runtimes:
**EfestoAI Pico** (OpenAI-compatible API on port 8000, Bearer key) and
**official vLLM** (OpenAI server). Identical request scheduling, metric
definitions and post-processing.

## Why a Python adapter instead of `vllm bench serve`

The NVIDIA tutorial and `jetson-llm-benchmark` skill use `vllm bench serve`
inside a separate pinned container (`vllm/vllm-openai:latest` on Thor).
On Odino the client is not installed natively; the container must be started
separately. Issue #27 explicitly allows a minimal Python adapter when the CLI
cannot be verified in situ. The adapter reproduces the tutorial's definitions:
`--num-prompts 50`, input 2048 / output 128, max-concurrency 1 and 8,
continuous arrivals (closed loop), separate warmup excluded from the results,
throughput = total generated tokens / total elapsed benchmark time.
T02 can rerun the reference `vllm bench serve` in the container as a cross-check
(see the [T01 handoff, Italian](../../reports/jetson-ai-lab/T01.md)).

## Suites

| Suite | Endpoint | Input | Output | Requests | Concurrency | EOS |
|---|---|---|---|---|---|---|
| `throughput` | `/v1/completions` | seeded word soup ~2048 tokens (target) | 128 (`ignore_eos`) | 50/replicate | C1, C8 (+C4 extension) | fixed |
| `speedbench/writing` | `/v1/chat/completions` | frozen subset (80) | ≤256 | 80/replicate | C1, C8 | natural |
| `speedbench/summarization` | `/v1/chat/completions` | frozen subset (80) | ≤256 | 80/replicate | C1, C8 | natural |
| `longctx` 32K/128K/255K | `/v1/chat/completions` | workload `longctx_*.json` | ≤64 | 2 probes/replicate (explicit cold+warm) | C1 | natural |

At least 3 replicates (`--replicates 3` default). Warmup: throughput 10
requests (NVIDIA skill convention), SPEED-Bench 2; both recorded with
`phase="warmup"` and excluded from statistics. Seed 42, temperature 0,
configurable timeout 600 s/request. See the [execution report](../../reports/jetson-ai-lab-benchmark/REPORT.en.md)
for actual token counts, timeout and cache caveats.

## Metric definitions (binding)

- **Output tok/s** (suite) = total generated tokens (`usage` fields) /
  elapsed time (first request start to last completion). Includes TTFT, as
  in NVIDIA's tutorial; this is a practical serving metric.
- **TTFT** = request submission to first non-empty delta.
- **ITL** = inter-chunk latency (a chunk may contain multiple tokens; this
  differs from the per-token ITL of `vllm bench serve`).
- **TPOT** = (e2e − TTFT) / (completion_tokens − 1) per request; the permitted
  estimate of pure decoding (the historical `decode_tps` from
  `bench_runner.py` is NOT reused as pure decoding).
- **E2E**, successes/errors, actual tokens (`usage`), `finish_reasons`,
  `cached_tokens`, `reasoning_tokens`.
- **Percentiles (frozen T01 convention)**: TTFT mean/p50/p95/p99;
  TPOT, ITL and E2E mean/p50/p99. p95 only for TTFT (small per-request
  sample; the T01 convention is not changed in T02).
- Token counts always come from `usage`, never the count of SSE events;
  `stream_options.include_usage=true`.

## EOS policy (verified live on Pico v0.14 on 2026-12-27)

- Pico `/v1/completions` **never emits EOS**: output is always exactly
  `max_tokens` (`finish_reason="length"` even on trivial prompts).
  Throughput therefore always generates 128 tokens; `ignore_eos=true`
  is still sent (vLLM honors it).
- Pico `/v1/chat/completions` **honors EOS** (`finish_reason="stop"` on
  short outputs) and ignores `ignore_eos`; SPEED-Bench/longctx use natural
  termination with caps 256/64. Actual `finish_reason` and token counts are
  recorded per request rather than claiming 128/256 if the counts differ.

## Raw results (JSONL schema)

`raw-results.jsonl`, one record per line, `schema: 1`:

- `kind="request"`: `suite, subset, concurrency, replicate, phase
  (warmup|measure|probe-1|probe-2), index, status (ok|error), error,
  http_status, ttft_s, itls_s[], n_deltas, finish_reason, usage{...},
  e2e_s`.
- `kind="unit_summary"`: one per unit (suite × subset × concurrency ×
  replicate), plus `window_s, n_ok, n_error, output_tok_s, req_tok_s,
  total_completion_tokens, cached/reasoning totals, finish_reasons,
  usage_missing`; for longctx also `workload_id` and `observed_cache`
  (cold/warm observed via `cached_tokens`, never assumed). Unit
  percentiles: `ttft_s` mean/p50/p95/p99; `tpot_s`/`itl_s`/`e2e_s`
  mean/p50/p99 (p95 for TTFT only).

Summaries: `summary.json` (unit medians across replicates), `summary.csv`
(one row per unit), `manifest.json` (protocol + workload checksums + git +
environment, API key masked). `checkpoints.json` enables resume: rerunning
the same command skips completed units (`--force` to rerun all,
`--no-resume` to ignore).

## Reproducible launch

```bash
# Full protocol on the live Pico service (C1+C8, 3 replicates)
./scripts/run-jetson-bench.sh benchmarks/results/<run-id>

# C4 extension
./scripts/run-jetson-bench.sh benchmarks/results/<run-id>-c4 \
    --suites throughput --concurrency 4 --replicates 3

# Official vLLM (OpenAI server on another port)
PICO_PORT=<port> JB_RUNTIME=vllm JB_MODEL=<served-id> \
    ./scripts/run-jetson-bench.sh benchmarks/results/<run-id>-vllm

# Automated tests (mock SSE, no GPU)
python3 -m pytest tests/jetson-bench -v
```

No secrets in the repository: key via `PICO_API_KEY`/`BENCH_API_KEY` env,
`--key-file`, or fallback `<repo>/.env` (never committed, never logged).

## Frozen NVIDIA sources (2026-12-27)

See [T01 source references (Italian)](../../reports/jetson-ai-lab/T01.md):
genai-benchmarking tutorial, Qwen4-35B-A3B model page,
`NVIDIA-AI-IOT/jetson-ai-lab` (rev `1291c46b...`), `NVIDIA/skills`
`jetson-llm-benchmark` (rev `6082b69f...`), `nvidia/SPEED-Bench`
(rev `9a5e0b3e...`) and `abisee/cnn_dailymail` (rev `96df5e68...`).
Frozen file checksums are in [manifest.json](manifest.json)
(regenerate with `./scripts/bench-protocol-manifest.sh`).
