# Workload di benchmark — schema e inventario

[English](README.en.md) · **Italiano**

Ogni workload è un manifest JSON versionato con:

```json
{
  "id": "stringa univoca",
  "category": "text|reasoning|code|code_edit|json|tool_calling|agentic|screenshot|diagram|document|long_context",
  "description": "descrizione in italiano",
  "prompt": "testo del prompt (o lista di turni per conversazionali)",
  "images": [{"file": "percorso relativo", "sha256": "..."}],
  "params": {"max_tokens": 512, "temperature": 0.0, "seed": 1234},
  "eval": {"type": "exact|contains|json_schema|needle|none", "criteria": "..."},
  "context_target_tokens": 8192
}
```

Regole:
- Gli hash SHA256 degli allegati sono calcolati sul file reale (mai inventati).
- I seed sono fissati per garantire la riproducibilità.
- Il criterio principale è un benchmark agentico realistico, non il picco di tok/s (vedi le istruzioni del progetto).

## Inventario e stato

| Manifest | Categoria | Stato |
|---|---|---|
| `text_prose.json` | testo libero | ✅ pronto |
| `code_programming.json` | programmazione | ✅ pronto |
| `code_edit.json` | code editing | ✅ pronto |
| `json_structured.json` | JSON structured output | ✅ pronto |
| `tool_calling.json` | tool calling | ✅ pronto |
| `agentic_multiturn.json` | conversazioni agentiche multi-turno | ✅ pronto |
| `long_context_*.json` | contesti 8K–256K | ✅ generati con `benchmarks/runner/gen_long_context.py` (seed fisso, needle in posizione relativa; il conteggio token autorevole è registrato dal runner dai campi `usage` del servizio) |
| `t08_262144full_seed7.json` | contesto pieno T08 | ✅ generato con `gen_long_context.py --target-tokens 259500 --needle-pos 0.97 --chars-per-token 4.93`: **260786 prompt token misurati** dal servizio (needle a 96.7% del documento — verifica assenza troncamento a contesto pieno); usato da `scripts/t08-phase1.sh` |
| `reasoning_puzzle_seed7.json` | reasoning | ✅ pronto (T09): rompicapo aritmetico multi-step, risposta esatta `144` a temperature 0 (token di reasoning dal campo `usage` del servizio); usato da `scripts/t09-campaign.sh` |
| `screenshot_*.json`, `diagram_*.json`, `document_*.json` | multimodali | ⏳ da generare con immagini reali e hash calcolati |

I workload del progetto *Agentic LLM on Thor* (task esistenti) saranno recuperati e integrati quando le fonti saranno identificate (vedi ROADMAP).