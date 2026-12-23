#!/usr/bin/env bash
# Gets a checkout ready to run the app's unit tests the way a hosted
# unit-tests shard does (.github/workflows/main.yml), on a Claude cloud
# machine (docs/agent/cloud-units.md). Run from anywhere:
#
#   prepare.sh deps <checkout>
#       vendored binaries, patched packages + SDK entry, locked pub get, i18n.
#   prepare.sh libs <checkout>
#       builds the native test libraries (about ten minutes) and checks each
#       like .github/actions/host-test-libs does. The hosted run's artifact
#       would save the build, but the default network of a Claude cloud
#       environment does not reach GitHub's artifact storage. The variables
#       the tests need go to <checkout>/.codex-test/cloud-units/env, one
#       NAME=VALUE per line.
#
# Flutter (the version in fushi/.fvmrc) must be on PATH or under
# $FUSHI_CLOUD_FLUTTER (setup.sh puts it there).
set -euo pipefail

usage='usage: prepare.sh deps|libs <checkout>'
mode=${1:?$usage}
cd "${2:?$usage}"
root=$PWD
export PATH="${FUSHI_CLOUD_FLUTTER:-/opt/fushi-cloud/flutter}/bin:$PATH"

case "$mode" in
  deps)
    python3 tool/vendored_binaries.py fetch > /tmp/fushi-vendored.log 2>&1 &
    vendored=$!
    bash ci/apply-patches.sh
    # shellcheck source=../flutter_sdk_env.sh
    . tool/flutter_sdk_env.sh
    fushi_use_sdk_entry "$root"
    (cd fushi && flutter pub get --enforce-lockfile)
    "$FLUTTER_ROOT/bin/dart" fushi/tool/gen_i18n.dart
    wait "$vendored" || { cat /tmp/fushi-vendored.log >&2; exit 1; }
    ;;
  libs)
    platform=linux
    # The C++ dictionary engine needs a newer standard library than the
    # image's default compiler has (host-test-libs installs the same).
    if ! command -v g++-14 > /dev/null; then
      apt-get update -qq
      apt-get install -y -qq ninja-build cmake gcc-14 g++-14 libstdc++-14-dev > /dev/null
    fi
    # Same settings as host-test-libs: disposable test libraries, no
    # whole-program LTO, one shared build directory.
    export CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
    first=$(python3 tool/native_crates.py list --host-test --language rust | sed -n 1p)
    export CARGO_BUILD_BUILD_DIR="$root/native/$first/target"
    while IFS=$'\t' read -r crate script _ _ <&3; do
      build_env=$(python3 tool/native_crates.py build-env "$crate" --with-id-audit-variant)
      # shellcheck disable=SC2086 # NAME=VALUE per line, no whitespace in values
      env $build_env bash "native/$crate/$script"
    done 3< <(python3 tool/native_crates.py host-test-libs "$platform")
    unset CARGO_BUILD_BUILD_DIR
    python3 .github/actions/host-test-libs/verify_abi.py "$platform"
    while IFS=$'\t' read -r verify lib want <&3; do
      [ -n "$verify" ] || continue
      bash "$verify" "$lib" "$want"
    done 3< <(python3 tool/native_crates.py host-test-checks "$platform")
    mkdir -p .codex-test/cloud-units
    python3 tool/native_crates.py host-test-env "$platform" --root "$root" \
      > .codex-test/cloud-units/env
    ;;
  *)
    echo "$usage" >&2
    exit 64
    ;;
esac
