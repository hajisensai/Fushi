#!/usr/bin/env bash
# SessionStart hook of a cloud machine that code is written on (installed by
# setup.sh): the scheduler's config from the environment's variables, the
# checkout's dependencies, and both for every later command of the session.
# What it prints on stdout the session reads. A failure here costs the
# scheduler, never the session.
set -uo pipefail
[ "${CLAUDE_CODE_REMOTE:-}" = true ] || exit 0
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../cloud_units/env.sh
. "$here/../cloud_units/env.sh"
log=/tmp/fushi-cloud-session.log

# The environment's disk is kept for days, and this checkout with it: what was
# merged since is had here, then this file is run again as it is now.
if [ -z "${FUSHI_SESSION_FRESH:-}" ]; then
  root=$(cd "$here/../.." && pwd)
  if ! timeout 90 git -C "$root" pull --quiet --ff-only 2> "$log"; then
    echo "Fushi scheduler: its own checkout $root could not be updated ($(tail -n 1 "$log")), it is $(git -C "$root" log -1 --format=%cs)'s."
  elif [ "$root/pubspec.lock" -nt "$root/.dart_tool/package_config.json" ]; then
    bash "$here/../cloud_units/prepare.sh" deps "$root" > "$log" 2>&1 ||
      echo "Fushi scheduler: preparing $root failed, see $log."
  fi
  FUSHI_SESSION_FRESH=1 exec bash "$here/start.sh"
fi

said=$(node "$here/session.mjs" --configure 2> "$log")
checkout=$(sed -n 's/^FUSHI_SESSION_CHECKOUT=//p' <<< "$said")
config=$(sed -n 's/^FUSHI_DIST_CONFIG=//p' <<< "$said")
if [ -z "$checkout" ] || [ -z "$config" ]; then
  echo "Fushi scheduler: off in this session ($(tail -n 1 "$log"))."
  exit 0
fi

if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  {
    printf '. %q\n' "$here/../cloud_units/env.sh"
    printf 'export FUSHI_DIST_CONFIG=%q\n' "$config"
    # One checkout, its own scheduler: nothing here to share it with. And the
    # machine's 16 GB less what the session itself takes, where /proc/meminfo
    # may show the host's.
    echo 'export FUSHI_SCHED_SCOPE=shared'
    echo 'export FUSHI_HEAVY_BUDGET_MB=12288'
  } >> "$CLAUDE_ENV_FILE"
fi

why=$(tail -n 1 "$log")
# heavy_exec.mjs needs a resolved checkout.
if [ ! -f "$checkout/.dart_tool/package_config.json" ] ||
  [ "$checkout/pubspec.lock" -nt "$checkout/.dart_tool/package_config.json" ]; then
  if ! bash "$here/../cloud_units/prepare.sh" deps "$checkout" >> "$log" 2>&1; then
    echo "Fushi scheduler: preparing $checkout failed, see $log; heavy commands run without it."
    exit 0
  fi
fi
echo "Fushi scheduler: on. Heavy commands typed as they are go through it, and it asks for more cloud machines when that is worth it.${why:+ But: $why.}"
echo "What this session may not do itself (the merge gate's commit status, deleting a merged claude/ branch, everything of services/leaderboard/scripts/feedback.mjs and decisions.mjs): fushi-handoff hands it to the owner's machine; run it without arguments for its usage."
