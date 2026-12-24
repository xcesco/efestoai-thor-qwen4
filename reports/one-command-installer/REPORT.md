# Report — Installer one-command + semplificazione Compose (issue #15)

Repo: `xcesco/efestoai-thor-qwen4` · Branch: `feature/one-command-installer`
(worktree `pico-qwen4-wt-15`, base `main` = `fbada0d`) · Data: 2026-12-24

## 1. Consegne

1. **`install.sh`** — installer/updater one-command idempotente (commit
   `0bf2bc3`, fix della suite `2270e01`): nessuna dipendenza da clone, build
   o Python globale; solo bash + docker/compose v2 + curl + openssl/sha256sum
   + (jq **o** python3 -I per l'accesso al manifest).
2. **Compose deploy-only + manifest versionato** (commit `2294922`):
   `deploy/docker-compose.yml` (singolo servizio `efestoai-qwen4`, nessun
   profile/anchor/default — ogni variabile `:?required`, `env_file: .env`) e
   `install-manifest.json` (schema versionato, §3).
3. **Suite automatica** `tests/installer/run-tests.sh` (commit `97647f7`):
   **PASS=156 FAIL=0 SKIP=0** (senza GPU, senza rete; log in
   `benchmarks/results/installer-20261224/inst-suite.log`).
4. **Audit «Compose simplification»** (commit `db2f4e1`):
   `docker-compose.yml` del repo a singolo servizio (profile ritirati),
   `.env.example` a due sezioni `EFESTOAI_*`/`PICO_*`, `Makefile` e
   `scripts/test-ci.sh` adattati; script storici annotati (§6).
5. **README in inglese** aggiornato (quick start one-command, profile
   ritirati, layout, CI).
6. **Test live GPU** con mutex (§7) e **evidenze**
   `benchmarks/results/installer-20261224/`.

## 2. install.sh — comportamento

- **Modi**: fresh install (default); `--update` (transazionale verso la
  release stable o `--version`); `--configure` (ri-configura con il menù
  pre-selezionato sullo stato corrente); `--check` / `--dry-run`
  (non-mutanti); `--no-start`.
- **Idempotenza**: re-run = resync — token/customizzazioni/pesi invariati
  preservati (marker `.installer-revision` + cache `.installer-sha256` per
  file; accettati anche i marker `.pico-revision` di
  `download-models.sh`); stato in `.installer-state`; lock `mkdir` atomico;
  `.env` scritto atomico 0600.
- **Update transazionale**: backup in `backups/<ts>/`, fetch+verifica degli
  artefatti **prima** di fermare il servizio, recreate, health+smoke,
  rollback automatico su fallimento; stessa release ⇒ no-op (no restart).
- **Adozione legacy** (run 2, §7.1): `.env` senza `.installer-state` ⇒
  adopta e migra (nome container, bind, porta, alias, slots, models-dir,
  variante drafter inferita da `PICO_DFLASH2_DIR`; il project-name resta
  il default documentato). Il tag
  `PICO_IMAGE`/`EFESTOAI_IMAGE` catturato è **informativo**: l'immagine è
  sempre risolta dal manifest (release stable, digest-pin) via
  `ensure_image_meta`, quindi un pin legacy (es. `:runtime`) migra al
  digest della release corrente al primo resync — comportamento voluto
  («le installazioni installer-managed seguono il manifest»); annotato
  anche come commento in `adopt_legacy_install`.
- **Token**: mai un'opzione argv — generazione `openssl rand -hex 32`,
  `--api-key-file`, `--api-key-stdin`, prompt tty; bind LAN senza token ⇒
  errore esplicito; smoke via header file `curl -K` (token fuori da argv).
- **Download**: curl `-fL --retry 3 -C -` (resume dei partial), sha256 per
  file contro il manifest, selettività (solo i modelli richiesti dalla
  variante drafter).
- **Preflight**: arch/docker/daemon/compose/curl/sha256sum/openssl, disco
  vs budget del manifest, porta/container in uso (proprietà del compose
  project verificata via label), servizi esterni solo warn (mai fermati).
- **Drafter**: 4 varianti dal manifest (`agentic-fp8` default,
  `standard-fp8`, `agentic-nvfp4`, `standard-nvfp4`); variante non
  supportata ⇒ errore esplicito (nessun fallback silenzioso); knob
  `PICO_DF2_NVFP4`/`PICO_DF2_LM_HEAD_NVFP4` risolti dal manifest.
- **Slot**: default 4; il menù mostra la memoria GPU-subtotal misurata
  (T08: 1/2/4/8 slot = 24.47/27.59/33.84/44.35 GiB). Il baseline repo/Odino
  resta 8 slot (preset di produzione validato).
- **Sorgenti**: `curl | bash` (raw da `main`, pin `MANIFEST_SHA256` +
  verifica `compose_sha256`) oppure `--source-dir` (directory locale:
  testing/offline, pin saltati).

### Fix trovati dalla suite (commit `2270e01`)

1. `menu_drafter`/`menu_slots`: su EOF del tty il loop usciva senza tenere
   la pre-selezione ⇒ morte invece di default (S6).
2. `interactive_setup`: il default del prompt project-name era il basename
   della directory di installazione, sovrascrivendo `DEF_PROJECT`
   documentato anche in `--non-interactive -y` ⇒ collisione
   porta/proprietà sbagliata (S8). L'euristica del basename è ora solo
   fallback.
3. `do_configure`: i valori `cur_*` erano catturati **dopo**
   `apply_options_to_config` (flag già integrati) ⇒ `--configure --slots N`
   sembrava sempre un no-change (S9). Ora letti dallo stato prima del merge.

### Fix trovato dal test live (run 3, §7.1)

4. **Relpath nested nel download modelli**: il modello base del manifest ha
   5 file sotto `tokenizer-compat/`; `ensure_model` scriveva con `curl -o`
   senza creare la directory padre ⇒ `curl: (23)` e RC=1. Fix:
   `mkdir -p "$(dirname "$dest")"` prima del download. Regressione coperta
   dalla suite: fixture con `tokenizer-compat/chat-template.jinja` nel
   modello base (selettività S2 ora = 8 fetch: base 4 + lora 2 + agent 2).

## 3. install-manifest.json — schema

Chiavi di primo livello: `schema_version` (1), `product`, `description`,
`generated_at`, `generator`, `stable`, `compose_file`, `compose_sha256`,
`prerequisites` (arch/os/commands/json_tool_one_of/docker_compose/gpu),
`releases` (per ogni release: `image_repo`, `image_tag`, `image_digest`,
`image_arch`, `pico_version`, `released`, `github_release`, `models`
(repo/revision/role/total_size_bytes/files{relpath: size+sha256}), `disk`
(weights/image compressa/estratta/temp headroom/`min_free_gib`), `notes`,
`required_models` (base + lora + `drafter_by_variant`)),
`slots_memory_gib` (unit/method/caveats/values 1/2/4/8), `drafter_variants`
(per variante: checkpoint/repo/revision/`pico_df2_nvfp4`/
`pico_df2_lm_head_nvfp4`/status/note).

Release presenti: **1.0.1** (stable; digest `sha256:438b0a05…`) e **1.0.0**
(`sha256:edfc1d67…`, target di rollback).

### Checklist build/publish di una nuova release

1. Build + push dell'immagine (tag release; digest Hub) e GitHub release.
2. Aggiungere la release in `install-manifest.json` (digest, revisioni dei
   modelli con sha256 per file, disco, `required_models`); aggiornare
   `stable` se del caso; aggiornare `compose_sha256` se
   `deploy/docker-compose.yml` cambia.
3. **Aggiornare `MANIFEST_SHA256` in `install.sh`** al nuovo sha256 del
   manifest (la modalità raw fallisce in modo chiaro su mismatch: «the
   manifest at $SOURCE_REF changed without install.sh being updated»).
4. La suite fixture ricalcola `compose_sha256` dal compose reale copiato:
   non serve update manuale.
5. `make test-ci` + `make test-installer` verdi; push.

Pin correnti: `install-manifest.json` =
`414e4cb018a9b3125e5d4a50d5e0e5c7a28109ab3ad73c9c495bf5b1fc4abc19` =
`MANIFEST_SHA256`; `deploy/docker-compose.yml` =
`000e399d452c41cdb9425962d26c8bbe8338e08c4170445a189aae2fc54402d6` =
`compose_sha256` del manifest.

## 4. Semplificazione Compose (audit del repo)

- `docker-compose.yml` (checkout repo): da 3 servizi profile + anchor
  `x-pico-base` a **un servizio** `efestoai-thor-qwen4`; i default SONO il
  preset di produzione validato (campagna 7U: fp8 dense/kv + LoRA
  abliteration, 8 slot × 262144 ctx, vision on — 322.0 tok/s aggregato a 8
  sessioni). Fallback nested `EFESTOAI_* :- PICO_* :- default` ⇒ i `.env`
  legacy migrano senza edit. Build context/args e semantica empty-vs-unset
  dei knob fase 6/6c/6d preservati. Healthcheck allineato ai default
  installer (60s/5s/5/480s; era 30s).
- `deploy/docker-compose.yml` (artefatto di release): deploy-only — niente
  build, niente profile, **nessun default** (`:?required`), `env_file:
  .env`, split porta host (`EFESTOAI_PORT`) / interna (`PICO_PORT`).
- `.env.example`: sezione `EFESTOAI_*` (deployment, override opzionali nel
  checkout repo) + sezione `PICO_*` (engine + legacy); nota profile-ritirati;
  profilo `standard` storico = `PICO_LORA_DIR=` (vuoto).
- `Makefile`: `PORT`/`HOST` leggono `EFESTOAI_*` poi `PICO_*` (fix del
  doppio `?=` che non faceva mai scattare il fallback); blocco `PROFILE`
  ritirato (`PROFILE=` resta analizzato, ignorato); `up`/`down`/`build` sul
  singolo servizio; nuovo target `make test-installer`.
- `scripts/test-ci.sh`: gate compose = compose repo (`--env-file
  .env.example`) + compose deploy **fail-closed** (senza `EFESTOAI_IMAGE`
  il render deve fallire); nuovo step suite installer; step 5/6.

## 5. Suite automatica (tests/installer)

Nessuna GPU, nessuna rete: manifest fixture generato (blob 4 KiB, schema
reale, 2 release rev101/rev100), compose deploy **reale** copiato nel
fixture source, mock `docker`/`curl`/`ss` con `calls.log`, workspace per
test (`KEEP_WORK=<dir>` per l'ispezione). Sezioni:

| Sez | Copertura |
|---|---|
| S1 | `bash -n`/shellcheck statici, `--help` |
| S2 | fresh install (~25 asserzioni: chiavi `.env`/0600, selettività download, marker revisione, cache sha256, artefatti deploy verbatim, health/smoke mocked, resync idempotente + token preservato) |
| S3 | update: no-op stessa release, 1.0.0→1.0.1 con preservazione token/slots/drafter/porta + backup, rollback su compose-up fail + retry |
| S4 | download interrotto (partial rimosso, messaggio «re-run to resume») + resume |
| S5 | menù drafter: risposte tty, scelta invalida-then-valida, Enter=default, loop 4 varianti `--drafter`, variante bogus |
| S6 | tty: nessun tty ⇒ die con remediation; `/dev/null` (EOF) ⇒ default; bind LAN con token generato; key file vuoto ⇒ rc=1 |
| S7 | errori d'uso (rc 1/2) e input malevoli |
| S8 | collisioni porta/nome (estranea/propria), disco insufficiente, versioni sconosciute/prerelease |
| S9 | `--configure`: change, rollback, no-change |
| S10 | `--no-start`, `--check`, `--dry-run` non-mutanti (snapshot sha256 della dir) |
| S11 | valori utente vincono (porta/alias/slots), backend python3 senza jq |
| G  | gate compose con docker reale: compose repo `config -q`, `--profile` storici risolvono (info), compose deploy via install dir (porta 8123→8000), singolo servizio, nessun profile, intervallo 60s, fail-closed |

**Esito: PASS=156 FAIL=0 SKIP=0**
(`benchmarks/results/installer-20261224/inst-suite.log`).

## 6. Script storici con profile ritirati

Mantenuti come evidenza (non ri-adattati); riferimenti a
`pico-standard`/`pico-uncensored`/`pico-production` e `--profile`:
`scripts/phase7bc.sh`, `scripts/calib-7d*.sh`, `scripts/t08-slot-cycle.sh`,
`scripts/switchover-pico.sh`, `scripts/migrate-container.sh`,
`scripts/calib-7f.sh`, `scripts/calib-v3b.sh`, `tests/uncensored/
test-uncensored.sh` (e analoghi). Annotati nell'header del compose repo;
`make up PROFILE=…` continua a essere accettato (PROFILE ignorato). Adattare prima
di un ri-run.

## 7. Test live GPU (mutex)

Finestra: container di produzione `efestoai-thor-qwen4` (1.0.1, :8000, 8
slot) lasciato in esecuzione; vLLM `qwen4` exited; mutex OK. Install live
in `/tmp/efestoai-live` con models symlinkati al checkout principale
(`models/` → `/home/odino/git/pico-qwen4/models`, marker `.pico-revision`
accettati — NB: i symlink per-singolo-modello non risolvono DENTRO il
container; il symlink dell'intero directory sì, perché il bind mount
risolve il sorgente sull'host): `--slots 4 --drafter agentic-fp8 --port
8010 --non-interactive -y`, immagine `1.0.1@sha256:438b0a05…` già presente.
Esiti in §7.1 (evidenze `live-install*.log`).

### 7.1 Esiti

- **Run 1** (`live-install-run1.log`): preflight ok (warn atteso: container
  di produzione in esecuzione), immagine presente, `.env` 0600 con token
  generato, **verifica sha256 completa dei pesi superata** (44.56 GiB =
  base NVFP4 43.70 + LoRA 0.13 + DFlash2-Agent 0.74, totali del manifest;
  marker `.installer-revision` scritti),
  `compose up` ok (network + container `efestoai-qwen4` creati), ma
  health wait ⇒ `unhealthy`: l'entrypoint riportava «model directory not
  found: /models/Qwen4-35B-A3B-NVFP4» — causa: symlink per-singolo-modello
  con target assoluto host, non risolvibile dentro il container (il bind
  mount risolve il sorgente `/tmp/efestoai-live/models` sull'host ma NON i
  symlink interni). RC=1.
- **Run 2** (`live-install-run2.log`, RC=**0**): stesso comando dopo aver
  sostituito i symlink per-modello con un unico symlink della intera
  `models/`. L'installer rileva l'installazione legacy del run 1 («legacy
  install detected — adopting and migrating»), preflight ok (stesso warn
  atteso), immagine presente, **token preservato**, sha256 dei 3 modelli
  riverificati dai marker, `compose up` → health. Timeline del container:
  pesi letti in **53.55 s** (cold read, 21.34 GiB, dense=fp8, dflash2=on,
  vision=on, ablate=26L); il warmup cuBLASLt (autotune dei plan FP8/NVFP4/
  BF16 + QSA/NVFP4 ~1000 plan) è durato **8 min 42 s** sotto contention GPU
  (motore di produzione 8 slot attivo + traffico) ⇒ `Engine ready: 4 slots
  x 262144 ctx (kv=fp8, vision=bf16-vit, ckpts=2+4, slots=12.50 GiB), GPU
  free=16.01 / 122.74 GiB` e health `healthy` a ~9 min 37 s dall'avvio —
  oltre il `start_period` di 480 s ma **assorbito dalla deadline 1025 s** di
  `wait_healthy` dell'installer (nessun falso negativo). NB: il container
  del run 2 è stato smontato senza salvare `docker logs`; i numeri di
  timeline/quota di quel run sono stati catturati al momento (53.55 s,
  8 min 42 s, `GPU free=16.01`) e **il log container persistito è quello
  del run 4** (`live-install-container.log`, stessa configurazione).
- **Run 3** (`live-install-run3.log`, RC=1): fresh install in
  `/tmp/efestoai-live3` con models come **file reali** (nessun symlink) per
  esercitare il percorso di download vero: 44.56 GiB da HF a ~106 MB/s
  (curl `-fL --retry 3 -C -`), poi fallimento sui relpath **nested**:
  `Qwen4-35B-A3B-NVFP4/tokenizer-compat/chat_template.jinja` — la directory
  padre non veniva creata ⇒ `curl: (23) Failure writing output` ⇒ die
  «download failed (partial removed; re-run to resume)». Bug trovato dal
  test live (fix #4, §2): `mkdir -p "$(dirname "$dest")"` prima del curl;
  regressione coperta dalla suite (fixture `tokenizer-compat/chat-template.jinja`
  nel modello base, selettività S2 = 8 fetch).
- **Run 4** (`live-install-run4.log`, RC=**0**): resume della stessa dir
  dopo il fix — i 5 file `tokenizer-compat/` scaricati, sha256 **riverificati
  per intero** sui 3 modelli (la cache `.installer-sha256` non era stata
  scritta dal run 3 fallito: re-hash completo dei 44 GiB), `compose up` ⇒
  health. Timeline del container (persistita in `live-install-container.log`,
  `docker logs --timestamps`): pesi letti in **17.71 s** (NVMe warm dopo il
  download; 21.34 GiB, dense=fp8, dflash2=on, vision=on, ablate=26L);
  warmup cuBLASLt **3 min 42 s** (contesa GPU minore del run 2) ⇒
  `Engine ready: 4 slots x 262144 ctx (kv=fp8, vision=bf16-vit, ckpts=2+4,
  slots=12.50 GiB, l2_ram=0.00 GiB), GPU free=17.90 / 122.74 GiB` e serving
  su :8000 (map host 8010), container `healthy`.
- Smoke dell'installer (run 2 e run 4): `/health` ok; `/v1/models` serve
  `qwen4`; OpenAI `/v1/chat/completions` ok; Anthropic `/v1/messages` ok.
- Smoke manuale con il token generato (da `.env` 0600), persistito in
  `live-smoke.log` (run 4): `/health` → `{"status":"ok","version":"0.12.0-cpp",…,"api_key":true}`;
  `/v1/models` → `qwen4`; chat completion OpenAI ok (superficie
  `reasoning_content` presente); `/v1/messages` Anthropic ok (blocco
  `thinking`); **senza token ⇒ 401**.
- Gauge verificato: summary dell'installer «slots: 4 x 262144 ctx
  (~33.84 GiB GPU-subtotal, measured)» coerente con la riga «Engine ready»
  persistita (21.34 pesi + 12.50 slot = 33.84 GiB).
- Cleanup: `docker compose down` + rimozione dir in `/tmp/efestoai-live`
  (run 1–2) e `/tmp/efestoai-live3` (run 3–4); i marker
  `.installer-revision`/`.installer-sha256` restano nel checkout principale
  `models/` (non tracciati; la cache sha256 accelera i run successivi).
  Container di produzione `efestoai-thor-qwen4` intatto (:8000, 8 slot,
  healthy per tutta la finestra).

## 8. Limitazioni

- La suite usa mock: il **pull reale** dell'immagine e la **verifica sha256
  dei pesi (44.56 GiB)** sono coperti solo dal test live (§7); i tempi di
  load cold sono coperti da `start_period=480s` (misura T06).
- **Slot**: l'install live ha testato **4 × 262144**; gli **8 slot custom**
  poggiano sulle evidenze storiche T08/T10 (matrice slot e preset di
  produzione validato, 322.0/324.5 tok/s delle campagne 7U-B/7UB-RIF), non
  su un install installer live a 8 slot.
- Un **secondo motore in contention GPU** gonfia il warmup cuBLASLt: 8 min
  42 s misurati col container di produzione attivo (§7.1) — oltre il
  `start_period` di 480 s ma entro la deadline 1025 s di `wait_healthy`.
  Su macchina dedicata il warmup è di secondi (produzione: health ~6 s).
- `install.sh` non invoca `gpu-mutex.sh` (è un artefatto Makefile): la
  coesistenza con il container di produzione è gestita dal warn di
  preflight (memoria unificata condivisa, nessun service esterno fermato).
- La modalità raw (`curl | bash`) richiede che il manifest su `main` sia
  aggiornato **insieme** al pin `MANIFEST_SHA256` in `install.sh`
  (checklist §3).
- Nel worktree il submodule non è compilato: `scripts/verify-pins.sh` della
  CI va con `--offline` (o l'annotazione nel report resta).
- Il worktree non ha `.env` locale: i gate compose della CI usano
  `.env.example` + un `.env` sintetico completo (fail-closed testato).
- Install live con models symlinkati: la verifica sha256 ha riscritto i
  marker nel checkout principale (accettato per il test; in produzione i
  pesi si scaricano nel proprio `models/`).

## 9. Cosa guardare al verificatore

1. I tre fix `2270e01` (EOF tty, project-name default, change-detection di
   `--configure`) — sono comportamenti di install.sh trovati dalla suite.
2. Il fallback nested `EFESTOAI_* :- PICO_* :- default` del compose repo:
   verificare che un `.env` legacy (solo `PICO_*`) renderizzi identicamente
   al preset (la suite lo copre via G con `.env.example`).
3. `MANIFEST_SHA256` / `compose_sha256` allineati (§3) e la fail-closed del
   compose deploy (senza `EFESTOAI_IMAGE` ⇒ render fallito).
4. La preservazione dei marker `.pico-revision` (adozione di
   `download-models.sh`) senza riscrittura dei pesi.
5. I pin del README (tabella immagini 1.0.1/1.0.0) vs CHANGELOG/evidenze.
6. Il fix dei relpath nested (§2 fix 4): `mkdir -p "$(dirname "$dest")"` in
   `ensure_model` + fixture `tokenizer-compat/chat-template.jinja` nella
   suite (selettività S2 = 8 fetch) — il percorso di download vero è
   coperto dal live run 3/4 (§7.1).
7. L'adozione legacy (§2 bullet «Adozione legacy»): il tag `PICO_IMAGE`
   catturato è informativo; l'immagine è sempre risolta dal manifest
   (digest-pin della release stable) — comportamento voluto, annotato anche
   come commento in `adopt_legacy_install`.
