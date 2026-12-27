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

## Struttura

```
lab/           TU di misura (lab_util.cuh + un banco per famiglia)
runner/        run_lab.sh (lock, health, gate memoria, monitoraggio)
results/       un direttorio per RUN_ID (CSV + manifest + log)
docs/          inventario kernel e architettura del banco
build/         artefatti compilati (gitignored)
```