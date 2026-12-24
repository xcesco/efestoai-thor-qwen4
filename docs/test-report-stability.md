# Report dei test di stabilità — pico-qwen4-jetson-thor

**Data**: 2026-12-20 · **Servizio**: `pico-qwen4` su 127.0.0.1:8030 (slot 2 × 32K, memoria condivisa con vLLM `:8000` — autorizzazione R-03) · **Evidenze**: `benchmarks/results/stability-test-20261220-010700/`

## Obiettivo

Ultima categoria di test prevista dalle specifiche (piattaforma, kernel, inferenza, API, multimodali, agentici, **stabilità**): validare il comportamento del servizio su esecuzione prolungata — nessun fallimento, nessuna degradazione di latenza, nessun leak di memoria, sessione multi-turno crescente stabile.

## Strumento

`tests/stability/test_stability_suite.py` + wrapper `scripts/test-stability.sh` + target `make test-stability`:

1. **Soak**: N richieste chat sequenziali (round-robin su 5 prompt → esercizio del prefix cache), non-streaming, `max_tokens=256` (budget adeguato al modello reasoning); health-check ogni 10 richieste, abort dopo 3 fallimenti consecutivi.
2. **Multi-turno crescente**: 1 sessione, 8 turni con storico crescente (verifica riuso prefix cache sotto crescita contesto).
3. **Micro-burst di concorrenza** (opzionali, `--concurrency ≥ 2`): 5 round × c richieste parallele.
4. **Drift latenza**: mediana del primo vs ultimo quartile; soglia fail > 2.0× (warn 1.5×).
5. **Memoria**: `MemAvailable` host prima/dopo (memoria unificata, euristica leak senza root) + metriche `/metrics` (prefix-cache hit ratio, token in cache).

## Risultati (run completo, 150 richieste)

| Check | Esito | Dettaglio |
|-------|-------|-----------|
| preflight_health | PASS | `{"status":"ok","model":"qwen4-35b-a3b"}` |
| soak_no_failures | PASS | **0 fallimenti su 150** richieste in 587 s (~3.9 s/richiesta, 0.256 req/s) |
| multiturn_growth | PASS | 8/8 turni; wall 4.02 s → 5.06 s (crescita attesa dello storico, non degradazione) |
| latency_drift | PASS | ratio **1.03×** (quartile iniziale 3.89 s, finale 3.99 s; soglie warn 1.5, fail 2.0) |
| post_health | PASS | status 200 a fine run |
| memory_no_leak | PASS | `MemAvailable` 30.32 → 30.32 GiB (drop −0.01 GiB, soglia 8.0) |

**Complessivo: 6/6 PASS.** Prefix-cache hit ratio ~25.6% stabile (in→out), token in cache 9950 → 11755.

## Contesto di esecuzione (onestà dei dati)

Il run è avvenuto in **finestra di contesa** (R-13): il container vLLM `qwen4` aveva traffico agente esterno nei 30 minuti precedenti (63 righe "Running: [1-9]" nel log, vedi `vllm-activity.txt` nell'intervallo). Le ~3.9 s/richiesta e il drift 1.03× vanno letti in questo contesto: la stabilità (0 fallimenti, nessun leak, drift contenuto) è un esito robusto anche sotto contesa; i valori di latenza assoluti non sono baseline prestazionali (quella è `calib-20261220-v2/A-default`).

Nota: il micro-burst di concorrenza non è stato eseguito in questa run (`--concurrency 1`); la concorrenza 2-slot è già stata validata nelle fasi 4–6.

## Seconda esecuzione — regressione funzionale + soak sotto traffico reale (2026-12-20, 16:46)

Dopo il completamento della Fase 6d (superficie knob esausta), il servizio è stato ricontrollato nello stato di produzione (env container verificato: tutti i knob ai default) in condizioni operative vere — **vLLM con traffico agente attivo durante tutto il run** (9 righe "Running: [1-9]" nella finestra, `vllm-activity.txt`):

- **Regressione funzionale: 14/14 PASS** — API 7/7 (`api-test-20261220-164605`), agentiche 4/4 (`agentic-test-20261220-164610`), multimodali 3/3 (`vision-test-20261220-164622`, incluso input malformato → 400 senza degrade del servizio).
- **Soak 150 richieste: 6/6 PASS** (`stability-test-20261220-164627`) — 0 fallimenti in 600 s (~4.0 s/richiesta), drift 1.03× (3.94 → 4.06 s), multi-turno 8/8 (3.73 → 4.47 s), MemAvailable 31.9 → 32.0 GiB (nessuna deriva).

Conferma: la robustezza non dipende dalla finestra senza contesa — il servizio regge sia in quiet sia sotto traffico vLLM concorrente (i valori di latenza assoluti restano quelli della finestra senza contesa come riferimento prestazionale).

## Conclusione

Il servizio regge soak di 10 minuti sotto carico sequenziale continuo e con traffico vLLM concorrente: nessuna anomalia, nessuna degradazione misurabile, nessuna deriva di memoria. Criteri di stabilità v1 soddisfatti (due esecuzioni indipendenti, 12/12 check complessivi).