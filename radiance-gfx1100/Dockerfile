# syntax=docker/dockerfile:1
#
# radiance for the AMD Radeon RX 7900 XTX (gfx1100): the published
# stilldeadcode/radiance image with libhalo rebuilt for gfx1100.
#
# The stock image's RDNA3 library (libr3d) lacks the rows Qwen3.x-27B's IQR
# containers need: i8a8h GEMMs, head_dim 256 paged attention and an i8 KV
# cache. libhalo (radiance's Strix Halo library) has them, but upstream builds
# it for gfx1151 only and it declines any other card. This builds libhalo alone,
# from the base image's version plus patches/, for gfx1100, and replaces the
# base image's copy. Nothing else in the image changes.
#
# Build context: a checkout of radiance at the commit pinned in
# scripts/build-and-push.sh with patches/ applied (the script does this; don't
# build this file on its own).
#
# Device code is compiled by the dev image's stock clang, not upstream's
# rebuilt libLLVM: that rebuild only makes VOPD pairing repeatable across
# builds (upstream Dockerfile, llvm stage), not the code correct.

ARG ROCM_VERSION=10.1.0-full
ARG UBUNTU_VERSION=24.04
ARG BASE_IMAGE=stilldeadcode/radiance:2.2.0

FROM rocm/dev-ubuntu-${UBUNTU_VERSION}:${ROCM_VERSION} AS build
ARG GPU_TARGETS=gfx1100
ARG JOBS=

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      cmake ninja-build pkg-config g++-14 gawk libopenblas-dev \
 && rm -rf /var/lib/apt/lists/*

ENV ROCM_PATH=/opt/rocm HIP_PATH=/opt/rocm CC=gcc-14 CXX=g++-14

WORKDIR /src
COPY . .

RUN cmake -S . -B /build -G Ninja \
      -DCMAKE_INSTALL_PREFIX=/opt/radiance \
      -DRAD_WITH_HIP=ON -DRAD_WITH_FFMPEG=OFF -DRAD_BUILD_TESTS=OFF \
      "-DRAD_GPU_TARGETS=${GPU_TARGETS}" \
      -DCMAKE_HIP_COMPILER=/opt/rocm/lib/llvm/bin/clang++ -DCMAKE_HIP_COMPILER_ROCM_ROOT=/opt/rocm \
      -DCMAKE_HIP_FLAGS=--rocm-path=/opt/rocm \
 && cmake --build /build --target libhalo ${JOBS:+-j${JOBS}} \
 && test -f /build/radiance_home/kernels/libhalo.so

FROM ${BASE_IMAGE}
COPY --from=build /build/radiance_home/kernels/libhalo.so /opt/radiance/share/radiance/kernels/libhalo.so
