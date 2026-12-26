#!/usr/bin/env bash
# download-models.sh — pinned, integrity-checked, idempotent model downloads.
#
# Public HF repos: no token required. Revisions are PINNED in the table below
# (not "latest"), so a re-run always converges to the same bytes and
# benchmarks stay reproducible (configs/engine-defaults.yaml is the source
# of truth for the production profile: NVFP4 base + DFlash2-Agent drafter +
# OpenUncensored abliteration LoRA).
#
# Usage:
#   scripts/download-models.sh [download|check|list] [options]
#
# Modes:
#   download (default)  Download missing files at the pinned revision,
#                       verify integrity (sha256), rewrite models/MANIFEST.json.
#                       Idempotent: a model whose revision marker matches the
#                       pin and whose required files are present is skipped.
#   check               Verify the local install without downloading: revision
#                       markers, required files, shard completeness (NVFP4) and
#                       per-file sha256. Non-zero exit on any drift.
#   list                Show installed state / what would be downloaded.
#
# Options:
#   --force             Re-download every model even if the marker matches,
#                       and refresh the cached HF tree-API hash maps.
#   --models-dir DIR    Model directory (default: <repo>/models).
#   --hf BIN            HF CLI (default: $HF_BIN, else "hf").
#   -h, --help          This help.
#
# Integrity: expected sha256 per file comes from the HF tree API (LFS oid)
# at the pinned revision; files not covered by the tree API are hashed
# locally once and cached in models/.sha256cache (re-hashed only when the
# file size changes). The manifest (models/MANIFEST.json) records repo,
# revision, role and the per-file sha256 map; scripts/run-benchmark.sh
# copies it into benchmarks/results/<run>/checkpoints.json.
#
# Subspace asset (T02, issue #24): the rank-2 abliteration edit
# (abliteration_edit.safetensors, 421 KiB) comes from the UPSTREAM GitHub
# release — NOT from HF — and is installed inside the base checkpoint dir
# (Qwen4-35B-A3B-NVFP4/) so the v0.14 entrypoint auto-detects it. Every
# mode handles it: download fetches it (atomic, sha256-verified), check
# verifies it, list reports it, and MANIFEST.json records it under
# "subspace_asset". The LoRA stays in the table for pre-v0.14 profiles and
# historical benchmarks (never pruned).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODELS_DIR="$ROOT/models"
MODE="download"
FORCE=0
HF="${HF_BIN:-hf}"
command -v "$HF" >/dev/null 2>&1 || HF="python3 -m huggingface_hub"

while [ $# -gt 0 ]; do
    case "$1" in
        download|check|list) MODE="$1" ;;
        --force) FORCE=1 ;;
        --models-dir) MODELS_DIR="${2:?--models-dir needs a value}"; shift ;;
        --hf) HF="${2:?--hf needs a value}"; shift ;;
        -h|--help) awk 'NR>1 && /^set -euo/{exit} NR>1{print}' "$0"; exit 0 ;;
        *) echo "download-models.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# Model table (ordered). Revs pinned 2026-12-23; verified against the HF API
# (head of each repo equals the pin) and configs/engine-defaults.yaml.
# ---------------------------------------------------------------------------
NAMES=(
    "Qwen4-35B-A3B-NVFP4"
    "Qwen4-35B-A3B-Dflash2"
    "Qwen4-35B-A3B-DFlash2-Agent"
    "Qwen4-35B-A3B-DFlash2-v1"
    "Qwen4-35B-A3B-Uncensored-LoRA"
)

declare -A REPOS=(
    ["Qwen4-35B-A3B-NVFP4"]="RadixArk/Qwen4-35B-A3B-NVFP4"
    ["Qwen4-35B-A3B-Dflash2"]="RadixArk/Qwen4-35B-A3B-Dflash2"
    ["Qwen4-35B-A3B-DFlash2-Agent"]="dari-ai/Qwen4-35B-A3B-DFlash2-Agent"
    ["Qwen4-35B-A3B-DFlash2-v1"]="omkardamame/Qwen4-35B-A3B-DFlash2-v1"
    ["Qwen4-35B-A3B-Uncensored-LoRA"]="OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA"
)

declare -A REVS=(
    ["Qwen4-35B-A3B-NVFP4"]="b5e5f103d0413640b83981af5b9cb932fd0e6d53"
    ["Qwen4-35B-A3B-Dflash2"]="162f0a55c9d0649a91eaf7d4514df15f6c5c95c8"
    ["Qwen4-35B-A3B-DFlash2-Agent"]="3c4b6387b3e90fd0bf0cf4b1fbb0a6ae4d26d8f9"
    ["Qwen4-35B-A3B-DFlash2-v1"]="f5d4c4809f8dd1afffdd0db4c2d8cf56771888f7"
    ["Qwen4-35B-A3B-Uncensored-LoRA"]="9ee1c4d4a1857b24a48693361224671d3b54e30c"
)

declare -A ROLES=(
    ["Qwen4-35B-A3B-NVFP4"]="base"
    ["Qwen4-35B-A3B-Dflash2"]="drafter"
    ["Qwen4-35B-A3B-DFlash2-Agent"]="drafter"          # production drafter (T02 preset)
    ["Qwen4-35B-A3B-DFlash2-v1"]="drafter-legacy"      # historical benchmarks (baseline.md)
    ["Qwen4-35B-A3B-Uncensored-LoRA"]="lora"           # pre-v0.14 profiles (PICO_LORA_DIR); v0.14 = subspace asset below
)

# ---------------------------------------------------------------------------
# Subspace asset (T02, issue #24) — rank-2 abliteration edit, upstream
# GitHub release (NOT HF). Pinned size + sha256; lives INSIDE the base
# checkpoint dir so the v0.14 entrypoint auto-detects it.
# ---------------------------------------------------------------------------
SUBSPACE_URL="https://github.com/tu95/pico-thor/releases/download/v0.14.0/qwen4-abliteration_edit.safetensors"
SUBSPACE_SIZE=430552
SUBSPACE_SHA="0c8bee07c3b941e46b3753a43eaf9fa176d2911f044cdff8e45c41022a0dffc3"
SUBSPACE_DEST="Qwen4-35B-A3B-NVFP4/abliteration_edit.safetensors"

declare -A NOTES=(
    ["Qwen4-35B-A3B-Uncensored-LoRA"]="rank-2 abliteration LoRA (26 layers 8-33); upstream --lora applies the 52 linear-tensor projection; the 26 fused mlp.experts tensors are NOT applied by the upstream v0.10.0 loader"
)

declare -A REQUIRED=(
    ["Qwen4-35B-A3B-NVFP4"]="config.json model.safetensors.index.json"
    ["Qwen4-35B-A3B-Dflash2"]="config.json model.safetensors"
    ["Qwen4-35B-A3B-DFlash2-Agent"]="config.json model.safetensors"
    ["Qwen4-35B-A3B-DFlash2-v1"]="config.json model.safetensors"
    ["Qwen4-35B-A3B-Uncensored-LoRA"]="adapter_config.json adapter_model.safetensors"
)

MARKER=".pico-revision"          # per-model revision marker (inside models/<name>/)
SHA_CACHE=".sha256cache"         # "<name>/<relpath>\t<size>\t<sha256>"
TREE_DIR=".hf-tree"              # cached tree-API sha256 maps per model
MANI_TSV="$MODELS_DIR/.manifest-check.tsv"  # previous-manifest sha256 map (check mode)
REHASH=0                         # 1 = bypass the sha256 cache (check/download verify)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# sha256_of <name> <relpath> — sha256 of a local file. With REHASH=0 the value
# is served from models/.sha256cache (re-hash only when the file size changes);
# with REHASH=1 (check/download verification) the cache is bypassed and
# refreshed, so same-size content drift is caught.
sha256_of() {
    local name="$1" rel="$2" key size sum=""
    key="$name/$rel"
    size=$(stat -c%s "$MODELS_DIR/$name/$rel")
    if [ "$REHASH" -eq 0 ]; then
        sum=$(awk -F'\t' -v k="$key" -v s="$size" '$1==k && $2==s{print $3; exit}' \
            "$MODELS_DIR/$SHA_CACHE" 2>/dev/null || true)
    fi
    if [ -z "$sum" ]; then
        sum=$(sha256sum "$MODELS_DIR/$name/$rel" | awk '{print $1}')
        awk -F'\t' -v k="$key" '$1!=k' "$MODELS_DIR/$SHA_CACHE" > "$SHA_CACHE.tmp" 2>/dev/null || true
        mv "$SHA_CACHE.tmp" "$MODELS_DIR/$SHA_CACHE"
        printf '%s\t%s\t%s\n' "$key" "$size" "$sum" >> "$MODELS_DIR/$SHA_CACHE"
    fi
    printf '%s' "$sum"
}

# tree_hashes <name> — "relpath\tsha256" (LFS files only) from the HF tree API
# at the pinned revision; cached under models/.hf-tree/<name>.tsv. Empty output
# when the API is unreachable (verification then relies on local hashes only).
tree_hashes() {
    local name="$1" cache="$MODELS_DIR/$TREE_DIR/$name.tsv"
    if [ ! -s "$cache" ] || [ "$FORCE" -eq 1 ]; then
        mkdir -p "$MODELS_DIR/$TREE_DIR"
        if curl -sf --max-time 30 \
            "https://huggingface.co/api/models/${REPOS[$name]}/tree/${REVS[$name]}?recursive=true" \
            | python3 -c '
import json, sys
try:
    entries = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for e in entries:
    if e.get("type") != "file":
        continue
    lfs = e.get("lfs") or {}
    if lfs.get("oid"):
        print(e["path"] + "\t" + lfs["oid"])
' > "$cache.tmp" 2>/dev/null && [ -s "$cache.tmp" ]; then
            mv "$cache.tmp" "$cache"
        else
            rm -f "$cache.tmp"
        fi
    fi
    [ -s "$cache" ] && cat "$cache"
    return 0
}

# missing_required <name> — prints required files not present on disk.
missing_required() {
    local name="$1" rel
    for rel in ${REQUIRED[$name]}; do
        [ -f "$MODELS_DIR/$name/$rel" ] || echo "$rel"
    done
}

# marker_state <name> — echoes: missing | ok | stale(<dir rev>)
marker_state() {
    local name="$1" marker="$MODELS_DIR/$name/$MARKER" have
    [ -d "$MODELS_DIR/$name" ] || { echo missing; return; }
    have=$(cat "$marker" 2>/dev/null || true)
    if [ "$have" = "${REVS[$name]}" ]; then
        echo ok
    else
        echo "stale(${have:-none})"
    fi
}

# verify_model <name> — per-file sha256 against the tree API (LFS files) and
# shard completeness for the NVFP4 index. Accumulates into VERIFY_FAILS.
VERIFY_FAILS=0
verify_model() {
    local name="$1" dir="$MODELS_DIR/$name" rel expected sum fails=0
    local -a hashes
    mapfile -t hashes < <(tree_hashes "$name")

    while IFS= read -r rel; do
        sum=$(sha256_of "$name" "$rel")
        expected=$(printf '%s\n' "${hashes[@]:-}" | awk -F'\t' -v r="$rel" '$1==r{print $2; exit}')
        if [ -n "$expected" ] && [ "$expected" != "$sum" ]; then
            echo "    FAIL $rel: sha256 $sum != expected $expected (HF tree @ pinned rev)"
            fails=$((fails + 1))
        fi
        # Also compare against the previous manifest (drift detection for files
        # the tree API does not cover, e.g. non-LFS configs).
        if [ -s "$MANI_TSV" ]; then
            expected=$(awk -F'\t' -v n="$name" -v r="$rel" '$1==n && $2==r{print $3; exit}' "$MANI_TSV")
            if [ -n "$expected" ] && [ "$expected" != "$sum" ]; then
                echo "    FAIL $rel: sha256 $sum != recorded $expected (MANIFEST.json)"
                fails=$((fails + 1))
            fi
        fi
    done < <(cd "$dir" && find . -type f ! -path "./.cache/*" ! -name "$MARKER" ! -name ".gitattributes" \
             | sed 's|^\./||' | sort)

    # NVFP4: every shard referenced by model.safetensors.index.json must exist.
    if [ -f "$dir/model.safetensors.index.json" ]; then
        local shard
        while IFS= read -r shard; do
            [ -f "$dir/$shard" ] || { echo "    FAIL missing shard $shard (index)"; fails=$((fails + 1)); }
        done < <(python3 -c '
import json, sys
idx = json.load(open(sys.argv[1]))
for s in sorted(set(idx["weight_map"].values())):
    print(s)
' "$dir/model.safetensors.index.json")
    fi

    local miss
    miss=$(missing_required "$name")
    if [ -n "$miss" ]; then
        echo "    FAIL missing required: $(echo "$miss" | tr '\n' ' ')"
        fails=$((fails + $(echo "$miss" | wc -l)))
    fi
    VERIFY_FAILS=$((VERIFY_FAILS + fails))
    return 0
}

# ensure_subspace_asset — T02 (issue #24): fetch/verify the rank-2
# abliteration subspace asset (upstream GitHub release, NOT HF). Idempotent:
# size + sha256 verified on EVERY run (the asset is ~421 KiB — hashing is
# cheap and catches external corruption); atomic tmp + rename. Returns 1 on
# download/verify failure.
ensure_subspace_asset() {
    local dest="$MODELS_DIR/$SUBSPACE_DEST" tmp sum
    mkdir -p "$(dirname "$dest")"
    if [ -f "$dest" ] && [ "$(stat -c%s "$dest" 2>/dev/null || echo 0)" = "$SUBSPACE_SIZE" ]; then
        sum=$(sha256sum "$dest" | awk '{print $1}')
        if [ "$sum" = "$SUBSPACE_SHA" ]; then
            echo ">>> subspace asset: up to date (sha256 verified) — skipped (idempotent)"
            return 0
        fi
        echo ">>> subspace asset: sha256 mismatch (corrupt?) — re-downloading"
        rm -f "$dest"
    fi
    echo ">>> Downloading subspace asset ($SUBSPACE_SIZE bytes) -> $dest"
    tmp="$dest.tmp.$$"
    if ! curl -fL --retry 3 -o "$tmp" "$SUBSPACE_URL"; then
        rm -f "$tmp"
        echo "!!! subspace asset: download failed (partial removed; re-run to retry)" >&2
        return 1
    fi
    sum=$(sha256sum "$tmp" | awk '{print $1}')
    if [ "$sum" != "$SUBSPACE_SHA" ]; then
        rm -f "$tmp"
        echo "!!! subspace asset: sha256 mismatch after download (got $sum, expected $SUBSPACE_SHA)" >&2
        return 1
    fi
    mv "$tmp" "$dest"
    echo ">>> subspace asset: integrity OK (sha256 verified)"
}

# write_manifest — deterministic JSON manifest of every model in the table.
# Hashes are read from models/.sha256cache (REHASH=0): in download mode the
# preceding verification already re-hashed everything (REHASH=1) and
# refreshed the cache, so the manifest never re-reads 47 G of weights and a
# fully-skipped (idempotent) run stays sub-second.
write_manifest() {
    local meta="$MODELS_DIR/.manifest-meta.tsv" files="$MODELS_DIR/.manifest-files.tsv"
    local name dir rel sum size src
    REHASH=0
    : > "$meta"
    : > "$files"
    for name in "${NAMES[@]}"; do
        dir="$MODELS_DIR/$name"
        if [ -d "$dir" ]; then
            printf '%s\t%s\t%s\t%s\tinstalled\n' \
                "$name" "${REPOS[$name]}" "${REVS[$name]}" "${ROLES[$name]}" >> "$meta"
            while IFS= read -r rel; do
                sum=$(sha256_of "$name" "$rel")
                size=$(stat -c%s "$dir/$rel")
                src="computed"
                if tree_hashes "$name" | awk -F'\t' -v r="$rel" '$1==r{found=1} END{exit !found}'; then
                    src="hf-tree-lfs"
                fi
                printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$rel" "$size" "$sum" "$src" >> "$files"
            done < <(cd "$dir" && find . -type f ! -path "./.cache/*" ! -name "$MARKER" ! -name ".gitattributes" \
                      | sed 's|^\./||' | sort)
        else
            printf '%s\t%s\t%s\t%s\tnot-installed\n' \
                "$name" "${REPOS[$name]}" "${REVS[$name]}" "${ROLES[$name]}" >> "$meta"
        fi
    done
    # T02: subspace asset state for the manifest (421 KiB — hash directly).
    local_sub=""
    if [ -f "$MODELS_DIR/$SUBSPACE_DEST" ] \
       && [ "$(sha256sum "$MODELS_DIR/$SUBSPACE_DEST" | awk '{print $1}')" = "$SUBSPACE_SHA" ]; then
        local_sub=1
    fi
    python3 - "$meta" "$files" "$MODELS_DIR/MANIFEST.json" "$MODELS_DIR" "${NOTES[Qwen4-35B-A3B-Uncensored-LoRA]}" \
        "$SUBSPACE_DEST" "$local_sub" "$SUBSPACE_SHA" "$SUBSPACE_SIZE" "$SUBSPACE_URL" <<'PY'
import json, sys, datetime, os

meta_path, files_path, out_path, models_dir, lora_note = sys.argv[1:6]
sub_rel, sub_installed, sub_sha, sub_size, sub_url = sys.argv[6:11]

models = {}
with open(meta_path) as fh:
    for line in fh:
        name, repo, rev, role, status = line.rstrip("\n").split("\t")
        models[name] = {
            "repo": repo,
            "revision": rev,
            "role": role,
            "installed": status == "installed",
        }
        if role == "lora":
            models[name]["note"] = lora_note
with open(files_path) as fh:
    for line in fh:
        name, rel, size, sha, src = line.rstrip("\n").split("\t")
        models[name].setdefault("files", {})[rel] = {
            "size": int(size),
            "sha256": sha,
            "sha256_source": src,
        }
for name, m in models.items():
    m["total_size_bytes"] = sum(f["size"] for f in m.get("files", {}).values())

doc = {
    "generator": "scripts/download-models.sh",
    "generated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    "models_dir": os.path.abspath(models_dir),
    "models": {k: models[k] for k in sorted(models)},
    # T02 (issue #24): the rank-2 abliteration subspace asset — upstream
    # GitHub release (NOT HF), inside the base checkpoint dir.
    "subspace_asset": {
        "path": sub_rel,
        "source": "github-release",
        "url": sub_url,
        "size": int(sub_size),
        "sha256": sub_sha,
        "installed": sub_installed == "1",
        "note": "rank-2 abliteration edit (v0.14 engine); auto-detected by scripts/container-entrypoint.sh",
    },
}
with open(out_path, "w") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
    fh.write("\n")
PY
    rm -f "$meta" "$files"
    echo ">>> Manifest written to $MODELS_DIR/MANIFEST.json"
}

# ---------------------------------------------------------------------------
# Modes
# ---------------------------------------------------------------------------
mkdir -p "$MODELS_DIR" "$MODELS_DIR/$TREE_DIR"
touch "$MODELS_DIR/$SHA_CACHE"

case "$MODE" in
list)
    echo ">>> Model inventory ($MODELS_DIR)"
    for name in "${NAMES[@]}"; do
        state=$(marker_state "$name")
        printf '%-38s role=%-15s pin=%s state=%s\n' \
            "$name" "${ROLES[$name]}" "${REVS[$name]:0:12}..." "$state"
        if [ "$state" = ok ]; then
            du -sh "$MODELS_DIR/$name" 2>/dev/null | awk '{printf "    installed: %s\n", $1}' || true
            miss=$(missing_required "$name")
            if [ -n "$miss" ]; then
                echo "    MISSING: $(echo "$miss" | tr '\n' ' ')"
            fi
        else
            echo "    would download: ${REPOS[$name]} @ ${REVS[$name]}"
        fi
    done
    # T02: subspace asset (upstream GitHub release, not HF).
    if [ -f "$MODELS_DIR/$SUBSPACE_DEST" ] \
       && [ "$(sha256sum "$MODELS_DIR/$SUBSPACE_DEST" | awk '{print $1}')" = "$SUBSPACE_SHA" ]; then
        printf '%-38s role=%-15s sha=%s... state=ok\n' \
            "$(basename "$SUBSPACE_DEST")" "subspace" "${SUBSPACE_SHA:0:12}"
    else
        printf '%-38s role=%-15s sha=%s... state=missing\n' \
            "$(basename "$SUBSPACE_DEST")" "subspace" "${SUBSPACE_SHA:0:12}"
        echo "    would download: $SUBSPACE_URL"
    fi
    ;;

check)
    REHASH=1   # true verification: bypass the sha256 cache
    if [ -s "$MODELS_DIR/MANIFEST.json" ]; then
        python3 - "$MODELS_DIR/MANIFEST.json" > "$MANI_TSV" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for name, m in d.get("models", {}).items():
    for rel, f in m.get("files", {}).items():
        print(f"{name}\t{rel}\t{f['sha256']}")
PY
    fi
    echo ">>> Verifying local install ($MODELS_DIR)"
    rc=0
    for name in "${NAMES[@]}"; do
        state=$(marker_state "$name")
        if [ "$state" != ok ]; then
            echo "  $name: FAIL (state=$state, expected ${REVS[$name]:0:12}...)"
            rc=1
            continue
        fi
        before=$VERIFY_FAILS
        verify_model "$name"
        if [ "$VERIFY_FAILS" -gt "$before" ]; then
            echo "  $name: FAIL ($((VERIFY_FAILS - before)) problem(s))"
            rc=1
        else
            echo "  $name: OK (revision ${REVS[$name]:0:12}..., sha256 verified)"
        fi
    done
    # T02: subspace asset verification (rank-2 abliteration edit).
    sub_dest="$MODELS_DIR/$SUBSPACE_DEST"
    if [ -f "$sub_dest" ]; then
        sub_sum=$(sha256sum "$sub_dest" | awk '{print $1}')
        if [ "$sub_sum" = "$SUBSPACE_SHA" ]; then
            echo "  subspace asset: OK (sha256 verified)"
        else
            echo "  subspace asset: FAIL (sha256 $sub_sum != $SUBSPACE_SHA — corrupt? re-run download)"
            rc=1
        fi
    else
        echo "  subspace asset: FAIL (missing — re-run: scripts/download-models.sh download)"
        rc=1
    fi
    rm -f "$MANI_TSV"
    exit "$rc"
    ;;

download)
    REHASH=1   # verification after (re-)download re-hashes, no stale cache hits
    rm -f "$MANI_TSV"
    for name in "${NAMES[@]}"; do
        repo="${REPOS[$name]}"
        rev="${REVS[$name]}"
        dir="$MODELS_DIR/$name"
        state=$(marker_state "$name")

        if [ "$state" = ok ] && [ -z "$(missing_required "$name")" ] && [ "$FORCE" -eq 0 ]; then
            echo ">>> $name: up to date at ${rev:0:12}... — skipped (idempotent)"
            continue
        fi
        if [ "$state" = ok ] && [ "$FORCE" -eq 0 ]; then
            echo ">>> $name: revision matches but files incomplete — resuming"
        fi

        echo ">>> Downloading $repo @ ${rev:0:12}... -> $dir"
        mkdir -p "$dir"
        # shellcheck disable=SC2086
        $HF download "$repo" --revision "$rev" --local-dir "$dir"
        printf '%s\n' "$rev" > "$dir/$MARKER"

        before=$VERIFY_FAILS
        verify_model "$name"
        if [ "$VERIFY_FAILS" -gt "$before" ]; then
            echo ">>> $name: WARNING — integrity check reported $((VERIFY_FAILS - before)) problem(s)"
        else
            echo ">>> $name: integrity OK"
        fi
    done
    # T02: subspace asset (independent of the HF model markers).
    ensure_subspace_asset
    write_manifest
    ;;
esac