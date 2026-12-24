# T10 — Verifica indipendente (Epic #1, issue #11)

Verificatore: agente differente da quello implementatore (protocollo
github-workflow, completamento ≠ verifica). Data: 2026-12-23 (~20:08Z).
Worktree `/home/odino/git/wt-consolidation/t10`, branch `consolidation/t10`,
base `f8d4ccb`, HEAD verificato `8edf2d3` (8 commit su base: `0d8fa42`
AGENTS.md, `5de0404` README, `b0ae833` .env.example, `2abc12a`
guida/ROADMAP/CHANGELOG, `fd7a93c` dashboard, `aef6425` README nota rebuild,
`7c8a877` evidenze, `8edf2d3` report `T10.md`). Worktree pulito prima del
commit di questa verifica (`git status --porcelain` vuoto).

Metodo: lettura criteri da GitHub (`gh issue view 11`), ispezione del diff
completo `f8d4ccb..HEAD --stat` e dei file documentali toccati, **riesecuzione
autonoma** dei comandi documentati (compose config ×4, make -n ×3, make help,
doctor.sh, curl live, Hub API, make test-github-workflow, py_compile),
confronto delle evidenze incluse in un commit (`benchmarks/results/t10-20261223-195744Z/`)
contro i log grezzi e lo stato del servizio in esecuzione, controlli trasversali (segreti, lingua,
upstream intatto, report di altri task non toccati).

## Esito per criterio di accettazione (issue #11)

| # | Criterio | Esito | Comandi / evidenze |
|---|---|---|---|
| 1 | Documentazione verificata contro configurazione effettiva e risultati | **PASS** | Ogni claim ricampionato in autonomia (tabella sotto): compose `config` per i 3 profili + mutex rc=0 e valori identici alle evidenze; live `/health` `0.12.0-cpp` alias `qwen4` 8 slot/262144; Hub `object not found` per `xcesco/efestoai-thor-qwen4` e tag `qwen4-v1.0.0` presente; submodule `6b747da` (v0.12.0) nel checkout principale; `engine-defaults.yaml` coerente; Makefile dry-run coerente; nessun segreto, nessun termine cinese, README inglese / docs italiane. |
| 2 | Test e comandi riproducibili documentati | **PASS** | Tutti i comandi della sezione «Comandi riproducibili» di `T10.md` rieseguiti dal verificatore con esito identico (sotto). Quick start README: i 13 target citati esistono tutti nel Makefile (`make help`). Regressione `make test-github-workflow` **PASS=96 FAIL=0** (rieseguita). `py_compile scripts/make-dashboard.py` OK. |
| 3 | Report `reports/consolidation-1.0.0/T10.md` con SHA, esito, evidenze, rischi, blocker | **PASS** | File presente (207 righe, italiano): tabella SHA base + 7 commit + report — SHA conferiti da `git log --oneline f8d4ccb..HEAD` (identici, nell'ordine); esito per criterio (3× PASS); 13 claim con fonte di verifica; 5 rischi accettati documentati; blocker «Nessuno»; rinvii coerenti con la regola 5. Unica imprecisione formale: «HEAD finale | vedi `git rev-parse HEAD` nel commit del report» — indifferibile ma verificabile (HEAD = `8edf2d3`, confermato). |

## Riesecuzione autonoma (verificatore)

```bash
cd /home/odino/git/wt-consolidation/t10

# Stato vivo (read-only; servizio non toccato — nessun up/down/restart):
docker ps --filter name=efestoai-thor-qwen4
# => efestoai-thor-qwen4  d87d8b4b39ba  Up (healthy)  0.0.0.0:8000->8000/tcp
docker inspect efestoai-thor-qwen4 \
  --format 'image={{.Config.Image}} imageid={{.Image}} restart={{.HostConfig.RestartPolicy.Name}}'
# => image=efestoai-thor-qwen4:runtime imageid=sha256:d87d8b4b39ba… restart=unless-stopped
docker ps -a --filter name=qwen4   # => qwen4 Exited (0) — rollback intatto

curl -s http://127.0.0.1:8000/health
# => {"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}
curl -s http://127.0.0.1:8000/metrics | grep pico_qwen4_info
# => pico_qwen4_info{model="qwen4",max_context="262144",max_slots="8"} 1

KEY=$(sed -n 's/^PICO_API_KEY=//p' /home/odino/git/pico-qwen4/.env | head -1)   # len 37, mai echoed
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8000/v1/models                       # 401
curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/v1/models   # 200
curl -s -o /dev/null -w '%{http_code}\n' -H "x-api-key: $KEY" http://127.0.0.1:8000/status     # 200

# Compose (worktree SENZA .env = default repo, come nelle evidenze):
for p in production standard uncensored; do docker compose --profile $p config >/dev/null; echo "rc=$?"; done
# => rc=0 ×3; grep sui valori: container_name efestoai-thor-qwen4, image :runtime,
#    PICO_ALIAS qwen4, 8 slot, 262144 ctx, fp8/fp8, LoRA solo per profilo,
#    PLE 2048, published 8000, host_ip 127.0.0.1 (default sicuro T07), start_period 480s
docker compose -f docker-compose.yml -f docker-compose.mutex.yml config >/dev/null   # rc=0

# Makefile:
make -n up                    # => PICO_PORT=8000 PICO_HOST=127.0.0.1 … --profile production (default T02)
make -n up PROFILE=standard   # => --profile standard (override)
make -n up PORT=9000 HOST=10.0.0.5   # => PICO_PORT=9000 PICO_HOST=10.0.0.5 (CLI vince)
make help                     # => tutti i 13 target del Quick start README presenti

# Hub / regressioni / sintassi:
curl -s 'https://hub.docker.com/v2/repositories/xcesco/efestoai-thor-qwen4/'   # => object not found
curl -s 'https://hub.docker.com/v2/repositories/xcesco/efestoai-thor/tags/?name=qwen4'  # => ['qwen4-v1.0.0']
make test-github-workflow     # => PASS=96 FAIL=0
python3 -I -m py_compile scripts/make-dashboard.py   # => OK
bash scripts/doctor.sh        # => 7 ok, 1 warn, 1 fail (vedi «Anomalie»)
```

Esito: identico alle evidenze incluse in un commit in
`benchmarks/results/t10-20261223-195744Z/` (00…05). Il doctor nel worktree
segnala `models/ missing` e `PICO_API_KEY empty` attesi (il worktree non ha
né `models/` né `.env` — regola AGENTS.md «solo nel checkout principale») e
«port 8000 busy» atteso (servizio in esecuzione); non è regressione.

## Confronto claim documentali ↔ realtà

| Claim (README/AGENTS/.env.template/guida/dashboard) | Fonte reale | Esito |
|---|---|---|
| Engine upstream v0.12.0 ≠ release progetto 1.0.0 (distinguizione epic) | `git submodule status` → `6b747da… (v0.12.0)`; `/health` → `0.12.0-cpp`; tag release `1.0.0` dichiarato | OK |
| Hub: `xcesco/efestoai-thor-qwen4:1.0.0` **publish pending** (repo non esiste); pubblicato `xcesco/efestoai-thor:qwen4-v1.0.0` (stesso ID `51d5b70672bb`) | curl Hub API (entrambi i rami); `docker images` → `xcesco/efestoai-thor:qwen4-v1.0.0 51d5b70672bb` | OK |
| Container in esecuzione `efestoai-thor-qwen4` su `:runtime` = `d87d8b4b39ba`; rollback `:runtime-prev` = `51d5b70672bb`; vLLM `qwen4` Exited restart `no` | docker ps/inspect/images/ps -a | OK (vedi «Anomalie» per la drift del tag) |
| Snippet compose README (production): `${PICO_BIND:-127.0.0.1}:${PICO_PORT:-8000}`, pin 8/262144/fp8/fp8, PLE default 2048 con pin locale 512, `start_period: 480s` | `docker-compose.yml` + `docker compose config` (default: host_ip 127.0.0.1, PLE 2048, start_period 480s; con `.env` Odino simulato: host_ip 0.0.0.0 published 8000 — identico a 01-compose-config.txt) | OK |
| `.env.example`: `PICO_BIND` commentato (default sicuro), commenti model-dir chiariti (host-script vs compose `*_NAME`), `BENCH_RUN_ID` rimosso, nota T07 su `PICO_API_KEY` | diff `b0ae833`: esattamente questi 4 cambi; nessun consumatore di `BENCH_RUN_ID` nel repo | OK |
| AGENTS.md regole 1/2/7/8: servizio Pico production :8000, `qwen4` rollback, 8030 ritirata, bind T07, `patches/jetson-thor/` vuota, README inglese | diff `0d8fa42`; `git ls-files patches/` vuoto; CLAUDE.md/direttiva 2026-12-23 | OK |
| Guida github-workflow: `block --partial` (non `--done`), comandi `help`/`repo`/`lock-acquire`/`lock-release`, flag `--epic`/`--limitations` | grep in `scripts/github-workflow/ghw.sh`: `--partial` (L453), `--limitations` (L382), `--epic` (L339), `lock-acquire`/`lock-release` (L646-651), help/repo presenti | OK |
| Dashboard: sottotitolo v0.12.0/`6b747da` + release 1.0.0; riga «Immagine runtime corrente (T06)» = `d87d8b4b39ba` | diff `fd7a93c` su `scripts/make-dashboard.py` + `docs/dashboard.html`; `cur_img` estratto da `migrate-20261223-1855/post-migration.txt` (regex verificata: il file contiene `image: efestoai-thor-qwen4:runtime sha256:d87d8b4b39ba…`); py_compile OK | OK |
| Nota rebuild (commit `aef6425`): il container in esecuzione precede il fix entrypoint T07, la chiave resta in argv | `docker top efestoai-thor-qwen4` → cmdline PID1 con `--api-key …` (chiave effettivamente in argv, come dichiarato); build immagine `d87d8b4b39ba` 17:35Z < fix ~20:00Z | OK |
| «Comandi principali» AGENTS.md / Quick start README allineati al Makefile | `make help`: doctor/build/test-engine/models/models-check/models-list/test-model/up/test-api/benchmark/report/validate/test-security/update/update-dry/test-github-workflow/dashboard tutti presenti | OK |
| `engine-defaults.yaml` = profilo production validato | grep: 8 slot, 262144, fp8/fp8, porta 8000, alias qwen4, `upstream_ref: v0.12.0 (6b747da…)` | OK |
| ROADMAP: nota datata senza riscrittura della tabella; CHANGELOG: voce T10 | diff `2abc12a`: nota `> **Nota 2026-12-23 (Epic #1, T10)**` + voce Changed in CHANGELOG | OK |

## Evidenze incluse in un commit (7c8a877) contro log grezzi

- `00-baseline-live-state.txt`: output reali (git state con file `M` attesi,
  docker ps/inspect/images, Hub API). Il claim «runtime = d87d8b4b39ba» è
  vero **al momento della cattura** (19:57Z); vedi drift in «Anomalie».
- `01-compose-config.txt`: 4 config rc=0 con i valori che ho riestratto io
  dal `config` corrente (identici). Simulazione `.env` Odino: host_ip
  0.0.0.0 / published 8000 — coerente con il live probe.
- `02-makefile-dryrun.txt`: i 3 dry-run coincidono byte-per-byte con la mia
  riesecuzione; ritagli `make help` veritieri.
- `03-live-probe.txt`: chiave **mai echoed** (solo «key length: 37»,
  formato T07); `/health`, `/metrics` (incl. `vllm:cache_config_info`
  kv 2097152), 401/200 Bearer, 200 `x-api-key` su `/status` e
  `/health_generate` — tutti riscontrati.
- `04-grep-syntax.txt` (15 KB): grep grezzi dei pattern obsoleti
  (8030, v0.10.0, 8368e68, qwen4-35b-a3b) nei file live — le occorrenze
  residue sono tutte giustificabili (commenti «retired», storia ROADMAP/
  CHANGELOG, nota storica 7A in download-models.sh, come dichiarato in
  T10.md § «Residui storici preservati»).
- `05-dashboard.txt`: note di rigenerazione con fonte parsificata; diff
  artefatto 9 righe come da commit `fd7a93c`.
- **Nessun sintetico individuato**: ogni file ha intestazione «== … ==» con
  run-id/timestamp UTC e output nel formato grezzo dei comandi; i valori
  riscontrati dal verificatore coincidono.

## Controlli trasversali

- **Segreti**: `git grep "$KEY"` (valore reale letto dal checkout
  principale, mai scritto) su HEAD → nessun file. `PICO_API_KEY=` vuoto nel
  template. OK.
- **Lingua**: nessun carattere CJK nei file toccati dal diff (grep
  Unicode CJK su tutti i path modificati → vuoto). README inglese;
  ROADMAP/CHANGELOG/guida/dashboard/report in italiano; commenti
  `.env.example`/compose/dashboard-py in inglese. OK.
- **Upstream intatto**: il diff `f8d4ccb..HEAD` non tocca `upstream/`,
  `patches/`, `configs/`, `Makefile`, `Dockerfile`, `docker-compose.yml` —
  solo doc/config-template/evidenze/report + `scripts/make-dashboard.py` e
  `docs/dashboard.html` (sezione UI, di competenza T10). Kernel/
  quantizzazione Pico intatti. OK.
- **Altri task**: `reports/consolidation-1.0.0/baseline.md`, `T01.md`…`T07.md`
  e le loro verifiche non modificati dal diff (solo nuovo file `T10.md`).
  `docs/github-workflow.md` e `ROADMAP.md` condivisi con T01: modifiche
  minime e tematizzate (flag corretti + comandi mancanti; nota datata),
  nessuna riscrittura storica. OK.
- **Servizio**: nessun up/down/restart da T10 — il container è lo stesso
  (start 19:40Z circa, prima della finestra T10; `Up` coerente tra
  l'evidenza 19:57Z e i miei probe). OK.

## Anomalie (non blocker)

1. **Drift del tag `:runtime` durante la verifica**: a 20:03Z (dopo la
   cattura delle evidenze T10 del 19:57–19:58Z) il tag
   `efestoai-thor-qwen4:runtime` punta a `931aa9bfa151` — rebuild di un
   agente concorrente (finestra condivisa T09/T11, già anticipata dal
   rischio R-T10-3 del report T10). Il container in esecuzione continua a girare su
   `d87d8b4b39ba` (immagine ora untagged) e i claim README/dashboard
   descrivevano lo stato al commit — corretti al momento e coerenti con
   R-T10-3 («rebuild rinviata»). Da monitorare alla prossima rigenerazione
   dashboard/README.
2. **SHA report non espliciti**: T10.md rimanda a `git rev-parse HEAD`
   invece di conferire lo SHA del commit del report nell'SHA table.
   Verificato: `8edf2d3`. Formale.
3. **doctor.sh nel worktree**: models «missing», `PICO_API_KEY` vuota e
   «port 8000 busy» sono attesi (worktree senza `models/`/`.env`, servizio
   vivo) — non regressioni, ma vale la nota che `make doctor` va inteso
   nel checkout principale.

## Verdetto

**PASS** — 3 criteri su 3 soddisfatti. Documentazione e UI allineate a
configurazione effettiva, stato del servizio in esecuzione e risultati T01–T07; comandi
riproducibili rieseguiti con esito identico; evidenze reali (nessun
sintetico); rischi e rinvii documentati; nessun blocker. Le anomalie 1–3
sono di natura osservativa (drift da finestra condivisa, forma del report, semantica
doctor nel worktree) e non invalidano l'esito.