#!/usr/bin/env python3
"""Frozen synthetic prompts for the throughput suite (Jetson AI Lab protocol).

The NVIDIA tutorial (`vllm bench serve --dataset-name random
--random-input-len 2048 --random-output-len 128 --num-prompts 50`) uses random
token ids so token counts are exact. Our client has no access to the serving
tokenizer offline, so we freeze *seeded word-soup* prompts instead: random
words from a fixed vocabulary, sized to ~2048 tokens with a chars-per-token
ratio measured on this machine for Qwen4 (4.93, see gen_long_context.py).
The authoritative prompt token count is always the `usage.prompt_tokens`
reported by the service at run time (recorded per request).

Divergence from the tutorial is documented in reports/jetson-ai-lab/T01.md.

Usage:
  python3 benchmarks/runner/gen_throughput_prompts.py \
      --seed 42 --num-prompts 50 --input-tokens 2048 \
      --out benchmarks/workloads/throughput/throughput_random_seed42.json
"""
import argparse
import hashlib
import json
import random
from datetime import datetime, timezone
from pathlib import Path

# Fixed vocabulary (word soup): ~140 common English words, no domain bias,
# frozen here so the same seed always yields the same prompts.
VOCAB = """the of and a to in is you that it he was for on are as with his they i at
be this have from or one had by word but not what all were we when your can said there
use an each which she do how their if will up other about out many then them these so
some her make like him into time has look two more write go see number no way could
people my than first water been call who oil its now find long down day did get come
made may part over new sound take only little work know place year live me back give
most very after thing our just name good sentence man think say great where help through
much before line right too means old any same tell boy follow came want show also around
form three small set put end does another well large must big even such because turn
here why ask went men read need land different home us move try kind hand again picture
change off play spell air away animal house point page letter mother answer found
study still learn should america world""".split()

# chars-per-token measured 2026-12-20 on this machine for Qwen4 filler text
# (gen_long_context.py: 1049066 chars -> 212945 tokens). Word soup tokenizes
# slightly differently; the runtime usage fields remain authoritative.
CHARS_PER_TOKEN = 4.93


def make_prompt(rng: random.Random, target_chars: int) -> str:
    parts = []
    n = 0
    i = 0
    while n < target_chars:
        w = VOCAB[rng.randrange(len(VOCAB))]
        # sentence-ish punctuation so the text is not a bare word list
        if parts and (i + 1) % 18 == 0:
            parts[-1] += "."
        elif parts and (i + 1) % 7 == 0 and rng.random() < 0.3:
            parts[-1] += ","
        parts.append(w)
        n += len(w) + 1
        i += 1
    return " ".join(parts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--num-prompts", type=int, default=50)
    ap.add_argument("--input-tokens", type=int, default=2048,
                    help="target input length in tokens (authoritative count "
                         "comes from usage at run time)")
    ap.add_argument("--chars-per-token", type=float, default=CHARS_PER_TOKEN)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    rng = random.Random(args.seed)
    target_chars = int(args.input_tokens * args.chars_per_token)
    prompts = []
    for i in range(args.num_prompts):
        p = make_prompt(rng, target_chars)
        prompts.append({
            "index": i,
            "chars": len(p),
            "approx_tokens": round(len(p) / args.chars_per_token),
            "sha256": hashlib.sha256(p.encode()).hexdigest(),
            "text": p,
        })

    doc = {
        "id": f"throughput-random-seed{args.seed}",
        "suite": "throughput",
        "description": "Prompt sintetici seeded (word soup) per la suite throughput "
                       "in stile NVIDIA random dataset: input ~"
                       f"{args.input_tokens} token, {args.num_prompts} richieste. "
                       "Il conteggio token autorevole e' usage.prompt_tokens a run time.",
        "seed": args.seed,
        "num_prompts": args.num_prompts,
        "target_input_tokens": args.input_tokens,
        "chars_per_token_assumption": args.chars_per_token,
        "vocabulary_size": len(VOCAB),
        "generated_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "prompts": prompts,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, ensure_ascii=False, indent=1) + "\n")
    print(f"written {out}: {args.num_prompts} prompts, "
          f"~{prompts[0]['approx_tokens']} tokens each (approx), "
          f"file sha256={hashlib.sha256(out.read_bytes()).hexdigest()[:16]}")


if __name__ == "__main__":
    main()