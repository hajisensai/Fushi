#!/bin/sh
# Runs a repository Dart script for a git merge driver:
#
#   sh tool/git_hooks/run_repo_dart.sh <script relative to repo root> [args...]
#
# Shared by every merge driver entry (i18n_merge_driver.sh,
# bugs_index_merge_driver.sh; registered by tool/git_hooks/install.sh). The
# script's exit code is passed through (0 merged, 1 conflict).
#
# Why not `dart <script>` directly: git exports GIT_DIR (and GIT_INDEX_FILE ...)
# to merge drivers in a linked worktree, and the Flutter SDK launchers misread
# it as the SDK's own repository -- the shared SDK's
# bin/cache/flutter.version.json ends up claiming this repo's version
# (BUG-5537; mechanism in git_env.sh). The drivers need no repository: their
# only git call is `git merge-file` on temp files.
#
# Dart: fushi_sdk_dart (git_env.sh) -- the SDK pub get used, its bundled
# binary, no launcher.
. "$(dirname "$0")/git_env.sh"
if ! fushi_drop_git_env; then
  echo "git merge driver: git rev-parse --local-env-vars failed; leaving the conflict to resolve by hand" >&2
  exit 2
fi

here=$(cd "$(dirname "$0")/../.." && pwd)
if ! dart=$(fushi_sdk_dart "$here"); then
  echo "git merge driver: no Dart SDK found (package_config flutterRoot, FLUTTER_ROOT, flutter / dart on PATH)" >&2
  exit 2
fi

script=$1
shift
exec "$dart" "$here/$script" "$@"
