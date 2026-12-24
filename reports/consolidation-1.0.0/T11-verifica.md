# T11 — Verifica indipendente (Epic #1, issue #12)

Verificatore: agente differente da quello implementatore (protocollo
github-workflow, completamento ≠ verifica). Data: 2026-12-23.
Worktree `/home/odino/git/wt-consolidation/t11`, branch `consolidation/t11`,
base `f8d4ccb` (merge T07), HEAD verificato `bd9044c` (9 commit: `0a6b6eb`
pin digest+OCI, `e38ef92` verify-pins.sh+test-ci.sh, `504cbae` Makefile
build pin + target test-ci/verify-pins, `71a7bab` patches/jetson-thor
tracked, `3c45c23` fix `make build --profile production`, `5fb0d94` README,
`cd5659c` evidenze, `8a34656` report `T11.md`, `bd9044c` fix verify-pins
WARN). Worktree pulito prima del commit di questa verifica.

Metodo: lettura criteri da GitHub (`gh issue view 12`), diff completo
`f8d4ccb..HEAD` + ispezione Dockerfile/Makefile/docker-compose/scripts,
**riesecuzione autonoma** di `verify-pins.sh` e `test-ci.sh` (leggeri su
GPU: nessuna rebuild, nessuna campagna benchmark), inspect dell'immagine
costruita e del manifest remoto, confronto evidenze incluse in un commit contro i
log grezzi, preview del merge contro `main` avanzato (T08 `48be181`,
T10 `3284bec`). Il servizio in esecuzione `efestoai-thor-qwen4` non è stato
toccato (container `d87d8b4b39ba`, healthy, verificato dopo la verifica).

## Esito per criterio di accettazione (issue #12)

| # | Criterio | Esito | Comandi / evidenze |
|---|---|---|---|
| 1 | Build tracciabile, CI PASS, digest remoto distinto da image ID | **PASS** | Pin verificati EFFETTIVAMENTE (non solo dichiarati): `scripts/verify-pins.sh` confronta il gitlink del superproject (`git ls-tree HEAD upstream/pico-thor-qwen4`), HEAD del submodule, risoluzione del tag v0.12.0, default `ARG PICO_REF` nel Dockerfile e i tre digest base image (grep nel Dockerfile + nuova risoluzione best-effort dei registry via `docker buildx imagetools inspect`). `make build` esegue verify-pins prima di buildare e inietta `PICO_SHA`/`BUILD_SHA` reali. Label OCI presenti nell'immagine (`docker image inspect efestoai-thor-qwen4:runtime`: revision `3c45c23…`, upstream-ref v0.12.0, upstream-revision `6b747da…`, version 1.0.0, source GitHub — identiche a `image-labels.json` incluso in un commit). `make test-ci` PASS=7 FAIL=0. Digest remoto ≠ image ID locale: index remoto `sha256:51d5b70672bb…`, manifest arm64 `sha256:32eb41bc101d…`; image ID locale della build T11 `sha256:931aa9bfa151…`; la release pullata (`:runtime-prev`) ha ID `51d5b706…` (containerd image store) — distinzione documentata in `remote-vs-local-digest.txt` e confermata al re-run del verificatore. |
| 2 | Test e comandi riproducibili documentati | **PASS** | Sezione README "Reproducible build & CI" (inglese): comandi `make build`, `make test-ci`, `make verify-pins`, `docker image inspect … --format '{{json .Config.Labels}}'`; target in `make help` (`.PHONY` verificato nel diff). Rieseguiti in autonomia con esito identico (sotto). Fix `3c45c23` verificato: `docker compose config --services` senza profilo → **lista vuota** (il no-op precedente è reale: i 3 servizi esistono solo nei profili `standard`/`uncensored`/`production`); `make build` ora usa `--profile production`. |
| 3 | Report in `reports/consolidation-1.0.0/T11.md` con SHA, esito, evidenze, rischi, blocker | **PASS** | File presente (215 righe, italiano): tabella SHA base + 9 commit, inventario build system prima/dopo, modifiche per file, esito per criterio, 5 evidenze, 5 rischi (R-T11-1…5), blocker nessuno. SHA conferiti da `git log --oneline f8d4ccb..HEAD`. |

## Riesecuzione autonoma (verificatore)

```bash
cd /home/odino/git/wt-consolidation/t11
bash scripts/verify-pins.sh   # + bash scripts/test-ci.sh
# output completo: /tmp/verifica-t11-rerun.log
```

Esiti del rerun (2026-12-23T21:13+01:00):

- `verify-pins`: **PASS=9 FAIL=0 SKIP=0 WARN=1**, exit 0. Il WARN è
  `registry tag python:3.12-slim moved: now sha256:df5f432e… (pinned
  sha256:d3483490…)` — esattamente il drift già documentato nel report
  (R-T11-5) e la ragione del fix `bd9044c` (mismatch registry = WARN, non
  FAIL: la garanzia di riproducibilità è il digest nel `FROM`, check 4).
  Le evidenze incluse in un commit (`verify-pins.log`) mostravano 10/10 PASS al
  momento della build, prima che il tag driftasse: coerente, non
  sintetico.
- `test-ci`: **PASS=7 FAIL=0**, exit 0 — identico a `test-ci.log`
  incluso in un commit: verify-pins, `bash -n` su 35 script, shellcheck `-S error`
  pulito (koalaman/shellcheck:stable via docker, 32 warning-level
  informational), `compose config -q` sui 3 profili, test ghw **96 PASS**.
- Lettura dello script: check 4 confronta i digest attesi contro il
  Dockerfile (grep, hard fail); check 5 confronta i digest fissati contro
  la risoluzione remota dei tag (best-effort, SKIP offline/senza docker,
  WARN su drift). La gerarchia WARN-vs-FAIL è sensata e documentata.

## Verifica del claim "build 2m21s" contro i log grezzi

`build.log` (4760 righe) è output buildkit grezzo: non contiene una riga
`real` totale (il `time` è andato a stderr, non nel log). Somma dei tempi
`DONE` dei singoli step = **136.8s ≈ 2m17s** (dominata da `#14` = 132.9s,
ricompilazione engine nvcc) + verify-pins + overhead compose ⇒ **2m21s
plausibile e coerente**; la ricompilazione completa dell'engine è visibile
nel log (non solo cache). Anomalia minore: il totale non è letteralmente
nel log (vedi Anomalie).

## Evidenze incluse in un commit contro log grezzi

- `verify-pins.log`: 10/10 PASS, formato identico all'output reale dello
  script (verificato riga per riga contro il rerun).
- `test-ci.log`: PASS=7, incluso "bash -n on 35 scripts", "shellcheck -S
  error clean (35 scripts)", "ghw tests (… PASS=96 FAIL=0)" — tutti
  rivisti al rerun.
- `image-labels.json`: identico a `docker image inspect` rieseguito dal
  verificatore (chiave per chiave); `org.opencontainers.image.revision` =
  `3c45c232…` = SHA del commit al momento della build (iniettato da
  `make build`, non default `unknown`).
- `remote-vs-local-digest.txt`: i tre SHA (index `51d5b706…`, arm64
  `32eb41bc…`, attestation `e562f4b2…`) confermati da
  `docker buildx imagetools inspect xcesco/efestoai-thor:qwen4-v1.0.0`
  rieseguito; image ID locali confermati da `docker image inspect`;
  container in esecuzione `d87d8b4b39ba` ancora `Up (healthy)`.
- `patches/jetson-thor/README.md`: la directory era untracked (R-T04-1:
  `docker build` da worktree falliva sul `COPY patches/jetson-thor`); ora
  tracked con README che spiega lo status vuoto — sensato.

## Controlli trasversali

- **Segreti**: `PICO_API_KEY` mai valorizzato nei file del branch (solo
  riferimenti a variabile); `.env` non tracciato (solo `.env.example`).
- **Lingua**: nessun termine cinese nei file del diff (grep CJK vuoto);
  aggiunte README in inglese, `T11.md` in italiano, commenti degli script
  in inglese.
- **Integrità**: `upstream/` e gitlink(kernel) intatti — verify-pins
  check 1/2 PASS (gitlink == `6b747da` == tag v0.12.0); il diff
  `f8d4ccb..HEAD` non tocca `upstream/` né i report T01–T07 né
  `baseline.md`.
- **`make test-github-workflow`**: 96 PASS dentro `test-ci` (step 5/5).
- **Servizio in esecuzione**: non arrestato né ricreato; il tag `:runtime` è
  avanzato a `931aa9bf…` mentre il container gira su `d87d8b4b39ba` — già
  documentato come R-T11-3.

## Preview del merge contro main (T08 `48be181`, T10 `3284bec`)

`git merge-tree --write-tree main HEAD`: **2 conflitti, entrambi
contenuti** (risoluzione stimata, il merge non è stato eseguito):

1. **Makefile** — riga `.PHONY`: main ha aggiunto `t08-phase1 t08-slots`,
   T11 ha aggiunto `test-ci verify-pins`. Risoluzione banale: unire le
   due additions sulla stessa riga.
2. **README.md** — un unico hunk: tabella release/nota Hub riscritta
   indipendentemente da T10 (colonna "Hub status (2026-12-23, T10)") e da
   T11 (nota 404 del repo Hub). La sezione nuova di T11 "Reproducible
   build & CI" si auto-merge senza conflitti. Risoluzione: tenere la
   tabella di main (più completa, con la colonna Hub status) e conservare
   integralmente la sezione T11; le due note Hub sono compatibili
   (stesso fatto: push del nome unificato in sospeso).

Nessun altro file in conflitto.

## Anomalie (minori, non bloccanti)

1. **Typo nel report**: `T11.md` riga 135 scrive `sha256:931aa9bfa177…`
   mentre le evidenze e `docker image inspect` danno `931aa9bfa151…`
   (il report stesso usa `931aa9bf…` altrove — troncamento incoerente).
   Solo il report; le evidenze sono corrette.
2. **Totale build non letterale**: i 2m21s dichiarati non compaiono come
   riga `real` in `build.log` (stderr del `time` non catturato); la somma
   dei tempi step (2m17s) li rende comunque coerenti.
3. **shellcheck warning baseline** (32): già registrata come R-T11-1; il
   gate è error-level. Accettata.

## Verdetto

**PASS** — criterio 1 (build tracciabile con pin verificati
effettivamente, CI PASS=7, digest remoto distinto da image ID), criterio 2
(test e comandi riproducibili documentati e rieseguiti con esito identico)
e criterio 3 (report completo) soddisfatti. Nessun blocker. Le 3 anomalie
sono cosmetiche/documentali. Merge verso main: 2 conflitti piccoli
(Makefile `.PHONY`, hunk tabella README), risoluzione stimata sopra.