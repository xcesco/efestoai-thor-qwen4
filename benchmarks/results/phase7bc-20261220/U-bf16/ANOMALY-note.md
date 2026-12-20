# Anomalia di misura — U-bf16 (campagna r1, 2026-12-20)

## Fatto

I numeri `bench_runner` della config U-bf16 (questo directory, `bench/`) risultano
**non riproducibili**: code-edit 79.6 tok/s (vs 136.9 di S-bf16 nella stessa campagna),
cpp 41.5 (vs 94.0), json 42.8 (vs 84.7), longctx-8k 18.2 (vs 40.1), longctx-32k 19.5
(vs 50.9); prose 53.5 ≈ 57.0 (invariato).

## Verifiche fatte (stesso giorno, 19:40–19:43 UTC)

1. **Riepilogo campagna**: gating quiet rispettato a entrambi gli estremi
   (start: vLLM idle 256 s; end: idle 246 s → vLLM silenzioso per l'intera finestra
   19:25–19:29). Non è contesa vLLM.
2. **Test diretto engine** (stesso hardware, vLLM attivo su entrambi i rami):
   richieste code-edit identiche a quelle di bench_runner (chat, T=0, max_tokens=512):
   - standard: dec= 7.7 / 7.1 / 6.3 ms per token (pf warm 80 ms)
   - uncensored: dec= 9.9 / 5.8 / 5.5 ms per token → uncensored ≥ standard
3. **Ripetizione esatta della sequenza bench_runner** (warmup + 3 measure + ttft,
   workload subset solo code_edit) su engine uncensored appena riavviato:
   **163.3 / 163.2 / 162.5 tok/s** (AL 8.25) — il doppio del valore r1 (79.6).
   Stessa sequenza su standard: 135.8 / 127.9 / 137.1 (AL ~6.4) — coerente con r1
   (136.9). Quindi i numeri S-bf16 r1 sono validi; solo U-bf16 r1 è anomalo.
4. **Telemetria energia** (`bench/power.jsonl`, 1 Hz): GPU 21–35 W, 45–54 °C,
   RAM ~94 GB stabile → nessuna throttling termica/potenza durante la finestra anomala.
5. Coerenza con la sezione repro 7C della stessa campagna (metodologia engine
   `/api/bench`, finestra quiet): U-bf16 decode code 171.6 tok/s (AL 8.0) >
   S-bf16 155.1 (AL 6.92, borderline conteso) — direzione opposta a bench_runner r1.

## Conclusione

Causa **non identificata** con le telemetrie disponibili; l'anomalia riguarda
esclusivamente la finestra bench_runner di U-bf16 r1 (19:25–19:29). I dati restano
conservati (policy: nessun risultato cancellato) ma **non sono utilizzabili** per il
confronto 7B. La campagna **r2** (`../phase7bc-r2-20261220/`) è stata rilanciata
per produrre il dataset valido; se r2 ripeterà U-bf16 ≈ 160+ tok/s l'anomalia r1
è classificata transiente e respinta (precedente: anomalia +31.5% longctx Fase 6d,
`docs/test-report-phase6d.md`).