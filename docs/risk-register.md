# Registro dei rischi — Pico-Qwen4 Jetson Thor

| ID | Rischio | Prob. | Impatto | Mitigazione / stato |
|----|---------|-------|---------|---------------------|
| R-01 | La grid dei kernel upstream è calibrata su 14 SM (DRIVE Thor); Odino ne ha 20 → sottoutilizzo GPU o quantizzazione wave sfavorevole | Alta (certa) | Medio (prestazionale, non di correttezza) | Fase 6: ricalibrazione A/B di `kQsaSplits`, `kDfSplits`, `kQsaSplitsT1`, grid persistenti (`<<<56>>>`, `<<<14>>>`, `<<<28>>>`). Baseline misurata prima di ogni modifica. |
| R-02 | Il runtime compat DRIVE (`cuda13/compat/libcuda.so` 620.81) non è compatibile con il driver L4T OpenRM di Jetson | Alta (certa se usato) | Alto | **Non si usa**: si compila da sorgente e si usa il libcuda iniettato da NVIDIA Container Toolkit. Verifica dipendenze dinamiche dell'eseguibile in Fase 2 (`ldd`). |
| R-03 | RAM/GPU disponibile (~37–40 GiB) insufficiente a caricare i pesi NVFP4 (~47 GB su disco) in coesistenza con vLLM (`qwen4`, porta 8000) | Alta | Alto (blocca Fase 3/4/5) | Non arrestare vLLM senza autorizzazione. Eseguire ora Fase 0–2 (test kernel senza modello). Richiedere all'utente una finestra di test dedicata (o l'autorizzazione a fermare il container `qwen4`) prima della Fase 3. **Aggiornamento 2026-12-19: memoria disponibile salita a ~59–60 GiB; l'utente ha autorizzato la Fase 3 in memoria condivisa con contesto limitato (8K, slot 1), con monitoraggio della pressione e interruzione se necessario. Nessuna modifica ai servizi vLLM.** |
| R-04 | cuBLAS host 13.4.1.3 vs 13.11.0.59 atteso da upstream: API o comportamenti diversi | Media | Medio | Build con CUDA 13.2 host; se fallisce, usare nel builder un toolkit CUDA 13.5+ (nel container, non sull'host). Test di correttezza kernel come gate. |
| R-05 | HugePages: `ensure_hugepages.sh` potrebbe essere necessario (come su DRIVE OS) | Media | Medio | Vincolo: non modificare hugepages senza autorizzazione. Verificare empiricamente il funzionamento senza; se indispensabile, chiedere. |
| R-06 | Differenze di correttezza numerica tra build CUDA 13.2 (host) e release upstream 13.5.1 | Bassa-Media | Medio | Gate: `--test-kernels`, `--test-parity`, test loader/antiloop/spec-tree devono passare bit-exact come da upstream. Documentare qualsiasi scostamento. |
| R-07 | Il checkpoint RadixArk (11 shard, 46.9 GB) potrebbe avere layout diverso da quello testato upstream (doc DRIVE cita ~23 GB) | Bassa | Medio | Verificare all'init del modello: il loader upstream carica safetensors per indice (`model.safetensors.index.json`). In caso di mismatch, confrontare con `local-inference-lab` (9 shard) presente nel container vLLM e documentare. |
| R-08 | Porta 8030 occupata da altri servizi nel frattempo | Bassa | Basso | Verificata libera oggi; il Makefile/compose la rende configurabile via `.env`. |
| R-09 | Credenziali: il container vLLM espone un `HF_TOKEN` | — | Alto se esposta | **Non copiare, non loggare, non committare.** I repo HF target sono pubblici: nessun token necessario per il download. |
| R-10 | Download HF interrotto/corrotto | Bassa | Basso | `hf download` è riprendibile; verifica size/sha dopo il download (manifest nel report). |
| R-11 | Build kernel molto lenta (file .cu da 20k+ righe, 14 core) | Alta (certa) | Basso | Build in background con log persistito; ccache opzionale nel builder. |
| R-12 | Spostamento di risultati/servizi esistenti durante i test | Bassa | Alto | Nessun arresto di container estranei; test confinati in container del progetto e porta 8030 su localhost. |

## Esperimenti falliti / risultati negativi

(verranno aggiunti man mano — policy: nessuna cancellazione di risultati precedenti.)