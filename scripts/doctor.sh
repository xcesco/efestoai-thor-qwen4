#!/usr/bin/env bash
# Platform doctor: read-only inventory + prerequisite checks for efestoai-agx-thor-qwen4.
set -uo pipefail

RED='\033[0;31m'; GRN='\033[0;32m'; YLW='\033[0;33m'; NC='\033[0m'
OK=0; WARN=0; FAIL=0

check() { # check <name> <command...>
    local name="$1"; shift
    if out=$("$@" 2>&1); then
        printf "${GRN}[OK]${NC} %s: %s\n" "$name" "$(echo "$out" | head -1)"
        OK=$((OK+1))
    else
        printf "${RED}[FAIL]${NC} %s: %s\n" "$name" "$(echo "$out" | head -1)"
        FAIL=$((FAIL+1))
    fi
}

warn() { printf "${YLW}[WARN]${NC} %s\n" "$1"; WARN=$((WARN+1)); }

echo "=== efestoai-agx-thor-qwen4 — doctor ==="
echo
echo "--- Platform ---"
uname -a
grep PRETTY_NAME /etc/os-release | cut -d= -f2
cat /proc/device-tree/model 2>/dev/null; echo
cat /etc/nv_tegra_release 2>/dev/null | head -1
echo
echo "--- GPU ---"
nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null || warn "nvidia-smi not available"
echo
echo "--- Toolchain ---"
check "nvcc"      bash -c 'nvcc --version | tail -1'
check "g++"       bash -c 'g++ --version | head -1'
check "docker"    bash -c 'docker --version'
check "compose"   bash -c 'docker compose version'
check "nvidia-ctk" bash -c 'nvidia-container-cli --version | head -1'
echo
echo "--- Resources ---"
free -h | head -2
df -h / | tail -1
echo
echo "--- Project ports ---"
# Port comes from the local .env (PICO_PORT; 8000 since the 2026-12-21
# switchover where Pico replaced the vLLM qwen4 service). Fallback: 8000
# (compose :- default; the pre-switchover 8030 was retired in T02).
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PORT="$(sed -n 's/^PICO_PORT=//p' "$ROOT_DIR/.env" 2>/dev/null | head -1)"
PORT="${PORT:-8000}"
if ss -tln | grep -q ":$PORT "; then
    printf "${RED}[FAIL]${NC} port %s is busy\n" "$PORT"; FAIL=$((FAIL+1))
else
    printf "${GRN}[OK]${NC} port %s is free\n" "$PORT"; OK=$((OK+1))
fi
echo
echo "--- Security (T07) ---"
# Bind + API-key posture. The local .env is the single source of truth;
# compose defaults are the safe ones (localhost-only bind, empty key =
# engine auth disabled). Explicit LAN config = PICO_BIND=0.0.0.0 + a key.
BIND="$(sed -n 's/^PICO_BIND=//p' "$ROOT_DIR/.env" 2>/dev/null | head -1)"
APIKEY="$(sed -n 's/^PICO_API_KEY=//p' "$ROOT_DIR/.env" 2>/dev/null | head -1)"
if [ -n "$APIKEY" ]; then
    printf "${GRN}[OK]${NC} PICO_API_KEY set (%s..., len %s) — engine auth ON\n" "${APIKEY:0:8}" "${#APIKEY}"; OK=$((OK+1))
else
    printf "${YLW}[WARN]${NC} PICO_API_KEY empty/absent in this checkout — engine auth would be DISABLED (empty key = no auth)\n"; WARN=$((WARN+1))
fi
if [ -n "$BIND" ]; then
    printf "  explicit bind (PICO_BIND in .env): %s\n" "$BIND"
else
    printf "${GRN}[OK]${NC} bind not set in .env — compose default 127.0.0.1 (localhost-only)\n"; OK=$((OK+1))
fi
if [ "${BIND:-127.0.0.1}" != "127.0.0.1" ] && [ -z "$APIKEY" ]; then
    printf "${YLW}[WARN]${NC} bind %s exposed WITHOUT API key — anonymous LAN access\n" "$BIND"; WARN=$((WARN+1))
fi
. "$ROOT_DIR/scripts/project-container.sh"
CONTAINER="$(efestoai_resolve_container "$ROOT_DIR")" || exit 1
LIVE="$(docker inspect -f '{{range $p, $conf := .NetworkSettings.Ports}}{{range $conf}}{{.HostIP}}:{{.HostPort}} {{end}}{{end}}' "$CONTAINER" 2>/dev/null)"
if [ -n "$LIVE" ]; then
    printf "  live service published on: %s\n" "$LIVE"; OK=$((OK+1))
else
    printf "${YLW}[WARN]${NC} live container %s not found\n" "$CONTAINER"; WARN=$((WARN+1))
fi
echo
echo "--- Models ---"
for m in Qwen4-35B-A3B-NVFP4 Qwen4-35B-A3B-Dflash2 Qwen4-35B-A3B-DFlash2-Agent; do
    d="models/$m"
    if [ -d "$d" ]; then
        n=$(ls "$d"/*.safetensors 2>/dev/null | wc -l)
        s=$(du -sh "$d" 2>/dev/null | cut -f1)
        printf "  %-32s %s shards, %s\n" "$m" "$n" "$s"
    else
        printf "  %-32s ${YLW}missing${NC}\n" "$m"
    fi
done
echo
echo "--- Existing services (must not be touched) ---"
docker ps --format '  {{.Names}}\t{{.Ports}}' | head -20
echo
echo "=== Summary: $OK ok, $WARN warnings, $FAIL failures ==="
[ "$FAIL" -eq 0 ]
