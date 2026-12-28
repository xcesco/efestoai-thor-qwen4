#!/usr/bin/env bash
# issue39-build.sh — build the three #39 profiles from ONE identical source
# tree (same checkout, same submodule pin, same toolchain/base images).
#
#   A  static + nvprune sm110/sm110a   (1.2.1 C04 baseline)  -> dev-39-a
#   B  static, no prune                (isolate nvprune)     -> dev-39-b
#   C  dynamic, no prune               (1.2.0 B00 layout)    -> dev-39-c
#
# The local tag dev-39 is (re)pointed at A at the end; the immutable image
# IDs of all three are recorded in experiments/issue39/images.json.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PICO_SHA=638188b41d0108b286f6a3a7b4ed4fc2a51db966
export PICO_SHA BUILD_SHA
BUILD_SHA="$(git rev-parse HEAD)"
mkdir -p experiments/issue39 logs

build_one() { # build_one <tag> <link_mode> <prune_cublas> <prune_lt> <log>
    local tag="$1" lm="$2" pc="$3" pl="$4" logf="$5"
    echo "=== build $tag (LINK_MODE=$lm PRUNE_CUBLAS=$pc PRUNE_LT=$pl) $(date -u +%FT%TZ)"
    EFESTOAI_IMAGE="efestoai-thor-qwen4:$tag" \
    LINK_MODE="$lm" PRUNE_CUBLAS="$pc" PRUNE_LT="$pl" \
    IMAGE_VERSION=1.2.1 \
        docker compose build --progress plain >"$logf" 2>&1
    local id
    id="$(docker image inspect "efestoai-thor-qwen4:$tag" --format '{{.Id}}')"
    echo "=== $tag -> $id $(date -u +%FT%TZ)"
    printf '%s\t%s\t%s\t%s\t%s\n' "$tag" "$lm" "$pc" "$pl" "$id" >>experiments/issue39/images.tsv
}

: >experiments/issue39/images.tsv
build_one dev-39-a static  sm110 sm110 logs/issue39-build-a.log
build_one dev-39-b static  none  none  logs/issue39-build-b.log
build_one dev-39-c dynamic none  none  logs/issue39-build-c.log
docker tag efestoai-thor-qwen4:dev-39-a efestoai-thor-qwen4:dev-39
python3 - "$PWD" <<'PY'
import json, subprocess, sys, datetime
root = sys.argv[1]
rows = []
for line in open(f"{root}/experiments/issue39/images.tsv"):
    tag, lm, pc, pl, iid = line.rstrip("\n").split("\t")
    insp = json.loads(subprocess.run(
        ["docker", "image", "inspect", iid,
         "--format", '{{json .}}'], capture_output=True, text=True, check=True).stdout)
    rows.append({
        "tag": tag, "link_mode": lm, "prune_cublas": pc, "prune_lt": pl,
        "image_id": iid,
        "size_bytes": insp.get("Size"),
        "created": insp.get("Created"),
        "labels": {k: v for k, v in (insp.get("Config", {}).get("Labels") or {}).items()
                   if k.startswith(("io.efestoai", "org.opencontainers"))},
    })
out = {
    "issue": 39,
    "generated_utc": datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds"),
    "superproject_commit": subprocess.run(["git", "-C", root, "rev-parse", "HEAD"],
        capture_output=True, text=True, check=True).stdout.strip(),
    "upstream_ref": "epic30/lab",
    "upstream_sha": "638188b41d0108b286f6a3a7b4ed4fc2a51db966",
    "image_version": "1.2.1",
    "images": rows,
}
with open(f"{root}/experiments/issue39/images.json", "w") as f:
    json.dump(out, f, indent=2)
print("wrote experiments/issue39/images.json")
PY
echo "=== ALL BUILDS DONE $(date -u +%FT%TZ)"
