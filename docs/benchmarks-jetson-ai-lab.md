# Reproducing the Jetson AI Lab benchmark on Jetson AGX Thor

**English** · [Italiano](benchmarks-jetson-ai-lab.it.md)

Reproduction guide for the [English benchmark report](../reports/jetson-ai-lab-benchmark/REPORT.en.md).
The original execution log is [T02 (Italian)](../reports/jetson-ai-lab/T02.md)
and the frozen protocol is described in the [English protocol](../benchmarks/protocol/README.en.md).

Everything below was run on an NVIDIA Jetson AGX Thor T5000 (tegra264),
JetPack R39.2.1, 128 GB unified memory, `nvpmodel` mode 120 W. The campaign
`20261227-t02-campaign` ran on 2026-12-27, 00:26 → 03:51 UTC.

## 1. What is compared

| Side | Build | Identity |
|---|---|---|
| EfestoAI | Pico Thor v0.14.0, release 1.1.0 | image `efestoai-thor-qwen4:1.1.0`, digest `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8`; `PICO_MAX_SLOTS=8` (plus a 4-slot evaluation), `PICO_PLE_CACHE_MB=512`, DFlash2 spec decode, rank-2 abliteration subspace on |
| NVIDIA | official vLLM Qwen4-35B-A3B recipe | image `xcesco/vllm-qwen4-thor:2026.12`, checkpoint `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev `ec22828e5c35e505b43c195133deb49a97e1c851`; `max-num-seqs 4`, `gpu-memory-utilization 0.70`, `kv-cache fp8_e4m3`, `max-num-batched-tokens 16384`, MTP `num-speculative-tokens 3`, prefix caching on |

The issue #28 text says `max-num-seqs 16` / `gpu-memory-utilization 0.75`;
the Jetson AI Lab model page and the host deployment say **4 / 0.70**. The
host (= page) recipe was used, which makes the C4 pairing
(`pico-4slot` vs `vllm-recipe-r3` C4) recipe-exact on the admitted sequence
count. The discrepancy is recorded in T02 §3.

There is **no published Qwen4-35B-A3B entry** in the NVIDIA Jetson AI Lab
catalog (`NVIDIA-AI-IOT/jetson-ai-lab`, `src/data/benchmarks.json`, rev
`1291c46b741215d5e876cdc251d98f687218cb13`, 2026-12-24; 22 model keys, none
of them `qwen4-35b-a3b`; re-verified 2026-12-27). The baseline is therefore
the local official-recipe measurement under the same frozen protocol. The
sibling A3B checkpoints (`qwen3-5-35b-a3b`, `qwen3-6-35b-a3b`) are context
only, never a substitute.

## 2. Host and service setup

Two compose projects share the board; only one runs at a time (exclusive GPU
lock):

- Production `efestoai-qwen4` (compose in the main checkout): EfestoAI Pico,
  port `0.0.0.0:8000`, models bind-mounted `:ro`. Paused with `docker stop`
  (never `rm`) during the vLLM phase; a smoke test (`smoke/pico-pre.txt`:
  GET `/v1/models`, non-streaming OpenAI chat, Anthropic messages) runs
  before the stop.
- Lab `qwen4`: the official vLLM recipe, served-model-name `qwen4`,
  `max-model-len 262144`, `mem_limit 85g`, `cpus 10.0`. Ready ~3 min after
  start. `/reset_prefix_cache` returns **404** on this build, so the cold
  regime is obtained with `docker restart qwen4`.

Nothing else was touched (portainer, neon-*, xmoney-*, buildkit). No power
or driver change: `jetson_clocks` needs root and there is no sudo on this
host, so the profile is recorded as `nvpmodel` 120 W plus observed tegrastats
frequencies.

## 3. Frozen runner commands

`D = benchmarks/results/20261227-t02-campaign`. Client
`benchmarks/runner/jetson_bench.py` (stdlib only, Python 3.12.3), launcher
`scripts/run-jetson-bench.sh`. One client for both runtimes.

```bash
# Official vLLM recipe, canonical run r3 (container qwen4 up, host :8000):
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime vllm \
  --suites throughput,speedbench,longctx \
  --concurrency 1,4,8 --longctx-concurrency 1 --replicates 3 \
  --output-dir "$D/vllm-recipe-r3" > "$D/vllm-recipe-r3-nohup.log" 2>&1 &

# EfestoAI Pico, 8 slots (production, after restore #1):
nohup python3 -I benchmarks/runner/jetson_bench.py \
  --base-url http://127.0.0.1:8000 --model qwen4 --runtime pico \
  --suites throughput,speedbench,longctx \
  --concurrency 1,8 --replicates 3 \
  --output-dir "$D/pico-8slot" > "$D/pico-8slot-nohup.log" 2>&1 &

# EfestoAI Pico, 4 slots (installer default profile; recreates the container
# with PICO_MAX_SLOTS=4 via phase-4slot-and-restore.sh):
./scripts/run-jetson-bench.sh "$D/pico-4slot" \
  --suites throughput,speedbench,longctx --concurrency 4 --replicates 3

# C4 multi-session stress (adapter protocol, three variants:
# vllm warm, vllm cold post-restart, pico-4slot):
PICO_API_KEY="$KEY" python3 -I "$D/adapters/longctx_c4_stress.py" \
  http://127.0.0.1:8000 <label> --sizes 32768,131072 --sessions 4 \
  --out "$D/stress/<file>.json"

# Needle correctness probe:
python3 -I "$D/correctness/needle_probe.py" http://127.0.0.1:8000 <label> \
  > "$D/correctness/needle-<label>.txt"

# Cross-check with the vLLM CLI (inside the qwen4 container):
docker exec qwen4 vllm bench serve --backend openai \
  --base-url http://127.0.0.1:8000 --model qwen4 \
  --tokenizer local-inference-lab/Qwen4-35B-A3B-NVFP4 \
  --endpoint /v1/completions --header "Authorization: Bearer $K" \
  --dataset-name random --random-input-len 2048 --random-output-len 128 \
  --num-prompts 50 --max-concurrency 1 --seed 42 \
  --percentile-metrics ttft,tpot,itl,e2el

# Campaign aggregate (outcomes matrix + campaign summary):
python3 "$D/aggregate_campaign.py" "$D"
```

Resume is keyed on `protocol_hash`, which includes `runtime_label` and the
concurrency list, so checkpoints are never shared across runtimes; `--force`
reruns a unit in full. Warmup (10 requests for throughput, 2 for speedbench)
is recorded with `phase="warmup"` and excluded from the medians but kept in
the raw JSONL.

## 4. Datasets and sampling

| Suite | Workload | Requests | Concurrency | Replicates |
|---|---|---|---|---|
| `throughput` | `--dataset-name random`, 2048-in target / 128-out, `ignore_eos` | 50 | 1, 4, 8 | 3 |
| `speedbench/writing` | 80 frozen samples, cap 256, natural EOS | 80 | 1, 4, 8 | 3 |
| `speedbench/summarization` | 80 frozen samples, cap 256, natural EOS | 80 | 1, 4, 8 | 3 |
| `longctx` | 32768 / 131072 / 255000 prompt tokens, cap 64 | 2 probes × 3 replicates | 1 | 3 |

Temperature 0, seed 42, timeout 300 s. Workload checksums are identical in
all five manifests (throughput `9ddbf764…`, writing `48996d9f…`,
summarization `e1d3aa74…`). The random prompt tokenizes to **~2262 tokens,
not 2048**: `input_tokens_target` is only a target and `usage.prompt_tokens`
is authoritative.

Metric definitions are binding (protocol README): `output_tok_s` = `usage`
tokens over the request window (first request start → last end, TTFT
included); **TPOT** = (e2e − TTFT)/(completion_tokens − 1) is the only
pure-decode estimate; **ITL** is inter-chunk and degenerates to 0 on Pico
(multi-token SSE chunks arrive in bursts), so ITL is never compared across
runtimes. Token counts always come from the `usage` fields, never from SSE
event counts. Medians across replicates use `statistics.median`.

## 5. Regenerating tables, charts and summaries

From the repository root:

```bash
python3 -I scripts/jetson-bench-report-data.py       # writes reports/jetson-ai-lab-benchmark/data/
python3 -I scripts/jetson-bench-report-figures.py    # writes reports/jetson-ai-lab-benchmark/figures/
```

Both scripts are deterministic: on the same campaign they write byte-identical
files, so a regeneration that leaves `git status` clean means nothing drifted.
(The reconciliation provenance timestamp is read from the campaign's
`finished_utc`, not from the wall clock.)

- `scripts/jetson-bench-report-data.py` reconciles the raw campaign against
  the aggregate matrix (checks R1–R8), recomputes every delta, dispersion,
  ratio and resource peak from the raw JSONL / manifests / tegrastats logs,
  and writes 12 CSV/JSON files. It exits 1 if any check fails; the recorded
  run is **8 PASS / 0 FAIL**
  ([data/reconciliation.json](../reports/jetson-ai-lab-benchmark/data/reconciliation.json)).
- `scripts/jetson-bench-report-figures.py` renders the four PNGs from those
  CSVs only (no number is retyped). matplotlib 3.6.3 with numpy 1.26.4 on
  Python 3.12.3; if matplotlib is unavailable the documented fallback is the
  CSV table view, which is always shipped.

Charts and their conditions:

| File | What it shows |
|---|---|
| `figures/fig-throughput-speedbench.png` | aggregate output tok/s for throughput / writing / summarization at C1, C4, C8, with delta % per row |
| `figures/fig-latency.png` | TTFT p50 (log scale), TPOT p50 and E2E p50, one y-axis per panel |
| `figures/fig-longcontext.png` | TTFT and TPOT by context size and cold/warm regime |
| `figures/fig-stress-c4.png` | per-session TTFT for the 4-session C4 stress (overlapped vs serialised prefill) |

The exported CSVs are the table view of every chart:
[table-throughput.csv](../reports/jetson-ai-lab-benchmark/data/table-throughput.csv),
[table-speedbench-writing.csv](../reports/jetson-ai-lab-benchmark/data/table-speedbench-writing.csv),
[table-speedbench-summarization.csv](../reports/jetson-ai-lab-benchmark/data/table-speedbench-summarization.csv),
[table-c4-default.csv](../reports/jetson-ai-lab-benchmark/data/table-c4-default.csv),
[table-longcontext.csv](../reports/jetson-ai-lab-benchmark/data/table-longcontext.csv),
[table-stress-c4.csv](../reports/jetson-ai-lab-benchmark/data/table-stress-c4.csv),
[table-resources.csv](../reports/jetson-ai-lab-benchmark/data/table-resources.csv),
[table-negative-runs.csv](../reports/jetson-ai-lab-benchmark/data/table-negative-runs.csv),
plus `summary-computed.json`, `published-values.json`,
`cache-and-spec-decode.json` and `reconciliation.json`.

## 6. Manifests and revisions

Each run directory carries a `manifest.json` (schema, protocol, workload
checksums, `protocol_hash`, `git_commit`, hostname, kernel, Python, client)
and a `summary.json` (`medians_by_unit`, notes). The campaign raw lives in
`benchmarks/results/20261227-t02-campaign/` (~27 MB, committed), including
the two negative outcomes `vllm-recipe` (invalid: client tuple bug, 978 HTTP
400s, throughput inflated ~2x) and `vllm-recipe-r2` (partial: 18 longctx
errors), kept for provenance.

Revisions that matter:

| Source | Rev / digest |
|---|---|
| EfestoAI image | `sha256:e2592c0813f6582b0d103b850735603d712b9fa006b984bf9ab35b1bf46050e8` (release 1.1.0) |
| NVIDIA vLLM image | `xcesco/vllm-qwen4-thor:2026.12`, ImageID `sha256:0020f3d8a7169302312410a589dc5f02a2ec9df2f1d6acb8761096049a977d29`, build commit `f247de72ba79b767ef778ec3b8ae042f77f56c13` |
| Checkpoint | `local-inference-lab/Qwen4-35B-A3B-NVFP4` rev `ec22828e5c35e505b43c195133deb49a97e1c851` |
| Jetson AI Lab catalog | rev `1291c46b741215d5e876cdc251d98f687218cb13` (2026-12-24), blob `e3f4a9d4a6acbb6dd67231df96c05d318bccc233` |

## 7. Safe procedure and restore evidence

1. Smoke test production, then `docker stop efestoai-qwen4` (production
   paused; exclusive GPU lock).
2. `docker start qwen4`, run the vLLM suite, the `vllm bench serve`
   cross-check and the C4 stress (warm, then cold via `docker restart`).
3. `docker stop qwen4`; `docker start efestoai-qwen4`; run the Pico suites
   (8 slots), then recreate with `PICO_MAX_SLOTS=4` for the 4-slot
   evaluation, then restore to 8 slots.
4. Restore verified **twice** (post1 02:57:17Z, post2 03:39:12Z): health,
   OpenAI smoke, Anthropic smoke (end_turn + text), identity checks (digest
   `e2592c0813f6…`, mounts `:ro`, port `0.0.0.0:8000`, RestartCount 0,
   `PICO_MAX_SLOTS=8`).

## 8. Limitations

1. Medians are **warm-dominant**: the frozen prompts repeat across
   replicates, so only probe-1 replicate 0 of the long-context suite is
   genuinely cold (a single sample). Cold and warm are never presented as
   medians side by side without this caveat.
2. vLLM exposes **no per-request `cached_tokens`**: KV reuse is reported from
   cumulative server metrics (94.4% baseline, including pre-campaign
   history), not as a per-request hit rate.
3. Pico **ITL degenerates to 0** (multi-token chunks): use TPOT for decode.
4. The 256-token cap **truncates the reasoning** on SPEED-Bench writing
   (~254 reasoning tokens per request on both runtimes): the writing
   comparison measures truncated reasoning, not a full answer.
5. C4 and C8 are **configuration-different**: NVIDIA `max-num-seqs 4`
   admits at most four sequences (C8 queues), while EfestoAI allocates 4 or
   8 per-session slots. The delta is reported with a note, not claimed as
   like-for-like. C1 has matched concurrency, not identical runtime configurations.
6. Aggregate throughput is **not single-user speed**, and E2E tok/s is not
   pure decode; TPOT is.
7. The two profiles differ in checkpoint, quantization, spec-decode design
   (MTP vs DFlash2), abliteration, slot count, sampling, cache and system:
   the differences are not attributed to the engine alone.
8. No published NVIDIA value exists for this checkpoint (section 1), so no
   external cross-check of the absolute numbers is possible.
9. The long-context suite is C1-only in the frozen protocol; the C4 stress
   uses a different adapter protocol and is labelled configuration-different.
10. The agent session itself routes through `:8000` (~1 request per turn,
    idle drift 0); it was not removed from the medians.