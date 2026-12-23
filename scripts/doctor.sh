#!/usr/bin/env bash
# Platform doctor: read-only inventory + prerequisite checks for efestoai-thor-qwen4.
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

echo "=== efestoai-thor-qwen4 — doctor ==="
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
# switchover where Pico replaced the vLLM qwen4 service). Fallback: 8000 (compose default since T02).
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PORT="$(sed -n 's/^PICO_PORT=//p' "$ROOT_DIR/.env" 2>/dev/null | head -1)"
PORT="${PORT:-8000}"
if ss -tln | grep -q ":$PORT "; then
    printf "${RED}[FAIL]${NC} port %s is busy\n" "$PORT"; FAIL=$((FAIL+1))
else
    printf "${GRN}[OK]${NC} port %s is free\n" "$PORT"; OK=$((OK+1))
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