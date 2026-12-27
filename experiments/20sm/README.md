# Banco 20 SM — Epic #30 (EfestoAI, Jetson AGX Thor T5000)

Microbenchmark di kernel per la ri-ottimizzazione nativa da 14 SM (DRIVE
Thor) a **20 SM** (Odino). Il servizio live `efestoai-thor-qwen4:1.1.0`
non viene toccato: nessuna seconda istanza del modello, lock GPU esplicito
fra i banco, dati grezzi preservati per ogni run.

- **Pin**: upstream `pico-thor-qwen4` v0.14.0 (`5a127b9`), patch console
  invariata (solo `web/app.js`).
- **Documentazione**: `docs/kernel-inventory.md` (assunzioni 14 SM per
  kernel), `docs/harness.md` (architettura e protocollo di misura).
- **Ramo**: `epic30/lab` — **merged in `main` e released come 1.2.0**
  (2026-12-27, directiva utente; merge FF `9def80b`, commit release `f9c3e43`,
  immagine pubblicata su Docker Hub `xcesco/efestoai-thor-qwen4:1.2.0`,
  digest `sha256:74a978a6c9a1433c644dcc98544d9d6026354b0bed16ebd9a13717c9d5709d0b`);
  la release corrente del repo è **1.2.1** (stesso motore della campagna,
  layout C04 potato di default — vedi la nota in coda a questa sezione).
  I pin del repo puntano a `epic30/lab @ 638188b`. Il branch del sottomodulo
  è **solo locale**: il remote `tu95/pico-thor` è in sola lettura per
  l'account GitHub corrente (push 403), quindi `make verify-pins` lo segnala
  con un WARN (check 2b) e un `git clone --recursive` fresh non può fetchare
  `638188b` — l'artefatto riproducibile è l'immagine su Docker Hub. Il branch
  va pushato da un account con accesso in scrittura (o da un fork).

## Riprodurre lo smoke T01

```bash
cd experiments/20sm
./runner/run_lab.sh df2 --b 4 --blk 8 --pa 2047 --splits 7,14 --ab 7,14 --reps 7
```

Il runner prende il lock GPU, verifica la salute del servizio, builda con
flag identiche a upstream e scrive `results/<RUN_ID>-df2/` (CSV, manifest,
log di attività). Uscita 3 = budget memoria insufficiente, 4 = lock tenuto.

Risultati attesi (2026-12-27, seed 42): S=14 batte S=7 del ~10–13% a livello
di kernel (B=1/B=4, `results/smoke-t01/`), parità a B=8 (−0.8%,
`results/20261227T114813Z-df2/`); correttezza vs riferimento host PASS.

## Riprodurre T02 e T03

```bash
cd experiments/20sm
./runner/run_lab.sh gdn --chunks 10 --reps 5                                        # T02
./runner/run_lab.sh moe --t 1,8,16,64 --pctas 336,280,400,480 --reps 31 --warmup 8  # T03 decode
./runner/run_lab.sh moe --prefill --pt 256,1024,2048 --pfctas 12,14,16,18,20 \
    --reps 15 --warmup 4                                                            # T03 prefill
```

Atti (dettagli in `docs/kernel-inventory.md` §3.1–3.2): T02 — maschera
`PICO_GDN_OPT_MASK=240150335` (V2 32 CTA) −4.7…−7.3% a livello kernel;
T03 — decode DN `PICO_MOE_PCTAS_DN=400` e/o `PICO_MOE_WARPS_DN=2`;
prefill `PICO_MOE_M9_TC_CTAS=20` (−5.7…−16.6% a T≥1024, overlap).
Run canonici in `results/` (decode `…120537Z`/`…120916Z`, prefill
`…122330Z`/`…122503Z`).

## Riprodurre T04 (LM Head + QSA)

```bash
cd experiments/20sm
# LM head: sweep canonico, A/B 56v80, default-rule (4xSM), reduced-plan
./runner/run_lab.sh lm
./runner/run_lab.sh lm --ab 56,80 --reps 9
./runner/run_lab.sh lm --blks 0 --occupancy
./runner/run_lab.sh lm --plan reduced
# QSA: tre superfici (t1 decode, sharedkv/tree verify), poi A/B vicini
./runner/run_lab.sh qsa --surface t1 --b 1,8 --pos0 511,4097 --splits 1,7,10,14,20,28
./runner/run_lab.sh qsa --surface shkv --u 512,0 --splits 1,7,10,14,20
./runner/run_lab.sh qsa --surface tree --splits 1,7,10,14
./runner/run_lab.sh qsa --surface t1 --b 8 --pos0 4097 --ab 7,10 --reps 9
```

Atti (dettagli in `docs/kernel-inventory.md` §3.3–3.4): LM head — regola
runtime 4×SM (80 CTA su Thor) −15…−19% sugli epiloghi fused M≥24, default
effettivo 80 con fallback 56; QSA — S=10 candidato per verify B≥2 e t1
sparse (−9.4% A/B t1 B=8/4097; −1.9/−2.6% sharedkv/tree), default
invariati (7 verify / 14 t1 B≥2 / 28 B=1 long-context). Run canonici:
LM `…125744Z`/`…125830Z`/`…125946Z`/`…125950Z`/`…130226Z`; QSA t1
`…134953Z`, shkv `…134955Z`, tree `…134535Z`, A/B `…134611Z`–`…134614Z`
+ `…135751Z`.

## T05 — report comparativo e raccomandazioni

Report completo (criteri a–e di #35):
[`docs/report-t05.md`](docs/report-t05.md) (italiano) e
[`docs/report-t05.en.md`](docs/report-t05.en.md) (sintesi inglese).
Figure: [`docs/assets/fig-t05-candidates.png`](docs/assets/fig-t05-candidates.png)
(delta per fase: decode / verify / prefill) e
[`docs/assets/fig-t05-amdahl.png`](docs/assets/fig-t05-amdahl.png) (scenario
Amdahl teorico sul decode step); script: `fig/gen_t05_figs.py`.

Verdetto in una riga: i candidati vincono al microbench (GDN −4.7…−7.3%,
MoE DN −8.4…−10.9%, LM head −14.8…−18.9% su M≥24, QSA t1 −9.4%, DFlash2
−22.6…−24.9% su B=1) ma l'Amdahl teorico sul decode B=1 è ~1–3%; i levers
migliori sono prefill/TTFT. Sette candidati sotto feature flag con
rilevamento hardware a runtime e fallback upstream; nessun default promosso
senza finestra A/B full-model autorizzata (§6 del report).

## T06 — A/B full-model: candidate vs live (finestra autorizzata)

Finestra di manutenzione (issue #36, directiva utente 2026-12-27): container
`efestoai-candidate` (`127.0.0.1:8001`, 2 slot × 262144, image
`efestoai-thor-qwen4:1.2.0-rc1` da epic30/lab @ submodule `638188b`) a fianco
del live (`:8000`, invariato); protocollo #26 invariato su entrambi gli
endpoint, poi spegnimento del candidate. Report:
[`docs/report-t06.md`](docs/report-t06.md) (italiano, completo) e
[`docs/report-t06.en.md`](docs/report-t06.en.md) (sintesi inglese). Verdetto
in una riga: **promote** della config combinata sui C1 puliti (longctx 255K
TPOT −11.0/−12.3%, throughput c1 +10.9%; regressioni confinate: 131K +5.9%,
C4/C8 = confound slot 2-vs-8); rollback = image `1.1.0`/`1.0.1` o i knob a 7.
**Post-finestra (2026-12-27)**: la config è stata promossa — merge in `main`,
release **1.2.0** (immagine Docker Hub pubblicata, `install-manifest.json`
`stable: 1.2.0`, knob promossi nei default del compose e nel `.env` generato
da `install.sh` per release ≥ 1.2.0). Il live è stato riavviato sulla 1.2.0
con 4 slot; dettagli e addendum in [`docs/report-t06.md`](docs/report-t06.md)
§9 e in [`reports/pico-v0.14.0/release-notes-1.2.0.md`](../../reports/pico-v0.14.0/release-notes-1.2.0.md).
Tooling: `runner/gen_t06_tables.py` (join baseline×candidate →
tabelle markdown, `--longctx-from` per le righe longctx) e `fig/gen_t06_figs.py`
(figure delta, palette T05). Dati grezzi: `benchmarks/results/
20261227-t06-ab{,-cand,-c4,-cand-c4,-warm,-cand-quiet,-cand-lc}/`.

## Post-release 1.2.0 — release 1.2.1 (layout C04 di default)

**2026-12-27, directiva utente**: il layout **C04** dell'esperimento #14
(`reports/cuda-library-pruning/REPORT.md` — link statico + `nvprune`
sm_110/sm_110a su cuBLAS e cuBLASLt + strip) diventa il **default di build**
del repo: `ARG LINK_MODE=static`, `PRUNE_CUBLAS=sm110`, `PRUNE_LT=sm110` nel
Dockerfile e nei build-arg del compose (l'override 1.2.0 resta documentato:
`LINK_MODE=dynamic PRUNE_CUBLAS=none PRUNE_LT=none`). L'immagine di release
**1.2.1** (`xcesco/efestoai-thor-qwen4:1.2.1`) monta lo **stesso motore**
della campagna (`epic30/lab @ 638188b`, stessi knob promossi): cambia solo
il layout delle librerie NVIDIA — `/usr/local/cuda/lib64` contiene solo
`libcudart.so.13`, `ldd` non risolve libcublas/libcublasLt. Footprint:
**366 MiB compressi / 0,58 GiB estratti** (−30,9% / −24,0% rispetto alla
1.2.0 dynamic-link; pari entro lo 0,01% al layout C04 della 1.1.0;
`benchmarks/results/measure-121/`). La parità prestazionale del prune era
già dimostrata nell'esperimento #14 (±4%); una finestra A/B accoppiata
1.2.1-vs-1.2.0 (stesso protocollo #26, C1, 3 repliche) la riconferma sul
motore della campagna — dati in
[`reports/pico-v0.14.0/release-notes-1.2.1.md`](../../reports/pico-v0.14.0/release-notes-1.2.1.md).
Nota di build: cambiare il **valore** di un `ARG` invalida la cache dei
layer a valle (ricompilazione completa dei 20 object); con un `.env` che
pinna `PICO_IMAGE`, `make build` taga la build con quel valore — per una
nuova release taggare esplicitamente (`docker tag <id> efestoai-thor-qwen4:1.2.1`).

## Struttura

```
lab/           TU di misura (lab_util.cuh + un banco per famiglia)
runner/        run_lab.sh (lock, health, gate memoria, monitoraggio)
results/       un direttorio per RUN_ID (CSV + manifest + log)
docs/          inventario kernel e architettura del banco
build/         artefatti compilati (gitignored)
```