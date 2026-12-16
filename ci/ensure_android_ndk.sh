#!/usr/bin/env bash
# The app pins its NDK separately from ANDROID_NDK_LATEST_HOME used by Cargo.
# Install that exact revision before committing time to the native builds.
set -euo pipefail
cd "$(dirname "$0")/.."
gradle=fushi/android/app/build.gradle
revision="$(sed -nE "s/^[[:space:]]*ndkVersion[[:space:]]+['\"]([0-9]+\\.[0-9]+\\.[0-9]+)['\"][[:space:]]*$/\\1/p" "$gradle")"
if [[ ! "$revision" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected one pinned NDK version in $gradle" >&2
  exit 1
fi
sdk="${ANDROID_HOME:?Android SDK is required}"
ndk="$sdk/ndk/$revision"
host=linux-x86_64
case "$(uname -s)" in
  MINGW*|MSYS*) host=windows-x86_64 ;;
esac
ready() {
  [[ -s "$ndk/source.properties" ]] &&
    [[ "$(sed -nE 's/^Pkg\.Revision[[:space:]]*=[[:space:]]*([0-9.]+)[[:space:]]*$/\1/p' "$ndk/source.properties")" == "$revision" ]] &&
    "$ndk/toolchains/llvm/prebuilt/$host/bin/clang" --version >/dev/null
}
if ready; then
  echo "NDK $revision is ready"
  exit 0
fi
manager="$sdk/cmdline-tools/latest/bin/sdkmanager"
[[ -x "$manager" ]] || { echo "Missing $manager" >&2; exit 1; }
for attempt in 1 2 3; do
  echo "Installing ndk;$revision (attempt $attempt/3)"
  if "$manager" --sdk_root="$sdk" --install "ndk;$revision" && ready; then
    exit 0
  fi
  if (( attempt < 3 )); then sleep "$((5 * attempt))"; fi
done
echo "Could not prepare NDK $revision for Gradle" >&2
exit 1
