# Contratto runtime v0.14 — entrypoint, env e variabili per T02/T03

Documento di T01 (Epic #21, issue #22) del 2026-12-26: fissa il contratto
runtime che `scripts/container-entrypoint.sh` espone all'immagine candidata
`efestoai-thor-qwen4:1.1.0-rc1` (motore upstream v0.14.0, gitlink `5a127b9`).
T02 (installer/compose/.env) e T03 (console/API/sicurezza)consumano questo
contratto; ogni variabile qui elencata è già mappata dall'entrypoint.

## 1. Novità abliteration: `--lora` → `--subspace`

Il motore v0.14 **rimuove `--lora`**. L'abliteration rank-2 ortogonale passa
a un file subspace autonomo (LoRA-free):

| Voce | Valore |
|---|---|
| Asset | `qwen4-abliteration_edit.safetensors` (release v0.14.0) |
| Size | 430552 B (421 KiB) — identico in v0.13.0 e v0.14.0 |
| SHA-256 | `0c8bee07c3b941e46b3753a43eaf9fa176d2911f044cdff8e45c41022a0dffc3` |
| Copertura | 26 layer (L8–L33), ~416 KiB VRAM |
| Installato in | `models/Qwen4-35B-A3B-NVFP4/abliteration_edit.safetensors` (models/ è gitignored; l'installer T02 lo poseona con download atomico + verifica SHA) |

Precedenza (rispecchia `serve-qwen4.sh` upstream, righe 30–64):

1. `PICO_QWEN4_SUBSPACE` (prefisso EfestoAI: `PICO_SUBSPACE` come fallback
   legacy): path esplicito del file, oppure `off`/`none` per **forzare** il
   disattivamento (batte l'auto-detect).
2. Auto-detect di `$MODEL_DIR/abliteration_edit.safetensors` (il mount
   models/ è `:ro`: l'asset deve già essere dentro la directory del
   checkpoint).
3. Assente ⇒ subspace OFF (motore standard).

Errori fatali: path esplicito inesistente ⇒ `exit 1` con
`ERROR: subspace file not found`. `--subspace-alpha` moltiplicatore
(default motore 1.0); si passa solo se l'env alpha è valorizzato.

**Legacy `PICO_LORA_DIR`**: ritirate dal motore (warning a startup +
ignored). La vecchia LoRA `Qwen4-35B-A3B-Uncensored-LoRA` (132 MiB) resta
sui disco per rollback/storia, ma il motore 0.14 non la usa più. T02 deve:
(a) togliere il default compose `PICO_LORA_DIR: /models/...` (oggi farebbe
warnings a ogni avvio), (b) migrare i `.env` legacy che la impostano.

## 2. API key file (v0.14 gateway)

| Variabile | Comportamento |
|---|---|
| `PICO_API_KEY_FILE` | path file 0600; l'entrypoint passa `--api-key-file`. Il motore (main.cu:985) lo legge anche da env nativo. **File valido preferito** alla env key; file illeggibile/vuoto ⇒ FATAL. Hot-reload: il gateway risolleve il mtime ogni ~250 ms — rename atomico = rotazione senza restart e senza perdita KV-cache. |
| `PICO_API_KEY` | invariata (T07: mai in argv di PID1; env key se nessun file). |

Warning auth: scatta solo se NE' key env NE' key file sono impostati e il
bind non è loopback.

Requisiti T02: file key in `.env`/installer con mode 0600, scrittura atomica
(tmp + rename), rigenerazione senza resurrezione di token revocati; smoke
T03: rotazione live (cambia file ⇒ 401/200 senza restart).

## 3. CORS e console web

| Variabile | Comportamento |
|---|---|
| `PICO_CORS_ORIGIN` | origin esplicita per la console (entrypoint → `--cors-origin`; main.cu:990 legge anche l'env). Vuota = default gateway (CORS separato per surface, `src/http/security.hpp`). |

Console 7-tab (`web/`, asset `api-hub.js`, i18n) copiata **integralmente**
dal runtime stage del Dockerfile (`/opt/pico/web`): gli asset nuovi entrano
in build senza modifiche al Dockerfile. Limite asset/guard image-bomb e
CSP sono in `security.hpp` (header-only, ~1105 righe).

Env di sicurezza letti nativamente dal gateway (T03):
`PICO_MAX_BODY_MB`, `PICO_MAX_SSE_CLIENTS`, `PICO_ALLOW_REMOTE_IMAGE_URLS`
(remote URLs off di default — multimodale con URL remoti da attivare di
volta in volta).

## 4. Gap compose/`.env` da colmare in T02 (elenco vincolante)

1. **Pass-through mancanti**: il blocco `environment:` di
   `docker-compose.yml` è esplicito — le nuove variabili
   (`PICO_QWEN4_SUBSPACE`, `PICO_SUBSPACE`, `PICO_QWEN4_SUBSPACE_ALPHA`,
   `PICO_SUBSPACE_ALPHA`, `PICO_API_KEY_FILE`, `PICO_CORS_ORIGIN`,
   `PICO_ALLOW_REMOTE_IMAGE_URLS`) NON arrivano al container finché T02 non
   le aggiunge (pattern `EFESTOAI_* :- PICO_* :- default`).
2. **Default slots**: compose ha `PICO_MAX_SLOTS:-8` (preset produzione
   1.0.x); l'epic #21 fissa il default candidato a **4** slot con 1/2/4/8
   configurabili. L'entrypoint default è già 4. Allineare compose +
   `.env.example` + `install-manifest.json` + deploy compose.
3. **`PICO_LORA_DIR` default compose** (riga ~79): rimuovere o rendere
   override-and-warn (vedi §1).
4. **Nome servizio/container di default**: epic #21 parla di
   `efestoai-qwen4` come servizio unico di default; oggi compose/repo usano
   `efestoai-thor-qwen4`. Verificare il testo di #21 in T02 e allineare
   (o documentare la scelta contraria nell'issue).
5. **`.env.example`**: sezione nuove variabili con commenti (subspace,
   key-file, CORS, remote image URLs) + migrazione `.env` legacy
   (PICO_LORA_DIR → nota; PICO_MAX_SLOTS invariato se l'utente lo fissa).

## 5. Fissi T03 (console/API/sicurezza)

- `make test-security` (target nuovo upstream: ASan/UBSan host-only, richiede
  `-Ithird_party`) + `tests/test_security_and_webui.cpp` (829 righe).
- Matrice auth localhost/LAN, CSRF, CSP, X-Frame-Options SAMEORIGIN,
  redaction path, admin non anonimo, limiti SSE/body.
- E2E OpenAI + Anthropic + Claude Code invariate (alias `qwen4`, porta
  8000, stessa API key del servizio vLLM ritirato).
- `/health` e `/metrics` compatibili con healthcheck compose (interval 60s,
  start_period 480s — cold load ~6 min).

## 6. Verifica

- `bash -n scripts/container-entrypoint.sh` OK (commit `df289d7`).
- `scripts/verify-pins.sh`: PASS=9 FAIL=0 SKIP=0 WARN=1 (WARN = tag
  `python:3.12-slim` moved; pin digest invariato, re-pin facoltativo).
- Smoke candidato (4 slot, subspace auto-detect, key file): dopo la build
  `1.1.0-rc1`, finestra dedicata in T01.