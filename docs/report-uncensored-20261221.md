# Report — GPU mutex Pico↔vLLM e campagna uncensored (7U) — 2026-12-21

Direttiva utente (2026-12-21, ~07:14Z): *«Prima di colmare i buchi devi fare in modo che
quando lancio Pico, il modello qwen4 sia spento e viceversa. Lavora sulla versione
uncensored. Una volta fatto questo completa le prove che ti mancano.»*

Lavoro eseguito, in ordine: (1) mutex GPU Pico↔qwen4 con watcher persistente; (2) due
campagne uncensored a 8 slot (U-bf16 e U-fp8) che colmano i buchi di misura; (3) test di
accettazione live del percorso «viceversa». Stato finale richiesto e raggiunto: **qwen4 in
esecuzione, pico-qwen4 fermo, watcher `pico-mutex` attivo**.

---

## 1. GPU mutex Pico↔qwen4

### 1.1 Motivazione (R-16)

Memoria unificata (122.74 GiB): vLLM `qwen4` riserva ~85.92 GiB (0.7×122.74) all'avvio;
con `pico-qwen4` attiva (~25–38 GiB) l'avvio di vLLM fallisce e la policy `unless-stopped`
produce il crash-loop dell'incidente 2026-12-20/21 (**696 restart in ~4.75 h**). I due
servizi non devono mai essere up insieme.

### 1.2 Meccanismo

| Componente | Percorso | Funzione |
|---|---|---|
| Script mutex | `scripts/gpu-mutex.sh` (POSIX sh, stesso codice su host e in container) | Subcommand: `status`, `ensure-pico-exclusive`, `restore-qwen4`, `watch-once`, `watch`; `DRY_RUN=1`; log+marker in `.gpu-mutex/` (gitignored) |
| Lato Pico | Makefile: guard `ensure-pico-exclusive` nel target `up`; `calib-7f.sh` gate 2 | Prima di lanciare pico: `docker stop -t 30 qwen4` (drain 30 s), marker `.gpu-mutex/qwen4-auto-stopped`, log |
| Lato «viceversa» | Watcher `pico-mutex` (`docker-compose.mutex.yml`, image `docker:cli`, `restart: unless-stopped`, poll 5 s) | Se `qwen4` è **running o restarting** e `pico-qwen4` è running → `docker stop pico-qwen4`. **Mai** tocca qwen4. Lo stato `restarting` copre il crash-loop R-16 |
| Ripristino | `make vllm-restore` (= `restore-qwen4`) | Ferma pico (se running) e riavvia qwen4; rimuove il marker |
| Campagne | `calib-7f.sh`: gate 2 da «rifiuta se qwen4 running» ad arresto automatico via mutex; knob `F7_PROFILE` (standard\|uncensored), `F7_DENSE_DTYPE` (bf16\|fp8), `F7_NO_PICO_RESTORE` (lascia pico fermo e ripristina vLLM) | Finestra dedicata automatizzata (R-13) |

Scelta implementativa del watcher: **contenitore di progetto** (progetto compose separato
`pico-mutex`), non unità systemd — la regola 3 di AGENTS.md richiede autorizzazione
esplicita per systemd; il contenitore resta nel dominio Docker del progetto ed è
rimovibile con un comando (`make mutex-uninstall`). Il mount di
`/var/run/docker.sock` è root-equivalente (precedente sullo stesso host: portainer); il
watcher esegue solo `docker stop pico-qwen4`.

### 1.3 Verifica (tutte le evidenze in `benchmarks/results/mutex-acceptance-20261221/`)

1. **Dry-run** (07:25Z, qwen4 serviva traffico attivo — nessuno stop reale):
   `ensure-pico-exclusive` → «would stop 'qwen4'»; `watch-once` → nessun conflitto
   (pico fermo); `restore-qwen4` → «already up».
2. **Simulazione conflitto** (07:26Z, nomi container falsi, DRY_RUN): `CONFLICT` rilevato,
   «would stop» solo sul lato pico.
3. **Campagne reali lato Pico** (07:28:18Z e 07:36:45Z): qwen4 fermato dal mutex prima del
   bring-up delle campagne 7U (drain 30 s: la prima stop avveniva con 1 richiesta attiva
   ~75 tok/s); ripristinato a fine campagna (07:32:42Z, 07:39:34Z).
4. **Accettazione live «viceversa»** (07:45:28–07:48:12Z): pre-state qwen4 running
   (0 richieste nei 5 min precedenti), watcher up da 19 min, pico assente.
   - 07:46:00Z `make up PROFILE=standard` → guard ferma qwen4 → pico baseline parte
     (07:46:00.66Z);
   - 07:46:06.35Z `docker start qwen4` (trigger simulato = utente che lancia vLLM);
   - 07:46:07Z watcher: `CONFLICT` (**1 s** dal trigger);
   - 07:46:08Z watcher: `stopped 'pico-qwen4'` (~2 s totali; pico `exitcode=0`,
     `oom=false`, `restarts=0` → stop pulito, non crash);
   - 07:48:12Z qwen4 healthy (`/health` HTTP 200) con **`RestartCount=0`**: il primo
     tentativo di avvio di vLLM riesce perché pico ha ceduto la memoria prima della sua
     fase di reservation → **scenario R-16 contenuto a zero restart** (vs 696
     nell'incidente);
   - cleanup `restore-qwen4` (no-op + rimozione marker). Stato finale verificato:
     qwen4 running / pico exited / watcher running.

Nota: il poll è di 5 s → detection worst-case ~5 s + tempo di stop di pico (drain fino a
30 s, poi SIGKILL); osservato 1–2 s. Il watcher non ha mai prodotto falsi positivi
(19+ min di poll silenziosi prima del test).

---

## 2. Campagna 7U — uncensored multi-sessione e U-fp8

### 2.1 Configurazione

Due campagne con `scripts/calib-7f.sh` (stesso protocollo di 7F, direttamente
confrontabile): profilo compose `uncensored` (LoRA abliteration OpenUncensored rank-2,
26 layer, 416.0 KiB VRAM), **8 slot × 65536 ctx, kv=fp8**, `BENCH_FULL=1` (subset 7
workload come phase7bc + matrice di concorrenza 1..8), repliche 3, finestre quiet
(qwen4 fermato dal mutex). Configurazioni: **A** `U-bf16` (dense bf16, riferimento
validato), **B** `U-fp8` (dense fp8 — combinazione fp8+LoRA **mai testata prima d'oggi**).

Boot (snapshot `snapshots/engine-log-boot.txt`):

| | A: U-bf16 | B: U-fp8 |
|---|---|---|
| Weights | 23.71 GiB in 3.43 s (dense=bf16, ablate=26L) | 21.34 GiB in 3.12 s (dense=fp8, ablate=26L) |
| LoRA | 26 layer, 416.0 KiB VRAM | 26 layer, 416.0 KiB VRAM |
| Engine ready | 8×65536, kv=fp8, slots 7.43 GiB, GPU free 23.08/122.74 GiB | 8×65536, kv=fp8, slots 7.43 GiB, GPU free 25.22/122.74 GiB |
| Durata campagna | 4 min 55 s (bench 3 min 59 s) | 2 min 51 s (bench 2 min 27 s) |

### 2.2 Matrice di concorrenza (tok/s aggregati, valori `agg=` del runner — autoritativi)

| Livello | S-bf16 (7F) | **U-bf16 (7U-A)** | **U-fp8 (7U-B)** |
|---|---|---|---|
| 1 | 48.9 | 59.1 | 111.7 |
| 2 | 93.1 | 98.6 | 158.9 |
| 3 | 131.0 | 119.0 | 188.5 |
| 4 | 146.0 | 157.0 | 221.6 |
| 5 | 162.8 | 169.5 | 256.8 |
| 6 | 174.9 | 171.6 | 293.0 |
| 7 | 199.3 | 207.3 | 295.1 |
| 8 | 215.0 | **231.6** | **322.0** |
| L8/L1 | 4.40× | 3.92× | 2.88× |
| Efficienza L8 | 55% | 49% | 36% |

- **Nuovo massimo assoluto di progetto: 322.0 tok/s aggregati (U-fp8, 8 sessioni)**,
  +49.8% vs il precedente record 215.0 (S-bf16, 7F). Record nella classe bf16: 231.6
  (U-bf16), +7.7% vs S-bf16.
- L'efficienza di parallelizzazione scende con la velocità per-token (fp8 satura prima:
  L6→L7 solo +0.7%, 293.0→295.1), ma il **massimo assoluto** resta il più alto: a 8
  sessioni fp8+LoRA produce ~1.5× i tok/s aggregati di bf16 standard.
- Anomalia U-bf16 L3 (119.0, sotto l'interpolazione): n=3 richieste, varianza nota della
  matrice (in 7F longctx-32k aveva un outlier 20.3 su mediana 50.5). Non interpretata.

### 2.3 Mediane sequenziali (n=3, config 8 slot) e TTFT

| Workload | S-bf16 decode | U-bf16 decode | U-fp8 decode | S-bf16 TTFT | U-bf16 TTFT | U-fp8 TTFT |
|---|---|---|---|---|---|---|
| code-edit-python-01 | 134.0 | 161.7 | **234.7** | 0.0849 | 0.0852 | **0.0793** |
| code-programming-cpp-01 | 83.6 | 106.3 | **188.6** | 0.0755 | 0.0747 | **0.0700** |
| json-structured-01 | **95.1** | 86.6 | 145.9 | 0.0770 | 0.0771 | **0.0725** |
| text-prose-it-01 | 51.7 | 58.7 | **105.5** | 0.0718 | 0.0705 | **0.0646** |
| longctx-32k-seed7 | **50.5** | 40.5 | 50.5 | 0.6017 | 0.6042 | **0.5380** |
| longctx-8k-seed7 | 39.8 | 39.7 | **50.6** | 0.6160 | 0.6226 | **0.5432** |

(Osservazione: i valori S-bf16 sono quelli di 7F, stessa config 8 slot — confronto
apples-to-apples. TTFT in secondi.)

- **U-fp8 code-edit 234.7 tok/s ≈ S-fp8 r3 239.4 (−2.0%)** a parità di config 8 slot:
  il costo del LoRA abliteration sul decode fp8 è entro il rumore → **U-fp8 è il
  candidato «uncensored di produzione»** (velocità quasi standard-fp8 + refusal 0/15 +
  TTFT migliori).
- U-bf16 code-edit 161.7 **riproduce** r3 (162.5, singola sessione) → nessuna
  regressione da config 8 slot anche per il profilo uncensored.
- Calo U-bf16 su json (86.6 vs 95.1, −8.9%) e longctx-32k (40.5 vs 50.5, −19.8%): n=3,
  longctx storicamente variabile (outlier 7F); U-fp8 longctx-32k torna a 50.5. Da
  confermare con repliche se diventerà un factor decisionale per 7G.
- AL (acceptance length, mediana bench_runner): U-bf16 > S-bf16 su tutti i workload
  (code-edit 7.68 vs 6.33; cpp 5.39 vs 4.25) — conferma il finding r1 (AL 8.0–8.5 vs
  6.5–6.9 su misura engine-side); U-fp8 AL 7.05 (code-edit) con decode molto più rapido.

### 2.4 Sintesi (summary.json, tutte e 3 le campagne)

| | S-bf16 (7F) | U-bf16 (7U-A) | U-fp8 (7U-B) |
|---|---|---|---|
| n_measured / n_skips / n_failures | 18 / 1 / 0 | 18 / 1 / 0 | 18 / 1 / 0 |
| aggregate_decode_tps_median | 67.60 | 73.27 | **132.29** |

Skip unico (entrambe le 7U): `tool-calling-single-01` (coperto dalla suite agentiche,
come in 7F). Suite funzionali sotto config 8 slot: **api exit=0, agentiche exit=0**
per entrambe le campagne. Nessun crash: i workload viaggiano via chat API reali (non il
filler sintetico `/api/bench` che innesca R-15 su fp8).

### 2.5 Buchi residui (non coperti da questa direttiva)

- **S-fp8 + 8 slot (profilo standard)**: l'ultima cella della matrice fp8×concorrenza
  (utile per isolare il contributo LoRA sotto saturazione);
- **>8 slot** (ipotesi non verificata);
- 7D-prof (profilazione one-shot) e validazione 7E: rinviati dall'utente («Non ora»).

---

## 3. Indice evidenze

| Artefatto | Percorso |
|---|---|
| Campagna A (U-bf16 8 slot) | `benchmarks/results/7u-20261221/u-bf16-8slot/` (bench/metrics.csv, summary.json, snapshots, suites, launcher.log, case.env, restore.log) |
| Campagna B (U-fp8 8 slot) | `benchmarks/results/7u-20261221/u-fp8-8slot/` (idem) |
| Log lancio campagne | `benchmarks/results/7u-20261221/u-{bf16,fp8}-8slot-launch.log` |
| Test accettazione mutex | `benchmarks/results/mutex-acceptance-20261221/` (00-pre … 08-post, watcher log, timeline, inspect, test-script.sh) |
| Script mutex | `scripts/gpu-mutex.sh`, `docker-compose.mutex.yml` (commit `3b59852`) |
| Report finestra precedente | `docs/report-finestra-20261221.md` (7D/7F/7E + incidente R-16) |

Tutti i numeri di questo report derivano dagli output reali nei percorsi sopra; nessun
valore sintetico (regola 6 AGENTS.md).