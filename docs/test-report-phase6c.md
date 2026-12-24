# Report Fase 6c — calibrazione dei parametri di runtime (drafter, DDTree, MoE, PLE)

**Data**: 2026-12-20 · **Piattaforma**: Jetson AGX Thor T5000 (20 SM), L4T R39.2.2 · **Servizio**: `pico-qwen4` 127.0.0.1:8030, 2 slot × 32K, memoria condivisa con vLLM `:8000` (R-03/R-13) · **Evidenze**: `benchmarks/results/calib3-20261220/`, `calib3-confirm-20261220/`, `calib3-highN-20261220/`

> **Nota 2026-12-21 (nota successiva al cut-over)**: tutte le misure qui riportate riguardano l'assetto di allora (:8030, 2 slot × 32K, GPU condivisa con vLLM `qwen4`). Assetto corrente: Pico `production` 8 slot × 256K su :8000, vLLM ritirato (`docs/switchover-qwen4-pico-20261221.md`, `docs/config-riferimento-7ub-20261221.md`). I verdetti restano validi per il regime misurato; il retest dei knob nel regime production è elencato fra le leve residue.

## Obiettivo

Dopo il falso negativo dei knob di split QSA/DFlash2 (Fase 6, v2), verificare se altri **knob runtime** dei sorgenti upstream offrano un incremento riproducibile dei tok/s sul T5000: precisione drafter DFlash2 (`PICO_DF2_NVFP4`), budget albero spec-tree (`PICO_DDTREE`), fusione MoE HC4 (`PICO_MOE_FUSE_HC4`), cache PLE (`PICO_PLE_CACHE_MB`). Profilo energetico lasciato a 120W su richiesta utente.

## Metodologia (3 passate)

1. **v3** (`scripts/calib-v3.sh`, 6 config, 3 repliche/workload): prima passata. Gating quiet ≥240 s ma con fallback "proceed tagged" — B ed E sono finite contese.
2. **v3b** (`scripts/calib-v3b.sh`, 4 config, gating quiet **stretto** con abort): conferma; B2/G2 comunque contese *durante* la campagna (vLLM attivo dopo il gate).
3. **v3c** (`scripts/calib-v3c.sh`, 4 config, **9 repliche/workload**, gating stretto): stima della banda di rumore.

Banda di rumore quantizzata: il confronto A-default vs F-ple2048 (differenza solo una cache di load-time, nessun effetto atteso su decode) mostra ±5% decode e fino +12% AL tra run → **segnali sotto ~10% non concludibili con 3 repliche**; v3c usa 9 repliche.

## Risultati (v3c high-N, finestre senza contesa)

Decode tok/s mediano (9 repliche/workload) e AL mediano:

| Workload | A3-default | B3-nvfp4 | D3-ddtree16 | G3-combo |
|---|---|---|---|---|
| code-edit-python-01 | **136.3** | 136.4 | 126.5 (−7.2%) | 63.7 (−53%) |
| code-programming-cpp-01 | **93.3** | 88.7 (−4.9%) | 87.8 (−5.9%) | 87.4 (−6.3%) |
| json-structured-01 | 84.5 | **88.6** (+4.9%) | 87.0 (+3.0%) | 83.6 (−1.1%) |
| longctx-8k-seed7 | 39.7 | **41.7** (+5.0%) | 40.4 (+1.8%) | 40.5 (+2.0%) |
| text-prose-it-01 | 55.9 | **56.3** (+0.7%) | 55.3 (−1.1%) | 54.9 (−1.8%) |
| **Aggregato (mediana)** | 84.5 | 88.6 (+4.9%) | 87.0 (+3.0%) | 83.6 (−1.1%) |
| Potenza VDD_GPU media | 21.5 W | 21.8 W | 24.4 W (+13%) | 24.6 W |

AL mediano: ddtree16 riproduce il guadagno per la **terza volta** (+4.5%…+13.9% su tutti i profili); nvfp4 **non** mostra guadagno AL coerente (−3%…−7% su 4 profili su 5, solo code-edit +4.5%).

Configurazioni scartate nelle passate precedenti: E-moe-fuse (entro rumore, contesa), C-ddtree0 (baseline lineare: −19…−29% → quantifica il valore dell'albero auto), F-ple2048 (nessun effetto su decode, come previsto: cache di load-time).

## Analisi

- **B3 (NVFP4 drafter)**: il segnale AL+8% di B2 (contesa) non si riproduce in quiet ad alto N; l'aggregato +4.9% è dentro la banda di rumore e senza supporto meccanicistico (AL incoerente). **Rifiutato.**
- **D3 (ddtree16)**: AL più alto è robusto (3 run), ma il tok/s netto **non migliora** (code-edit −7.2%, cpp −5.9%) e la potenza sale +2.9 W → energia/token peggiore. Meccanismo: albero più grande = più token da verificare per step; sui profili ad AL già alto (code-edit 6.5) i rami aggiuntivi vengono rifiutati e il costo di verifica non è ripagato — il "verify cliff" M>8 (B=1) documentato nei sorgenti. La modalità **auto** upstream (N=12 solo, 8 con B≥2) è già il compromesso ottimale. **Rifiutato.**
- **G3/G2 (combo nvfp4+ddtree16)**: regressione severa e selettiva su code-edit (−53…−56%) in due run indipendenti, con TTFT ×2 in v3b. **Rifiutato.**
- **A-default stabile tra pass** (86.1 / 84.2 / 84.5 aggregato): i controlli interni sono coerenti; la deriva vs v2 (91.0) è tra finestre diverse, dentro la banda QSA inter-campagna.

## Verdetto

**Nessun parametro di runtime offre un incremento riproducibile dei tok/s sul T5000**: i default upstream (DDTree auto, drafter FP8, MoE fuse off, split 7) restano la configurazione ottimale anche a 20 SM. Estende a Drafter/DDTree/MoE/PLE il risultato negativo della Fase 6 (split QSA/DFlash2). Le uniche leve residue sono strutturali, non da knob: finestra GPU dedicata (×2.2 vs contesa), concorrenza 3–4 slot (scaling ~1.69× già misurato a c=2), profilo energetico (richiede autorizzazione host).

## Riproducibilità

```bash
./scripts/calib-v3.sh    # prima passata (6 config)
./scripts/calib-v3b.sh   # conferma (4 config, quiet stretto)
./scripts/calib-v3c.sh   # high-N 9 repliche (4 config, quiet stretto)
python3 -I scripts/compare_calib.py benchmarks/results/calib3-highN-20261220
```