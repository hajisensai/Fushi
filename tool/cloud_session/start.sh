#!/usr/bin/env bash
# SessionStart of an explicitly installed cloud writing environment. stdout
# goes to the session. A startup failure must not prevent editing files.
set -uo pipefail
host=${1:-claude}
case "$host" in
  claude) [ "${CLAUDE_CODE_REMOTE:-}" = true ] || exit 0 ;;
  codex) ;;
  *) echo 'usage: start.sh [claude|codex]' >&2; exit 64 ;;
esac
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

# The cached disk may predate the last merge. Never pull in the working repo.
if [ -z "${FUSHI_SESSION_FRESH:-}" ]; then
  if ! env -u FUSHI_CLOUD_TOKEN timeout 90 git -C "$root" pull --quiet --ff-only < /dev/null > "$log" 2>&1; then
    export FUSHI_SESSION_CACHED=1
  fi
  FUSHI_SESSION_FRESH=1 exec bash "$here/start.sh" "$host"
fi

if [ -z "${FUSHI_SESSION_CACHED:-}" ]; then : > "$log"; fi
if ! said=$(node "$here/session.mjs" --configure "$host" --hook 2>> "$log"); then
  status "Fushi scheduler: session configuration failed or overridden, see $log."
  exit 0
fi
checkout=$(sed -n 's/^FUSHI_SESSION_CHECKOUT=//p' <<< "$said")
config=$(sed -n 's/^FUSHI_DIST_CONFIG=//p' <<< "$said")
providers=$(sed -n 's/^FUSHI_SESSION_PROVIDERS=//p' <<< "$said")
if [ -z "$checkout" ] || [ ! -f "$config" ]; then
  status "Fushi scheduler: missing checkout or worker configuration, see $log."
  exit 0
fi
# The token belongs only in the scheduler's file. Never hand it to a
# checkout's dependency preparation or persist it in the shell bootstrap.
unset FUSHI_CLOUD_TOKEN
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
    echo 'unset FUSHI_CLOUD_TOKEN'
  } >> "$CLAUDE_ENV_FILE"; then
    status 'Fushi scheduler: shell bootstrap failed, only the installed heavy command runner has the configuration.'
  fi
fi
messages=("Fushi scheduler: session configured for $host. Cloud pools: ${providers:-none (local only)}. See $log for unavailable pools.")
if [ -n "${FUSHI_SESSION_CACHED:-}" ]; then
  messages+=("Using the cached seed because its update failed.")
fi
if [ "$host" = codex ]; then
  printf -v runner '%q' "$root/tool/claude_hooks/heavy_exec.mjs"
  messages+=("Run a single heavy command as usual. The trusted hook routes matching commands through node $runner. If it rejects a compound command, resubmit the suggested scheduled command under normal permissions."
    "Automatic checks require your trust in the Codex PreToolUse hook.")
fi
case ",$providers," in
  *,codex,*) messages+=("Codex capacity requires an authenticated CLI here. A mailbox heartbeat confirms the machine.") ;;
esac
case ",$providers," in
  *,claude,*)
    printf -v handoff 'FUSHI_DIST_CONFIG=%q %q' "$config" "$FUSHI_CLOUD_BASE/bin/fushi-handoff"
    messages+=("For the gate, merged claude/ branches and feedback, use $handoff.")
    ;;
esac
status "${messages[@]}"
