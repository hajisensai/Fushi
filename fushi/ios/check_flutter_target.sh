#!/usr/bin/env bash
# Xcode build phase "Check Flutter entry point": the iOS app must be built from
# lib/main_ios.dart. lib/main.dart imports the store-restricted implementations
# (torrent / download centre / extension hosts), and App Review rejects a binary
# that contains them even when they are hidden (guideline 2.5.19).
set -euo pipefail

target="${FLUTTER_TARGET:-lib/main.dart}"
case "$target" in
  *lib/main_ios.dart) exit 0 ;;
  # Integration tests run their own root library and are never shipped. On a
  # device `flutter test` wraps them in <project>/build/test/listener_<n>.dart.
  *integration_test/*|*/build/test/listener_*.dart)
    [[ "${CONFIGURATION:-}" == Release* ]] || exit 0 ;;
esac
echo "error: iOS must be built from lib/main_ios.dart (got ${target}); pass -t lib/main_ios.dart. See docs/agent/ios-store-split.md" >&2
exit 1
