#!/usr/bin/env bash
# Native artifact store names: the ONE place that turns build inputs into the artifact
# name `.github/actions/native-artifact-store` looks up. Producers (release-desktop.yml
# on develop, native-cache-warm.yml) and consumers (build-multiplatform.yml PR gates)
# all call this through `.github/actions/native-store-names`, so a name can never be
# computed two ways (guard: fushi/test/build/native_store_names_single_source_guard_test.dart).
#
#   names.sh <windows|macos|ios|linux|android|flatpak>
#   names.sh --inputs <platform>
#
# Prints `key=value` lines and appends them to $GITHUB_OUTPUT when that is set, so a
# local dry run is just `bash .github/actions/native-store-names/names.sh linux`.
# --inputs prints, one per line, every path the platform's names hash instead (the same
# tree_hash calls below, recorded instead of hashed; nothing is appended to $GITHUB_OUTPUT):
# build-multiplatform.yml's changes job feeds them to `tool/native_crates.py route-regex`, so
# a PR touching any input of an artifact a platform job restores opens that job -- derived,
# never copied into the workflow by hand.
#
# A name encodes every input of the build:
#   * source: the source key of the input paths -- `tool/native_crates.py tree-key`, the ONE
#     implementation shared with the local stamps (tool/native_libs.ps1) and the dist workers
#     (sha256 over `git ls-tree -r HEAD` of the paths, Markdown left out). A crate's input paths
#     come from the registry (`tool/native_crates.py paths <crate>`: its directory, external_sources,
#     key_extra_inputs; the iOS umbrella = its own directory plus every member's), so they cannot
#     drift from what the crate compiles. Blob ids are COMMITTED content.
#     Not hashFiles(): that hashes whatever is on disk at the time, so it had to run
#     before gitignored build/ prebuilt/ target/ dist/ .anki-src/ appeared, and on
#     Windows it hashes the autocrlf-converted checkout. Blob ids are immune to both
#     and identical on every runner OS. On a pull_request run HEAD is the merge commit,
#     so an input tree the PR does not touch yields exactly the develop-side name.
#   * runner image: ImageOS + ImageVersion (preinstalled compilers, SDKs, Xcode, vcpkg
#     revision) and, where the output is single-arch, the runner arch;
#   * toolchain pins that live outside the hashed tree: the fushi_p2p Rust toolchain
#     (exported as p2p_rust; the dtolnay steps read it from here) and the job's CC/CXX.
#     fushi-anki-sync's Rust channel and protoc pin are inside its hashed paths
#     (native/fushi_anki_sync/rust-toolchain.toml, .github/actions/setup-fushi-anki-sync).
# A crate build starts reading another directory => add it to the crate's external_sources /
# key_extra_inputs in native/crates.json; the non-crate inputs (MIHON, baseapp) are listed below.
set -euo pipefail

inputs_only=false
if [ "${1:-}" = "--inputs" ]; then
  inputs_only=true
  shift
fi
platform="${1:?usage: names.sh [--inputs] <windows|macos|ios|linux|android|flatpak>}"
# --inputs: tree_hash runs inside $(...), so it writes its paths to fd 3 (this script's stdout).
exec 3>&1

cd "$(git rev-parse --show-toplevel)"

# Fold the installer's exact pins into the names and expose them to the build.
source .github/actions/setup-fushi-rust/pins.sh

sanitize() { printf '%s' "$1" | tr -c '0-9A-Za-z._-' '-'; }
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; }

image="$(sanitize "${ImageVersion:-unknown-image}")"
image_os="$(sanitize "${ImageOS:-unknown-os}")"
arch="$(sanitize "$(printf '%s' "${RUNNER_ARCH:-unknown-arch}" | tr 'A-Z' 'a-z')")"
# Compilers a job pins through env (build-multiplatform linux-server job: gcc-14). Folded into
# the hash, so a producer that forgot to set them can never feed a consumer that did.
toolchain_env="CC=${CC:-} CXX=${CXX:-}"

py=python3
python3 -c '' >/dev/null 2>&1 || py=python

# tree_hash <extra-identity> <path>... : sha256 over the source key of <path>s plus the
# extra identity string. The source key (tool/native_crates.py tree-key) fails when a path
# matches nothing (a renamed directory must not silently turn the name into a constant)
# and leaves Markdown out (no build reads a .md; a README edit used to cold-rebuild every
# platform).
tree_hash() {
  local extra="$1"
  shift
  if [ "$inputs_only" = true ]; then
    printf '%s\n' "$@" >&3
    return 0
  fi
  local source
  if ! source="$("$py" tool/native_crates.py tree-key "$@")"; then
    echo "::error title=native-store-names::tool/native_crates.py tree-key failed for: $*" >&2
    exit 1
  fi
  { printf 'source: %s\n' "$source"; printf 'identity: %s\n' "$extra"; } | sha256 | cut -c1-64
}

# crate_paths <crate> : the registry's input paths of a native crate, one array element each.
crate_paths() {
  local out
  if ! out="$("$py" tool/native_crates.py paths "$1")"; then
    echo "::error title=native-store-names::tool/native_crates.py paths $1 failed" >&2
    exit 1
  fi
  printf '%s\n' "$out"
}

# vendored_identity <path>... : sha256 over the pinned sha256s of the prebuilt binaries
# under <path>s. They are gitignored (tool/vendored_binaries.json, fetched by
# .github/actions/fetch-vendored-binaries), so `git ls-tree` no longer sees them; without
# this a LunaHook / jogamp bump would keep serving the artifact built from the old bytes.
vendored_identity() {
  [ "$inputs_only" = false ] || return 0
  local listing
  listing="$("$py" tool/vendored_binaries.py identity "$@")"
  if [ -z "$listing" ]; then
    echo "::error title=native-store-names::tool/vendored_binaries.json has no entry under: $*" >&2
    exit 1
  fi
  printf '%s\n' "$listing" | sha256 | cut -c1-64
}

# Crate inputs come from the registry (native/crates.json via crate_paths; paths carry no spaces).
TORRENT=($(crate_paths fushi_torrent))
P2P=($(crate_paths fushi_p2p))
# iOS umbrella staticlib (fushi_p2p + fushi_fsrs + fushi_compute + fushi_web_core + fushi_rwkv + fushi_music + fushi_corpus in one
# crate, one Rust std).
IOS_NATIVE=($(crate_paths fushi_ios_umbrella))
# Mihon runtime inputs: server source + overlay, jogamp repo, the offline build kit
# (Gradle distribution, Gradle dependency cache, JDK archives; vendored, see
# third_party/mihon_build/README.md) and the build scripts. Same list on every OS.
MIHON=(third_party/m_extension_server third_party/jogamp third_party/mihon_build tool/mihon)
GALGAME=($(crate_paths galgame_hook))
ANKI_SYNC=($(crate_paths fushi_anki_sync))

# The plain libraries of the release job are one entry; P2P has its own. What each of them was
# built from is written inside it and compared one crate at a time (tool/native_release_store.py),
# so the name only carries what they share. With the sources in the name, one edited crate
# recompiled all of them (8 to 10 minutes on Windows and macOS). --inputs still lists the
# sources: a pull request that touches one has to open the platform's job.
PACKAGED_INPUTS=(native/crates.json tool/native_crates.py tool/native_release_store.py .cargo rust-toolchain.toml .github/actions/setup-fushi-rust .github/actions/setup-fushi-native .github/actions/host-test-libs)
if [ "$platform" = windows ] || [ "$platform" = macos ]; then
  packaged_crates="$("$py" tool/native_crates.py list --host-build "$platform")"
  PACKAGED=()
  for crate in $packaged_crates; do
    if [ "$crate" = fushi_p2p ]; then continue; fi
    paths="$(crate_paths "$crate")"
    while IFS= read -r path; do PACKAGED+=("$path"); done <<< "$paths"
  done
  [ "${#PACKAGED[@]}" -gt 0 ] || { echo 'Empty desktop library set' >&2; exit 1; }
  # Not empty: bash 3.2 (macOS) takes an empty array for an unset variable.
  [ "$inputs_only" = true ] || PACKAGED=(native/crates.json)
  desktop_env="$toolchain_env rust=$P2P_RUST rustflags=${RUSTFLAGS:-} encoded=${CARGO_ENCODED_RUSTFLAGS:-} cflags=${CFLAGS:-} cxxflags=${CXXFLAGS:-} sdk=${SDKROOT:-} deployment=${MACOSX_DEPLOYMENT_TARGET:-}"
fi

names=()
# Mihon runtime (windows / macos / flatpak): JDK and server commit are pinned inside tool/mihon
# and third_party/mihon_build (their bytes via vendored_identity); the build runs offline from
# that kit, so the runner image is not an input.
case "$platform" in windows|macos|flatpak) mihon_vendored="$(vendored_identity "${MIHON[@]}")" ;; esac

case "$platform" in
  windows)
    galgame_vendored="$(vendored_identity "${GALGAME[@]}")"
    names+=(
      "torrent=win-x64-fushi-torrent-dll-v2-$image-$(tree_hash "$toolchain_env" "${TORRENT[@]}")"
      "packaged=windows-plain-v2-$arch-$image_os-$image-$(tree_hash "$desktop_env" "${PACKAGED_INPUTS[@]}" "${PACKAGED[@]}" tool/native_atomic.ps1)"
      "p2p=win-x64-fushi-p2p-dll-v2-rust$P2P_RUST-$image-$(tree_hash "$toolchain_env rust=$P2P_RUST" "${P2P[@]}")"
      "mihon=win-x64-mihon-runtime-v2-$(tree_hash "vendored=$mihon_vendored" "${MIHON[@]}")"
      "galgame=win-galgame-helper-dist-v2-$image-$(tree_hash "$toolchain_env vendored=$galgame_vendored" "${GALGAME[@]}")"
      "anki_sync_release=win-x64-fushi-anki-sync-release-v2-$image-$(tree_hash "$toolchain_env" "${ANKI_SYNC[@]}")"
      "anki_sync_debug=win-x64-fushi-anki-sync-debug-v2-$image-$(tree_hash "$toolchain_env" "${ANKI_SYNC[@]}")"
    )
    ;;
  macos)
    names+=(
      # macOS ships Apple Silicon (arm64) only; Intel Macs are not supported. Release
      # dylib: the PR gate and the desktop release build the same bytes with the same
      # script, so they share one name.
      "packaged=macos-plain-v2-$arch-$image_os-$image-$(tree_hash "$desktop_env" "${PACKAGED_INPUTS[@]}" "${PACKAGED[@]}")"
      "p2p=macos-arm64-fushi-p2p-dylib-v1-rust$P2P_RUST-$image_os-$image-$(tree_hash "$toolchain_env rust=$P2P_RUST" "${P2P[@]}")"
      # arm64 static libtorrent bridge (build_macos_dylib.sh); same sharing rule as p2p.
      # The runner's vcpkg checkout is part of the image identity.
      "torrent=macos-arm64-fushi-torrent-dylib-v1-$image_os-$image-$(tree_hash "$toolchain_env" "${TORRENT[@]}")"
      # Mihon runtime-macos-arm64 (tool/mihon/build_desktop_runtime.sh).
      "mihon=macos-arm64-mihon-runtime-v1-$(tree_hash "vendored=$mihon_vendored" "${MIHON[@]}")"
      "anki_sync_release=macos-arm64-fushi-anki-sync-release-v1-$image_os-$image-$(tree_hash "$toolchain_env" "${ANKI_SYNC[@]}")"
      # The PR gate's debug build targets the runner's own arch only.
      "anki_sync_debug=macos-$arch-fushi-anki-sync-debug-v1-$image_os-$image-$(tree_hash "$toolchain_env" "${ANKI_SYNC[@]}")"
    )
    ;;
  ios)
    names+=(
      # Umbrella staticlib (fp2p_* + ffsrs_* + ffc_*), device slice only
      # (native/fushi_ios_umbrella/build_ios_staticlib.sh device), shared by PR gate and release.
      "ios_native=ios-device-fushi-ios-umbrella-staticlib-v1-rust$P2P_RUST-$image_os-$image-$(tree_hash "$toolchain_env rust=$P2P_RUST" "${IOS_NATIVE[@]}")"
    )
    ;;
  linux)
    names+=(
      "torrent=linux-x64-fushi-torrent-so-static-v1-$image_os-$image-$(tree_hash "$toolchain_env" "${TORRENT[@]}")"
      "p2p=linux-x64-fushi-p2p-so-v1-rust$P2P_RUST-$image_os-$image-$(tree_hash "$toolchain_env rust=$P2P_RUST" "${P2P[@]}")"
      "anki_sync_debug=linux-x64-fushi-anki-sync-debug-v1-$image_os-$image-$(tree_hash "$toolchain_env" "${ANKI_SYNC[@]}")"
    )
    ;;
  flatpak)
    # Only the app bundle has a Debian build image. The BaseApp job also
    # resolves flatpak names but does not build that image.
    if [ "$inputs_only" = true ] || [ -n "${LINUX_BUILD_PACKAGES:-}" ]; then
      if [ "$inputs_only" != true ]; then
        [[ "$LINUX_BUILD_PACKAGES" =~ ^[0-9a-f]{64}$ && "${LINUX_BUILD_VCPKG:-}" =~ ^[0-9a-f]{40}$ ]] ||
          { echo 'Invalid Linux container identity' >&2; exit 1; }
      fi
      linux_crates="$("$py" tool/native_crates.py list --host-build linux)"
      [ -n "$linux_crates" ] || { echo 'Empty Linux release set' >&2; exit 1; }
      linux_sources=()
      for crate in $linux_crates; do
        paths="$(crate_paths "$crate")"
        while IFS= read -r path; do linux_sources+=("$path"); done <<< "$paths"
      done
      [ "$inputs_only" = true ] || linux_sources=(native/crates.json)
      # Literal paths are hash inputs, not invocations of the bundle or
      # bootstrap scripts. Keep them separate from shell command text.
      container=('tool/linux/Dockerfile' 'tool/linux/build_image.sh' 'tool/linux/build_bundle.sh' '.github/workflows/_build-linux.yml')
      build_scripts=('tool/native_libs.sh' 'tool/bootstrap.sh')
      packages="dpkg=${LINUX_BUILD_PACKAGES:-}"
      names+=(
        "torrent=trixie-x64-torrent-v1-$(tree_hash "$packages vcpkg=${LINUX_BUILD_VCPKG:-}" "${container[@]}" "${TORRENT[@]}")"
        "anki_sync_release=trixie-x64-anki-v1-$(tree_hash "$packages" "${container[@]}" .cargo "${ANKI_SYNC[@]}")"
        "packaged=trixie-x64-rust-v2-$(tree_hash "$packages" "${container[@]}" "${PACKAGED_INPUTS[@]}" "${linux_sources[@]}" "${build_scripts[@]}")"
      )
    fi
    # Flatpak BaseApp (WebKit, mpv, ...; release-desktop.yml flatpak-baseapp job). It is
    # built inside the tool/linux/flatpak/Dockerfile container from Flathub's GNOME SDK,
    # so the runner image is not an input; the container image and the manifest are.
    names+=(
      "baseapp=flatpak-x86_64-fushi-baseapp-v1-$(tree_hash "" tool/linux/flatpak/baseapp tool/linux/flatpak/Dockerfile)"
      # Mihon runtime for the Linux bundle (release-desktop.yml linux job; built inside the
      # tool/linux container by tool/linux/build_bundle.sh from the vendored JDK; the
      # container is not an input because nothing of it ends up in the jlink image).
      "mihon=linux-x64-mihon-runtime-v1-$(tree_hash "vendored=$mihon_vendored" "${MIHON[@]}")"
    )
    ;;
  android)
    # release.yml's Android build job (the only producer and consumer). The NDK and
    # the runner's vcpkg checkout are build inputs the tree hash cannot see.
    ndk="$(sed -n 's/^Pkg\.Revision[[:space:]]*=[[:space:]]*//p' "${ANDROID_NDK_LATEST_HOME:-}/source.properties" 2>/dev/null | sed -n 1p || true)"
    [ -n "$ndk" ] || ndk="$(basename "${ANDROID_NDK_LATEST_HOME:-unknown-ndk}")"
    ndk="$(sanitize "$ndk")"
    vcpkg_rev="$(sanitize "$(git -C "${VCPKG_INSTALLATION_ROOT:-/nonexistent}" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)")"
    names+=(
      "torrent=android-arm64-fushi-torrent-so-v2-ndk$ndk-vcpkg$vcpkg_rev-$image-$(tree_hash "ndk=$ndk vcpkg=$vcpkg_rev" "${TORRENT[@]}")"
      # One entry per ABI: a release builds each on a runner of its own.
      "p2p=android-${NATIVE_ABI:-arm64-v8a}-fushi-p2p-so-v3-rust$P2P_RUST-cargondk$CARGO_NDK-ndk$ndk-$image-$(tree_hash "ndk=$ndk rust=$P2P_RUST cargo-ndk=$CARGO_NDK" "${P2P[@]}")"
    )
    ;;
  *)
    echo "::error title=native-store-names::unknown platform '$platform' (windows|macos|ios|linux|android|flatpak)" >&2
    exit 2
    ;;
esac
[ "$inputs_only" = false ] || exit 0
names+=("p2p_rust=$P2P_RUST" "cargo_ndk=$CARGO_NDK")

for line in "${names[@]}"; do
  echo "$line"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$line" >> "$GITHUB_OUTPUT"; fi
done
