#!/usr/bin/env bash
# exp-measure-image.sh — misure omogenee per issue #14 (cuda-pruning).
# Misura UN'immagine locale: size compressa (content store), riga docker
# images (DISK USAGE / CONTENT SIZE), rootfs estratto (du nel container),
# dimensione di /usr/local/cuda/lib64 e /opt/pico, file delle librerie CUDA,
# ldd dell'engine. Stesso metodo per B00 e tutti i candidati.
# Uso: ./scripts/exp-measure-image.sh <tag|id> [out-dir]
#   out-dir: se dato, scrive measure-du.txt / measure-ldd.txt / measure.txt
#            al suo interno (creato se manca); altrimenti solo stdout.
set -uo pipefail
IMG="${1:?usage: exp-measure-image.sh <tag|id> [out-dir]}"
OUTDIR="${2:-}"

run() { docker run --rm --entrypoint sh "$IMG" -c "$1"; }

DU=$(run 'du -sx --block-size=1 / 2>/dev/null | tail -1
du -sb /usr/local/cuda/lib64 /opt/pico /opt/pico/bin 2>/dev/null
ls -l /usr/local/cuda/lib64/ 2>/dev/null')
LDD=$(run 'ldd /opt/pico/bin/pico-qwen4 2>&1')

MAIN="=== measure: $IMG ($(date -u +%FT%TZ)) ===
--- docker image inspect ---
$(docker image inspect "$IMG" --format 'id={{.Id}}
size_compressed_contentstore={{.Size}}
created={{.Created}}')
--- docker images row ---
$(docker images "$IMG")
--- du estratto (container) ---
$DU
--- ldd engine ---
$LDD"

echo "$MAIN"
if [ -n "$OUTDIR" ]; then
    mkdir -p "$OUTDIR"
    printf '%s\n' "$MAIN" > "$OUTDIR/measure.txt"
    printf '%s\n' "$DU" > "$OUTDIR/measure-du.txt"
    printf '%s\n' "$LDD" > "$OUTDIR/measure-ldd.txt"
fi