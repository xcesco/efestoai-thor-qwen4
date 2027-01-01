# efestoai-agx-thor-qwen4 — multi-stage Dockerfile (arm64 / Jetson AGX Thor)
#
# Targets:
#   builder   — CUDA toolkit (ARG CUDA_VERSION, default 13.5.1) + g++ C++20, compiles pico-qwen4 for sm_110a
#   runtime   — minimal runtime: engine binary (cublas/cuBLASLt statically
#               linked since 1.2.1, experiment #14 C04) + libcudart + web UI
#               (NO Python, NO PyTorch; driver libs come from the host via nvidia-container-toolkit)
#   benchmark — Python + HTTP/bench tooling (Python allowed HERE ONLY, never in engine runtime)
#
# Build:  docker build --target runtime -t efestoai-thor-qwen4:runtime .
# Notes:
#   - We deliberately do NOT bundle the DRIVE-OS compat libcuda (upstream cuda13/compat):
#     on Jetson the libcuda comes from L4T via the NVIDIA Container Toolkit.
#   - Upstream sources are expected at ./upstream/pico-thor-qwen4 (git submodule
#     @ the pinned ref: tag v0.14.0 up to 1.1.0, campaign branch epic30/lab
#     = v0.14.0 + 4 patches since 1.2.0; canonical repo tu95/pico-thor).

# CUDA 13.5.1 is the default: it matches the upstream reference environment
# (CUDA 13.5.1 + cuBLAS 13.11.0.59), which enables MoE prefill mode 9
# (cublasLtGetVersion() >= 130400). Validated 2026-12-21 (7E window): kernels
# 79 PASS/0 FAIL, parity bit-exact 3/3, +2.0% prefill vs the 13.2.0/mode-5
# image, and the R-15 crash class eliminated on the config that crashed.
# Pass --build-arg CUDA_VERSION=13.2.0 to rebuild the previous behavior.
ARG CUDA_VERSION=13.5.1
ARG UBUNTU_TAG=24.04

# --- EXPERIMENT #14: cuBLAS/cuBLASLt specialization -----------------------
# LINK_MODE=static (default since 1.2.1: the C04 candidate of experiment #14 —
# cuBLAS/cuBLASLt linked INTO the engine binary) | dynamic (the 1.2.0 B00
# layout: libcudart + libcublas + libcublasLt as .so in the runtime).
# PRUNE_CUBLAS / PRUNE_LT = sm110 (default since 1.2.1: nvprune keeps only the
# sm_110 + sm_110a cubins Thor needs) | none; meaningful in static mode only
# (nvprune accepts static libs, not .so). The 1.2.0 layout is one override away:
#   LINK_MODE=dynamic PRUNE_CUBLAS=none PRUNE_LT=none
ARG LINK_MODE=static
ARG PRUNE_CUBLAS=sm110
ARG PRUNE_LT=sm110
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

# Re-declare the #14 experiment ARGs INSIDE the stage (global ARGs declared
# before FROM are not visible to RUN shells unless re-declared here; the
# re-declaration without value inherits the global default / build-arg).
ARG LINK_MODE
ARG PRUNE_CUBLAS
ARG PRUNE_LT

# Since 1.2.0 the pin is the Epic #30 campaign branch (upstream v0.14.0 =
# 5a127b9 plus the four campaign patches through 638188b); since issue #37
# the pin is issue37-38/dashboard, stacked on 638188b with the unified-memory
# telemetry; since issue #38 the pin is issue38-precision, stacked on the #37
# branch with the per-component precision telemetry. The OCI metadata labels
# below carry it. Kept in sync with scripts/verify-pins.sh.
ARG PICO_REF=issue38-precision

RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates patch \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY upstream/pico-thor-qwen4 upstream/pico-thor-qwen4
# Jetson/EfestoAI patches (minimal, tracked in patches/jetson-thor/) are copied
# and applied AFTER the compile/link layers below — see the "EfestoAI console
# patches" RUN: they touch web/ + index.html only, so the object cache (the
# make layer) stays valid across console edits.

# Build for sm_110a (same gencode as upstream). Host driver/libs are NOT used:
# the binary links against the toolkit's cudart/cublas; libcuda is linked against
# the toolkit STUB and replaced at runtime by the Jetson L4T driver library
# (injected by nvidia-container-toolkit).
# Since v0.11.0 the upstream Makefile defaults to `all: qwen4 muse`; we pin the
# `qwen4` target because the runtime image ships only build/pico-qwen4 + web/
# (the Muse engine is not used on this machine). v0.13.0/v0.14.0 keep the same
# default (`all: qwen4 muse`): the pin remains valid.
# --- #14: compile/link split ----------------------------------------------
# Object compilation is identical across every variant (same sources +
# GENCODE sm_110a): ONE cacheable layer shared by all candidate builds.
# Object list enumerated explicitly = upstream OBJS (CU_SRCS + CPP_SRCS of
# v0.14.0 — verified identical to the v0.12.0 list: same 14 .cu + 6 .cpp;
# the v0.14 gateway security.hpp is a header, web/api-hub.js is a runtime
# asset; the Makefile pattern rules compile them, order-only `dirs` included).
# Explicit instead of `make $(OBJS)` because the Dockerfile parser/shell escape
# chain eats make-variable expansion in RUN lines (verified empirically twice).
RUN cd upstream/pico-thor-qwen4 \
    && make build/weights.o build/kernels/dense.o build/kernels/hc4.o \
         build/kernels/ple.o build/kernels/gdn.o build/kernels/qsa.o \
         build/kernels/moe_nvfp4.o build/kernels/dflash2.o build/kernels/vision.o \
         build/kv_l2_cache.o build/engine.o build/pp_pipeline.o \
         build/http/pico_engine_runner.o build/main.o \
         build/safetensors.o build/http/tokenizer.o build/http/qwen4_chat.o \
         build/http/vision_prep.o build/http/metrics_store.o build/http/http_server.o \
         -j"$(nproc)"

# Static cuBLAS/cuBLASLt libraries from the toolkit (staged once, shared by
# every static variant via the BuildKit cache).
RUN if [ "$LINK_MODE" = "static" ]; then \
        mkdir -p /static \
        && cp /usr/local/cuda/lib64/libcublas_static.a /static/libcublas.a \
        && cp /usr/local/cuda/lib64/libcublasLt_static.a /static/libcublasLt.a \
        && ls -l /static; \
    fi

# Optional nvprune (static libs only — never .so): keep sm_110 + sm_110a
# cubins (Thor T5000 = SM110; cuBLASLt ships 1009 sm_110 + 3 sm_110a cubins,
# so sm_110a alone is NOT sufficient). compute_120 PTX is dropped: useless on
# a CC 11.0 device and no compute_110*.ptx exists in the libraries.
RUN if [ "$LINK_MODE" = "static" ] && [ "$PRUNE_CUBLAS" != "none" ]; then \
        nvprune -gencode arch=compute_110,code=sm_110 \
                -gencode arch=compute_110a,code=sm_110a \
                /static/libcublas.a -o /static/libcublas-pruned.a \
        && ls -l /static; \
    fi
RUN if [ "$LINK_MODE" = "static" ] && [ "$PRUNE_LT" != "none" ]; then \
        nvprune -gencode arch=compute_110,code=sm_110 \
                -gencode arch=compute_110a,code=sm_110a \
                /static/libcublasLt.a -o /static/libcublasLt-pruned.a \
        && ls -l /static; \
    fi

# Link. dynamic = production link line (make qwen4 default LDFLAGS, objects
# already built above). static = group-link the (optionally pruned) static
# libs; only the link runs (objects are up to date in the cached layer).
# RPATH $ORIGIN/../cuda13/... intentionally omitted in the static variant:
# no such path exists in the runtime image — LD_LIBRARY_PATH=/usr/local/cuda/
# lib64 + host libcuda (nvidia-container-toolkit) cover every dependency.
RUN cd upstream/pico-thor-qwen4 \
    && if [ "$LINK_MODE" = "static" ]; then \
        CU=/static/libcublas.a; \
        if [ -f /static/libcublas-pruned.a ]; then CU=/static/libcublas-pruned.a; fi; \
        LT=/static/libcublasLt.a; \
        if [ -f /static/libcublasLt-pruned.a ]; then LT=/static/libcublasLt-pruned.a; fi; \
        echo "LINK static: LT=$LT CU=$CU"; \
        make qwen4 LDFLAGS="-L/usr/local/cuda/lib64/stubs -Xlinker --start-group $LT $CU /usr/local/cuda/lib64/libculibos.a -Xlinker --end-group -lcuda -lcudart -lpthread -lgomp"; \
    else \
        make qwen4 -j"$(nproc)" EXTRA_LIB="-L/usr/local/cuda/lib64/stubs"; \
    fi

# Strip the statically-linked binary (the runtime image keeps no symbols; the
# dynamic .so baseline is stripped by NVIDIA). Section profile BEFORE strip =
# evidence of where the bytes were (size -A on the linked binary).
RUN if [ "$LINK_MODE" = "static" ]; then \
        cd upstream/pico-thor-qwen4 \
        && echo "--- section profile (pre-strip) ---" \
        && size -A build/pico-qwen4 | sort -k2 -nr | head -12 \
        && strip --strip-all build/pico-qwen4 \
        && ls -l build/pico-qwen4; \
    fi

RUN cd upstream/pico-thor-qwen4 \
    && ldd build/pico-qwen4 > /tmp/ldd.txt || true \
    && cat /tmp/ldd.txt

# EfestoAI console patches (web assets + release meta). Applied AFTER the
# compile/link layers on purpose: the patches touch web/ + index.html only,
# so the object cache (the make layer above) stays valid across console edits.
# The COPY lives here (not at the top of the builder) for the same reason.
COPY patches/jetson-thor patches/jetson-thor
ARG IMAGE_VERSION=1.2.1
RUN cd upstream/pico-thor-qwen4 \
    && for p in /src/patches/jetson-thor/*.patch; do \
         [ -e "$p" ] || continue; \
         echo "Applying patch: $p"; \
         git apply --verbose "$p" || patch -p1 < "$p"; \
       done \
    && sed -i "s|<title>pico-thor</title>|<title>efestoai-agx-thor-qwen4 ${IMAGE_VERSION}</title>|" web/index.html \
    && sed -i "s|</title>|</title>\n<meta name=\"efestoai-release\" content=\"${IMAGE_VERSION}\">|" web/index.html \
    && grep -n 'efestoai-release\|<title>' web/index.html

# Stage runtime libraries with symlinks dereferenced (cp -L): BuildKit COPY of
# a symlink can resolve stale targets across cached layers; staging avoids that.
# dynamic: cudart + cublas + cublasLt (production B00 layout, unchanged).
# static:  cudart ONLY — cublas/cuBLASLt live inside the binary (no .so copies,
# no duplicates; the ldd above is the evidence).
RUN mkdir -p /stage \
    && cp -L /usr/local/cuda/lib64/libcudart.so.13 /stage/ \
    && if [ "$LINK_MODE" = "dynamic" ]; then \
        cp -L /usr/local/cuda/lib64/libcublas.so.13 /stage/ \
        && cp -L /usr/local/cuda/lib64/libcublasLt.so.13 /stage/; \
    fi \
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
# the pinned ref BEFORE the build (a tag up to 1.1.0, the campaign branch
# epic30/lab since 1.2.0); `make build` injects the actual SHA of this
# checkout (BUILD_SHA) via docker-compose build args. Inspect with:
#   docker image inspect efestoai-thor-qwen4:runtime \
#     --format '{{json .Config.Labels}}'
ARG PICO_REF=issue38-precision
ARG PICO_SHA=0fb6fe566616eba312f57c964c678b47ec4ba85a
ARG BUILD_SHA=unknown
ARG IMAGE_VERSION=1.2.1
LABEL org.opencontainers.image.title="efestoai-agx-thor-qwen4" \
      org.opencontainers.image.description="Pico Qwen4 35B-A3B inference engine — containerized port for NVIDIA Jetson AGX Thor (upstream pico-thor-qwen4)" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.source="https://github.com/xcesco/efestoai-agx-thor-qwen4" \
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