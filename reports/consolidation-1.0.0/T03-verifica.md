# T03 — Verifica indipendente (Epic #1, issue #4)

Verificatore: agente `ver-t03`, differente dall'implementatore `impl-t03`
(nessun codice implementato in questa sessione). Data: 2026-12-23. Worktree
`/home/odino/git/wt-consolidation/t03`, branch `consolidation/t03`, 5 commit
`bb81719`, `b94eef8`, `d8087e6`, `417d577`, `41e331a` (base main `b56063c`).
Repo `xcesco/efestoai-thor-qwen4`. Servizio attivo `pico-qwen4` su `:8000`
**non toccato** (solo probe read-only; nessun up/down/restart). Cache reale
dei modelli: `/home/odino/git/pico-qwen4/models` (~47 G, gitignored),
raggiunta via `--models-dir` come documentato dal report implementatore.

## Criteri di accettazione (issue #4) — uno per uno

| Criterio | Esito | Evidenza |
|---|---|---|
| (a) Installazione riproducibile da cache vuota; manifest modelli verificato | **OK** | `/tmp/t03-empty-cache` esiste ancora con tutti e 5 i modelli; map sha256 per-file del suo `MANIFEST.json` **coincide** (confronto programmatico del verificatore, § test 5) con quello del repo principale → due install convergono sugli stessi byte. Log evidenze `empty-cache-run1.log` (real 8m52.8s, rc=0, 5× `integrity OK`) e `empty-cache-run2.log` (skip 0.53 s) presenti nel branch. Manifest verificato: `check` con re-hash completo (REHASH=1) rc=0 su 5 modelli (§ test 2). |
| (b) Test/comandi riproducibili documentati | **OK** | Report `T03.md` §«Evidenze»: comandi esatti per pin-HF-API, cache esistente (download/idempotenza/check/list), drift test, cache vuota, manifest. Tutti i comandi chiave **riprodotti** dal verificatore (§ sotto) con esiti coincidenti. Log in `t03-evidence/` (6 file) esistono nel branch. |
| (c) Report `reports/consolidation-1.0.0/T03.md` con SHA, esito, evidenze, rischi, blocker | **OK** | File presente (commit `41e331a`, 230 righe): tabella SHA (base + 5 commit), modifiche per file, evidenze con comandi, rischi R-01..R-04, blocker (nessuno), limitazioni. In **italiano** (come da AGENTS.md). |

Vincoli Epic/AGENTS.md verificati sul diff `b56063c..consolidation/t03`
(10 file, +765/−34):

- **Sintassi**: `bash -n scripts/download-models.sh` → OK.
- **Nessun segreto** introdotto: grep del diff su `api_key|token|secret|password|sk-`
  → solo la stringa `HF_TOKEN` dentro i warning HF Hub (testo di output, non
  valore) e il commento «no token required».
- **File degli altri task intatti**: `git diff --name-only b56063c..consolidation/t03`
  elenca solo `Makefile`, `README.md`, `scripts/download-models.sh`,
  `reports/consolidation-1.0.0/T03.md` + `t03-evidence/`. `run-benchmark.sh`,
  `make-report.sh`, `test-model.sh`, `test-engine.sh` (T04) **non toccati**;
  diff vuoto su `upstream/`, `patches/`, `docker-compose.yml`, `Dockerfile`,
  `configs/`, `tests/`, `benchmarks/`.
- **Makefile/README coerenti con T02**: target `models` → `download-models.sh
  download`, nuovi `models-check`/`models-list`; README mantiene porta 8000 e
  «production profile = default since T02»; il paragrafo on-disk layout e il
  quick start descrivono pin/idempotenza/`models-check`. `make -n
  models-check`, `make -n models-list`, `make -n models` risolvono ai comandi
  attesi.

## Test riprodotti dal verificatore (esiti reali)

Comandi eseguiti dal worktree; `$M=/home/odino/git/pico-qwen4/models`,
`$S=scripts/download-models.sh`.

```bash
# 1. Sintassi + diff
bash -n scripts/download-models.sh            # -> OK
git diff --name-only b56063c..consolidation/t03   # -> solo file T03 (sopra)
```

```bash
# 2. list + check sulla cache esistente
$S list   --models-dir "$M"    # -> 5 modelli state=ok (44G + 3×754M + 132M), rc=0
$S check  --models-dir "$M"    # -> 5x "OK (revision <pin>..., sha256 verified)",
                               #    real 53.5 s (REHASH=1: ricalcolo 47 G), rc=0
```

Determinismo del manifest: due esecuzioni `download` su cache esistente,
`MANIFEST.json` copiato dopo ciascuna e confrontato ignorando `generated_at`:

```bash
time $S download --models-dir "$M"   # -> 5x "up to date ... skipped (idempotent)",
                                     #    real 0.49 s, rc=0
cp "$M/MANIFEST.json" /tmp/a.json
time $S download --models-dir "$M"   # -> identico, real 0.49 s, rc=0
cp "$M/MANIFEST.json" /tmp/b.json
python3 -c "...pop('generated_at')... a==b"   # -> True
```

```bash
# 3. Drift test stesso-size (file non-LFS, Dflash2/config.json)
cp "$M/Qwen4-35B-A3B-Dflash2/config.json" /tmp/orig.json   # 2072 byte
python3 -c "... s[0] -> 'x' ..."                            # stessa size: 2072
$S check --models-dir "$M"   # -> rc=1: "FAIL config.json: sha256 ab07319... !=
                             #    recorded 62812584... (MANIFEST.json)"
cp /tmp/orig.json "$M/Qwen4-35B-A3B-Dflash2/config.json"   # ripristino
$S check --models-dir "$M"   # -> rc=0, 5x OK
```

Riproduzione **con byte diverso** da quello del report implementatore (primo
carattere `config.json` invece di una virgoletta interna): stesso esito
(rc=1 a parità di size 2072, hash diverso da quello nel report `413228dc...`
perché il byte corrotto è diverso) — la capacità di intercettare il drift
same-size è confermata indipendentemente dal byte scelto.

```bash
# 4. Pin revisioni (tabella script vs HF API, 2026-12-23)
#    grep dei 5 pin in download-models.sh (righe 78-82) = pin dichiarati;
#    per ciascuno dei 5 repo: curl api/models/<repo> -> "sha" coincide:
#      RadixArk/Qwen4-35B-A3B-NVFP4            b5e5f103d0413640b83981af5b9cb932fd0e6d53  public
#      RadixArk/Qwen4-35B-A3B-Dflash2          162f0a55c9d0649a91eaf7d4514df15f6c5c95c8  public
#      dari-ai/Qwen4-35B-A3B-DFlash2-Agent     3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9  public
#      omkardamame/Qwen4-35B-A3B-DFlash2-v1    f5d4c4809f8dd1afffdd0db4c2d8cf56771888f7  public
#      OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA 9ee1c4d4a1857b24a48693361224671d3b54e30c  public
#    -> 5/5 coincidono, tutti non-gated. LoRA OpenUncensored e i 3 drafters
#       (Agent, Dflash2, v1 legacy) presenti nella tabella con role corretti
#       (base / drafter / drafter / drafter-legacy / lora).
#    -> configs/engine-defaults.yaml contiene b5e5f103... (base), 3c4b6387...
#       (drafter production) e 162f0a55... (alternativa upstream): coerente.
```

```bash
# 5. Cache vuota (non rifatta: ~9 min; verificata per confronto manifest)
ls /tmp/t03-empty-cache    # -> esiste, 5 modelli + MANIFEST.json
python3 -c "...confronto map sha256 per-file dei due manifest..."
#   -> EMPTY_CACHE_MODELS_EQUAL: True (5/5 modelli, tutti i file)
```

```bash
# 6. Servizio e make
docker ps                       # -> pico-qwen4 Up 3 hours (healthy)
curl -s http://127.0.0.1:8000/health
#   -> {"status":"ok","version":"0.12.0-cpp","model":"qwen4",...}
make -n models-check models-list models   # -> invocano il download-models.sh atteso
```

```bash
# 7. Test workflow GitHub
make test-github-workflow   # -> PASS=96 FAIL=0
```

## Divergenze / note

- **Nessuna divergenza sostanziale** tra report implementatore e r-esecuzioni
  del verificatore: tempi coincidenti (idempotenza 0.49-0.53 s; check ~53 s;
  cache vuota 8m52.8s dai log), stessi rc, stessi pin, manifest deterministico
  e convergente tra install diversi.
- Il drift test del verificatore usa un byte diverso da quello del report
  (vedi sopra): esito identico, non è una divergenza ma una conferma
  indipendente.
- `write_manifest` forza `REHASH=0` (legge la cache sha256): un drift
  file delle stesse dimensioni non rilevato dalla cache potrebbe teoricamente finire nel manifest
  se si rigenera il manifest *senza* un `check`/`download` precedente con
  REHASH=1; nella pratica il percorso `download` verifica sempre prima
  (REHASH=1) e `check` intercetta via MANIFEST.json. Coerente con R-01.
- `run-benchmark.sh` copia `models/MANIFEST.json` in `checkpoints.json`
  (riga 41): consumo confermato, schema nuovo consumato wholesale (R-04).
- Limite documentato (non blocca): il test cache vuota usa la cache HF globale
  come sorgente dei blob; `make models` nel worktree scaricherebbe in
  `wt-consolidation/t03/models` (default `ROOT/models`).

## Rischi (conferma indipendente dei rischi dichiarati)

- **R-01** (cache keyed size): confermato leggendo il codice (`sha256_of`,
  chiave `name/relpath + size`); mitigato da REHASH=1 in check/download.
  Basso.
- **R-02** (offline senza tree API): confermato (`tree_hashes` fallisce
  silenziosamente, `curl -sf --max-time 30`); verifica degrada agli hash
  locali/manifest. Basso.
- **R-03** (DFlash2-v1 legacy 754M): presente in tabella/README/marker;
  rimozione candidate T06, nessuna rimozione in T03. Basso.
- **R-04** (schema manifest): sostituito il formato appiattito; unico
  consumatore `run-benchmark.sh` (copia wholesale), nessun parser rigido nel
  repo. Nota.

## Blocker

Nessuno.

## Esito

**PASS** — criteri (a), (b), (c) soddisfatti; tutti i retest indipendenti del
verificatore con esito atteso; tree del worktree pulito; commit della presente
verifica su `consolidation/t03`, nessun push, label non toccate.