# Protocollo benchmark Jetson AI Lab (T01, Epic #26)

[English](README.en.md) · **Italiano**

Client unico `benchmarks/runner/jetson_bench.py` per entrambi i runtime:
**EfestoAI Pico** (API OpenAI-compat port 8000, Bearer key) e **vLLM
ufficiale** (OpenAI server). Stesso calendario di richieste, stesse
definizioni di metriche, stessa post-elaborazione.

## Perché un adattatore Python e non `vllm bench serve`

Il tutorial NVIDIA e la skill `jetson-llm-benchmark` usano
`vllm bench serve` dentro un container separato pinned
(`vllm/vllm-openai:latest` su Thor). Su Odino il client non è installato
nativamente e il container va avviato a parte; la issue #27 consente
esPLICITAMENTE l'adattatore minimale Python quando la CLI non è verificabile
in situ. L'adattatore riproduce le definizioni del tutorial:
`--num-prompts 50`, input 2048 / output 128, max-concurrency 1 e 8,
arrivi continui (closed loop), warmup pass escluso dai risultati,
throughput = token generati totali / durata complessiva della prova.
T02 può rieseguire il reference `vllm bench serve` nel container come
verifica incrociata (handoff nel report `reports/jetson-ai-lab/T01.md`).

## Suite

| Suite | Endpoint | Input | Output | Richieste | Concorrenza | EOS |
|---|---|---|---|---|---|---|
| `throughput` | `/v1/completions` | word-soup seeded ~2048 tok | 128 (`ignore_eos`) | 50/replica | C1, C8 (+C4 estensione) | forzata |
| `speedbench/writing` | `/v1/chat/completions` | subset congelato (80) | ≤256 | 80/replica | C1, C8 | naturale |
| `speedbench/summarization` | `/v1/chat/completions` | subset congelato (80) | ≤256 | 80/replica | C1, C8 | naturale |
| `longctx` 32K/128K/255K | `/v1/chat/completions` | workload `longctx_*.json` | ≤64 | 2 probe/replica (cold+warm espliciti) | C1 | naturale |

Repliche: minimo 3 (`--replicates 3` default). Warmup: throughput 10
richieste (convenzione skill NVIDIA), speedbench 2; entrambi registrati con
`phase="warmup"` ed esclusi dalle statistiche. Seed 42, temperature 0,
timeout 600 s/request configurabile.

## Definizione metriche (vincolanti)

- **output tok/s** (suite) = token generati totali (campi `usage`) / durata
  della finestra (prima richiesta → ultima fine). Include TTFT: metrica di
  serving pratica, come nel tutorial NVIDIA.
- **TTFT** = invio richiesta → primo delta non vuoto.
- **ITL** = latenza inter-chunk (livello chunk: un chunk può portare più
  token — divergenza dichiarata dal per-token ITL di `vllm bench serve`).
- **TPOT** = (e2e − TTFT) / (completion_tokens − 1) per richiesta; è la
  stima di decode puro consentita (il campo storico `decode_tps` di
  `bench_runner.py` NON viene riciclato come decode puro).
- **E2E**, successi/errori, token reali (`usage`), `finish_reasons`,
  `cached_tokens`, `reasoning_tokens`.
- **Percentili (convenzione congelata T01)**: TTFT ha mean/p50/p95/p99;
  TPOT, ITL ed E2E hanno mean/p50/p99 — il p95 è calcolato solo per TTFT
  (per le altre metriche il campione per-request è esiguo e la convenzione
  T01 non viene mutata a T02).
- I conteggi token vengono **sempre** dai campi `usage` (mai dal numero di
  eventi SSE); `stream_options.include_usage=true`.

## Policy EOS (verificata su Pico v0.14 live, 2026-12-27)

- `/v1/completions` su Pico **non emette mai EOS**: l'output è sempre
  esattamente `max_tokens` (`finish_reason="length"` anche con prompt banali)
  → la suite throughput ha output fisso 128 garantito; `ignore_eos=true`
  viene inviato ugualmente (vLLM lo onora).
- `/v1/chat/completions` su Pico **rispetta EOS** (`finish_reason="stop"`
  su output brevi) e `ignore_eos` risulta ignorato → speedbench/longctx
  usano terminazione naturale con cap 256/64; il `finish_reason` reale e i
  token effettivi sono registrati per richiesta (non si dichiarano 128/256
  effettivi se diversi).

## Risultati grezzi (schema JSONL)

`raw-results.jsonl`, una riga per record, `schema: 1`:

- `kind="request"`: `suite, subset, concurrency, replicate, phase
  (warmup|measure|probe-1|probe-2), index, status (ok|error), error,
  http_status, ttft_s, itls_s[], n_deltas, finish_reason, usage{...},
  e2e_s`.
- `kind="unit_summary"`: una per unità (suite × subset × concurrency ×
  replica) più `window_s, n_ok, n_error, output_tok_s, req_tok_s,
  total_completion_tokens, cached/reasoning totals, finish_reasons,
  usage_missing`; per longctx anche `workload_id` e `observed_cache`
  (cold/warm **osservato** via `cached_tokens`, mai assunto). Percentili
  per unità: `ttft_s` mean/p50/p95/p99; `tpot_s`/`itl_s`/`e2e_s`
  mean/p50/p99 (p95 solo TTFT — vedi "Definizione metriche").

Riepiloghi: `summary.json` (mediane per unità su repliche), `summary.csv`
(una riga per unità), `manifest.json` (protocollo + checksum workload +
git + ambiente; chiave API mascherata). `checkpoints.json` abilita il
resume: ri-eseguire lo stesso comando salta le unità completate
(`--force` per rifare tutto, `--no-resume` per ignorare).

## Lancio ripetibile

```bash
# protocollo completo sul servizio live Pico (C1+C8, 3 repliche)
./scripts/run-jetson-bench.sh benchmarks/results/<run-id>

# estensione C4
./scripts/run-jetson-bench.sh benchmarks/results/<run-id>-c4 \
    --suites throughput --concurrency 4 --replicates 3

# vLLM ufficiale (server OpenAI su altra porta)
PICO_PORT=<port> JB_RUNTIME=vllm JB_MODEL=<served-id> \
    ./scripts/run-jetson-bench.sh benchmarks/results/<run-id>-vllm

# test automatici (mock SSE, nessuna GPU)
python3 -m pytest tests/jetson-bench -v
```

Nessun segreto nel repository: chiave via env `PICO_API_KEY`/`BENCH_API_KEY`,
`--key-file` o fallback `<repo>/.env` (mai committato, mai nei log).

## Fonti NVIDIA congelate (2026-12-27)

Vedi `reports/jetson-ai-lab/T01.md` § Fonti: tutorial genai-benchmarking,
pagina modello Qwen4-35B-A3B, `NVIDIA-AI-IOT/jetson-ai-lab` (rev
`1291c46b...`), skill `NVIDIA/skills` `jetson-llm-benchmark` (rev
`6082b69f...`), dataset `nvidia/SPEED-Bench` (rev `9a5e0b3e...`) e
`abisee/cnn_dailymail` (rev `96df5e68...`). Checksum dei file congelati in
`manifest.json` (rigenerabile con `./scripts/bench-protocol-manifest.sh`).