# Suite agentica deterministica — n=11 per cella (warm rep 1–10)

*Scenario scripted 5 turni (summary→fix→json→rerun→confirm). Unità = sessione (un task): a C>1 le c sessioni girano in parallelo per replica. Metrica primaria sul pool WARM (replica ≥ 1: la rep 0 è cold-start post-boot, ~5× l'e2e) → n = 10×C sessioni per cella; stats complete (11 rep) in `summary.json`. `rerun_ok` = tools_ok del turno `rerun` (azione decisiva: `run_tests`); `done` = testo terminale «Done/passed»; `json_ok` = il turno `json` emette testo JSON parsabile (sul path openai il modello risponde spesso con una tool-call `write_file` → testo vuoto → False: artefatto del check, identico per tutti i candidati). Fonti: `D0x/agentic.json` (grezzi).*

| API | C | Cand. | n sess | e2e mediana | e2e min–max | CV% | tok mediano | rerun_ok | json_ok | done |
|---|---|---|---|---|---|---|---|---|---|---|
| anthropic | C1 | D00 (prod) | 10 | 9.1 s | 6.78–18.92 s | 40.1 | 701.0 | 1/10 | 8/10 | 1/10 |
| anthropic | C1 | D01 (rumore) | 10 | 7.99 s | 4.91–16.25 s | 42.8 | 641.0 | 2/10 | 5/10 | 4/10 |
| anthropic | C1 | D02 (v1) | 10 | 8.94 s | 5.63–26.73 s | 65.4 | 697.0 | 0/10 | 7/10 | 3/10 |
| anthropic | C2 | D00 (prod) | 20 | 13.08 s | 5.66–33.23 s | 44.9 | 845.5 | 4/20 | 14/20 | 6/20 |
| anthropic | C2 | D01 (rumore) | 20 | 12.45 s | 6.5–22.73 s | 33.7 | 821.0 | 0/20 | 14/20 | 5/20 |
| anthropic | C2 | D02 (v1) | 20 | 11.12 s | 5.54–55.05 s | 93.3 | 856.0 | 1/20 | 16/20 | 6/20 |
| anthropic | C4 | D00 (prod) | 40 | 12.53 s | 5.55–100.36 s | 115.0 | 638.0 | 2/40 | 25/40 | 13/40 |
| anthropic | C4 | D01 (rumore) | 40 | 10.67 s | 5.86–20.27 s | 36.8 | 704.0 | 5/40 | 23/40 | 14/40 |
| anthropic | C4 | D02 (v1) | 40 | 12.87 s | 3.62–86.73 s | 103.6 | 853.5 | 2/40 | 29/40 | 10/40 |
| openai | C1 | D00 (prod) | 10 | 6.18 s | 5.04–7.34 s | 11.9 | 632.5 | 10/10 | 0/10 | 10/10 |
| openai | C1 | D01 (rumore) | 10 | 3.85 s | 3.85–3.91 s | 0.6 | 591.0 | 10/10 | 0/10 | 10/10 |
| openai | C1 | D02 (v1) | 10 | 4.57 s | 4.57–4.58 s | 0.1 | 742.0 | 10/10 | 0/10 | 10/10 |
| openai | C2 | D00 (prod) | 20 | 8.25 s | 5.66–11.97 s | 19.9 | 711.5 | 20/20 | 0/20 | 20/20 |
| openai | C2 | D01 (rumore) | 20 | 7.97 s | 6.74–9.21 s | 15.2 | 1028.0 | 20/20 | 0/20 | 20/20 |
| openai | C2 | D02 (v1) | 20 | 6.31 s | 6.19–6.44 s | 1.4 | 734.0 | 20/20 | 0/20 | 20/20 |
| openai | C4 | D00 (prod) | 40 | 10.97 s | 7.42–13.68 s | 13.6 | 742.0 | 40/40 | 2/40 | 40/40 |
| openai | C4 | D01 (rumore) | 40 | 9.72 s | 6.84–12.96 s | 13.5 | 802.0 | 40/40 | 7/40 | 40/40 |
| openai | C4 | D02 (v1) | 40 | 8.94 s | 7.53–10.74 s | 13.2 | 798.0 | 40/40 | 0/40 | 40/40 |

## Rapporti mediani warm (D0x / D00)

| API | C | Confronto | e2e mediano | tok mediano |
|---|---|---|---|---|
| anthropic | C1 | D01/D00 | ×0.878 | ×0.914 |
| anthropic | C1 | D02/D00 | ×0.982 | ×0.994 |
| anthropic | C2 | D01/D00 | ×0.952 | ×0.971 |
| anthropic | C2 | D02/D00 | ×0.85 | ×1.012 |
| anthropic | C4 | D01/D00 | ×0.852 | ×1.103 |
| anthropic | C4 | D02/D00 | ×1.027 | ×1.338 |
| openai | C1 | D01/D00 | ×0.623 | ×0.934 |
| openai | C1 | D02/D00 | ×0.739 | ×1.173 |
| openai | C2 | D01/D00 | ×0.966 | ×1.445 |
| openai | C2 | D02/D00 | ×0.765 | ×1.032 |
| openai | C4 | D01/D00 | ×0.886 | ×1.081 |
| openai | C4 | D02/D00 | ×0.815 | ×1.075 |

*`×>1` = più lento / più token di D00. D01/D00 = soglia di rumore (stessi pesi).*
