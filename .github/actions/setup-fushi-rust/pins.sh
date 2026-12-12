#!/usr/bin/env bash
# Sourced from the checkout root by the installer and the artifact name resolver.
# Hosted Ubuntu 22.04 does not include Python's tomllib. Accept a single exact
# channel so an invalid / duplicate pin cannot silently select the runner default.
rust_channel() {
  local version
  version="$(sed -nE 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"([0-9]+\.[0-9]+\.[0-9]+)"[[:space:]]*(#.*)?$/\1/p' "$1")" || return 1
  if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Expected one pinned Rust channel in $1" >&2
    return 1
  fi
  printf '%s\n' "$version"
}

P2P_RUST="$(rust_channel rust-toolchain.toml)"
CARGO_NDK=4.1.2
