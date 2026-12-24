# T12 — Piano di pubblicazione release 1.0.0 (da autorizzare)

> **ESEGUITO il 2026-12-23** su autorizzazione utente («Pubblica tutto» +
> «Sì, dopo il publish» + «Epic + subtask»): `docker tag` + `docker push`
> `xcesco/efestoai-thor-qwen4:1.0.0` (= `edfc1d67…`), `docker pull` di
> verifica, recreate del container in esecuzione dalla candidata (downtime 12 s,
> evidenze `benchmarks/results/t12-recreate-20261223-210607/`), docs di
> chiusura, `git tag -a 1.0.0`, push `main` + tag, `gh release create
> 1.0.0`, chiusura issue #2–#13 + epic #1. Il piano sotto resta il
> record di What/Why dell'esecuzione.

Stato al 2026-12-23 (T12): **tutto ciò che non richiede autorizzazione è
eseguito** (regressione PASS, immagine candidata costruita e verificata,
rollback intatto). Restano da autorizzare 4 operazioni remote: `git push`
(main + tag), `gh release create`, `docker push` (nome Hub unificato),
`docker pull` di verifica. Nessun push eseguito (AGENTS.md rule 5).

## (a) Immagine da promuovere a 1.0.0 sul nuovo Hub repo

**Scelta: `efestoai-thor-qwen4:runtime` =
`sha256:edfc1d670a40a99fae7afa3465787c3b76fba2d8677dc834ca18c03f86c9e811`**
(build T12 dal branch `consolidation/t12` @ `2b0d0cf`; label OCI
`version=1.0.0`, `revision=2b0d0cf…`, `upstream-ref=v0.12.0`,
`upstream-revision=6b747da…`; engine self-test PASS=79/0 sull'immagine
stessa).

Razionale (confronto delle tre candidate iniziali + la rebuild T12):

| Candidata | Pro | Contro | Verdetto |
|---|---|---|---|
| `51d5b70672bb` (release già su Hub come `xcesco/efestoai-thor:qwen4-v1.0.0`) | già pubblicata e pullata; rollback vivente | nessuna label OCI di progetto (solo `image.version=24.04` della base); precede tutto lo stato repo del consolidamento; resta comunque la release precedente da conservare | resta la release precedente da conservare |
| `d87d8b4b39ba` (quella viva nel container) | è esattamente l'immagine che serve il servizio | **assente dall'image store** (riferimento orfano del container running): non taggabile/pushabile senza rebuild; nessuna label OCI di progetto | non taggabile/pushabile direttamente |
| `931aa9bfa151` (rebuild T11) | label OCI complete | `revision=3c45c23…` = commit del worktree T11, **anteriore** ai merge T09/T10/T11 su main; tag `:runtime` già sostituito dalla rebuild T12 | sostituita |
| `edfc1d67…` (rebuild T12) | stessi sorgenti engine pinned v0.12.0/`6b747da` (layer engine contenuto-cached rispetto a `931aa9bf…`: stesso binario, PASS=79); label OCI puntano al branch di consolidamento; tag `:runtime` = candidate; build riproducibile da `make build` | richiede il push (autorizzazione) | **SCELTA** |

Comandi (in ordine):

```bash
cd /home/odino/git/wt-consolidation/t12

# verifica preliminare (idempotente): label + image ID
docker image inspect efestoai-thor-qwen4:runtime \
  --format 'ID={{.Id}} labels={{json .Config.Labels}}' | tee /tmp/t12-prepush.txt
# atteso: ID=sha256:edfc1d670a40a99fae7afa3465787c3b76fba2d8677dc834ca18c03f86c9e811

# tag + push sul nome Hub unificato (crea il repo Hub, oggi 404)
docker tag efestoai-thor-qwen4:runtime xcesco/efestoai-thor-qwen4:1.0.0
docker push xcesco/efestoai-thor-qwen4:1.0.0

# digest atteso/rilevato: annotate immediately
docker manifest inspect xcesco/efestoai-thor-qwen4:1.0.0 > /tmp/t12-hub-manifest.json
docker image inspect xcesco/efestoai-thor-qwen4:1.0.0 --format '{{.Id}} {{json .RepoDigests}}'
```

Nota digest: l'image ID locale `sha256:edfc1d67…` è il digest dell'index
nel containerd image store locale; il digest del manifest remoto (index
multi-arch + attestation, come per `qwen4-v1.0.0` dove index ≠ manifest
arm64 `32eb41bc…`) va annotato da `docker manifest inspect` **dopo** il
push — distinto dall'image ID locale (stessa distinzione documentata da
T11 in `remote-vs-local-digest.txt`).

## (b) Git tag `1.0.0` + push + gh release

```bash
cd /home/odino/git/pico-qwen4

# 1. portare main sul branch di consolidamento (ff-only: main = 0f233ef è
#    ancestors di consolidation/t12; questo pubblica anche i merge T01–T11,
#    oggi assenti su origin/main = 4067cd5)
git checkout main
git merge --ff-only consolidation/t12

# 2. tag annotato 1.0.0 sul main aggiornato
git tag -a 1.0.0 -m "Release 1.0.0 — consolidamento EfestoAI Thor Qwen4 (Epic #1, T01–T12)" main

# 3. push (main + tag) — ORA serve autorizzazione
git push origin main
git push origin 1.0.0

# 4. GitHub release
gh release create 1.0.0 \
  --target main \
  --title "1.0.0" \
  --notes "Release 1.0.0 — Epic #1 consolidation (T01–T12). Image: xcesco/efestoai-thor-qwen4:1.0.0 (sha256:edfc1d670a40a99fae7afa3465787c3b76fba2d8677dc834ca18c03f86c9e811, OCI version 1.0.0, upstream pico-thor-qwen4 v0.12.0/6b747da). Previous release preserved: xcesco/efestoai-thor:qwen4-v1.0.0 (sha256:51d5b70672bb...). Report: reports/consolidation-1.0.0/FINAL-REPORT.md"
```

## (c) Verifica post-publish

```bash
# pull del nuovo riferimento da Hub e confronto digest
docker pull xcesco/efestoai-thor-qwen4:1.0.0
docker image inspect xcesco/efestoai-thor-qwen4:1.0.0 \
  --format 'ID={{.Id}} RepoDigests={{json .RepoDigests}}'
docker manifest inspect xcesco/efestoai-thor-qwen4:1.0.0
# atteso: ID coerente con sha256:edfc1d67… (containerd store)
# RepoDigests = il digest remoto annotato al punto (a)

# health del servizio (invariato durante la pubblicazione)
curl -s http://127.0.0.1:8000/health
# atteso: {"status":"ok","version":"0.12.0-cpp","model":"qwen4","api_key":true}
curl -s http://127.0.0.1:8000/metrics | grep -E '^pico_qwen4_(max_slots|max_context_tokens) '
# atteso: 8 e 262144

# GitHub: tag + release presenti
gh release view 1.0.0 --repo xcesco/efestoai-thor-qwen4
git ls-remote --tags origin   # atteso: refs/tags/1.0.0
```

Opzionale (consigliato, separato dalla pubblicazione): **recreate del
container in esecuzione** dalla candidata per convergere `d87d8b4b39ba` →
`edfc1d67…` e chiudere R-T12-1/R-T12-2 (chiave in argv). Procedura:
`make up PROFILE=production` (riusa la mutex GPU; cold load modello ~6 min
containerizzato) oppure la procedura distaccata di
`scripts/migrate-container.sh`; restore documentato: `runtime-prev` +
`make vllm-restore`.

## (d) Rollback plan se il push fallisce

Vincolo epic: «in caso di blocco mantenere release precedente».

1. **Non toccare** `xcesco/efestoai-thor:qwen4-v1.0.0` (= `51d5b70672bb…`,
   release precedente viva su Hub) e `efestoai-thor-qwen4:runtime-prev`
   (copia rollback locale).
2. Container in esecuzione e vLLM `qwen4` restano intatti (nessuna operazione T12
   li ha toccati).
3. Se `docker push` fallisce (auth/rete/repo Hub): riprovare in
   variante; se persiste, pubblicare comunque git tag/release e
   documentare il blocco in `docs/risk-register.md` + estendere
   `T12.md` (la release precedente resta l'unica pubblicata).
4. Se il tag git `1.0.0` viene creato su un main sbagliato:
   `git tag -d 1.0.0`/locale reset prima del re-push (mai force-push su
   main senza autorizzazione).
5. Dopo push riuscito ma pull incoerente: confrontare `RepoDigests` e
   `manifest inspect`; il riferimento locale di riferimento resta
   `:runtime-prev` finché la verifica (c) non è ripetuta.

## Cosa resta da autorizzare (esplicito)

1. `git push origin main` (pubblica i merge T01–T11: `4067cd5` → HEAD
   `consolidation/t12`).
2. `git push origin 1.0.0` (tag annotato).
3. `gh release create 1.0.0`.
4. `docker tag` + `docker push xcesco/efestoai-thor-qwen4:1.0.0`
   (crea il repo Hub unificato, oggi 404).
5. (Opzionale) recreate del container in esecuzione dalla candidata + `docker pull`
   di verifica.

Tutto il resto (regressione, build candidata, evidenze, report, piano) è
già eseguito e incluso in un commit nel branch `consolidation/t12`.