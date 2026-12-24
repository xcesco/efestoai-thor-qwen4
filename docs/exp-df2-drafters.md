# Campagna sperimentale sui drafter DFlash2 — branch `experiment/df2-drafters`

Worktree `/home/odino/git/pico-qwen4-exp`: campagna comparativa dei drafter
DFlash2 (D00 baseline produzione, D01 controllo rumore, D02 omkardamame v1)
con orchestratore autonomo, suite benchmark estesa e report automatico in
italiano.

Tutti i comandi (launch/status/log/stop/restore/report) e l'architettura
dell'harness sono documentati in [`exp/README.md`](../exp/README.md).

Il report comparativo completo (16 sezioni + chart PNG + HTML autonomo) è
generato da `exp/make_report.py` in `benchmarks/results/<run-id>/report.md`
e `report.html` al termine della campagna; i grezzi (CSV/JSONL) risiedono
nella stessa directory.

Esito atteso: nessuna promozione automatica in produzione — il drafter
vincitore va promosso manualmente (`PICO_DFLASH2_NAME`).
