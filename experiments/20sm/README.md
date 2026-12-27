# Banco 20 SM — Epic #30 (EfestoAI, Jetson AGX Thor T5000)

Microbenchmark di kernel per la ri-ottimizzazione nativa da 14 SM (DRIVE
Thor) a **20 SM** (Odino). Il servizio live `efestoai-thor-qwen4:1.1.0`
non viene toccato: nessuna seconda istanza del modello, lock GPU esplicito
fra i banco, dati grezzi preservati per ogni run.

- **Pin**: upstream `pico-thor-qwen4` v0.14.0 (`5a127b9`), patch console
  invariata (solo `web/app.js`).
- **Documentazione**: `docs/kernel-inventory.md` (assunzioni 14 SM per
  kernel), `docs/harness.md` (architettura e protocollo di misura).
- **Ramo**: `epic30/lab` (niente merge/deploy senza autorizzazione).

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

## Struttura

```
lab/           TU di misura (lab_util.cuh + un banco per famiglia)
runner/        run_lab.sh (lock, health, gate memoria, monitoraggio)
results/       un direttorio per RUN_ID (CSV + manifest + log)
docs/          inventario kernel e architettura del banco
build/         artefatti compilati (gitignored)
```