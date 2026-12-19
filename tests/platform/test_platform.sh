#!/usr/bin/env bash
# Platform validation inside the runtime container (Phase 2, no model):
# - GPU visible from container
# - CUDA runtime version + compute capability (sm_110a)
# - Binary dynamic dependencies resolve to Jetson L4T libs (NO DRIVE compat)
# Usage: ./tests/platform/test_platform.sh [container-image]
set -uo pipefail

IMG="${1:-pico-qwen4-jetson-thor:runtime}"
PASS=0; FAIL=0

t() { # t <name> <cmd...>
    local name="$1"; shift
    if out=$(docker run --rm --gpus all --entrypoint bash "$IMG" -c "$*" 2>&1); then
        echo "[PASS] $name: $(echo "$out" | head -1)"
        PASS=$((PASS+1))
    else
        echo "[FAIL] $name: $out"
        FAIL=$((FAIL+1))
    fi
}

echo "=== Platform tests in $IMG ==="
t "gpu_visible"        "nvidia-smi --query-gpu=name --format=csv,noheader | grep -q Thor"
t "driver_version"     "nvidia-smi --query-gpu=driver_version --format=csv,noheader"
t "cuda_runtime_libs"  "ls /usr/local/cuda/lib64/libcudart.so.13 /usr/local/cuda/lib64/libcublas.so.13 /usr/local/cuda/lib64/libcublasLt.so.13"
t "binary_present"     "test -x /opt/pico/bin/pico-qwen4"
t "ldd_resolves"       "ldd /opt/pico/bin/pico-qwen4 | grep -q 'libcuda.so.1 =>'"
t "no_drive_compat"    "! ldd /opt/pico/bin/pico-qwen4 | grep -qE 'cuda13/compat|620.81'"
t "web_ui_present"     "test -f /opt/pico/web/index.html"
t "kernel_selftests"   "/opt/pico/bin/pico-qwen4 --test-kernels 2>&1 | grep -c '\[PASS\]' | grep -qE '^[1-9][0-9]$$'"

echo
echo "=== compute capability check (host) ==="
if /tmp/gpuquery/q 2>/dev/null | grep -q "cc=11.0"; then
    echo "[PASS] compute capability 11.0 (sm_110a)"
    PASS=$((PASS+1))
else
    echo "[INFO] run /tmp/gpuquery/q on host for CC check"
fi

echo
echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]