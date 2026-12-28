# EfestoAI 1.2.1 component precision

**English** · [Italiano](precision.it.md) · [Back to README](../README.md)

**NVFP4** identifies the main Qwen4-35B-A3B checkpoint. At inference time,
Pico uses NVFP4 for MoE experts and FP8 for dense layer weights.
**DFlash2 Agentic FP8** is the auxiliary model that proposes tokens for
verification. Selecting a drafter does not change the main model format.

| Component | Default precision | Configuration |
|---|---|---|
| MoE experts | NVFP4 | `Qwen4-35B-A3B-NVFP4` |
| Dense layer weights | FP8 | `PICO_DENSE_DTYPE=fp8` |
| KV cache | FP8 | `PICO_KV_DTYPE=fp8` |
| DFlash2 drafter | FP8 | `--drafter agentic-fp8` |
| Vision encoder | BF16 | `vision=bf16-vit` in the logs |

## Local verification

From the installation directory, check the settings and engine startup logs.

```bash
grep -E '^PICO_(MODEL_DIR|DENSE_DTYPE|KV_DTYPE|DFLASH2_DIR|DF2_NVFP4|DF2_LM_HEAD_NVFP4)=' .env
docker compose logs --no-color | grep -E 'Weights loaded|Engine ready' | tail -n 2
```

The [manifest](../install-manifest.json) lists the checkpoints. The [1.2.1 startup log](../benchmarks/results/cutover-121-20261227-2107/smoke.log)
confirms `dense=fp8`, `kv=fp8` and `vision=bf16-vit`.
