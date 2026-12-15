#!/usr/bin/env bash
# Registry source closure, including Cargo path deps and external_sources.
# A server-only reader extracts a subset from the same complete host build.
set -euo pipefail
py="$1"
platform="$2"
pin="$3"
libs="$("$py" tool/native_crates.py host-test-libs "$platform")"
[ -n "$libs" ] || exit 1
inputs=(native/crates.json tool/native_crates.py tool/native_atomic.ps1 tool/native_libs.ps1
        .github/actions/host-test-libs .github/actions/native-store-names/names.sh
        .cargo rust-toolchain.toml tool/vendored_binaries.json)
while IFS=$'\t' read -r crate rest; do
  paths="$("$py" tool/native_crates.py paths "$crate")"
  while IFS= read -r path; do inputs+=("$path"); done <<< "$paths"
done <<< "$libs"
source_key="$("$py" tool/native_crates.py tree-key "${inputs[@]}")"
identity="$(printf '%s\0' "$platform" "$ImageOS" "$ImageVersion" "$RUNNER_ARCH" "$pin" \
    "${CC:-}" "${CXX:-}" "${CFLAGS:-}" "${CXXFLAGS:-}" "${RUSTFLAGS:-}" \
    "${CARGO_ENCODED_RUSTFLAGS:-}" "$source_key" | "$py" -c 'import hashlib,sys; sys.stdout.write(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')"
echo "host-test-build-v1-$platform-$identity"
