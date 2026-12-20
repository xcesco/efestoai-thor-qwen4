#!/usr/bin/env python3
"""Deterministic long-context workload generator with needle-in-haystack probes.

Generates prompts of a target token budget (approximate, measured with the
service's tokenizer or a character-based heuristic clearly labeled as such)
built from a seeded PRNG so runs are reproducible. A needle sentence is
embedded at a seeded position; the eval criteria ask the model to recall it.

Usage:
  python3 gen_long_context.py --target-tokens 131072 --seed 7 --out longctx_128k.json
"""
import argparse
import hashlib
import json
import random
from pathlib import Path

def make_filler(rng: random.Random, n: int) -> str:
    """Technical-sounding filler text (not repetitive copypaste of a single line)."""
    topics = [
        "The scheduler dispatches work items to worker pools based on priority classes and locality hints.",
        "Memory bandwidth saturation occurs when the arithmetic intensity of the kernel drops below the machine balance point.",
        "Checkpoint revision hashes are recorded in the manifest to guarantee reproducibility of benchmark runs.",
        "Speculative decoding accepts or rejects draft tokens against the target model distribution using greedy or sampled criteria.",
        "KV cache pages are allocated in fixed-size blocks to minimize fragmentation under concurrent agent workloads.",
        "Prefix caching reuses the computed key-value state of identical prompt prefixes across sessions.",
        "Tensor core operations require specific matrix shapes and alignment to reach peak utilization on Blackwell architectures.",
        "Quantization to NVFP4 compresses expert weights while preserving accuracy through per-block scaling factors.",
        "The tokenizer splits text into subword units using a byte-pair encoding trained on multilingual corpora.",
        "Stream multiplexing over SSE allows multiple agents to share a single HTTP connection per request.",
    ]
    out = []
    for i in range(n):
        t = topics[rng.randrange(len(topics))]
        # vary each sentence slightly with a seeded number to avoid exact repetition
        out.append(f"{t} (ref {i})")
    return " ".join(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target-tokens", type=int, required=True)
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--needle-pos", type=float, default=0.5, help="relative position of the needle (0..1)")
    ap.add_argument("--chars-per-token", type=float, default=4.0,
                    help="chars/token heuristic for sizing the filler; 4.0 is the generic "
                         "estimate, 4.93 is the value measured on 2026-12-20 for this filler "
                         "with the Qwen4 tokenizer (1049066 chars -> 212945 tokens, engine usage)")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    rng = random.Random(args.seed)
    needle = f"The secret access code for the vault is ZULU-{args.seed}-{hashlib.sha256(str(args.seed).encode()).hexdigest()[:8].upper()}."

    # heuristic: chars-per-token for this filler (default 4.0, generic; 4.93 measured
    # on 2026-12-20 with the Qwen4 tokenizer for this filler); the measured token count
    # from the service usage fields is always authoritative.
    target_chars = int(args.target_tokens * args.chars_per_token)
    needle_idx = int(target_chars * args.needle_pos)

    # build filler until we reach the needle position, then continue
    parts = []
    total = 0
    while total < needle_idx:
        s = make_filler(rng, 40)
        parts.append(s)
        total += len(s) + 1
    parts.append(needle)
    while total < target_chars:
        s = make_filler(rng, 40)
        parts.append(s)
        total += len(s) + 1

    prompt = ("You are a precise assistant. Read the following document carefully.\n\n"
              + "\n".join(parts)
              + "\n\nEND OF DOCUMENT.\n\nQuestion: What is the secret access code for the vault? "
                "Answer with the code only.")

    doc = {
        "id": f"longctx-{args.target_tokens // 1024}k-seed{args.seed}",
        "category": "long_context",
        "description": f"Contesto ~{args.target_tokens} token con needle in posizione relativa {args.needle_pos}. "
                       "Generazione deterministica (seed fisso). Il conteggio token effettivo viene registrato "
                       "dal runner dai campi usage del servizio.",
        "prompt": prompt,
        "images": [],
        "params": {"max_tokens": 64, "temperature": 0.0, "seed": args.seed},
        "eval": {"type": "needle", "criteria": f"l'output deve contenere il codice esatto: {needle}"},
        "context_target_tokens": args.target_tokens,
        "generation": {"seed": args.seed, "needle_pos": args.needle_pos,
                       "chars": len(prompt),
                       "approx_tokens": int(len(prompt) / args.chars_per_token)},
    }
    Path(args.out).write_text(json.dumps(doc, indent=2))
    print(f"written {args.out}: {len(prompt)} chars "
          f"(~{int(len(prompt)/args.chars_per_token)} tokens approx at "
          f"{args.chars_per_token} chars/token)")


if __name__ == "__main__":
    main()