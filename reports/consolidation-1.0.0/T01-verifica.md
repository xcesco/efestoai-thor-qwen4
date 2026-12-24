# T01 — Verifica indipendente (Epic #1, issue #2)

Verificatore: agente differente dall'implementatore `impl-t01` (nessun codice
implementato in questa sessione). Data: 2026-12-23. Worktree
`/home/odino/git/wt-consolidation/t01`, branch `consolidation/t01`,
HEAD verificato `4b6d16f` (base main `630c86c`). Repo
`xcesco/efestoai-thor-qwen4`. Nessun up/down/restart eseguito: servizio attivo
non toccato.

## Criteri di accettazione (issue #2) — uno per uno

| Criterio | Esito | Evidenza |
|---|---|---|
| Nessun nome obsoleto operativo; alias `qwen4` invariato | **OK** | Grep mirato (esclusi `.git`, `upstream/`, `docs/`, `benchmarks/results/`, `reports/`, `.claude/`): nessun `container_name: pico-qwen4` operativo; `pico-qwen4-jetson-thor:runtime` e `xcesco/efestoai-thor:` presenti solo in note migrazione/retag (`.env.example:18`, `README.md:27`, header `docker-compose.yml`, `Makefile`, `gpu-mutex.sh`) e in storici (riga fase-7 `ROADMAP.md:16`, voci CHANGELOG pregresse). Residui `pico-qwen4` tutti ammessi: nomi engine Pico (binario `/opt/pico/bin/pico-qwen4`, `build/pico-qwen4`, target upstream `qwen4` in Dockerfile/test-engine/test-model/test_platform) e fallback legacy espliciti (`gpu-mutex.sh` `PICO_LEGACY`, guard `make up`). Alias: `curl :8000/health` → `"model":"qwen4"`; `.env` locale `PICO_ALIAS=qwen4`, `PICO_PORT=8000`, `PICO_BIND=0.0.0.0` intatti. |
| Test e comandi riproducibili documentati | **OK** | Report implementatore §«Comandi di test ed esiti reali»: comandi con esiti; tutti i comandi chiave sono stati **riprodotti** dal verificatore (§ sotto) con esiti coincidenti. |
| Report in `reports/consolidation-1.0.0/T01.md` con SHA, esito, evidenze, rischi e blocker | **OK** | File presente (commit `4b6d16f`): tabella SHA (base `630c86c`, 3 commit codice/docs + report), esito per file, inventario dipendenze nome container, comandi+esiti, 5 rischi, sezione Blocker (nessuno; retag/push rinviati a T06 per autorizzazione), nota T06. |

Vincoli Epic: nome/repo/Docker Hub `xcesco/efestoai-thor-qwen4` e tag `1.0.0`
(in diff; nessun `1.0.1` ovunque tranne la nota baseline «senza 1.0.1»);
container/Compose `efestoai-thor-qwen4` (`container_name` e `name:` in
`docker-compose.yml`); immagine locale `efestoai-thor-qwen4:runtime` (default
`PICO_IMAGE:-` in compose, Dockerfile, test scripts); alias `qwen4`, porta
8000, compatibilità Claude Code/OpenAI invariati (nessun env/route toccato);
kernel Pico/quantizzazione non alterati (nessuna modifica a `upstream/`,
`patches/`, `configs/` se non header commento); storici preservati
(`git diff --stat main..consolidation/t01 -- docs/ benchmarks/results/
reports/consolidation-1.0.0/baseline.md` → vuoto; voci CHANGELOG pregresse
intatte); nessun segreto nel diff (solo riferimenti `$PICO_API_KEY`, nessun
valore). **Tutti OK.**

## Test riprodotti dal verificatore (esiti reali)

```bash
# 1. Sintassi (worktree)
for f in scripts/*.sh tests/platform/test_platform.sh; do bash -n "$f"; done
#   -> OK, nessun fail
python3 -I -m py_compile scripts/make-dashboard.py \
  benchmarks/runner/bench_runner.py tests/{api,agentic,stability,uncensored}/test_*_suite.py
#   -> OK

# 2. Compose (4 config)
docker compose --profile standard config     # rc=0
docker compose --profile uncensored config   # rc=0
docker compose --profile production config   # rc=0
docker compose -f docker-compose.mutex.yml config  # rc=0
```

Coerenza su tutti e 3 i profili (da output renderizzato): stesso
`container_name: efestoai-thor-qwen4`, stessa immagine default
`efestoai-thor-qwen4:runtime`, stesso volume `./models` → target `/models`,
stesso healthcheck (`curl .../health`, interval 30s, retries 5, start_period
2m); differenze solo attese per profilo (`PICO_LORA_DIR` assente in standard,
presente in uncensored/production). Porta `8030` perché il worktree non ha
`.env` locale (default compose; su Odino `.env` fissa `PICO_PORT=8000`) —
comportamento preesistente documentato nel Makefile, non regressione. Mutex:
`GPU_MUTEX_PICO_CONTAINER: efestoai-thor-qwen4`, watcher `pico-mutex` invariato.

```bash
make test-github-workflow   # -> github-workflow tests: PASS=96 FAIL=0  (nessuna regressione)

make -n up PROFILE=production  # rc=0; recipe con doppio inspect (nuovo efestoai-thor-qwen4 + legacy pico-qwen4) presente
./scripts/gpu-mutex.sh status  # -> vLLM 'qwen4': exited / Pico 'pico-qwen4': running / Watcher 'pico-mutex': missing  (rc=0)
DRY_RUN=1 ./scripts/gpu-mutex.sh watch-once  # -> rc=0, nessun conflitto
```

Il fallback legacy di `gpu-mutex.sh` è posato **prima** della dispatch dei
subcommand (`status`/`ensure-pico-exclusive`/`restore-qwen4`/`watch-once`/
`watch`): copre tutti i paths, non solo `status`. Verificato live: risolve il
container legacy `pico-qwen4: running` mentre il nuovo nome non esiste.

## Regressione servizio in esecuzione (read-only)

- `docker inspect pico-qwen4`: state=running, health=**healthy**,
  project=`pico-qwen4`, service=`pico-production`,
  image=`pico-qwen4-jetson-thor:runtime`, ports `0.0.0.0:8000->8000/tcp`.
- `docker ps`: `pico-qwen4  Up 2 hours (healthy)  0.0.0.0:8000->8000/tcp`.
- `curl -s http://127.0.0.1:8000/health` →
  `{"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}`.
- `.env` locale (main): `PICO_PORT=8000`, `PICO_ALIAS=qwen4`, `PICO_BIND=0.0.0.0`
  intatti. Il container attivo appartiene al vecchio progetto compose
  (label verificata) — coerente con il rischio #1 del report implementatore
  (a T06 il down deve usare `-p pico-qwen4`).
- Immagini host: `efestoai-thor-qwen4:runtime` **non ancora taggato** (atteso:
  retag rinviato a T06, rischio #2 del report); `pico-qwen4-jetson-thor:runtime`
  e `xcesco/efestoai-thor:qwen4-v1.0.0` presenti, stesso ID `51d5b70672bb`
  (coerente con baseline).

## Issue e workflow

- Issue #2: `state=open`, label `ai:completed` — **non chiusa** (corretto:
  chiusura = passo separato autorizzato).
- Verifica indipendente da agente differente: soddisfatta (questo report).

## Divergenze dal report implementatore

Nessuna divergenza sostanziale. Osservazioni minori (non fail):

1. Gli script calibrazione (`calib-7d.sh`, `calib-7f.sh`, `calib-7d-prof.sh`,
   `phase7bc.sh`) e `test-uncensored.sh` usano solo il nome nuovo **senza**
   fallback legacy: in finestra di migrazione ispezionano un container
   inesistente (`PREV_PROFILE`/`TAG` degradano a vuoto/`unknown`). Inoffensivo
   (gli script gestiscono loro il compose down/up e il restore), ma il report
   implementatore cita il fallback solo per `gpu-mutex.sh` e `make up`;
   l'inventario elenca comunque i calib come «→ nuovo nome». Da rimozione
   fallback a T06 come documentato.
2. `docs/dashboard.html` non rigenerato (scelta deliberata documentata:
   artefatto = evidenza; rigenerazione = `make dashboard` esplicito).
   Accettato.
3. Nel worktree manca `.env`: i test compose mostrano porta 8030 (default).
   Documentato dall'implementatore; su Odino il servizio attivo resta :8000.

## Esito complessivo

**PASS** — tutti e 3 i criteri di accettazione verificati con test riprodotti
(esiti reali coincidenti con il report implementatore); vincoli Epic rispettati
(nessun nome obsoleto operativo, alias/porta/compatibilità intatti, storici
preservati, nessun segreto, nessuna 1.0.1); servizio attivo `pico-qwen4`
running+healthy su `0.0.0.0:8000` non toccato; issue #2 aperta. Rischi residui
(retag/push a T06, progetto compose del container attivo) correttamente identificati e
documentati, coperti dalla procedura T06 nel report.