# T02 — Verifica indipendente (Epic #1, issue #3)

Verificatore: agente differente dall'implementatore `impl-t02` (nessun codice
implementato in questa sessione). Data: 2026-12-23. Worktree
`/home/odino/git/wt-consolidation/t02`, branch `consolidation/t02`,
HEAD verificato `bc6505c` (base main `c920cca`). Repo
`xcesco/efestoai-thor-qwen4`. Nessun up/down/restart eseguito: servizio attivo
`pico-qwen4` non toccato (solo `config`, `make -n`, probe read-only e un
`.env` temporaneo rimosso subito dopo).

## Criteri di accettazione (issue #3) — uno per uno

| Criterio | Esito | Evidenza |
|---|---|---|
| (a) `docker compose config` coerente su tutti i profili; nessuna modifica alle ottimizzazioni kernel/quantizzazione | **OK** | rc=0 su `--profile standard/uncensored/production` e su `docker-compose.mutex.yml` (§ test 1). Valori renderizzati identici tra profili tranne `PICO_LORA_DIR` (atteso: `""` in standard, LoRA in uncensored/production). Diff `c920cca..bc6505c`: nessun tocco a `upstream/`, `patches/`, slot/ctx/dtype in compose (`PICO_MAX_SLOTS=8`, `PICO_MAX_CONTEXT=262144`, `fp8`/`fp8` invariati), nessun knob kernel/quantizzazione modificato. |
| (b) Test/comandi riproducibili documentati | **OK** | Report implementatore §«Comandi di test ed esiti reali»: comandi con esiti; tutti i comandi chiave **ripprodotti** dal verificatore (§ sotto) con esiti coincidenti. |
| (c) Report `reports/consolidation-1.0.0/T02.md` con SHA, esito, evidenze, rischi, blocker | **OK** | File presente (commit `bc6505c`): tabella SHA (base `c920cca`, 4 commit codice/docs + report), modifiche per file, verifica PLE cache e mapping porte, 8 slot configurati vs capacità dimostrata, comandi+esiti, 5 rischi, blocker (nessuno), note T05/T06/T10/T12. In **italiano** (come da AGENTS.md). |

Vincoli Epic: `make up` default **production** con PORT/HOST da `.env`
(fallback espliciti 8000/127.0.0.1); compose/Dockerfile porta progetto **8000**
e alias **`qwen4`** di default; `configs/engine-defaults.yaml` e
`.env.example` allineati al preset production (8 slot × 262144, fp8/fp8, LoRA
Uncensored, DFlash2-Agent, vision on, upstream v0.12.0); PLE cache: compose
default 2048, `.env` locale Odino 512, production non pinna il knob.
**Tutti OK** (evidenze sotto). README in inglese nella parte toccata
(commit `381d89e`: snippet `:-8000`, quick start, nota Profiles — tutto in
inglese); report in italiano. Nessun segreto nel diff (solo riferimenti a
`PICO_API_KEY`, nessun valore); nessun `1.0.1`; nessun nome obsoleto
reintrodotto operative (i residui `pico-qwen4`/`8030`/`qwen4-35b-a3b` nel diff
sono commenti esplicativi o testo del report).

## Test riprodotti dal verificatore (esiti reali)

```bash
# 1. Coerenza compose (worktree t02, senza .env)
for p in standard uncensored production; do
  docker compose --profile $p config -q; echo rc=$?
done
#   -> rc=0 per tutti e 3 i profili
docker compose -f docker-compose.mutex.yml config -q   # -> rc=0

docker compose --profile production config | grep <chiavi>
#   -> container_name: efestoai-thor-qwen4 (identico su tutti i profili)
#      image: efestoai-thor-qwen4:runtime · volume ./models -> /models:ro
#      healthcheck: curl -fsS http://127.0.0.1:8000/health
#      PICO_ALIAS: qwen4 · PICO_MAX_SLOTS: "8" · PICO_MAX_CONTEXT: "262144"
#      PICO_DENSE_DTYPE: fp8 · PICO_KV_DTYPE: fp8
#      PICO_LORA_DIR: /models/Qwen4-35B-A3B-Uncensored-LoRA
#      PICO_DFLASH2_DIR: /models/Qwen4-35B-A3B-DFlash2-Agent
#      PICO_MODEL_DIR: /models/Qwen4-35B-A3B-NVFP4
#      PICO_PLE_CACHE_MB: "2048" · PICO_PORT: "8000"
#      published: "8000" · target: 8000
#   standard   -> PICO_LORA_DIR: ""                        (atteso)
#   uncensored-> PICO_LORA_DIR: …Uncensored-LoRA           (atteso)
# Mutex: docker-compose.mutex.yml -> watcher container_name pico-mutex,
#   GPU_MUTEX_PICO_CONTAINER: efestoai-thor-qwen4 (default del file).
```

```bash
# 2. Makefile dry-run
make -n up                        # -> PICO_PORT=8000 PICO_HOST=127.0.0.1
                                   #    docker compose --profile production up -d
                                   #    echo "Service [production]: http://127.0.0.1:8000/"
make -n up PROFILE=standard       # -> --profile standard up -d          (override OK)
make -n up PORT=9000 HOST=10.0.0.5
                                  # -> PICO_PORT=9000 PICO_HOST=10.0.0.5  (CLI vince)
# .env Odino simulato (PICO_PORT=8000, PICO_BIND=0.0.0.0) temporaneo:
make -n up                        # -> PICO_PORT=8000 PICO_HOST=0.0.0.0
                                   #    echo "… http://0.0.0.0:8000/"  (HOST = bind reale)
make help | grep ' up '           # -> "… default production) on $(HOST):$(PORT)"
```

Nota (atteso, già documentata nel report implementatore e in T01-verifica):
nel worktree **non c'è `.env`** (PICO_API_KEY vive solo nel repo principale),
quindi i test compose/make usano i default del file (8000/127.0.0.1) — non una
regressione. `make help` stampa `$(HOST):$(PORT)` letterale nel testo:
comportamento preesistente del target help (il recipe `up` espande correttamente,
come mostra `make -n up` sopra).

```bash
# 3. Parse YAML
python3 -I -c "import yaml; yaml.safe_load(open('docker-compose.yml'))"
python3 -I -c "import yaml; yaml.safe_load(open('configs/engine-defaults.yaml'))"
#   -> entrambi OK; valori chiave engine-defaults:
#      slots=8 ctx=262144 dense=fp8 kv=fp8 ple=512
#      port=8000 alias=qwen4 host=0.0.0.0
#      lora=models/Qwen4-35B-A3B-Uncensored-LoRA
#      upstream=v0.12.0 (6b747da37d307580f82c409b106fa0ce4ee23f9a)
```

```bash
# 4. bash -n / py_compile: NON APPLICABILI (verificato)
git diff --name-only c920cca..bc6505c
#   -> .env.example, Dockerfile, Makefile, README.md,
#      configs/engine-defaults.yaml, docker-compose.yml,
#      reports/consolidation-1.0.0/T02.md
#      Nessun .sh né .py toccato: la sintassi Makefile è coperta da
#      `make -n`/`make help`, quella YAML da yaml.safe_load (punto 3).
```

```bash
# 5. Diff: segreti, nomi obsoleti, ottimizzazioni
git diff c920cca..bc6505c | grep -inE 'PICO_API_KEY|api_key|1\.0\.1'
#   -> solo riferimenti (engine-defaults.yaml: «authenticated via PICO_API_KEY
#      (.env, never committed)»; report: output di test). Nessun valore segreto.
#      Nessun 1.0.1.
git diff … | grep '^\+' | grep -E 'pico-qwen4|qwen4-35b-a3b|8030'
#   -> tutti i match sono commenti esplicativi («pre-switchover 8030 retired»)
#      o testo del report (nome container attivo legacy, note migrazione).
#      Nessun nome obsoleto reintrodotto in valori operativi.
#   Ottimizzazioni invariate: compose diff non tocca slots/ctx/dtype/LoRA/
#   DFlash2/vision/knobs GDN; engine-defaults dense/kv dtype fp8 invariato.
```

```bash
# 6. PLE cache e 8 slot (claim dell'implementatore)
#    Repo: engine-defaults ple=512 (verificato al punto 3) e compose default
#    PICO_PLE_CACHE_MB=2048 (punto 1); .env.example: 2048 + nota che production
#    non pinna il knob e che il .env locale Odino pinna 512. Coerente.
#    Live (riletto report + ri-probato read-only):
docker inspect pico-qwen4 --format '{{range .Config.Env}}{{println .}}{{end}}' \
  | grep -E 'PLE|PORT|ALIAS|SLOTS|CONTEXT'
#   -> PICO_PLE_CACHE_MB=512 · PICO_PORT=8000 · PICO_ALIAS=qwen4
#      PICO_MAX_SLOTS=8 · PICO_MAX_CONTEXT=262144
curl -s http://127.0.0.1:8000/metrics | grep -E 'max_slots |max_context_tokens|kv_cache'
#   -> pico_qwen4_max_slots 8 · pico_qwen4_max_context_tokens 262144
#      vllm:cache_config_info{model_name="qwen4",kv_cache_size_tokens="2097152"}
#      (= 8 × 262144) · pico_qwen4_info{model="qwen4",max_context="262144",max_slots="8"}
```

```bash
# 7. Servizio attivo intatto (read-only)
docker ps   # -> pico-qwen4  Up 3 hours (healthy)  0.0.0.0:8000->8000/tcp, 8030/tcp
curl -s http://127.0.0.1:8000/health
#   -> {"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}
```

```bash
# 8. Regressioni
make test-github-workflow   # -> github-workflow tests: PASS=96 FAIL=0
git status --short          # -> pulito
```

## Divergenze dal report implementatore

Nessuna divergenza sostanziale. Osservazioni minori (non fail):

1. `make help` mostra `$(HOST):$(PORT)` letterale nella riga del target `up`
   (preesistente: anche prima del diff era così; il recipe `up` espande
   correttamente, verificato con `make -n`). Non introdotto da T02.
2. Nel worktree manca `.env`: i test mostrano i default del file (8000 /
   127.0.0.1) invece dei valori Odino (8000 / 0.0.0.0). L'implementatore lo
   documenta; il verificatore ha riprodotto il caso con `.env` simulato
   (HOST=0.0.0.0, URL coerente alla bind reale) e rimosso il file subito dopo.
3. I residui `:-8030` negli script calibrazione storici e l'`EXPOSE 8030` del
   container attivo (build vecchia) sono già risks #2/#3 del report
   implementatore, rinviati a T06. Confermati inerti su Odino (`.env` → 8000;
   il mapping compose prevail su EXPOSE: `docker ps` mostra
   `0.0.0.0:8000->8000/tcp`).

## Esito complessivo

**PASS** — tutti e 3 i criteri di accettazione verificati con test riprodotti
(esiti reali coincidenti con il report implementatore); vincoli Epic rispettati
(default production, porta 8000, alias `qwen4`, 8 slot × 262144, fp8/fp8, LoRA
Uncensored, DFlash2-Agent, vision on, upstream v0.12.0, PLE coerente
2048/512); ottimizzazioni kernel/quantizzazione non toccate; nessun segreto,
nessun nome obsoleto operativo; servizio attivo `pico-qwen4` running+healthy
su `0.0.0.0:8000` non toccato; `make test-github-workflow` PASS=96 FAIL=0;
worktree pulito. Issue #3 non chiusa (passo separato autorizzato).