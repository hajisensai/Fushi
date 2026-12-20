#!/usr/bin/env bash
# Test-only compiler stand-ins. release_cache_test.py appends the real bundle routing.
set -euo pipefail
SKIP_NATIVE=0
VCPKG_ROOT=/vcpkg
step() { :; }
ldd() { echo "$DEPENDENCIES"; }
bash() { echo "bash $* skip=${FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE:-0}"; }
python3() {
  if [[ "$1" == tool/native_crates.py ]]; then echo libfushi_torrent_ffi.so; else echo "python $*"; fi
}
flutter() { :; }
