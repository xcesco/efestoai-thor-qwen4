# Benchmark workloads — schema and inventory

**English** · [Italiano](README.md)

Each workload is a versioned JSON manifest with the following fields
(the original manifests remain unchanged):

```json
{
  "id": "unique string",
  "category": "text|reasoning|code|code_edit|json|tool_calling|agentic|screenshot|diagram|document|long_context",
  "description": "description in Italian",
  "prompt": "prompt text (or list of turns for conversations)",
  "images": [{"file": "relative path", "sha256": "..."}],
  "params": {"max_tokens": 512, "temperature": 0.0, "seed": 1234},
  "eval": {"type": "exact|contains|json_schema|needle|none", "criteria": "..."},
  "context_target_tokens": 8192
}
```

Rules:
- SHA256 hashes of attachments are calculated from the actual files, never invented.
- Seeds are fixed for reproducibility.
- The main criterion is realistic agentic workload performance, not peak tokens/s (see project instructions).

## Inventory and status

| Manifest | Category | Status |
|---|---|---|
| `text_prose.json` | free text | ready |
| `code_programming.json` | programming | ready |
| `code_edit.json` | code editing | ready |
| `json_structured.json` | JSON structured output | ready |
| `tool_calling.json` | tool calling | ready |
| `agentic_multiturn.json` | agentic multi-turn conversations | ready |
| `long_context_*.json` | 8K–256K contexts | generated with `benchmarks/runner/gen_long_context.py` (fixed seed, needle at relative position; authoritative token count is captured from the service's `usage` fields) |
| `t08_262144full_seed7.json` | T08 full context | generated with `gen_long_context.py --target-tokens 259500 --needle-pos 0.97 --chars-per-token 4.93`: **260786 prompt tokens measured** by the service (needle at 96.7% of the document, confirming lack of truncation); used by `scripts/t08-phase1.sh` |
| `reasoning_puzzle_seed7.json` | reasoning (T09) | multi-step arithmetic puzzle, exact answer `144` at temperature 0 (reasoning token count from service `usage` fields); used by `scripts/t09-campaign.sh` |
| `screenshot_*.json`, `diagram_*.json`, `document_*.json` | multimodal | to be generated with real images and computed hashes |

Workloads from the *Agentic LLM on Thor* project are to be retrieved and
integrated once their sources are identified (see the [roadmap](../../ROADMAP.md)).

For the current Jetson AI Lab campaign, see the [English protocol](../protocol/README.en.md),
[reproduction guide](../../docs/benchmarks-jetson-ai-lab.md) and
[benchmark report](../../reports/jetson-ai-lab-benchmark/REPORT.en.md).
