# Cutover live 1.2.1-dev → 1.2.2 stabile (2027-01-01)

Servizio `efestoai-qwen4` (:8000, 4 slot) ricreato con `docker compose up -d
--force-recreate` su `xcesco/efestoai-agx-thor-qwen4:1.2.2`
(index digest `sha256:99b009e92d37…`, stessa immagine collaudata come
`1.2.2-rc.1`). Cutover autorizzato dall'utente 2027-01-01.

- `pre-state.txt` / `post-state.txt`: image id e health prima/dopo (healthy
  ~28 s dopo il recreate; page cache calda, stessi pesi montati :ro).
- `smoke-1.txt`: health, 401 senza auth, /v1/models.
- `smoke-2.txt`: models autenticati, completion OpenAI (2,26 s, 0 errori),
  endpoint Anthropic `/v1/messages` (thinking + text), console HTTP 200,
  `api/monitor`, `api/state/stream`.
- `state-stream-sample.txt`: telemetria #37/#38 nel payload
  (`hardware.ram_*`/`swap_*`, `engine.mem.weights_*`/`kv_*`,
  `engine.precision`, `hardware_static`).
- Rollback: `PICO_IMAGE=xcesco/efestoai-thor-qwen4:1.2.1` (7d049851af99) o
  `efestoai-thor-qwen4:1.2.2-dev` (37afe0132215, stessa engine pin 0fb6fe5).
