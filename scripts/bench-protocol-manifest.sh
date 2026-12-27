#!/usr/bin/env bash
# Regenerate benchmarks/protocol/manifest.json: sha256 checksums of the
# frozen benchmark files + repeatable commands + git provenance.
# No secrets, no private inputs. Usage: ./scripts/bench-protocol-manifest.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

python3 - <<'PY'
import hashlib, json, subprocess
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(".")
FILES = [
    "benchmarks/workloads/speedbench/writing.jsonl",
    "benchmarks/workloads/speedbench/summarization.jsonl",
    "benchmarks/workloads/speedbench/FREEZE-MANIFEST.json",
    "benchmarks/workloads/throughput/throughput_random_seed42.json",
    "benchmarks/workloads/longctx_32768.json",
    "benchmarks/workloads/longctx_131072.json",
    "benchmarks/workloads/longctx_255000_seed7_p25.json",
    "benchmarks/workloads/longctx_262144_seed7_p25.json",
    "benchmarks/workloads/longctx_8192.json",
    "benchmarks/runner/jetson_bench.py",
    "benchmarks/runner/freeze_speedbench.py",
    "benchmarks/runner/gen_throughput_prompts.py",
    "benchmarks/runner/gen_long_context.py",
    "scripts/run-jetson-bench.sh",
    "tests/jetson-bench/test_jetson_bench.py",
]

def sha256(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()

checksums = {}
for f in FILES:
    p = Path(f)
    checksums[f] = {"sha256": sha256(p),
                    "bytes": p.stat().st_size} if p.exists() else {"missing": True}

git = subprocess.run(["git", "rev-parse", "HEAD"], capture_output=True,
                     text=True).stdout.strip() or "unknown"

manifest = {
    "schema": 1,
    "name": "jetson-ai-lab-protocol-T01",
    "generated_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    "git_commit": git,
    "client": "benchmarks/runner/jetson_bench.py",
    "launcher": "scripts/run-jetson-bench.sh",
    "repeatable_commands": {
        "full_protocol_pico": "./scripts/run-jetson-bench.sh "
            "benchmarks/results/<run-id> --suites throughput,speedbench,longctx "
            "--concurrency 1,8 --replicates 3",
        "c4_extension": "./scripts/run-jetson-bench.sh benchmarks/results/<run-id>-c4 "
            "--suites throughput --concurrency 4 --replicates 3",
        "vllm_official": "PICO_PORT=<port> JB_RUNTIME=vllm JB_MODEL=<served-id> "
            "./scripts/run-jetson-bench.sh benchmarks/results/<run-id>-vllm "
            "--suites throughput,speedbench,longctx --concurrency 1,8 --replicates 3",
        "freeze_speedbench": "python3 benchmarks/runner/freeze_speedbench.py "
            "--qualitative-parquet <sb.parquet> --cnn-test-parquet <cnn.parquet> "
            "--outdir benchmarks/workloads/speedbench",
        "regen_throughput_prompts": "python3 benchmarks/runner/gen_throughput_prompts.py "
            "--seed 42 --num-prompts 50 --input-tokens 2048 "
            "--out benchmarks/workloads/throughput/throughput_random_seed42.json",
        "tests": "python3 -m pytest tests/jetson-bench -v",
    },
    "checksums": checksums,
}
out = Path("benchmarks/protocol/manifest.json")
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
print(f"written {out} ({len(checksums)} files)")
PY