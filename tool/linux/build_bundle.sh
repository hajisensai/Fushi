#!/usr/bin/env bash
# Builds the full Fushi Linux x64 release bundle inside the tool/linux/Dockerfile
# image (run by tool/linux/build_in_docker.sh; source tree at /src).
#
# Every native library is built and REQUIRED here, including the one the app's
# CMake treats as copy-if-present (the C++ torrent engine): a shipped bundle
# must never be "light" by accident. Output:
#   /src/fushi/build/linux/x64/release/bundle/
#   /out/fushi-<version>-linux-x64.tar.gz
#
# Usage: build_bundle.sh [--skip-native]   (--skip-native reuses existing prebuilt/)
#
# FUSHI_BUILD_NAME / FUSHI_BUILD_NUMBER: the release channel's version name and
# release sequence (release-desktop.yml passes them, as for Windows / macOS) so the
# app reports e.g. 3.4.0-debug.7001 and the update check compares the right thing.
# Default: the pubspec version.
set -euo pipefail

SKIP_NATIVE=0
for arg in "$@"; do
  case "$arg" in
    --skip-native) SKIP_NATIVE=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

cd /src
step() { echo; echo "==> $*"; }

# bootstrap.sh in release mode (FUSHI_RELEASE_NATIVE=1, below) builds the prebuilt
# libraries the app's CMake packages and fails without (tool/native_crates.py
# list --host-build linux: the Rust crates). It does not build the host test
# libraries that are not packaged from prebuilt/: fushidicts goes into the bundle
# through the app's own CMake (add_subdirectory) during `flutter build linux`.
# The torrent engine is copy-if-present for the app CMake, so it is built here to
# make it required for a shipped bundle.
# These switches are supplied only for entries of a verified develop desktop push.
# Local --skip-native retains its old meaning and never stages a cache entry.
cache_hit() {
  [[ "$SKIP_NATIVE" == 0 && "${FUSHI_LINUX_CACHE:-}" == true && "$1" == true ]]
}
cache=/src/build/linux-native-cache
if [[ "$SKIP_NATIVE" == 0 ]]; then
  if cache_hit "${FUSHI_LINUX_TORRENT_HIT:-}"; then
    step "restore static torrent bridge"
    bridge="$(python3 tool/native_crates.py get fushi_torrent platforms.linux.artifact)"
    deps="$(ldd "$cache/torrent/$bridge")"
    if grep -Eq 'not found|torrent-rasterbar|libssl|libcrypto|libboost' <<<"$deps"; then
      echo "unexpected torrent runtime dependencies: $deps" >&2
      exit 1
    fi
    mkdir -p native/fushi_torrent/prebuilt/linux-x64
    install -m755 "$cache/torrent/$bridge" "native/fushi_torrent/prebuilt/linux-x64/$bridge"
  else
    step "native: fushi_torrent (vcpkg static)"
    bash native/fushi_torrent/build_linux_so.sh "$VCPKG_ROOT"
  fi
  if cache_hit "${FUSHI_LINUX_RUST_HIT:-}"; then
    step "restore the release libraries whose source did not change"
    reused="$(python3 tool/native_release_store.py restore linux "$cache/rust")"
    export FUSHI_RELEASE_NATIVE_REUSED="${reused//$'\n'/ }"
  fi
else
  export FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1
fi

step "bootstrap (pub get, pub-cache patches, vendored binaries, packaged prebuilt libs)"
# FUSHI_RELEASE_NATIVE=1: only the libraries the bundle packages from prebuilt/ (no
# test-only prebuilt), and fushi_fsrs without its test-only raw SQL channel (cargo
# feature raw_sql, which bootstrap.sh adds for dev / test libraries).
# FUSHI_VENDORED_GROUPS=mihon: the bundle reads no other vendored binary (the jogamp jars
# feed the Mihon build below). Without it bootstrap fetched every group, ~150 MB of iOS /
# Android / Windows binaries this build never opens, and on 2026-11-27 an HTTP 500 on one
# of those (the iOS libdvdread framework) failed the Linux release build.
# Cargo reuses compatible dependency fingerprints across the independent
# release crates. Keep each final .so under its crate's own target directory.
# The source volume retains fushi/build; the Anki helper uses another toolchain
# and must not inherit this build directory.
CARGO_BUILD_BUILD_DIR="$PWD/fushi/build/linux-native-intermediates" \
FUSHI_VENDORED_GROUPS="${FUSHI_VENDORED_GROUPS:-mihon}" FUSHI_RELEASE_NATIVE=1 bash tool/bootstrap.sh
bash native/fushi_fsrs/verify_raw_sql.sh native/fushi_fsrs/prebuilt/linux-x64/libfushi_fsrs.so absent

if [[ "$SKIP_NATIVE" == 0 && "${FUSHI_LINUX_CACHE:-}" == true ]]; then
  python3 .github/actions/host-test-libs/verify_abi.py linux --packaged
  # Nothing new when every library came out of the store.
  packaged="$(python3 tool/native_crates.py list --host-build linux)"
  for crate in $packaged; do
    case " ${FUSHI_RELEASE_NATIVE_REUSED:-} " in
      *" $crate "*) ;;
      *) python3 tool/native_release_store.py stage linux build/linux-native-staged; break ;;
    esac
  done
fi

step "flutter build linux --release"
pubspec_version="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' fushi/pubspec.yaml)"
version="${FUSHI_BUILD_NAME:-$pubspec_version}"
build_args=(--build-name "$version" --dart-define="FUSHI_BUILD_VERSION=$version")
[[ -n "${FUSHI_BUILD_NUMBER:-}" ]] && build_args+=(--build-number "$FUSHI_BUILD_NUMBER")
# Discord activity application id (public value; unset = feature not offered in this build).
[[ -n "${FUSHI_DISCORD_APP_ID:-}" ]] && build_args+=(--dart-define="FUSHI_DISCORD_APP_ID=$FUSHI_DISCORD_APP_ID")
(cd fushi && rm -rf build/linux && flutter build linux --release --no-pub ${build_args[@]+"${build_args[@]}"})

BUNDLE=/src/fushi/build/linux/x64/release/bundle

step "fushi-anki-sync (release) into bundle"
anki_args=()
if cache_hit "${FUSHI_LINUX_ANKI_HIT:-}"; then
  anki_args=(--prebuilt-binary "$cache/anki/fushi-anki-sync")
fi
FUSHI_SOURCE_COMMIT="${FUSHI_SOURCE_COMMIT:-unknown}" \
  bash native/fushi_anki_sync/build.sh --install-dir "$BUNDLE" ${anki_args[@]+"${anki_args[@]}"}

step "mihon_bridge runtime into bundle"
# FUSHI_MIHON_RUNTIME_DIR (release-desktop.yml linux job): a directory the host restored from
# the native artifact store. A complete runtime there is used as is; otherwise it is built into
# that directory (offline, third_party/mihon_build) so the host can save it for later runs.
if [[ -n "${FUSHI_MIHON_RUNTIME_DIR:-}" ]]; then
  if [[ ! -f "$FUSHI_MIHON_RUNTIME_DIR/m-extension-server.jar" ]]; then
    bash tool/mihon/build_desktop_runtime.sh "$FUSHI_MIHON_RUNTIME_DIR"
  fi
  rm -rf -- "$BUNDLE/mihon_bridge"
  cp -a "$FUSHI_MIHON_RUNTIME_DIR" "$BUNDLE/mihon_bridge"
else
  bash tool/mihon/build_desktop_runtime.sh "$BUNDLE/mihon_bridge"
fi

step "fushi_cli into bundle"
# Same as release-desktop.yml for Windows: the desktop CLI ships next to the app
# (ai/mcp/ai_mcp_access.dart looks for it there).
dart compile exe packages/fushi_cli/bin/fushi_cli.dart -o "$BUNDLE/fushi_cli"

step "verify required native libs are in the bundle"
# Every library the registry (native/crates.json) gives a Linux artifact, whatever its `required`
# mode: a shipped bundle carries all of them (see the header). Read here, not listed.
py=python3
python3 -c '' >/dev/null 2>&1 || py=python
registry_libs="$("$py" tool/native_crates.py artifacts linux | cut -f2)"
[[ -n "$registry_libs" ]] || { echo "tool/native_crates.py artifacts linux listed nothing (native/crates.json)" >&2; exit 1; }
missing=0
for lib in $registry_libs libapp.so libflutter_linux_gtk.so; do
  if [[ -f "$BUNDLE/lib/$lib" ]]; then echo "ok   lib/$lib"; else echo "MISS lib/$lib"; missing=1; fi
done
for f in fushi fushi_cli fushi-anki-sync mihon_bridge/runtime/bin/java; do
  if [[ -e "$BUNDLE/$f" ]]; then echo "ok   $f"; else echo "MISS $f"; missing=1; fi
done
if [[ "$missing" != 0 ]]; then
  echo "bundle is missing required pieces (see MISS above)" >&2
  exit 1
fi

# Stage only the individual files that actually made it into the bundle.
# Never upload the bundle directory (it also carries the app and credentials).
if [[ "$SKIP_NATIVE" == 0 && "${FUSHI_LINUX_CACHE:-}" == true ]]; then
  if ! cache_hit "${FUSHI_LINUX_TORRENT_HIT:-}"; then
    bridge="$(python3 tool/native_crates.py get fushi_torrent platforms.linux.artifact)"
    mkdir build/linux-native-torrent
    install -m755 "$BUNDLE/lib/$bridge" "build/linux-native-torrent/$bridge"
  fi
  if ! cache_hit "${FUSHI_LINUX_ANKI_HIT:-}"; then
    mkdir build/linux-native-anki
    install -m755 "$BUNDLE/fushi-anki-sync" build/linux-native-anki/
  fi
fi

step "unwinder load order (BUG-5961)"
# libflutter_linux_gtk.so exports part of LLVM libunwind's _Unwind_* ABI. If it
# precedes libgcc_s in the executable's DT_NEEDED list, every C++ exception in
# g++-built code (plugins, runner) ends in std::terminate, even when caught
# (fushi/linux/runner/CMakeLists.txt links libgcc_s first for that reason).
needed="$(readelf -d "$BUNDLE/fushi" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')"
gcc_at="$(grep -n -x 'libgcc_s.so.1' <<<"$needed" | sed -n 1p | cut -d: -f1)"
flutter_at="$(grep -n -x 'libflutter_linux_gtk.so' <<<"$needed" | sed -n 1p | cut -d: -f1)"
if [[ -z "$gcc_at" || -z "$flutter_at" || "$gcc_at" -gt "$flutter_at" ]]; then
  echo "fushi must list libgcc_s.so.1 before libflutter_linux_gtk.so in DT_NEEDED; got:" >&2
  echo "$needed" >&2
  exit 1
fi
echo "ok   libgcc_s.so.1 (#$gcc_at) before libflutter_linux_gtk.so (#$flutter_at)"

step "unresolved shared-library dependencies (should be only distro runtime deps)"
find "$BUNDLE" -maxdepth 2 -type f \( -name 'fushi' -o -name '*.so*' \) -print0 \
  | xargs -0 -I{} sh -c 'LD_LIBRARY_PATH="'"$BUNDLE"'/lib" ldd "{}" 2>/dev/null | grep "not found" | sed "s|^|{}: |"' \
  | sort -u || true
echo "required glibc: $(objdump -T "$BUNDLE/fushi" "$BUNDLE"/lib/*.so 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -n1)"

mkdir -p /out
tarball="/out/fushi-${version}-linux-x64.tar.gz"
step "package $tarball"
tar -C "$(dirname "$BUNDLE")" -czf "$tarball" --transform "s|^bundle|fushi-${version}-linux-x64|" bundle
ls -lh "$tarball"
