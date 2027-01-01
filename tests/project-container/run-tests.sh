#!/bin/sh
# CPU-only regression for container name resolution and mutex dry-run.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin" "$TMP/config"
cat > "$TMP/bin/docker" <<'MOCK'
#!/bin/sh
case "$1 $2" in
    "container inspect")
        case " ${MOCK_CONTAINERS:-} " in *" $3 "*) exit 0 ;; *) exit 1 ;; esac ;;
    "inspect -f")
        case " ${MOCK_CONTAINERS:-} " in *" $4 "*) echo running ;; *) exit 1 ;; esac ;;
    *) echo "Unexpected Docker operation: $*" >&2; exit 99 ;;
esac
MOCK
chmod +x "$TMP/bin/docker"
PATH="$TMP/bin:$PATH"; export PATH
unset EFESTOAI_CONTAINER_NAME PICO_CONTAINER_NAME GPU_MUTEX_PICO_CONTAINER
. "$ROOT/scripts/project-container.sh"
check() {
    actual=$(efestoai_resolve_container "$TMP/config" "${2:-}")
    [ "$actual" = "$1" ] || { echo "Expected $1, got $actual"; exit 1; }
    echo "PASS: $actual"
}
MOCK_CONTAINERS=; export MOCK_CONTAINERS
check efestoai-qwen4
MOCK_CONTAINERS=efestoai-thor-qwen4
check efestoai-thor-qwen4
MOCK_CONTAINERS=efestoai-qwen4
check efestoai-qwen4
MOCK_CONTAINERS='efestoai-qwen4 efestoai-thor-qwen4'
if efestoai_resolve_container "$TMP/config"; then exit 1; fi
echo 'PASS: ambiguous containers rejected'
check explicit-name explicit-name
printf '%s\n' 'PICO_CONTAINER_NAME=legacy-custom' > "$TMP/config/.env"
check legacy-custom
printf '%s\n' 'EFESTOAI_CONTAINER_NAME="custom-name"' >> "$TMP/config/.env"
check custom-name
EFESTOAI_CONTAINER_NAME=env-name
check env-name
unset EFESTOAI_CONTAINER_NAME
printf '%s\n' 'EFESTOAI_CONTAINER_NAME=invalid/name' > "$TMP/config/.env"
if efestoai_resolve_container "$TMP/config"; then exit 1; fi
echo 'PASS: invalid container names rejected'
MOCK_CONTAINERS='qwen4 efestoai-qwen4'
out=$(GPU_MUTEX_STATE_DIR="$TMP/mutex" DRY_RUN=1 sh "$ROOT/scripts/gpu-mutex.sh" watch-once)
printf '%s\n' "$out" | grep -F "would stop 'efestoai-qwen4'"
MOCK_CONTAINERS='qwen4 efestoai-thor-qwen4'
out=$(GPU_MUTEX_STATE_DIR="$TMP/mutex" DRY_RUN=1 sh "$ROOT/scripts/gpu-mutex.sh" watch-once)
printf '%s\n' "$out" | grep -F "would stop 'efestoai-thor-qwen4'"
echo 'PASS: mutex targets current and legacy container in dry-run'
