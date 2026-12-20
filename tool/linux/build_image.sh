#!/usr/bin/env bash
# Both release CI and build_in_docker.sh must build from the same pins.
# The checkout may already contain baked secrets: never send it as a whole.
set -euo pipefail
image="${1:?usage: bash tool/linux/build_image.sh <image:tag>}"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
tar -cf - tool/linux/Dockerfile tool/linux/vcpkg.commit rust-toolchain.toml \
  native/fushi_anki_sync/rust-toolchain.toml fushi/.fvmrc \
  | docker build -t "$image" -f tool/linux/Dockerfile -
