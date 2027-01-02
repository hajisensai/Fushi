# shellcheck shell=bash
# Sourced, not run:
#
#   . tool/flutter_sdk_env.sh && fushi_use_sdk_entry <repo root> || exit 1
#
# Makes this shell (and everything it starts) use the checkout's Flutter SDK
# entry -- the content-addressed, patched SDK fushi/tool/flutter_sdk_store.dart
# built for this checkout's patch set and recorded in
# <repo root>/.dart_tool/fushi_flutter_root -- instead of whatever flutter is on
# PATH: FLUTTER_ROOT is set to it and its bin/ goes first on PATH. The
# installed SDK is never patched any more, so a flutter / dart that is not the
# entry's builds without the framework patches and the patched engine.
#
# The record is written by `bash ci/apply-patches.sh` (bootstrap, dist worker
# prepare, every CI job) and by tool/heavy.dart; a missing or incomplete one
# is an error here, never a silent fallback to the PATH SDK.
# PowerShell twin: tool/flutter_sdk_env.ps1 (same record, same checks).

fushi_use_sdk_entry() {
  local root="${1:-.}" record entry posix
  record="$root/.dart_tool/fushi_flutter_root"
  if [ ! -f "$record" ]; then
    echo "error: $record is missing: this checkout has no Flutter SDK entry yet; run: bash ci/apply-patches.sh" >&2
    return 1
  fi
  entry=$(head -n 1 "$record" | tr -d '\r')
  if [ -z "$entry" ] || [ ! -f "$entry/bin/cache/fushi-sdk-entry.json" ]; then
    echo "error: $record names '$entry', which is not a complete Flutter SDK entry; run: bash ci/apply-patches.sh" >&2
    return 1
  fi
  posix=$entry
  if command -v cygpath > /dev/null 2>&1; then
    posix=$(cygpath -u "$entry")
  fi
  export FLUTTER_ROOT="$entry"
  export PATH="$posix/bin:$PATH"
}

# fushi_flutter_tool <args>: the flutter tool of the entry in FLUTTER_ROOT,
# started as its launcher starts it (bin/internal/shared.{sh,bat}) but without
# the launcher: that one first takes the SDK's lock, shared by every checkout of
# the machine, and waits for it without end (BUG-7125). What it is for, bringing
# the tool up to date, an entry does not need: it is recorded only once it is
# built. One without a compiled tool still starts by the launcher, which makes it.
fushi_flutter_tool() {
  local root="${FLUTTER_ROOT//\\//}" dart
  for dart in "$root/bin/cache/dart-sdk/bin/dart.exe" "$root/bin/cache/dart-sdk/bin/dart" ""; do
    [ -z "$dart" ] || [ ! -x "$dart" ] || break
  done
  if [ -z "$dart" ] || [ ! -f "$root/bin/cache/flutter_tools.snapshot" ]; then
    flutter "$@"
    return
  fi
  "$dart" "--packages=$root/packages/flutter_tools/.dart_tool/package_config.json" \
    "$root/bin/cache/flutter_tools.snapshot" "$@"
}
