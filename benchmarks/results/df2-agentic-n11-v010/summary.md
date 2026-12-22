# Suite agentica deterministica — n=11 per cella (warm rep 1–10)

*Scenario scripted 5 turni (summary→fix→json→rerun→confirm). Unità = sessione (un task): a C>1 le c sessioni girano in parallelo per replica. Metrica primaria sul pool WARM (replica ≥ 1: la rep 0 è cold-start post-boot, ~5× l'e2e) → n = 10×C sessioni per cella; stats complete (11 rep) in `summary.json`. `rerun_ok` = tools_ok del turno `rerun` (azione decisiva: `run_tests`); `done` = testo terminale «Done/passed»; `json_ok` = il turno `json` emette testo JSON parsabile (sul path openai il modello risponde spesso con una tool-call `write_file` → testo vuoto → False: artefatto del check, identico per tutti i candidati). Fonti: `D0x/agentic.json` (grezzi).*

| API | C | Cand. | n sess | e2e mediana | e2e min–max | CV% | tok mediano | rerun_ok | json_ok | done |
|---|---|---|---|---|---|---|---|---|---|---|
| anthropic | C1 | D00 (prod) | 10 | 6.73 s | 5.25–9.88 s | 25.2 | 714.0 | 0/10 | 7/10 | 3/10 |
| anthropic | C1 | D01 (rumore) | 10 | 9.25 s | 7.67–22.51 s | 44.2 | 717.0 | 1/10 | 8/10 | 2/10 |
| anthropic | C1 | D02 (v1) | 10 | 6.77 s | 3.77–17.32 s | 61.1 | 876.0 | 0/10 | 9/10 | 0/10 |
| anthropic | C2 | D00 (prod) | 20 | 10.02 s | 4.34–67.89 s | 133.7 | 891.0 | 0/20 | 16/20 | 5/20 |
| anthropic | C2 | D01 (rumore) | 20 | 10.96 s | 5.91–23.07 s | 38.3 | 700.5 | 1/20 | 16/20 | 5/20 |
| anthropic | C2 | D02 (v1) | 20 | 8.84 s | 4.32–65.75 s | 148.8 | 805.0 | 0/20 | 14/20 | 4/20 |
| anthropic | C4 | D00 (prod) | 40 | 13.04 s | 7.06–35.57 s | 55.8 | 811.5 | 2/40 | 31/40 | 11/40 |
| anthropic | C4 | D01 (rumore) | 40 | 11.75 s | 5.44–22.35 s | 28.5 | 681.5 | 5/40 | 23/40 | 11/40 |
| anthropic | C4 | D02 (v1) | 40 | 11.59 s | 4.02–74.36 s | 116.6 | 742.0 | 1/40 | 26/40 | 8/40 |
| openai | C1 | D00 (prod) | 10 | 3.84 s | 3.83–4.69 s | 6.6 | 591.0 | 10/10 | 0/10 | 10/10 |
| openai | C1 | D01 (rumore) | 10 | 3.84 s | 3.83–3.86 s | 0.2 | 591.0 | 10/10 | 0/10 | 10/10 |
| openai | C1 | D02 (v1) | 10 | 4.58 s | 4.56–9.42 s | 35.5 | 742.0 | 10/10 | 0/10 | 10/10 |
| openai | C2 | D00 (prod) | 20 | 7.95 s | 6.73–9.19 s | 15.2 | 1028.0 | 20/20 | 0/20 | 20/20 |
| openai | C2 | D01 (rumore) | 20 | 7.98 s | 6.74–9.21 s | 15.1 | 1028.0 | 20/20 | 0/20 | 20/20 |
| openai | C2 | D02 (v1) | 20 | 6.29 s | 6.2–6.39 s | 1.3 | 734.0 | 20/20 | 0/20 | 20/20 |
| openai | C4 | D00 (prod) | 40 | 7.96 s | 6.82–12.85 s | 15.8 | 724.0 | 40/40 | 1/40 | 40/40 |
| openai | C4 | D01 (rumore) | 40 | 7.93 s | 6.82–12.92 s | 15.7 | 724.0 | 40/40 | 1/40 | 40/40 |
| openai | C4 | D02 (v1) | 40 | 8.22 s | 7.42–10.68 s | 12.3 | 753.5 | 40/40 | 0/40 | 40/40 |

## Rapporti mediani warm (D0x / D00)

| API | C | Confronto | e2e mediano | tok mediano |
|---|---|---|---|---|
| anthropic | C1 | D01/D00 | ×1.374 | ×1.004 |
| anthropic | C1 | D02/D00 | ×1.006 | ×1.227 |
| anthropic | C2 | D01/D00 | ×1.094 | ×0.786 |
| anthropic | C2 | D02/D00 | ×0.882 | ×0.903 |
| anthropic | C4 | D01/D00 | ×0.901 | ×0.84 |
| anthropic | C4 | D02/D00 | ×0.889 | ×0.914 |
| openai | C1 | D01/D00 | ×1.0 | ×1.0 |
| openai | C1 | D02/D00 | ×1.193 | ×1.255 |
| openai | C2 | D01/D00 | ×1.004 | ×1.0 |
| openai | C2 | D02/D00 | ×0.791 | ×0.714 |
| openai | C4 | D01/D00 | ×0.996 | ×1.0 |
| openai | C4 | D02/D00 | ×1.033 | ×1.041 |

*`×>1` = più lento / più token di D00. D01/D00 = soglia di rumore (stessi pesi).*
