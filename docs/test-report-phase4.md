# Report test Fase 4 — Validazione servizio HTTP (porta 8030)

Data: 2026-12-20 · Servizio: container `pico-qwen4` (immagine `pico-qwen4-jetson-thor:runtime`, 1.35 GB)
su `127.0.0.1:8030` (solo localhost), via `docker compose up -d`.

## Configurazione servizio (memoria condivisa — rischio R-03)

| Parametro | Valore |
|---|---|
| Modello | `/models/Qwen4-35B-A3B-NVFP4` (rev `b5e5f10`) |
| Drafter | `/models/Qwen4-35B-A3B-DFlash2-Agent` (rev `3c4b638`) |
| Slot × contesto | 2 × 32768 (slots=1.57 GiB) |
| dtype | dense=bf16, kv=fp8, vision=bf16-ViT (attiva) |
| PLE / workspace condiviso | fisso upstream: `kSharedBigBytes` 960 MiB (PLE 721 MiB + MoE + GDN WY + QSA); nessuna knob runtime — una passata versione di questi docs citava un `PICO_PLE_CACHE_MB` inesistente (ineffettivo), corretto il 2026-12-20 |
| VRAM pesi | 23.71 GiB ( caricamento ~40 s cold / ~10 s warm) |
| GPU free a servizio pronto | ~2.4 GiB (vLLM `qwen4`:8000 intoccato) |

Avvio: HEALTHY in ~15 s (cache calda). `GET /health` → `{"status":"ok","model":"qwen4-35b-a3b","api_key":false}`.

## Risultati

### Suite API (`scripts/test-api.sh`) — ✅ 7/7 PASS

Evidenze: `benchmarks/results/api-test-20261220-000751/`

| Test | Esito |
|---|---|
| health | 200 |
| models_list | `['qwen4-35b-a3b']`, max_model_len=32768 |
| chat_completions | `PONG`, usage completo |
| sse_streaming | 29 chunk, finish=stop |
| anthropic_messages (`/v1/messages`) | `PONG` |
| tool_calling | `get_weather({"city":"Paris"...})` |
| structured_output_json | `{"name": "Mario Rossi", "age": 42}` |

Nota: il modello è un **reasoning model**: con `max_tokens` piccoli (16–32) il budget si esauriva
in `reasoning_content` e il content tornava vuoto. Budget alzati a 256–512 nelle suite (fix dei test,
non del servizio). I campi `usage` includono `prompt_tokens`, `completion_tokens`,
`prompt_tokens_details.cached_tokens` e `completion_tokens_details.reasoning_tokens`: i conteggi
token sono quindi disponibili dai campi usage (come richiesto dal vincolo sui benchmark).

### Suite agentica (`scripts/test-agentic.sh`) — ✅ 4/4 PASS

Evidenze: `benchmarks/results/agentic-test-20261220-000850/`

| Test | Esito |
|---|---|
| multi_turn_tool_loop | 2 tool call al turno 1, risposta finale 597 char (w1=2.30s, w2=4.83s) |
| session_isolation | A='BANANA' B='ORANGE' — nessuna contaminazione fra sessioni interleaved |
| history_retention | reply='ZERCONI' — storico mantenuto |
| prefix_cache_ttft | w1=0.55s w2=0.54s w3=0.54s — hit cache stabile, nessun degrado |

### Suite multimodale (`scripts/test-multimodal.sh`) — ✅ 3/3 PASS

Evidenze: `benchmarks/results/vision-test-20261220-000935/`

| Test | Esito |
|---|---|
| image_qa | "The object in the center is a red circle." (immagine generata con PIL, data URI) |
| image_two_turn | 'blue' — contesto immagine persiste multi-turno |
| image_bad_input | base64 malformato → 400 graceful, `/health`=200 dopo |

### Cancellazione — ✅ OK (test manuale)

Stream SSE interrotto dal client dopo 2 chunk: log server `[srv] path=/v1/chat/completions stream=1
prompt=36 CANCELLED`; servizio successivo sano (`/health` 200). Il motore rileva la morte del client
(`client_dead`) e chiama `gen_stream->cancel()`.

### Concorrenza HTTP — ✅ OK (test manuale, 2 slot)

Due richieste chat parallele: entrambe 200 (0.64 s / 0.92 s wall), risposte corrette (391, 899).
Con 2 slot disponibili la concorrenza oltre 2 non è stata testata (limite memoria, vedi sotto).

## Limitazioni (finestra memoria condivisa)

- **Slot=2, contesto=32K** invece di 4 slot × 262K: la riserva vLLM (~86 GiB del pool unificato)
  lascia ~2.4 GiB di headroom GPU. Le campagne complete (contesto 128K–256K, concorrenza 4) richiedono
  una finestra dedicata o una riduzione della riserva vLLM (decisione utente — R-03).
- Test "timeout" a livello engine non eseguito: nessun endpoint di timeout documentato; i test
  coprono cancel-by-disconnect.
- E2E con Claude Code contro il servizio: rinviato (richiede configurazione dedicata; le endpoint
  base sono però ora validate).

## Conclusione

Il servizio è **funzionante e conforme** su tutti gli endpoint di base: OpenAI-compatible
(chat, streaming SSE, tools, structured output), Anthropic Messages, multimodale (immagini),
multi-turno, isolamento sessioni, prefix caching con TTFT stabile, cancellazione, concorrenza
entro i slot disponibili. I conteggi token provengono dai campi `usage`.