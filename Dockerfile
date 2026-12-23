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
# Pinned base-image digests (T11, verified 2026-12-23 by scripts/verify-pins.sh:
# multi-arch manifest digests resolved with `docker buildx imagetools inspect`).
# NOTE: when overriding CUDA_VERSION, also override CUDA_IMAGE_DIGEST /
# RUNTIME_IMAGE_DIGEST with the digests of the matching tags — the pin and the
# tag must move together (verify-pins.sh checks the default pair).
ARG CUDA_IMAGE_DIGEST=sha256:eb219cfc50a7073426a21de46fdd8756394ca71ed115b6a33963536ceb199971
ARG RUNTIME_IMAGE_DIGEST=sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09
ARG PYTHON_IMAGE_DIGEST=sha256:d348349087e79cfc52b4a3eda389c62ff9cee8f71f01cafb9e0f4e3e7eb70c14
ARG BASE_IMAGE=nvcr.io/nvidia/cuda:${CUDA_VERSION}-devel-ubuntu${UBUNTU_TAG}@${CUDA_IMAGE_DIGEST}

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
FROM ubuntu:${UBUNTU_TAG}@${RUNTIME_IMAGE_DIGEST} AS runtime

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

# ---------------------------------------------------------------------------
# OCI metadata (T11 — traceable build). The PICO_REF/PICO_SHA defaults below
# are checked by scripts/verify-pins.sh against the superproject gitlink and
# the upstream tag BEFORE the build; `make build` injects the actual SHA of
# this checkout (BUILD_SHA) via docker-compose build args. Inspect with:
#   docker image inspect efestoai-thor-qwen4:runtime \
#     --format '{{json .Config.Labels}}'
ARG PICO_REF=v0.12.0
ARG PICO_SHA=6b747da37d307580f82c409b106fa0ce4ee23f9a
ARG BUILD_SHA=unknown
ARG IMAGE_VERSION=1.0.0
LABEL org.opencontainers.image.title="efestoai-thor-qwen4" \
      org.opencontainers.image.description="Pico Qwen4 35B-A3B inference engine — containerized port for NVIDIA Jetson AGX Thor (upstream pico-thor-qwen4)" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.source="https://github.com/xcesco/efestoai-thor-qwen4" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.revision="${BUILD_SHA}" \
      io.efestoai.pico.upstream-ref="${PICO_REF}" \
      io.efestoai.pico.upstream-revision="${PICO_SHA}"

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
FROM python:3.12-slim@${PYTHON_IMAGE_DIGEST} AS benchmark

RUN apt-get update && apt-get install -y --no-install-recommends \
        curl jq git \
    && rm -rf /var/lib/apt/lists/* \
    && pip install --no-cache-dir requests aiohttp matplotlib

WORKDIR /bench
COPY benchmarks/ /bench/
COPY scripts/ /bench/scripts/

ENTRYPOINT ["/bin/bash"]