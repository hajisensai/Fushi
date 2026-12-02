#!/usr/bin/env bash
# Keeps baked-in secrets out of git.
#
# Baked-in secrets (keys the app ships inside its binary) live in untracked,
# gitignored `*_secret.dart` files; only the `*_secret.example.dart` templates
# next to them are tracked, with empty values (fushi/tool/baked_secrets.dart
# materializes the targets; CI's provide-baked-secrets writes the real values).
# The old scheme -- a tracked placeholder hidden with `git update-index
# --skip-worktree` -- leaked twice: the bit lives in one worktree's index, a
# concurrent index write drops it, and `git add -u` then commits the real value
# (merge commits 5fd180a60b and 28ddd5347e;
# docs/bugs/BUG-5786-secret-files-tracked.md).
#
# Rules (any path in the repository, not just fushi/lib):
#   1. no tracked / staged file is named `*_secret.dart`;
#   2. a `*_secret.example.dart` template holds no non-empty string literal
#      (comment lines aside);
#   3. every template's target path is gitignored;
#   4. no tracked / staged text contains a Google OAuth client secret
#      (GOCSPX-...).
#
#   bash tool/git_hooks/secret_guard.sh staged   what is staged (the pre-commit
#                                                 and pre-merge-commit hooks)
#   bash tool/git_hooks/secret_guard.sh tree     the whole index (CI:
#                                                 .github/workflows/history-guard.yml,
#                                                 where the index is HEAD)
# Exit 0 clean, 1 a rule broken, 64 usage. Guard of this script:
# fushi/test/build/baked_secret_files_untracked_guard_test.dart.
set -euo pipefail

mode=${1:-}
case "$mode" in
  staged | tree) ;;
  *)
    echo "usage: bash tool/git_hooks/secret_guard.sh staged|tree" >&2
    exit 64
    ;;
esac

cd "$(git rev-parse --show-toplevel)"

signature='GOCSPX-[A-Za-z0-9_-]{20,}'
problems=()

# Portable to bash 3.2 (macOS): no mapfile, and empty arrays expanded as
# ${a[@]+"${a[@]}"} so `set -u` does not trip on them.
paths=()
if [ "$mode" = staged ]; then
  # Added, copied, modified, renamed or type-changed entries of the index.
  list() { git diff --cached --name-only --diff-filter=ACMRT -z; }
else
  list() { git ls-files -z; }
fi
while IFS= read -r -d '' path; do
  paths+=("$path")
done < <(list)

for path in ${paths[@]+"${paths[@]}"}; do
  base=${path##*/}
  case "$base" in
    *_secret.dart)
      problems+=("$path: a baked-in secret file is tracked. It must stay untracked: git rm --cached -- '$path' (the file itself stays; .gitignore covers it).")
      ;;
    *_secret.example.dart)
      # Template: string literals outside comment lines must be empty.
      literals=$(git cat-file blob ":$path" | grep -v '^[[:space:]]*//' |
        grep -nE "'[^']+'|\"[^\"]+\"" || true)
      if [ -n "$literals" ]; then
        problems+=("$path: a template must hold empty values only; non-empty string literal on line(s) $(printf '%s' "$literals" | cut -d: -f1 | paste -sd, -). Put real values in the untracked ${base%.example.dart}.dart instead.")
      fi
      target=${path%.example.dart}.dart
      if ! git check-ignore -q --no-index -- "$target"; then
        problems+=("$target: not gitignored, so its real values could be committed. .gitignore must cover it (/fushi/lib/**/*_secret.dart).")
      fi
      ;;
  esac
done

if [ "$mode" = staged ]; then
  if [ "${#paths[@]}" -gt 0 ]; then
    hits=$(git grep --cached -I -l -E "$signature" -- "${paths[@]}" || true)
  else
    hits=
  fi
else
  hits=$(git grep --cached -I -l -E "$signature" || true)
fi
if [ -n "$hits" ]; then
  while IFS= read -r path; do
    problems+=("$path: contains a Google OAuth client secret (GOCSPX-...). Keep it in the untracked google_oauth_secret.dart; redact it here.")
  done <<<"$hits"
fi

if [ "${#problems[@]}" -eq 0 ]; then
  echo "secret guard ($mode): no baked-in secret in git"
  exit 0
fi
for p in ${problems[@]+"${problems[@]}"}; do
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::error title=Secret guard::$p"
  else
    echo "secret guard ($mode): $p" >&2
  fi
done
exit 1
