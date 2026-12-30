#!/usr/bin/env bash
# Adapted from OMP's official installer: https://omp.sh/install.sh
# Linux, prebuilt binary only. Downloads the release binary into
# ~/.local/share/omp/bin/omp, off PATH: `omp` is the sandboxed launcher and
# `omp-host` runs this binary directly.
set -eu

export PI_INSTALL_DIR="$HOME/.local/share/omp/bin"
mkdir -p "$PI_INSTALL_DIR"
curl -fsSL https://omp.sh/install.sh | sh -s -- --binary
