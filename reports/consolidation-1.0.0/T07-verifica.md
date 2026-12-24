# T07 — Verifica indipendente (Epic #1, issue #8)

Verificatore: agente differente da quello implementatore (protocollo
github-workflow, completamento ≠ verifica). Data: 2026-12-23.
Worktree `/home/odino/git/wt-consolidation/t07`, branch `consolidation/t07`,
base `7c56923`, HEAD verificato `7bd2abc` (5 commit: `f1a8505` script,
`bf8622a` entrypoint/doctor, `b234d56` README, `8896c08` evidenze,
`7bd2abc` report `T07.md`). Worktree pulito prima del commit di questa
verifica (nessun file spurio).

Metodo: lettura criteri da GitHub (`gh issue view 8`), ispezione del diff
completo `7c56923..HEAD`, confronto evidenze incluse in un commit contro i log grezzi,
**riesecuzione autonoma** della suite contro il servizio in esecuzione, controlli
trasversali (segreti, lingua, postura default), verifica delle claim upstream.

## Esito per criterio di accettazione (issue #8)

| # | Criterio | Esito | Comandi / evidenze |
|---|---|---|---|
| 1 | Test autenticazione positiva/negativa e compatibilità Claude Code | **PASS** | Suite `scripts/test-security.sh`: 43 PASS / 0 FAIL / 1 WARN atteso (`/v1/unload` 404). Matrice: Bearer e `x-api-key` → 200; senza chiave e chiave sbagliata → 401 su `/v1/models`, `/v1/chat/completions` (errore OpenAI `invalid_api_key`) e `/v1/messages` (errore Anthropic `authentication_error`); SSE `message_start`; `~/.claude/settings.json` (BASE_URL porta 8000, MODEL `qwen4`, TOKEN = `PICO_API_KEY`). Evidenze incluse in un commit `benchmarks/results/t07-security-20261223-201356/` verificate contro i log grezzi (sotto). |
| 2 | Test e comandi riproducibili documentati | **PASS** | `make test-security` (target + `.PHONY` verificati nel diff) e `./scripts/test-security.sh [port]`; comandi riproducibili nel report `T07.md` e nella sezione "Security defaults" del README. Rieseguito in autonomia con esito identico (sotto). |
| 3 | Report in `reports/consolidation-1.0.0/T07.md` con SHA, esito, evidenze, rischi, blocker | **PASS** | File presente (225 righe, italiano): tabella SHA base+5 commit, esito per criterio, 5 rischi, blocker nessuno, note di processo. SHA conferiti da `git log --oneline 7c56923..HEAD` e `git rev-parse HEAD`. |

## Verifica del claim "43 PASS" contro i log grezzi

- `grep -c '^\[PASS\]' summary.log` = **43**; `^\[FAIL\]` = **0**;
  `^\[WARN\]` = **1** (warn atteso: `/v1/unload` non implementato dal motore
  0.12.0-cpp — modello sempre residente, console lo nasconde).
- `matrix.log`: 33 righe, tutte `expect == got` (200/401/404 coerenti con la
  matrice auth e con `check_auth` upstream).
- I file `.body` sono output reali: es. `messages-bearer.body` contiene una
  generazione vera (`"usage":{"input_tokens":29,...,"output_tokens":8}`),
  `models-nokey.body` l'errore OpenAI, `public_metrics.body` 19926 byte di
  metriche Prometheus. Nessun risultato sintetico individuato.
- Decomposizione 43: 33 req + 2 body-check + 1 SSE + 3 settings.json +
  2 segreti + 1 default compose + 1 bind live = 43. Coerente.
- Test chiave-vuota live (`t07-emptykey-20261223-201625/`): log coerenti —
  pre-state `api_key:true` → recreate con `PICO_API_KEY=` vuoto →
  `api_key:false`, `/v1/models` 200 senza e con la vecchia chiave,
  generazione reale 1 token senza auth, bind invariato `0.0.0.0:8000`,
  cmdline PID1 senza `--api-key` → restore `api_key:true`, 401/200,
  `health=healthy`, stesso image ID `sha256:d87d8b4b39ba…` (nessuna rebuild).

## Riesecuzione autonoma (verificatore)

```bash
docker ps                      # efestoai-thor-qwen4 Up (healthy), 0.0.0.0:8000->8000/tcp
curl -fsS http://127.0.0.1:8000/health
# => {"status":"ok","version":"0.12.0-cpp","model":"qwen4","pp_stage":0,"api_key":true}
cd /home/odino/git/wt-consolidation/t07
PICO_API_KEY="$(sed -n 's/^PICO_API_KEY=//p' /home/odino/git/pico-qwen4/.env | head -1)" \
  bash scripts/test-security.sh 8000   # output: /tmp/verifica-t07-rerun.log
```

Esito: **43 pass / 0 fail / 1 warn**, exit code **0**. La `matrix.log` del
rerun è **identica** a quella inclusa in un commit (`diff` vuoto). Le due directory di
evidenza prodotte dal rerun (byproduct non inclusi in un commit) sono state rimosse
per lasciare il worktree pulito; l'output completo è in
`/tmp/verifica-t07-rerun.log`. La suite è read-only (curl HTTP) e ha
convissuto con l'eventuale campagna T08 senza conflitti.

## Controlli trasversali

| Controllo | Esito | Dettaglio |
|---|---|---|
| Nessun segreto nel repo | **PASS** | `git grep -lF "$KEY" HEAD` sul valore completo (37 char da `/home/odino/git/pico-qwen4/.env`): NONE. `.env.example` ha `PICO_API_KEY=` vuoto. Nelle evidenze compare solo il prefisso mascherato (8 char + lunghezza), documentato. |
| Nessun termine cinese | **PASS** | Check CJK (`[\x{4e00}-\x{9fff}\x{3040}-\x{30ff}]`) sui 51 file toccati da T07: nessuno. (I match CJK nel repo sono preesistenti: output dei modelli nei benchmark e un PNG.) |
| Report italiano / README inglese / codice inglese | **PASS** | `T07.md` in italiano; sezione "Security defaults" del README in inglese; commenti e identificatori in `scripts/*.sh` in inglese. |
| Chiave fuori da argv (entrypoint) | **PASS** | Il diff rimuove `OPT_ARGS+=(--api-key "$API_KEY")`; l'`exec` finale non trasmette più la chiave. Fallback upstream verificato: `upstream/.../src/main.cu:951` `std::getenv("PICO_API_KEY")` quando `hcfg.api_key` è vuoto. |
| Warning entrypoint bind senza auth | **PASS** | Logica isolata testata in 4 combinazioni: `HOST=0.0.0.0`+chiave vuota → WARNING; `HOST=127.0.0.1`+vuota → no warning; `0.0.0.0`+chiave → no; `127.0.0.1`+chiave → no. |
| Doctor sezione Security | **PASS** | Eseguito dal worktree (senza `.env`): WARN chiave vuota + OK bind default 127.0.0.1 + bind live `0.0.0.0:8000`. Evidenza inclusa in un commit dal checkout principale (con `.env`): auth ON (chiave mascherata, len 37), bind esplicito 0.0.0.0. |
| Default vs LAN coerenti col compose | **PASS** | compose: `ports: "${PICO_BIND:-127.0.0.1}:..."` e `PICO_API_KEY: ${PICO_API_KEY:-}` → default = localhost + auth off, LAN esplicita = `PICO_BIND=0.0.0.0` + chiave (autoria 2026-12-20). `compose-config.txt` del checkout senza `.env` mostra `127.0.0.1:8000:8000` + chiave vuota; bind live `0.0.0.0:8000`. README coerente. |
| Superfici admin/README | **PASS** | `/tokenize` e `/detokenize` esistono e sono dietro `check_auth` (`http_server.cpp:3712-3713, 3736-3737`); `/v1/unload` assente (404 stabile, GET e POST); `switchover-pico.sh` rifiuta chiave vuota (exit 2) — claim di esplorazione verificate. |
| `check_auth` upstream | **PASS** | `http_server.cpp:491-508`: chiave vuota → `return true` (auth disattivata); Bearer + `x-api-key` accettati; 401 con formato OpenAI/Anthropic. |

## Anomalie / limitazioni

- **A1 (accettata, documentata nel report come R-T07-1)**: il container in esecuzione
  gira ancora con l'entrypoint vecchio (cotto nell'immagine): la chiave resta
  visibile in PID1 argv (`--api-key`, masked in `inspect-proc1-cmdline.txt`)
  e via `docker inspect` (env). Il fix entrypoint è effettivo alla prossima
  rebuild. Comportamento equivalente con chiave impostata; non un blocker.
- **A2 (cosmetica)**: il warning dell'entrypoint valuta `PICO_HOST` (bind
  *dentro* il container, hardcoded `0.0.0.0` in compose), non il bind host
  `PICO_BIND` (non visibile al container). Nella postura default
  (`PICO_BIND` unset → loopback) con chiave vuota il warning scatta comunque:
  conservativo/rumoroso ma non sbagliato (il test isolato del report usava
  `PICO_HOST=127.0.0.1`, che via compose non si verifica mai).
- **A3 (cosmetica)**: il commento della sezione 9 di `test-security.sh`
  ("the entrypoint passes the key via --api-key, so it is visible here")
  descrive l'immagine viva attuale; diventerà obsoleto dopo la rebuild.
- **A4 (preesistente, R-T07-5)**: `doctor.sh` segnala FAIL "port busy" quando
  il servizio è su — comportamento non toccato da T07, confermato in rerun.
- **A5 (minori)**: `scripts/test-security.sh` termina senza newline finale;
  ogni esecuzione della suite crea una nuova `t07-security-<ts>/`
  (byproduct rimossi dal verificatore). La directory `upstream/` del worktree
  è vuota (nested repo non materializzato): le referenze upstream nel report
  sono state verificate dal checkout principale e coincidono.

## Blocker

Nessuno.

## Verdetto finale

**PASS** — i tre criteri di accettazione sono soddisfatti; il claim
"43 PASS / 0 FAIL / 1 WARN" è supportato dai log grezzi e riprodotto in
riesecuzione autonoma (matrix identica, exit 0); le anomalie A1-A5 sono
cosemetiche o già accettate e documentate dal report implementatore.