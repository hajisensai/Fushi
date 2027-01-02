#!/usr/bin/env bash
set -euo pipefail

# Patched pub packages (ci/patches/hosted, ci/patches/git) are NOT written
# into the pub cache. The root pubspec.yaml overrides each of them with a path
# dependency on .dart_tool/fushi_patched/<name>, and fushi/tool/patched_pub.dart
# points that per-checkout link at an immutable, content-addressed copy
# (verified upstream + overlay) in a machine-wide store outside the pub cache.
# It also heals a pub cache an older branch's version of this script polluted.
# Run this BEFORE pub get: the overrides need their links to exist.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCHES_DIR="$SCRIPT_DIR/patches"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Same SDK as the pub get that follows: FLUTTER_ROOT (bootstrap.ps1 / CI's
# flutter-action set it) first, then the dart next to flutter on PATH. The Dart
# binary of that SDK, not its launcher: that one waits for the SDK's lock, which
# every checkout on the machine shares, without a word and without end
# (tool/pub_get_standalone.sh, BUG-7125). Only an SDK that has none yet starts
# by its launcher, which fetches it.
if [[ -n "${FLUTTER_ROOT:-}" && -x "${FLUTTER_ROOT//\\//}/bin/dart" ]]; then
  sdk="${FLUTTER_ROOT//\\//}"
elif command -v flutter >/dev/null 2>&1; then
  sdk="$(dirname "$(dirname "$(command -v flutter)")")"
else
  sdk=
fi
# shellcheck source=../tool/git_hooks/git_env.sh
. "$ROOT_DIR/tool/git_hooks/git_env.sh"
if [[ -z "$sdk" ]]; then
  dart=dart
elif dart="$(fushi_bundled_dart "$sdk")"; then
  # As the launcher does for what it starts.
  export FLUTTER_ROOT="${FLUTTER_ROOT:-$sdk}"
else
  dart="$sdk/bin/dart"
fi
echo "==> patched pub packages (fushi/tool/patched_pub.dart sync)"
"$dart" "$ROOT_DIR/fushi/tool/patched_pub.dart" sync "--repo=$ROOT_DIR"

# The Flutter SDK this checkout builds with: a content-addressed entry of a
# machine-wide store = the installed SDK's revision + ci/patches/flutter-sdk
# (framework Dart + the SDK launchers) + on Windows the patched engine
# (ci/patches/flutter-engine). The installed SDK itself is never written.
# The entry is recorded in .dart_tool/fushi_flutter_root; flows that run
# flutter after this switch to it (tool/flutter_sdk_env.{sh,ps1}; in GitHub
# Actions the tool exports FLUTTER_ROOT / PATH for the following steps).
echo "==> Flutter SDK entry (fushi/tool/flutter_sdk_store.dart ensure)"
"$dart" "$ROOT_DIR/fushi/tool/flutter_sdk_store.dart" ensure "--repo=$ROOT_DIR"

echo "All patches applied."
