#!/usr/bin/env bash
# Test-only compiler stand-ins. native_release_store_test.py appends the real bundle routing.
set -euo pipefail
SKIP_NATIVE=0
VCPKG_ROOT=/vcpkg
step() { :; }
ldd() { echo "$DEPENDENCIES"; }
bash() { echo "bash $* skip=${FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE:-0} reused=${FUSHI_RELEASE_NATIVE_REUSED:-}"; }
python3() {
  case "$*" in
    "tool/native_crates.py list"*) printf 'fushi_a\nfushi_b\n' ;;
    tool/native_crates.py*) echo libfushi_torrent_ffi.so ;;
    "tool/native_release_store.py restore"*) printf '%s\n' $REUSED ;;
    *) echo "python $*" ;;
  esac
}
flutter() { :; }
