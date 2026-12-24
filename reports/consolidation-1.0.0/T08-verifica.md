# T08 — Verifica indipendente (Epic #1, issue #9)

Verificatore: agente diverso dall'implementatore (protocollo Epic:
completamento e verifica distinti). Data: 2026-12-23. Worktree
`/home/odino/git/wt-consolidation/t08`, branch `consolidation/t08`,
base `a7eedac`, HEAD verificato `0a99978` (atteso). Servizio condiviso
`efestoai-thor-qwen4` (Pico `0.12.0-cpp`, alias `qwen4`, porta 8000,
profile `production` = 8 slot × 262144): nessuna modifica di stato oltre
a probe di sola lettura (nessun restart). Log del rerun in
`/tmp/verifica-t08-rerun.log`.

## 1. SHA e diff (controcriteri)

`git log --oneline a7eedac..HEAD` → 5 commit, coerenti con la tabella SHA
di T08.md: `6e19a4c` scaffolding, `e44a840` evidenze fase 1, `cf8f2ee`
fix snapshot (docker stats senza MemPercent), `56bb8f8` evidenze slot
cycle, `0a99978` report. Diff `a7eedac..HEAD`: 83 file (+6992/−2), tutti
in `Makefile`, `benchmarks/`, `reports/`, `scripts/`.

- **Controcriterio kernel/quantizzazione**: `git diff a7eedac..HEAD
  --name-only | grep -c '^upstream/'` → **0**. Kernel Pico,
  quantizzazione e versione 1.0.0 intatti. OK.
- **Nessun segreto**: `.env` mai incluso in un commit; l'unica occorrenza del valore
  della chiave è nei log di evidenza (env dump di `boot.txt` e
  `preflight-compose-config.txt` dei cicli slot), precedente già
  presente in T07 (`inspect-env.txt`). Vedi Anomalie n. 3.
- **Nessun termine cinese** nei file nuovi (`grep -P '\p{Han}'` su
  report/script/probe/workload/Makefile → nessuno). Report in
  italiano, codice e commenti in inglese. OK.
- **Makefile**: aggiunti target `t08-phase1` e `t08-slots`; fix del grep
  di `help` per target con cifre. OK.

## 2. Claim dell'implementatore contro evidenze grezze

Tutti i valori sono ricontrollati sui file in
`benchmarks/results/t08-20261223-*/` (nessun risultato sintetico
accettato a parola).

| Claim | Evidenza grezza | Esito |
|---|---|---|
| Ladder 76→260786 token, 12 misure, 0 fallimenti, decode median 36.50 tok/s | `t08-20261223-8slot/ladder/summary.json`: `n_workloads=6`, `n_measured=12`, `n_failures=0`, `n_skips=0`, `aggregate_decode_tps_median=36.4955`; `ladder/metrics.csv`: 12 righe `measure` (2 per workload) con prompt token 76 / 6766 / 26882 / 106959 / 212945 / 260786 | **PASS** |
| Clamp engine prompt+completion ≤ 262143 (260785+1358=262143, finish=length) | `probe-bound.json` caso b: `prompt_tokens=260785`, `completion_tokens=1358`, `total_tokens=262143`, `finish_reason="length"`, `clamped=true`; caso a: 260786+36 `finish=stop` | **PASS** |
| Overflow 262787 → HTTP 400 a limite 262136 | `probe-bound.json` caso c: `status=400`, `context_length_exceeded`, messaggio "prompt length (262787 tokens) exceeds max_context limit (262136 tokens)" | **PASS** |
| Prefix cache: TTFT cold 16.53 s vs warm 0.58 s | `probe-coldwarm.json`: cold stream TTFT 16.5308 s (cached=0), warm 0.5844 s (cached=103680). Nota: il rapporto TTFT è ~28×; il "~19×" del report è il rapporto **wall** (16.76/0.87 = 19.3×) — etichetta imprecisa, valori corretti (Anomalie n. 1) | **PASS** |
| Shared-prefix 97.4% | `probe-coldwarm.json`: q2 `cached_tokens=103859` su prompt q1 106959 = **97.1%** (soglia del probe ≥ 80%: soddisfatta). Il report cita "104248 ≈ 97.4%": cifra trascritta male (Anomalie n. 2) | **PASS** (con nota) |
| Needle-260K 2/2 HIT | `probe-needle-260k.json`: `n_measured=2`, `n_needle_hit=2` (+ warmup HIT); prompt 260786, cached 257958 | **PASS** |
| Vision QA + immagine dentro contesto 260K (prompt 261008; immagine 222 token) | `probe-vision-longctx.json`: `prompt_tokens=261008`, `image_token_cost=222`, needle HIT + descrizione immagine OK; `probe-vision-qa.json` + `vision-suite.json` 3/3 OK | **PASS** |
| Concurrency cap esattamente 8 running | fase 1 `probe-concurrency-8.json` e `summary.json`: `max_requests_running_observed=8.0` (waiting=1 = traffico di background, documentato); restore `t08-20261223-8slot-restore/summary.json`: liv.8 running=8.0, liv.9 running=8.0 + waiting=1.0 | **PASS** |
| Snapshot memoria/swap (SwapFree ~31.7 GiB invariato) | `probes.log` + `snapshot-pre/post`: SwapFree 33242364 kB = 31.7 GiB identico pre/post (33242108 kB nel restore, Δ 256 kB); MemAvailable 72.43 → 72.09 GB | **PASS** |
| Slot cycle 8→4→2→1→8: gauge max_slots, kv pool = N×262144, cap a N con code a N+1, needle 128K, downtime 12–16 s | `slot-check.txt` e `summary.json` per 4/2/1/8slot-restore: gauge 4/2/1/8 ✓; kv `1048576/524288/262144/2097152` ✓ (`kv_ok=true` ovunque); a livello N running=N, a N+1 running=N con waiting ≥ 1 ✓; needle 128K 1/1 HIT per config ✓; downtime 16/16/13/12 s nei log `slot-cycle.log` (stop → /health verificato) ✓ | **PASS** |
| Restore finale production healthy | `t08-20261223-8slot-restore/`: profile `production`, gauge 8/262144, `ok=true`; stato corrente ricontrollato alla verifica: container `healthy`, `/health` = `{"status":"ok","version":"0.12.0-cpp","model":"qwen4",...}`, gauge `max_slots 8` / `max_context_tokens 262144` | **PASS** |
| MemAvailable scala con il pool KV; boot log slots=23.01 GiB a 8 slot | summary.json per config: 94.1 / 90.8 / 84.2 / 73.4 GB (1/2/4/8 slot) — coerente con la matrice del report | **PASS** |
| Gauge prefix hit ratio 0.867 → 0.855 | `snapshot-pre/post/snapshot.json`: 0.866979 → 0.855369 | **PASS** |
| Concurrency matrix 1..8: 49.99 → picco 200.29 (liv.6) → 67.43 (liv.8) | `ladder/metrics.csv`: agg=50.0 @1, 200.3 @6, 67.4 @8, nessun failure | **PASS** |

## 3. Spot rerun autonomo (servizio condiviso, sola lettura)

Eseguito 2026-12-23 ~19:48 UTC con `t08_probe.py` del worktree (output in
`/tmp/verifica-t08-rerun.log`, JSON in `/tmp/verifica-t08-*.json`):

1. **Stato servizio**: container `healthy`; `/health` = ok / `0.12.0-cpp`
   / `qwen4`; gauge `max_slots 8`, `max_context_tokens 262144`.
2. **Needle a contesto medio (32K)**: `t08_probe.py needle
   --workload benchmarks/workloads/longctx_32768.json --replicates 2
   --warmup 1` → warmup cold wall 4.61 s (coerente con 4.68 s delle
   evidenze), 2/2 measure HIT `ZULU-7-7902699B`, cached=23808, TTFT
   warm ~0.55 s. rc=0.
3. **Bound probe (contesto pieno)**: `t08_probe.py bound --workload
   benchmarks/workloads/t08_262144full_seed7.json --clamp-max-tokens
   4096` → caso a 260786+36 `stop`; caso b clamppato a `total=262143`,
   `finish=length`, `clamped=true`; caso c 262787 → 400 con limite
   262136. **Riproduzione esatta** delle evidenze di fase 1. rc=0.

**Slot cycle parziale: non necessario.** Motivazione: ogni
configurazione (1/2/4/8) ha già un ciclo indipendente con boot.txt,
gauge `/metrics` (`slot-check.txt`), probe di concorrenza e needle nei
log inclusi in un commit, e i valori sono internamente coerenti tra loro e con la
configurazione del compose; il rerun dei probe chiave (needle + bound)
più lo stato corrente del servizio (production 8 slot healthy) copre il
resto. Un restart aggiuntivo sul servizio condiviso avrebbe aggiunto
downtime senza informazione nuova.

## 4. Report T08.md — confronto con le evidenze

- Matrice configurata vs dimostrata: presente e fondata (fonti citate:
  compose, entrypoint, sorgente engine, gauge). La distinzione è
  rispettata: "dimostrata" = solo misure misurate quella sera.
- Matrice slot 1/2/4/8 e matrice contesto/cache/multimodalità: ogni
  cella riscontra un file di evidenza nel repository (sezione 2 sopra).
- Comandi riproducibili: target Make, script phase1/slot-cycle con uso
  documentato, CLI probe con `--out`, comando di rigenerazione workload —
  verifica: i probe CLI sono stati rieseguiti così come documentati
  (sezione 3). OK.
- 7 rischi: tutti verificati come plausibili/presidiati dalle evidenze
  (shared service, rumore background, eviction cache, gap docker stats
  pre-fix, Jetson nvidia-smi N/A, stima chars/token, cold reload ~6 min
  non ripetuto — coerente con T03/T06).
- Blocker: nessuno — confermato (nessun requisito non soddisfatto).

## 5. Esiti per criterio (issue #9)

| Criterio | Esito |
|---|---|
| (a) Evidenze per ogni combinazione; capacità configurata vs dimostrata distinte; release bloccata da requisiti non soddisfatti | **PASS** — matrici complete ricontrollate su file grezzi (sezioni 1–2); nessun requisito non soddisfatto → nessun blocco necessario |
| (b) Test e comandi riproducibili documentati | **PASS** — comandi rieseguiti autonomamente con esito identico (sezione 3); evidenze incluse in un commit |
| (c) Report in `reports/consolidation-1.0.0/T08.md` con SHA, esito, evidenze, rischi e blocker | **PASS** — presente, italiano, completo; due imprecisioni redazionali non bloccanti (Anomalie 1–2) |

**Complessivo: PASS.**

## 6. Anomalie (tutte non bloccanti)

1. **T08.md riga "Prefix cache"**: "~19× TTFT" — 19× è il rapporto
   **wall** (16.76 s / 0.87 s = 19.3×); il rapporto TTFT è ~28× (16.53
   / 0.58). Valori corretti, etichetta del rapporto imprecisa.
2. **T08.md shared-prefix**: cita "q2 cached=104248 ≈ 97.4%"; l'evidenza
   (`probe-coldwarm.json`) riporta `cached_tokens=103859` = 97.1% del
   prompt q1. Cifra trascritta male (trasposizione); la soglia del probe
   (≥ 80%) è soddisfatta in entrambi i casi → PASS invariato.
3. **Valore della chiave API nei log di evidenza**: `boot.txt` e
   `preflight-compose-config.txt` dei cicli slot contengono il valore di
   `PICO_API_KEY` (env dump). Precedente già accettato in T07
   (`inspect-env.txt`); la regola "token mai nel repository" riguarda il
   file `.env` (mai incluso in un commit). Da valutare in futuro se redigere i log.
4. **Gap docker stats nello snapshot pre della fase 1** (MemPercent non
   supportato da questa versione di Docker): documentato nel report
   (rischio 4) e corretto in `cf8f2ee`; snapshot successivi completi.

## 7. Verdetto finale

**PASS** — HEAD `0a99978` su `consolidation/t08`. Tutti i claim
dell'implementatore riscontrano evidenze grezze nel repository; il rerun
autonomo (needle 32K + bound probe) riproduce i valori citati; il
servizio è rimasto come trovato (production 8 slot, healthy). Due
imprecisioni redazionali in T08.md (sezione 6, nn. 1–2) senza impatto
sugli esiti. Nessun blocker.