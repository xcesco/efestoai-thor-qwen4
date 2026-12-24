# Cut-over di servizio — Pico sostituisce vLLM `qwen4` sulla porta 8000

**Data**: 2026-12-21 · **Stato**: eseguito e verificato (5/5 smoke test) ·
**Evidenze**: `benchmarks/results/switchover-pico-20261221/` (`switch.log`,
`launch.log`; nessun token nei log)

---

## 1. Direttiva utente

> «Potresti analizzare che token e a quale porta lavora qwen4, riportarle su
> pico-qwen4 e poi fare in modo che il servizio Pico al posto del qwen che sto
> attualmente usando anche per Claude code?»

## 2. Analisi di `qwen4` (pre-stato, misurato il 2026-12-21)

| Elemento | Valore |
|---|---|
| Container / immagine | `qwen4` · `xcesco/vllm-qwen4-thor:2026.12` (vLLM Thor custom) |
| Porta | `0.0.0.0:8000 → 8000/tcp` (tutte le interfacce) |
| Nome modello servito | `qwen4` (`--served-model-name=qwen4`) |
| Checkpoint | `local-inference-lab/Qwen4-35B-A3B-NVFP4` (rev `ec22828e`) |
| Token API | `--api-key vllm_icpN…` — **stesso valore** di `ANTHROPIC_AUTH_TOKEN` in `~/.claude/settings.json`; ora custodito in `.env` locale di pico (gitignored, regola 4: mai nel repository) |
| Restart policy | `unless-stopped` |
| Capacità | `--max-model-len=262144`, `--max-num-seqs=4`, KV fp8, MTP spec-decode |

**Come Claude Code si aggancia a `qwen4`** (`~/.claude/settings.json`):
`ANTHROPIC_BASE_URL=http://127.0.0.1:8000/`, `ANTHROPIC_AUTH_TOKEN` = il token
sopra, modello `qwen4` per opus/sonnet/haiku. La sessione Claude Code in corso
lavorava **attraverso `qwen4`**: durante il cut-over si è interrotta ed è
ripartita su Pico.

## 3. Perché Pico può sostituirlo: API Anthropic nativa

Il motore upstream v0.10.0 espone nativamente l'Anthropic Messages API
(`src/http/http_server.cpp`, `src/http/qwen4_chat.cpp`):

- `POST /v1/messages` con traduttore `anthropic_to_openai_messages` (system,
  tool definition, `tool_use`/`tool_result`, immagini in formato Anthropic);
- **streaming SSE** con eventi standard (`message_start`,
  `content_block_*`, …);
- controlli di *thinking* risolti dal body Anthropic;
- autenticazione: `Authorization: Bearer <key>` oppure `x-api-key` contro
  `PICO_API_KEY` (401 in formato Anthropic/OpenAI se errata; se vuota → tutto
  aperto);
- il campo `model` nel body è **opzionale** (default: alias servito) → la
  richiesta `"model": "qwen4"` di Claude Code funziona senza modifiche.

Copertura preesistente nel repo: smoke `/v1/messages` nella suite API (fase 4,
risposta `PONG`).

## 4. Modifiche apportate («riportare token e porta su pico-qwen4»)

| Dove | Modifica |
|---|---|
| `.env` (locale, **non incluso in un commit**) | `PICO_PORT=8000`, `PICO_ALIAS=qwen4`, `PICO_API_KEY=<token qwen4>` |
| `scripts/switchover-pico.sh` | **nuovo**: cut-over distaccato con smoke test e rollback automatico |
| `Makefile` | default `PORT` ora letto da `.env` (fallback 8030); override `PORT=… make …` invariato |
| `scripts/test-{api,agentic,multimodal,stability}.sh`, `scripts/validate.sh`, `scripts/run-benchmark.sh` | default porta 8030 → 8000 |
| `scripts/doctor.sh` | porta letta da `.env` |
| `docker-compose.yml` | header commenti aggiornato (porta da `.env`; `qwen4` in pensione; API key ora impostata) — nessuna modifica funzionale |
| `AGENTS.md` | regola 2: override documentato (porta progetto 8000 dal 2026-12-21) |
| `README.md` | avvio rapido, profili, mutex, struttura, documentazione aggiornati |

## 5. Cut-over (timeline da `switch.log`)

| UTC | Evento |
|---|---|
| 21:06:51 | avvio script + grace 90 s (lascia completare la risposta della sessione orchestrante) |
| 21:08:21 | `docker stop qwen4` |
| 21:08:23 | `docker update --restart=no qwen4`; guard mutex: `vLLM 'qwen4' not up (state=exited) — Pico may launch` |
| 21:08:23 | `docker compose --profile production up -d` (rete + container `pico-qwen4` creati e avviati) |
| 21:08:29 | **Pico healthy** su `http://127.0.0.1:8000/health` (~6 s dal bring-up) |
| 21:08:29–30 | smoke test 5/5 OK |
| 21:08:30 | post-state + `SWITCHOVER OK` (exit 0) |

## 6. Smoke test (tutti passati)

| Test | Esito |
|---|---|
| `/health` | `{"status":"ok","model":"qwen4","api_key":true}` |
| `/v1/models` con Bearer | serve `qwen4` ✓ |
| `/v1/messages` non-stream con `x-api-key` | `PONG` ✓ |
| `/v1/messages` streaming | evento `message_start` ✓ |
| `/v1/messages` con tool definition | blocco `tool_use` ✓ |
| `/v1/messages` **senza** chiave | HTTP 401 ✓ |

## 7. Stato permanente e rollback

**Stato attuale**: `pico-qwen4` (profilo `production`, versione di riferimento
U-fp8 8 slot × 256K) su `0.0.0.0:8000`, healthy, `restart: unless-stopped` in
compose → riparte anche ai reboot dell'host. `qwen4`: **fermo**, restart
policy `no` (container e immagine intatti). Watcher `pico-mutex`: attivo come
rete di sicurezza (se `qwen4` venisse riavviato a mano, arresterà Pico —
regola «mai insieme» invariata).

**Nota (2026-12-21 sera, decisione utente «il Pico mutex può essere spento e
rimosso»)**: il watcher `pico-mutex` è stato rimosso (`make mutex-uninstall`);
`pico-qwen4` in servizio invariato. Infrastruttura conservata
(`scripts/gpu-mutex.sh`, `docker-compose.mutex.yml`, target `mutex-*` e
`vllm-restore`): `make mutex-install` lo reinstalla. Il guard in `make up`
(direzione diretta) resta attivo; la direzione inversa non è più automatica —
il rollback `qwen4` qui sotto va eseguito in ordine (fermare pico, poi avviare
`qwen4`).

**Rollback manuale** (riporta `qwen4` in servizio):

```bash
docker compose --profile production down
docker start qwen4
docker update --restart=unless-stopped qwen4
# .env: PICO_PORT=8030, PICO_ALIAS=qwen4-35b-a3b, PICO_API_KEY= (vuoto)
```

## 8. Note oneste

- La sessione Claude Code che orchestrava il cut-over lavorava attraverso `qwen4`:
  interruzione di ~1 minuto, ripresa su Pico (nessun lavoro perso: lo script
  girava distaccato con `setsid`).
- Capacità: `qwen4` serviva `max-num-seqs=4`; il profilo `production` di pico
  ne ha 8 × 256K → parità o meglio.
- Funzionalità vLLM-specifiche del vecchio container (flag `--tool-call-parser`,
  `--reasoning-parser`, MTP spec-decode con config vLLM) non sono state
  «ported»: pico ha equivalenti nativi nel proprio stack; la prova vivente è
  l'uso reale di Claude Code su Pico (questa sessione).
- L'immagine mode-5 dangling (`6c68290a6c59`, rollback 7E) resta in attesa di
  decisione dell'utente.

## 9. Indice evidenze

| Percorso | Contenuto |
|---|---|
| `benchmarks/results/switchover-pico-20261221/switch.log` | log completo del cut-over (pre/post-state, timeline, smoke) — token mai scritto |
| `benchmarks/results/switchover-pico-20261221/launch.log` | output del lancio distaccato |
| commit `7912571` | script `scripts/switchover-pico.sh` |