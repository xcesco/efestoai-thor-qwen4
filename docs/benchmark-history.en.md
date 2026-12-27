# Historical benchmark evidence

**English** · [Italiano: documentazione storica](../README.it.md#modelli-e-validazione)

These measurements predate the current
[Jetson AI Lab campaign](../reports/jetson-ai-lab-benchmark/REPORT.en.md).
They use different workloads and metrics, and are not directly comparable to
the new tables. The original reports and raw data are retained as provenance.

## 7UB-RIF reference configuration (2026-12-21)

The U-fp8 reference configuration was retested on CUDA 13.5.1 (MoE prefill mode 9)
on Jetson AGX Thor T5000; image `pico-qwen4-jetson-thor:runtime`,
`d88477b065d1`, checkpoint `RadixArk/Qwen4-35B-A3B-NVFP4` (rev `b5e5f10`).
The historical campaign used 8 slots, a 65,536-token context configuration,
FP8 dense/KV, LoRA abliteration, DFlash2-Agent, vision, 3 replicates and the
7UB-RIF harness. The 262,144-token deployment setting was not the
configuration used for that concurrency matrix.

| Concurrent sessions | 7UB-RIF (historical aggregate tok/s) |
|---|---:|
| 1 | 104.13 |
| 2 | 159.00 |
| 3 | 200.58 |
| 4 | 217.25 |
| 5 | 260.43 |
| 6 | 279.05 |
| 7 | 299.46 |
| 8 | 324.46 |

The last row rounds to 324.5 tokens/s. This value is not a single-session
speed, and the historical harness label “decode” should not be read as a
pure per-token decoding rate. The reference campaign records 18 measured
workloads, one skip and zero failures.
[Original configuration and benchmark evidence (Italian)](config-riferimento-7ub-20261221.md) ·
[raw reference campaign](../benchmarks/results/7ub-ref-20261221/).

## Release 1.0.1 image validation

The CUDA/cuBLAS pruning experiment (#14) evaluated static linking,
SM110/SM110a pruning and stripping while retaining the same checkpoint,
drafter, LoRA, data types, eight slots, 262,144-token context and vision.
The original report documents functional, quality and performance gates,
candidate comparisons, and negative outcomes. Its purpose was image-size
reduction, not a head-to-head comparison with NVIDIA vLLM.

[Original pruning report (Italian)](../reports/cuda-library-pruning/REPORT.md) ·
[raw pruning results](../benchmarks/results/cuda-pruning-20261223/).

## Release 1.1.0 A/B validation

On 2026-12-26, the frozen 1.0.1/Pico v0.12.0 baseline was compared with
the 1.1.0/Pico v0.14.0 release candidate using the same checkpoints,
DFlash2-Agent drafter, 262,144-token context, seed 7, temperature 0 and
3 replicates (1 warmup). Eight-slot parity was the primary comparison.
The release notes report **+26.3% aggregate historical throughput**
(52.3 → 66.1 tok/s), 14/18 faster workloads, 16/18 within the predefined
5% threshold and 0 critical functional regressions. These are historical
end-to-end harness measurements, not directly comparable with pure decode TPOT
or the current Jetson AI Lab benchmark. Other candidate arms evaluated 4 slots
and the rank-2 subspace disabled.

[Release notes in English](../reports/pico-v0.14.0/release-notes-1.1.0.md) ·
[original T04 report (Italian)](../reports/pico-v0.14.0/T04.md) ·
[raw A/B campaign](../benchmarks/results/20261226-t04-ab/).
