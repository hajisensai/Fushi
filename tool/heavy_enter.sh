# shellcheck shell=bash
# A script's own way into this machine's heavy-work scheduler (fushi/tool/heavy.dart, docs/agent/heavy-lease.md).
# A .sh that is about to run heavy work, before it does:
#
#   . "$(dirname "$0")/heavy_enter.sh"
#   heavy_enter "$0" "$@"        # runs the whole script again through the scheduler and exits with its code;
#                                # returns only where the work is to run right here
#   heavy_run flutter build ...  # or only this command, where the script does more than heavy work
#
# Typed by hand, called by another script, rerouted by the hook first: the same way for all. What is heavy is listed
# once, in fushi/tool/test_flow/heavy_commands.dart; a new script goes into its kHeavyScripts
# (fushi/test/tools/heavy_commands_test.dart checks). tool/heavy_enter.ps1 is the same rule.

# Why the work runs right here; empty: it goes to the scheduler. The first three are
# fushi/tool/test_flow/heavy_budget.dart heavyLeaseSkipReason.
heavy_skip_reason() {
  if [ "${CI:-}" = true ]; then
    echo CI
  elif [ "${FUSHI_HEAVY:-}" = off ]; then
    echo FUSHI_HEAVY=off
  elif [ -n "${FUSHI_HEAVY_LEASE:-}" ]; then
    # Already in a place the scheduler gave: queueing again would wait for itself.
    echo "held by $FUSHI_HEAVY_LEASE"
  elif [ -n "${DIST_CHECKOUT:-}" ]; then
    # Another machine's worker is the scheduler's far end.
    echo "a dist worker"
  fi
}

# Runs `<command...>` through the scheduler. 125: it cannot run here (this checkout has not been through pub get),
# nothing was started.
heavy_through() {
  local repo config dart root
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  config="$repo/.dart_tool/package_config.json"
  [ -f "$config" ] && [ -f "$repo/fushi/tool/heavy.dart" ] || return 125
  root="$(sed -n 's/.*"flutterRoot"[[:space:]]*:[[:space:]]*"file:\/\/\([^"]*\)".*/\1/p' "$config" | sed -n 1p | sed 's/%20/ /g')"
  # file:///C:/... on Windows.
  case "$root" in /[A-Za-z]:/*) root="${root#/}" ;; esac
  dart="$root/bin/cache/dart-sdk/bin/dart"
  [ -x "$dart" ] || dart="$dart.exe"
  [ -x "$dart" ] || return 125
  # The compiled client, where there is a node to find or build it: from source each one that waits takes 300 MB.
  if command -v node >/dev/null 2>&1 && [ -f "$repo/tool/claude_hooks/heavy_client.mjs" ]; then
    (cd "${heavy_cwd:-$PWD}" && exec node "$(heavy_native_path "$repo/tool/claude_hooks/heavy_client.mjs")" heavy -- "$@")
    return
  fi
  (cd "${heavy_cwd:-$PWD}" && exec "$dart" "$(heavy_native_path "$repo/fushi/tool/heavy.dart")" -- "$@")
}

# One heavy command of a script that does more than that (starts an emulator that stays, launches the app): only the
# command goes through the scheduler, from this directory. Its exit code.
heavy_run() {
  if [ -z "$(heavy_skip_reason)" ]; then
    local rc=0
    heavy_through "$@" || rc=$?
    [ "$rc" -eq 125 ] || return "$rc"
  fi
  "$@"
}

# A path as a Windows program reads it (Git Bash converts arguments, but not every form).
heavy_native_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

# The script runs from $heavy_cwd (default: here). One that is a compile from start to end says heavy_compiles=1:
# inside a run that is none it still takes compiler threads of its own (docs/agent/heavy-lease.md「编译线程」).
heavy_enter() {
  if [ -n "$(heavy_skip_reason)" ]; then
    [ -n "${heavy_compiles:-}" ] && [ -n "${FUSHI_HEAVY_LEASE:-}" ] && [ -n "${FUSHI_COMPILE_SCHED:-}" ] \
      && [ -z "${FUSHI_COMPILE_THREADS:-}" ] && [ -z "$(FUSHI_HEAVY_LEASE='' && heavy_skip_reason)" ] || return 0
  fi
  local script="$1" rc=0
  shift
  # This very bash: on Windows a bare `bash` may be WSL's.
  heavy_through "$(heavy_native_path "$BASH")" "$(heavy_native_path "$script")" "$@" || rc=$?
  [ "$rc" -eq 125 ] || exit "$rc"
}
