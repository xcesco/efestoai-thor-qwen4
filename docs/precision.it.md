# Precisione dei componenti di EfestoAI 1.2.1

[English](precision.en.md) · **Italiano** · [Torna al README](../README.it.md)

**NVFP4** identifica il checkpoint principale di Qwen4-35B-A3B. Durante
l’inferenza Pico usa NVFP4 per gli esperti MoE e FP8 per i pesi dei livelli
densi. **DFlash2 Agentic FP8** è il modello ausiliario che propone token
da verificare. La scelta del drafter è indipendente dal formato del modello principale.

| Componente | Precisione predefinita | Configurazione |
|---|---|---|
| Esperti MoE | NVFP4 | `Qwen4-35B-A3B-NVFP4` |
| Pesi dei livelli densi | FP8 | `PICO_DENSE_DTYPE=fp8` |
| Cache KV | FP8 | `PICO_KV_DTYPE=fp8` |
| Drafter DFlash2 | FP8 | `--drafter agentic-fp8` |
| Encoder visivo | BF16 | `vision=bf16-vit` nel log |

## Verifica locale

Dalla cartella di installazione, controlla le impostazioni e le righe di avvio del motore.

```bash
grep -E '^PICO_(MODEL_DIR|DENSE_DTYPE|KV_DTYPE|DFLASH2_DIR|DF2_NVFP4|DF2_LM_HEAD_NVFP4)=' .env
docker compose logs --no-color | grep -E 'Weights loaded|Engine ready' | tail -n 2
```

Il [manifest](../install-manifest.json) indica i checkpoint. Il [log di avvio della 1.2.1](../benchmarks/results/cutover-121-20261227-2107/smoke.log)
conferma `dense=fp8`, `kv=fp8` e `vision=bf16-vit`.
