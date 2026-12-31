#!/usr/bin/env bash
# SessionStart of an explicitly installed cloud writing environment. stdout
# goes to the session. A startup failure must not prevent editing files.
set -uo pipefail
# The host writes the hook's input here. Taken whole before anything may exit:
# who writes to a program that is gone gets EPIPE.
input=
if [ ! -t 0 ]; then input=$(cat); fi
host=${1:-claude}
case "$host" in
  claude) [ "${CLAUDE_CODE_REMOTE:-}" = true ] || exit 0 ;;
  codex) ;;
  *) echo 'usage: start.sh [claude|codex]' >&2; exit 64 ;;
esac
# Only the trusted configuration step needs the token values. Keep them
# shell-local while running git, status commands and dependency preparation.
tokens=()
for name in "${!FUSHI_CLOUD_TOKEN@}"; do
  if [[ $name == FUSHI_CLOUD_TOKEN || $name == FUSHI_CLOUD_TOKEN_* ]]; then
    tokens+=("$name")
    export -n "$name"
  fi
done
export_tokens() {
  if (( ${#tokens[@]} )); then export "${tokens[@]}"; fi
}
status() {
  if [ "$host" = codex ]; then
    node -e 'console.log(JSON.stringify({hookSpecificOutput: {
      hookEventName: "SessionStart", additionalContext: process.argv.slice(1).join("\n")
    }}))' "$@"
  else
    printf '%s\n' "$@"
  fi
}
if [ "${CI:-}" = true ] || [ -n "${DIST_CHECKOUT:-}${FUSHI_HEAVY_LEASE:-}" ] ||
  [ "${FUSHI_HEAVY:-}" = off ]; then
  status 'Fushi scheduler: session setup skipped (CI, worker, existing lease or disabled).'
  exit 0
fi
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=../cloud_units/env.sh
. "$here/../cloud_units/env.sh"
log=${TMPDIR:-/tmp}/fushi-cloud-session.log
# With no log (a full disk) everything runs all the same: a redirection that
# fails would keep its command from it, the cleanup above all.
{ : >> "$log"; } 2> /dev/null || log=/dev/null

seed_tool() {
  "$FUSHI_CLOUD_FLUTTER/bin/cache/dart-sdk/bin/dart" --packages="$root/.dart_tool/package_config.json" \
    "$root/fushi/tool/$1" "${@:2}" < /dev/null 2>> "$log"
}
# The cached disk may predate the last merge. Never update the working repo.
# Only the newest commit, never with `git pull`: this shallow seed would first
# download all the history before it, and a pull killed at its time limit left
# 2 GB behind each time (BUG-6948, fushi/tool/git_transfer.dart).
if [ -z "${FUSHI_SESSION_FRESH:-}" ]; then
  : > "$log"
  # An update of a full disk fails, and goes on failing: make room first. Only
  # then; what is merely unused goes below, once the checkout is known.
  made_room=$(seed_tool disk_room.dart session --if-short | tail -n 1)
  [ -z "$made_room" ] || export FUSHI_SESSION_MADE_ROOM="$made_room"
  if ! said=$(seed_tool git_transfer.dart update "$root" --limit=90); then
    export FUSHI_SESSION_CACHED="${said:-see $log}"
  fi
  export_tokens
  FUSHI_SESSION_FRESH=1 exec bash "$here/start.sh" "$host" <<< "$input"
fi

if ! said=$(export_tokens; node "$here/session.mjs" --configure "$host" --hook 2>> "$log" <<< "$input"); then
  status "Fushi scheduler: session configuration failed or overridden, see $log."
  exit 0
fi
checkout=$(sed -n 's/^FUSHI_SESSION_CHECKOUT=//p' <<< "$said")
config=$(sed -n 's/^FUSHI_DIST_CONFIG=//p' <<< "$said")
providers=$(sed -n 's/^FUSHI_SESSION_PROVIDERS=//p' <<< "$said")
mapfile -t notes < <(sed -n 's/^FUSHI_SESSION_NOTE=//p' <<< "$said")
if [ -z "$checkout" ] || [ ! -f "$config" ]; then
  status "Fushi scheduler: missing checkout or worker configuration, see $log."
  exit 0
fi
if (( ${#tokens[@]} )); then unset "${tokens[@]}"; fi
# Before anything more is written: what nobody uses goes (docs/agent/heavy-lease.md).
disk=$(seed_tool disk_room.dart session --checkout="$checkout" | tail -n 1)
for dir in "$root" "$checkout"; do
  if [ ! -f "$dir/.dart_tool/package_config.json" ] ||
    [ "$dir/pubspec.lock" -nt "$dir/.dart_tool/package_config.json" ]; then
    if ! bash "$here/../cloud_units/prepare.sh" deps "$dir" >> "$log" 2>&1; then
      status "Fushi scheduler: preparing $dir failed, see $log."
      exit 0
    fi
  fi
  [ "$root" != "$checkout" ] || break
done
# A fresh shell need not inherit any of this hook's environment. The
# installed heavy_exec.mjs reads only the seed's private path descriptor.
if ! node "$here/session.mjs" --activate "$checkout" >> "$log" 2>&1; then
  status "Fushi scheduler: could not activate the session, see $log."
  exit 0
fi

if [ "$host" = claude ] && [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  if ! {
    printf '. %q\n' "$here/../cloud_units/env.sh"
    printf 'export FUSHI_DIST_CONFIG=%q\n' "$config"
    echo 'export FUSHI_SCHED_SCOPE=shared'
    echo 'export FUSHI_HEAVY_BUDGET_MB="${FUSHI_HEAVY_BUDGET_MB:-12288}"'
    if (( ${#tokens[@]} )); then printf 'unset %q\n' "${tokens[@]}"; fi
  } >> "$CLAUDE_ENV_FILE"; then
    status 'Fushi scheduler: shell bootstrap failed, only the installed heavy command runner has the configuration.'
  fi
fi
messages=("Fushi scheduler: session configured for $host. Cloud pools: ${providers:-none (local only)}. See $log for unavailable pools.")
if (( ${#notes[@]} )); then messages+=("${notes[@]}"); fi
if [ -n "${FUSHI_SESSION_CACHED:-}" ]; then
  messages+=("Using the cached seed because its update failed: $FUSHI_SESSION_CACHED.")
fi
if [ -n "${FUSHI_SESSION_MADE_ROOM:-}" ]; then
  messages+=("Before updating the seed: $FUSHI_SESSION_MADE_ROOM")
fi
messages+=("${disk:-Disk: the cleanup did not run, see $log.}")
if [ "$host" = codex ]; then
  printf -v runner '%q' "$root/tool/claude_hooks/heavy_exec.mjs"
  messages+=("Run a single heavy command as usual. The trusted hook routes matching commands through node $runner. If it rejects a compound command, resubmit the suggested scheduled command under normal permissions."
    "Automatic checks require your trust in the Codex PreToolUse hook.")
fi
case ",$providers," in
  *,shared,*) messages+=("The owner's shared scheduler assigns cloud jobs. No session launch tokens or Codex CLI are needed. While the owner's machine is away, jobs run on this machine.") ;;
  *,codex,*) messages+=("Codex capacity requires an authenticated CLI here. A mailbox heartbeat confirms the machine.") ;;
esac
case ",$providers," in
  *,shared,*|*,claude,*)
    printf -v handoff 'FUSHI_DIST_CONFIG=%q %q' "$config" "$FUSHI_CLOUD_BASE/bin/fushi-handoff"
    messages+=("For the gate, merged claude/ branches and feedback, use $handoff.")
    ;;
esac
status "${messages[@]}"
