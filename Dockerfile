# efestoai-thor-qwen4 — multi-stage Dockerfile (arm64 / Jetson AGX Thor)
#
# Targets:
#   builder   — CUDA toolkit (ARG CUDA_VERSION, default 13.5.1) + g++ C++20, compiles pico-qwen4 for sm_110a
#   runtime   — minimal runtime: binary + CUDA runtime libs (cudart/cublas/cublasLt) + web UI
#               (NO Python, NO PyTorch; driver libs come from the host via nvidia-container-toolkit)
#   benchmark — Python + HTTP/bench tooling (Python allowed HERE ONLY, never in engine runtime)
#
# Build:  docker build --target runtime -t efestoai-thor-qwen4:runtime .
# Notes:
#   - We deliberately do NOT bundle the DRIVE-OS compat libcuda (upstream cuda13/compat):
#     on Jetson the libcuda comes from L4T via the NVIDIA Container Toolkit.
#   - Upstream sources are expected at ./upstream/pico-thor-qwen4 (git submodule @ v0.12.0).

# CUDA 13.5.1 is the default: it matches the upstream reference environment
# (CUDA 13.5.1 + cuBLAS 13.11.0.59), which enables MoE prefill mode 9
# (cublasLtGetVersion() >= 130400). Validated 2026-12-21 (7E window): kernels
# 79 PASS/0 FAIL, parity bit-exact 3/3, +2.0% prefill vs the 13.2.0/mode-5
# image, and the R-15 crash class eliminated on the config that crashed.
# Pass --build-arg CUDA_VERSION=13.2.0 to rebuild the previous behavior.
ARG CUDA_VERSION=13.5.1
ARG UBUNTU_TAG=24.04
ARG BASE_IMAGE=nvcr.io/nvidia/cuda:${CUDA_VERSION}-devel-ubuntu${UBUNTU_TAG}

# ---------------------------------------------------------------- builder
FROM ${BASE_IMAGE} AS builder

ARG PICO_REF=v0.12.0

RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates patch \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY upstream/pico-thor-qwen4 upstream/pico-thor-qwen4
COPY patches/jetson-thor patches/jetson-thor

# Apply Jetson-specific patches (minimal, tracked in patches/jetson-thor/)
RUN cd upstream/pico-thor-qwen4 \
    && for p in /src/patches/jetson-thor/*.patch; do \
         [ -e "$p" ] || continue; \
         echo "Applying patch: $p"; \
         git apply --verbose "$p" || patch -p1 < "$p"; \
       done

# Build for sm_110a (same gencode as upstream). Host driver/libs are NOT used:
# the binary links against the toolkit's cudart/cublas; libcuda is linked against
# the toolkit STUB and replaced at runtime by the Jetson L4T driver library
# (injected by nvidia-container-toolkit).
# Since v0.11.0 the upstream Makefile defaults to `all: qwen4 muse`; we pin the
# `qwen4` target because the runtime image ships only build/pico-qwen4 + web/
# (the Muse engine is not used on this machine). v0.12.0 keeps the same default
# (`all: qwen4 muse`): the pin remains valid.
RUN cd upstream/pico-thor-qwen4 \
    && make qwen4 -j"$(nproc)" EXTRA_LIB="-L/usr/local/cuda/lib64/stubs"

RUN cd upstream/pico-thor-qwen4 \
    && ldd build/pico-qwen4 > /tmp/ldd.txt || true

# Stage runtime libraries with symlinks dereferenced (cp -L): BuildKit COPY of
# a symlink can resolve stale targets across cached layers; staging avoids that.
RUN mkdir -p /stage \
    && cp -L /usr/local/cuda/lib64/libcudart.so.13 /stage/ \
    && cp -L /usr/local/cuda/lib64/libcublas.so.13 /stage/ \
    && cp -L /usr/local/cuda/lib64/libcublasLt.so.13 /stage/ \
    && ls -la /stage/

# ---------------------------------------------------------------- runtime
FROM ubuntu:${UBUNTU_TAG} AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl libgomp1 libstdc++6 \
    && rm -rf /var/lib/apt/lists/*

# CUDA runtime libraries from the builder toolkit (cudart + cublas + cublasLt).
# Driver (libcuda.so.1) is injected by nvidia-container-toolkit from the Jetson L4T host.
COPY --from=builder /stage/ /usr/local/cuda/lib64/
COPY --from=builder /src/upstream/pico-thor-qwen4/build/pico-qwen4 /opt/pico/bin/pico-qwen4
COPY --from=builder /src/upstream/pico-thor-qwen4/web /opt/pico/web
COPY --from=builder /src/upstream/pico-thor-qwen4/LICENSE /opt/pico/LICENSE
COPY --from=builder /src/upstream/pico-thor-qwen4/THIRD_PARTY_LICENSES /opt/pico/THIRD_PARTY_LICENSES

ENV LD_LIBRARY_PATH=/usr/local/cuda/lib64 \
    PICO_WEB_DIR=/opt/pico/web

WORKDIR /opt/pico
# Project service port (PICO_PORT; 8000 since the 2026-12-21 switchover —
# see .env.example). Informational only: the compose `ports:` mapping and the
# engine --port (from PICO_PORT, default 8000 in container-entrypoint.sh)
# are authoritative.
EXPOSE 8000

# Entrypoint reads configuration from environment (see .env.example / docker-compose.yml)
COPY scripts/container-entrypoint.sh /usr/local/bin/container-entrypoint.sh
RUN chmod +x /usr/local/bin/container-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/container-entrypoint.sh"]

# ---------------------------------------------------------------- benchmark
FROM python:3.12-slim AS benchmark

RUN apt-get update && apt-get install -y --no-install-recommends \
        curl jq git \
    && rm -rf /var/lib/apt/lists/* \
    && pip install --no-cache-dir requests aiohttp matplotlib

WORKDIR /bench
COPY benchmarks/ /bench/
COPY scripts/ /bench/scripts/

ENTRYPOINT ["/bin/bash"]