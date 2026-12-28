# Performance of previous releases

**English** · [Italiano](benchmark-history.it.md) · [Back to README](../README.md)

Each campaign uses its own configuration and protocol. Compare results within the same experiment.

## 1.2.0 — native 20-SM configuration (Epic #30)

T06 compared the configuration tuned for the T5000’s 20 SMs with the
reference settings calibrated for the 14-SM DRIVE Thor. Median synthetic
C1 throughput rose from **106.2 to 117.7 tok/s (+10.9%)** against the warmed
baseline in that test. The two uncontended replicates reached 117.7 and
117.8 tok/s. The first replicate ran alongside an active agent and reached
58.4 tok/s. The 112.4 tok/s in the chart below comes from the earlier campaign.

Time per output token (TPOT) fell by 6.5% on synthetic C1 and by 11.0–12.3%
at 255K, but rose by 5.9% at 131,072 tokens. At C4 and C8, queueing due to
different slot counts (2 vs 8) prevents isolating the effect of tuning.

The release uses `PICO_DF_SPLITS=10`, `PICO_QSA_BSPLITS=10`, `PICO_GDN_OPT_MASK`,
`PICO_MOE_PCTAS_DN`, `PICO_MOE_WARPS_DN` and `PICO_MOE_M9_TC_CTAS`. The engine
does not check the SM count. Repeat the measurements on Thor devices with
a different number of SMs.

[T06 report (English synthesis)](../experiments/20sm/docs/report-t06.en.md) ·
[T06 report (Italian, complete)](../experiments/20sm/docs/report-t06.md) ·
[20-SM kernel bench](../experiments/20sm/README.md)

[Release 1.2.0 notes](../reports/pico-v0.14.0/release-notes-1.2.0.md)

## 1.1.0 — comparison with NVIDIA vLLM

On 27 December 2026 we compared EfestoAI **1.1.0** (8 slots at C1/C8, 4 at C4) with the NVIDIA
vLLM recipe on the same Thor T5000. With one request at a time (C1), output
throughput increased by **34.1%** on the synthetic test, **64.3%** on
SPEED-Bench writing and **70.0%** on summarization. Percentages use the CSV
medians before rounding for display in the chart.

![C1 end-to-end output throughput: synthetic 112.4 vs 83.8 tok/s; writing 128.5 vs 78.2; summarization 145.9 vs 85.8.](assets/benchmark-c1.en.png)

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

[Full benchmark report, C1/C4/C8 and long context](../reports/jetson-ai-lab-benchmark/REPORT.en.md) ·
[Reproduce the benchmark](benchmarks-jetson-ai-lab.md) ·
[CSV/JSON results](../reports/jetson-ai-lab-benchmark/data/)

## Release 1.1.0 A/B validation

On 2026-12-26, the frozen 1.0.1/Pico v0.12.0 baseline was compared with
the 1.1.0/Pico v0.14.0 release candidate using the same checkpoints,
DFlash2-Agent drafter, 262,144-token context, seed 7, temperature 0 and
3 replicates (1 warmup). Eight-slot parity was the primary comparison.
The release notes report **+26.3% aggregate historical throughput**
(52.3 → 66.1 tok/s), 14/18 faster workloads, 16/18 within the predefined
5% threshold and 0 critical functional regressions. These are historical
end-to-end harness measurements, not directly comparable with pure decode TPOT
or the Jetson AI Lab benchmark. Other candidate arms evaluated 4 slots
and the rank-2 subspace disabled.

[Release notes in English](../reports/pico-v0.14.0/release-notes-1.1.0.md) ·
[original T04 report (Italian)](../reports/pico-v0.14.0/T04.md) ·
[raw A/B campaign](../benchmarks/results/20261226-t04-ab/).

## Release 1.0.1 image validation

The CUDA/cuBLAS pruning experiment (#14) evaluated static linking,
SM110/SM110a pruning and stripping while retaining the same checkpoint,
drafter, LoRA, data types, eight slots, 262,144-token context and vision.
The original report documents functional, quality and performance gates,
candidate comparisons, and negative outcomes. Its purpose was image-size
reduction, not a head-to-head comparison with NVIDIA vLLM.

[Original pruning report (Italian)](../reports/cuda-library-pruning/REPORT.md) ·
[raw pruning results](../benchmarks/results/cuda-pruning-20261223/).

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
