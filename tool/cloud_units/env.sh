#!/usr/bin/env bash
# Source in every entry point. Setup runs in a child process, so changes made
# only there would be lost before the scheduler probes or starts the worker.
# Codex's machines start with 077 (BUG-6870); the checkout is to be as anywhere.
umask 022
if (( EUID == 0 )); then
  FUSHI_CLOUD_BASE=${FUSHI_CLOUD_BASE:-/opt/fushi-cloud}
else
  FUSHI_CLOUD_BASE=${FUSHI_CLOUD_BASE:-${XDG_CACHE_HOME:-$HOME/.cache}/fushi-cloud}
fi
export FUSHI_CLOUD_BASE
export FUSHI_CLOUD_FLUTTER="${FUSHI_CLOUD_FLUTTER:-$FUSHI_CLOUD_BASE/flutter}"
export FUSHI_CLOUD_PACKAGES="${FUSHI_CLOUD_PACKAGES:-$FUSHI_CLOUD_BASE/seed/.dart_tool/package_config.json}"
export PATH="$FUSHI_CLOUD_FLUTTER/bin:$FUSHI_CLOUD_BASE/bin:${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
if [ -x "$FUSHI_CLOUD_BASE/bin/google-chrome" ]; then
  export CHROME_PATH="${CHROME_PATH:-$FUSHI_CLOUD_BASE/bin/google-chrome}"
fi
