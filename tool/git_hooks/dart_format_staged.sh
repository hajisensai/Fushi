#!/usr/bin/env bash
# The commit hook's format check (started by secret_guard.sh staged): the
# staged Dart files are formatted the way history-guard.yml wants them.
#
# Why here: `dart format FILE` in a worktree without its package_config.json
# succeeds, in the style of another language version, and only CI noticed. This
# refuses such a commit, and says what to run when the packages are not resolved.
#
# Left to CI, with a line that says so: a file staged in part (the file on disk
# is not what is committed), and a machine without a Dart SDK. In a merge, only
# files that differ from both sides are looked at: the rest is not ours.
set -euo pipefail

# Hooks run at the top of the worktree, with git's variables set: everything
# that asks git comes first (git_env.sh).
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
top="$(git rev-parse --show-toplevel)"
cd "$top"
# A repository made of tool/git_hooks only (the tests of the other hooks).
[ -f "$here/../dart_format.sh" ] || exit 0

staged() { git diff --cached --name-only -z --diff-filter=ACMR "$@" -- '*.dart'; }
theirs=()
if git rev-parse -q --verify MERGE_HEAD >/dev/null; then
  while IFS= read -r -d '' f; do theirs+=("$f"); done < <(staged MERGE_HEAD)
  [ "${#theirs[@]}" -ne 0 ] || exit 0
fi
files=()
while IFS= read -r -d '' f; do
  if [ "${#theirs[@]}" -ne 0 ]; then
    both=
    for t in "${theirs[@]}"; do [ "$t" != "$f" ] || both=1; done
    [ -n "$both" ] || continue
  fi
  if ! git diff --quiet -- ":(literal)$f"; then
    echo "dart format: $f is staged in part, not checked here"
    continue
  fi
  files+=("$f")
done < <(staged)
[ "${#files[@]}" -ne 0 ] || exit 0

. "$here/git_env.sh"
fushi_drop_git_env
if ! dart="$(fushi_sdk_dart "$top")"; then
  echo "dart format: no Dart SDK here, not checked"
  exit 0
fi
[ "$dart" = dart ] || PATH="$(cd "$(dirname "$dart")" && pwd):$PATH"

if printf '%s\0' "${files[@]}" | xargs -0 -s 7000 bash "$here/../dart_format.sh" check; then
  exit 0
fi
echo "dart format: commit refused. If it is not about unresolved packages (above), run:" >&2
printf '  bash tool/dart_format.sh fix' >&2
# Avoid `printf %q`: macOS /bin/bash 3.2 splits UTF-8 multibyte filenames into
# invalid byte sequences. Single-quote escaping stays valid UTF-8 in every shell.
sq="'"
for f in "${files[@]:0:20}"; do
  case "$f" in
    *[!A-Za-z0-9._/@:+-]*) printf " '%s'" "${f//$sq/$sq\\$sq$sq}" >&2 ;;
    *) printf ' %s' "$f" >&2 ;;
  esac
done
[ "${#files[@]}" -le 20 ] || printf ' ... (%s files)' "${#files[@]}" >&2
printf '\nthen git add them again.\n' >&2
exit 1
