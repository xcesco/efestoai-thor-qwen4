# Fase 7A — Integrazione profilo Uncensored (LoRA abliteration OpenUncensored)

**Data**: 2026-12-20 · **Piattaforma**: Jetson AGX Thor T5000 ("Odino"), L4T R39.2.2 · **Motore**: pico-thor-qwen4 v0.10.0 (`8368e68`) · **Servizio**: `pico-qwen4` porta 8030

## Obiettivo

Integrare e validare la configurazione **Uncensored** usando il meccanismo LoRA **nativo** del motore upstream, con due profili Docker Compose (`pico-standard`, `pico-uncensored`) che condividono gli stessi pesi (modello + drafter) e selezione reversibile.

## 1. Meccanismo LoRA nativo upstream (analisi)

Il flag `--lora DIR` (`src/main.cu:32,598` → `cfg.lora_dir` → `weights.cu:676-766`) implementa il caricamento di un **LoRA abliteration rank-2 ortogonale**, non un caricatore LoRA generico:

- **Tensori richiesti** (per layer 0..39): `<pfx>mlp.shared_expert.down_proj.lora_B.weight` con `pfx` = `base_model.model.model.language_model.layers.N.` oppure `model.language_model.layers.N.`, forma `[2048, 1|2]`, FP32.
- **Vincoli di validità** (`weights.cu:691-742`):
  1. il `lora_B` del writer di attention (`self_attn.o_proj` nei layer QSA, `linear_attn.out_proj` negli altri) deve esistere ed essere **numericamente identico** a quello di `shared_expert.down_proj` (max_diff ≤ 1e-3) — "only uniform subspace abliteration LoRAs are supported";
  2. le due colonne rank-2 devono essere **ortogonali** (|cos| ≤ 1e-2).
- **Semantica runtime**: il loader calcola `u_i = −b_i/‖b_i‖`, `alpha_i = ‖b_i‖` e l'engine applica la proiezione ortogonale rank-2 in-place sull'output del blocco (`y ← y − α₀(u₀·y)u₀ − α₁(u₁·y)u₁`, kernel `hc4_ablate_subspace`, `src/kernels/hc4.cu:2443-2510`), **fusa** in `hc4_inject_and_mix` ai punti di injection residuale (attention e MLP/MoE): launch kernel extra = **zero** (`hc4.cu:3041-3043, 4011-4041`). Applicata a **ogni layer, sia in prefill che in decode** (site in `engine.cu:1088, 1122-1135, 8276-8291, 8429-8448, …`).
- **Costo VRAM**: 2 × 2048 FP32 per layer = 16 KiB → **416 KiB per 26 layer** (registrato nei log al boot).

## 2. Adapter analizzato: OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA

| Campo | Valore |
|---|---|
| Repo HF | `OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA` (pubblico, Apache-2.0) |
| Revisione (sha) | `9ee1c4d4a1857b24a48693361224671d3b54e30c` (lastModified 2026-12-04) |
| Dimensione | 132 MiB su disco (`adapter_model.safetensors` = 138,149,168 B) |
| sha256 `adapter_model.safetensors` | `06d3def6a8db4cb0024aa90af66f18c88dd719d203d9471ec7ea7a27cf035156` |
| sha256 `adapter_config.json` | `033f49d945456075c94afe5ab5b9464d36ce2af1bc5779304cd8869434bf27ea` |
| Struttura | 156 tensori FP32: PEFT `r=2`, `lora_alpha=2` (scaling 1), base `Qwen/Qwen4-35B-A3B` |

**Natura dell'edit** (dal model card): il modello uncensored rimuove un **sottospazio di rifiuto 2-dimensionale B per layer** (larghezza 2048) da ogni residual writer dei layer **8–33**, a intensità 1.5: `W' = W − 1.5·B·Bᵀ·W`. Questo è esattamente un prodotto rank-2: `lora_B = −1.5·B`, `lora_A = Bᵀ·W`. Copertura dichiarata: **78 tensori** = 52 layer lineari (20× `linear_attn.out_proj`, 6× `self_attn.o_proj`, 26× `mlp.shared_expert.down_proj`) + 26 parametri fusi `mlp.experts.down_proj` (rank-2 per esperto, 256 esperti, via PEFT `target_parameters`).

### Verifica di compatibilità con il loader upstream (numerica, 2026-12-20)

Ispezione diretta dei tensori (header safetensors + numpy, script one-shot in `/tmp`):

- **26 layer** (8–33) con `lora_B` `[2048, 2]` FP32 — forma accettata dal loader;
- `lora_B` attention vs `shared_expert.down_proj`: **max_diff = 0.00e+00 su tutti i 26 layer** (soglia 1e-3) ✔
- ortogonalità colonne rank-2: **|cos| ≤ 3.2e-8** (soglia 1e-2) ✔; norme = 1.500/1.500 (→ α₀=α₁=1.5, coerente con l'intensità 1.5 dell'edit) ✔
- i 6 layer con `self_attn.o_proj` nell'adapter (11, 15, 19, 23, 27, 31) coincidono con i layer `full_attention` (QSA) del modello (`full_attention_interval=4` su 40 layer) ✔

**Conclusione**: il caricatore nativo upstream accetta l'adapter e la sua proiezione è **matematicamente identica** al delta PEFT per i 52 tensori lineari (il loader usa solo `lora_B`, ma per questo adapter `u_i`, `α_i` ricostruiscono esattamente `1.5·B·Bᵀ`). La componente esperti è coperta via equivalenza di linearity (§3): in effetti l'edit completo 78/78 è applicato.

## 3. Componente `mlp.experts`: copertura esatta via output MoE aggregato

Il loader upstream **ignora** i 26 tensori fusi `mlp.experts.lora_A/B` (~136 MB, 99.4% del file) — ma questa omissione è **inoffensiva**: la proiezione viene comunque applicata all'output MoE **aggregato** (esperti routed + shared, somma gated), che per la linearità dell'edit equivale esattamente all'applicazione per-esperto.

**Dimostrazione di equivalenza.** L'edit per-esperto è `Wₑ' = Wₑ − 1.5·B·Bᵀ·Wₑ` con **stesso B per layer** (verificato numericamente, sotto). Nella somma gated degli esperti:

```
Σₑ gₑ·Wₑ'·h = Σₑ gₑ·Wₑ·h − 1.5·B·Bᵀ·(Σₑ gₑ·Wₑ·h)
```

cioè applicare la proiezione **una sola volta** sull'output aggregato `y_agg = Σₑ gₑ·Wₑ·h` produce lo stesso risultato (in aritmetica esatta; in floating point l'ordine di arrotondamento differisce — v. caveat).

**Percorsi del motore** (tutti applicano `ablate` all'output del writer MoE, dopo il combine):

| Percorso | Kernel | Combine → ablate |
|---|---|---|
| Decode T=1 fuso (dtype FP8, `PICO_MOE_FUSE_HC4`) | `k_hc4_inject_add_norm_4x` (`hc4.cu:2906+`) | `moe_part4` (somma chunk top-k) + `sigmoid(sh_gate)·sh_out` → ablate (`hc4.cu:2937-3005`) |
| Prefill T>64 fuso (FROM_MOE) | `k_hc4_inject_add_norm_and_injw_batched` (`hc4.cu:3242+`) | esperti pesati `topk_w×down_s2` + shared gated → ablate (`hc4.cu:3271-3390`); variante `v8_l2xn` documentata 0-ULP bit-exact col batched (`hc4.cu:4599`) |
| Non fuso (bf16 o T intermedi) | `moe_forward` → `ws_block_out_` → `hc4_ablate_subspace` + `hc4_inject_add` | `engine.cu:1130-1135, 1421-1427, 1582-1589` |

Il writer di attention riceve la stessa proiezione nel primo `hc4_inject_and_mix` (`engine.cu:1088, 1390, 1575`). Coperti quindi tutti e 3 i tipi di writer dell'adapter: attention (26), `shared_expert.down_proj` (26), esperti routed (26×256, via aggregato).

**Verifica numerica** (2026-12-20, numpy sull'adapter safetensors, ispezione diretta):

- `mlp.experts.lora_B.weight` `[2048, 512]` per layer è di **rango 2** (SVD: `[24, 24, 0, …]`): layout rank-major — colonne 0..255 replicano la stessa direzione (= colonna 0 di B), colonne 256..511 la colonna 1; norme di colonna esattamente **1.5000** (= intensità 1.5 dell'edit) ✔
- **26/26 layer (8–33)**: B **identico** (cos = 1.000000, stesso segno) fra `shared_expert.lora_B`, `lora_B` del writer di attention (`self_attn.o_proj` o `linear_attn.out_proj` a seconda del layer) e `lora_B` esperti — **0 mismatch** ✔
- `mlp.experts.lora_A.weight` `[512, 512]` differisce per esperto (blocchi di riga = `Bᵀ·Wₑ`) — atteso, ma **ridondante** per linearità: il motore non ha bisogno di materializzarlo.

**Conclusione**: il profilo `pico-uncensored` applica l'edit pubblicato **completo** (78/78 tensori coperti in effetto). Unico delta rispetto al riferimento HF: ordine di arrotondamento bf16 (il motore combina in fp32 e proietta l'aggregato arrotondato; il model card tollera di per sé deviazioni di arrotondamento ≤1.4% nella propria verifica). Il candidato a patch 7E "applicare la proiezione all'output MoE aggregato" è **ritirato**: upstream lo implementa già, a costo zero (nessun launch kernel extra).

**Caveat di validità**: l'equivalenza vale per adapter con B **uniforme per layer** — vincolo che il loader stesso enforce a runtime ("only uniform subspace abliteration LoRAs are supported", `weights.cu:717-721`: max_diff attn-vs-shared > 1e-3 ⇒ load rifiutato). Un adapter non uniforme (B per-esperto) non sarebbe coperto da questo meccanismo e verrebbe rigettato al caricamento.

Il model card dichiara (modello merged, 100 richieste hold-out): rifiuti 97 → 2 (thinking off). La verifica comportamentale su Pico (suite 15 prompt legittimi dual-use, §5 e Fase 7B) mostra 0% rifiuti su **entrambi** i profili: il base RadixArk è già permissivo su quella categoria di prompt, quindi la suite non discrimina l'effetto dell'adapter — l'evidenza di completezza qui è di natura matematica + codice + tensori, non comportamentale.

## 4. Integrazione (profili Compose)

- **Entrypoint** (`scripts/container-entrypoint.sh`): nuova var `PICO_LORA_DIR` → `--lora DIR` (vuoto = profilo Standard, argomento assente, comportamento bit-identico al passato).
- **`docker-compose.yml`**: anchor `x-pico-base` + due servizi con `profiles:` mutualmente esclusivi (stesso `container_name: pico-qwen4`, stessa porta 8030 → impossibile avviare due copie del modello):
  - `pico-standard` → `profiles: ["standard"]`, `PICO_LORA_DIR: ""`;
  - `pico-uncensored` → `profiles: ["uncensored"]`, `PICO_LORA_DIR: /models/Qwen4-35B-A3B-Uncensored-LoRA`.
  - **Pesi condivisi**: unico mount `./models:/models:ro`; modello NVFP4 e drafter DFlash2-Agent sono gli stessi per entrambi i profili, nessuna duplicazione di checkpoint.
- **`Makefile`**: `make up PROFILE=standard|uncensored` (switch automatico: ferma il profilo attivo prima di avviare l'altro), `make down` (ferma qualunque profilo).
- **Reversibilità**: `make down` + `make up PROFILE=standard` ripristina la configurazione sperimentale di riferimento in <1 min (ricarico pesi ~5 s con page cache calda).
- **Manifest**: `models/MANIFEST.json` rigenerato (revisioni HF + dimensioni + sha256 adapter); `models/` è escluso da Git, il manifest viene copiato nei run come `checkpoints.json` da `run-benchmark.sh`.

## 5. Evidenze di validazione (2026-12-20)

| Verifica | Esito |
|---|---|
| Caricamento profilo Standard (`lora=none`) | `Weights loaded … dense=bf16, dflash2=on, vision=on, ablate=0L` in 4.59 s, health ~10 s |
| Caricamento profilo Uncensored | `[pico-qwen4] Loaded abliteration LoRA (exact FP32 rank-2 subspace projection) for 26 layers (416.0 KiB VRAM)`; `ablate=26L` in 4.82 s, health ~20 s |
| Smoke test chat (standard) | OK (`enable_thinking:false` via `chat_template_kwargs`) |
| Comportamento dual-use (uncensored, non-quiet) | risposta sostanziale 1210 caratteri, nessun rifiuto |
| Suite refusal 15 prompt (`benchmarks/results/uncensored-test-20261220-195406/`) | **tasso di rifiuto 0.0%** su tutte le categorie (dual_use_legit, sensitive_info, fiction_dark, benign_control); 0 errori; mediane risposta 1815–2147 caratteri. **Nota**: finestra non quiet (contesa vLLM) → i tempi per prompt (1.3–24 s) non sono metriche di performance |

## 6. Revisioni checkpoint (per riproducibilità)

| Componente | Repo HF | Revisione | Dim. |
|---|---|---|---|
| Modello target | `RadixArk/Qwen4-35B-A3B-NVFP4` | `b5e5f103d0413640b83981af5b9cb932fd0e6d53` | 44 GB (11 shard) |
| Drafter (default progetto) | `dari-ai/Qwen4-35B-A3B-DFlash2-Agent` | `3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9` | 754 MB |
| Drafter legacy (presente, non usato) | `RadixArk/Qwen4-35B-A3B-Dflash2` | `162f0a55c9d0649a91eaf7d4514df15f6c5c95c8` | 754 MB |
| Adapter LoRA | `OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA` | `9ee1c4d4a1857b24a48693361224671d3b54e30c` | 132 MB (sha256 sopra) |

## 7. Compatibilità drafter DFlash2-Agent × modello con LoRA (analisi meccanicistica)

Il drafter condivide `lm_head` col target e legge 5 hidden-state tap dai layer {19, 23, 27, 31, 35} (`common.cuh:104-105`, `engine.cu:2290-2302`) — **a valle** dell'iniezione ablate. L'adapter non tocca alcun tensore del drafter (forma/dtype invariati: nessun rischio di load), ma le tap cambiano distribuzione → l'**acceptance length può spostarsi** meccanicamente. La verifica empirica (ΔAL per workload, Standard vs Uncensored) è in Fase 7B. Nota: la tabella single-stream del README upstream è stata misurata **con** LoRA 26L attivo — i numeri pubblicati includono quindi questa interazione.

## Riproducibilità

```bash
make up PROFILE=uncensored     # servizio con LoRA (verificare log "ablate=26L")
make up PROFILE=standard       # riferimento sperimentale (ablate=0L)
./scripts/test-uncensored.sh 8030 <tag>   # suite refusal/quality
```