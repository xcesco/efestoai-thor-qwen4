#!/usr/bin/env python3
"""Freeze the SPEED-Bench writing/summarization subsets used by T01/T02.

Provenance (pinned 2026-12-27):
- nvidia/SPEED-Bench, dataset revision 9a5e0b3efca111030a2c0fbaa05180d33f06d0d4,
  config `qualitative`, split `test`, file
  qualitative/test-00000-of-00001.parquet (880 rows, 80 per category).
- Placeholder resolution: the 80 summarization rows carry the marker
  "FULL BENCHMARK DATA SHOULD BE FETCHED FROM THE SOURCE USING SPECDEC_BENCH"
  with a `{article}` hole; the article text is resolved from
  abisee/cnn_dailymail, revision 96df5e686bee6baa90b8bee7c28b81fa3fa6223d,
  config 1.0.0, split test (all 80 src_ids match that split; verified).

Freezing rules (documented decisions, see reports/jetson-ai-lab/T01.md):
- Dataset order is preserved verbatim (no resampling): 80 writing + 80
  summarization prompts, in the order they appear in the qualitative parquet.
- Only turn 0 of each sample is used as the request prompt (single-turn
  completion semantics, aligned with how vllm bench serve consumes datasets);
  `n_turns` and `multiturn` are recorded so multi-turn samples stay visible.
- The placeholder marker sentence is stripped and `{article}` is substituted
  with the cnn_dailymail article text; nothing else is edited.

Usage:
  python3 benchmarks/runner/freeze_speedbench.py \
      --qualitative-parquet <path> --cnn-test-parquet <path> \
      --outdir benchmarks/workloads/speedbench
"""
import argparse
import hashlib
import json
import sys
from pathlib import Path

MARKER = "FULL BENCHMARK DATA SHOULD BE FETCHED FROM THE SOURCE USING SPECDEC_BENCH"
EXPECTED_PER_CATEGORY = 80
CATEGORIES = ("writing", "summarization")


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_parquet(path: Path):
    try:
        import pyarrow.parquet as pq
    except ImportError:
        sys.exit("pyarrow is required for freezing (pip3 install --user pyarrow==17.0.0)")
    return pq.read_table(str(path)).to_pylist()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--qualitative-parquet", required=True,
                    help="nvidia/SPEED-Bench qualitative/test-00000-of-00001.parquet")
    ap.add_argument("--cnn-test-parquet", required=True,
                    help="abisee/cnn_dailymail 1.0.0 test-00000-of-00001.parquet")
    ap.add_argument("--outdir", required=True)
    args = ap.parse_args()

    qual = read_parquet(Path(args.qualitative_parquet))
    if len(qual) != 880:
        sys.exit(f"unexpected qualitative row count: {len(qual)} (expected 880)")

    # category census (fail loudly, never silently partial)
    census = {}
    for r in qual:
        census[r["category"]] = census.get(r["category"], 0) + 1
    for cat in CATEGORIES:
        if census.get(cat) != EXPECTED_PER_CATEGORY:
            sys.exit(f"category {cat}: {census.get(cat)} rows (expected {EXPECTED_PER_CATEGORY})")

    cnn = {r["id"]: r["article"] for r in read_parquet(Path(args.cnn_test_parquet))}

    outdir = Path(args.outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    checksums = {}
    for cat in CATEGORIES:
        rows = [r for r in qual if r["category"] == cat]  # dataset order preserved
        out = outdir / f"{cat}.jsonl"
        n_resolved = 0
        with open(out, "w", encoding="utf-8") as f:
            for r in rows:
                prompt = r["turns"][0]
                if MARKER in prompt:
                    if "{article}" not in prompt:
                        sys.exit(f"{r['question_id']}: marker without {{article}} hole")
                    if r["src_id"] not in cnn:
                        sys.exit(f"{r['question_id']}: src_id {r['src_id']} not in cnn_dailymail test split")
                    prompt = prompt.replace(MARKER, "").strip()
                    prompt = prompt.replace("{article}", cnn[r["src_id"]])
                    n_resolved += 1
                rec = {
                    "question_id": r["question_id"],
                    "category": cat,
                    "sub_category": r.get("sub_category"),
                    "src_id": r["src_id"],
                    "source": r["source"],
                    "difficulty": r.get("difficulty"),
                    "multiturn": bool(r.get("multiturn")),
                    "n_turns": len(r["turns"]),
                    "prompt": prompt,
                }
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")
        checksums[out.name] = sha256_file(out)
        print(f"[ok] {out}: {len(rows)} prompts "
              f"({n_resolved} articles resolved from cnn_dailymail), "
              f"sha256={checksums[out.name][:16]}...")

    meta = {
        "generated_by": "benchmarks/runner/freeze_speedbench.py",
        "generated_utc": __import__("datetime").datetime.now(
            __import__("datetime").timezone.utc).isoformat(timespec="seconds"),
        "sources": {
            "speedbench": {
                "repo": "nvidia/SPEED-Bench",
                "revision": "9a5e0b3efca111030a2c0fbaa05180d33f06d0d4",
                "config": "qualitative", "split": "test",
                "file": "qualitative/test-00000-of-00001.parquet",
                "sha256": sha256_file(Path(args.qualitative_parquet)),
                "rows": len(qual),
            },
            "cnn_dailymail": {
                "repo": "abisee/cnn_dailymail",
                "revision": "96df5e686bee6baa90b8bee7c28b81fa3fa6223d",
                "config": "1.0.0", "split": "test",
                "file": "test-00000-of-00001.parquet",
                "sha256": sha256_file(Path(args.cnn_test_parquet)),
            },
        },
        "freezing_rules": [
            "dataset order preserved verbatim (80 per category)",
            "turn 0 only as request prompt; n_turns/multiturn recorded",
            "placeholder marker stripped, {article} substituted with cnn_dailymail text",
        ],
        "checksums": checksums,
    }
    (outdir / "FREEZE-MANIFEST.json").write_text(
        json.dumps(meta, indent=2, ensure_ascii=False) + "\n")
    print(f"[ok] {outdir / 'FREEZE-MANIFEST.json'}")


if __name__ == "__main__":
    main()