#!/usr/bin/env bash
# Download HF checkpoints (resumable). Public repos — no token required.
# Records exact revisions in models/MANIFEST.json for benchmark reproducibility.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p models

HF="${HF_BIN:-hf}"
command -v "$HF" >/dev/null 2>&1 || HF="python3 -m huggingface_hub"

declare -A REPOS=(
    ["Qwen4-35B-A3B-NVFP4"]="RadixArk/Qwen4-35B-A3B-NVFP4"
    ["Qwen4-35B-A3B-Dflash2"]="RadixArk/Qwen4-35B-A3B-Dflash2"
    ["Qwen4-35B-A3B-DFlash2-Agent"]="dari-ai/Qwen4-35B-A3B-DFlash2-Agent"
)

for name in "${!REPOS[@]}"; do
    repo="${REPOS[$name]}"
    dir="models/$name"
    echo ">>> Downloading $repo -> $dir"
    # shellcheck disable=SC2086
    $HF download "$repo" --local-dir "$dir"
done

# Record revisions
MANIFEST=models/MANIFEST.json
echo "{" > "$MANIFEST"
first=1
for name in "${!REPOS[@]}"; do
    repo="${REPOS[$name]}"
    sha=$(curl -s "https://huggingface.co/api/models/$repo" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("sha","unknown"))' 2>/dev/null || echo unknown)
    size=$(du -sh "models/$name" 2>/dev/null | cut -f1)
    [ $first -eq 0 ] && echo "," >> "$MANIFEST"
    first=0
    printf '  "%s": {"repo": "%s", "revision": "%s", "size": "%s"}' "$name" "$repo" "$sha" "$size" >> "$MANIFEST"
done
echo "" >> "$MANIFEST"
echo "}" >> "$MANIFEST"
echo ">>> Manifest written to $MANIFEST"
cat "$MANIFEST"