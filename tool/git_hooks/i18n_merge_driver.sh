#!/bin/sh
# Git merge driver entry for fushi/lib/i18n/*.i18n.json (registered by
# tool/setup_worktree.ps1):
#
#   git config merge.fushi-i18n-json.driver \
#     "sh tool/git_hooks/i18n_merge_driver.sh %O %A %B"
#
# Runs fushi/tool/i18n_merge_driver.dart (exit code passed through: 0 merged,
# 1 conflict) with the git repository environment removed.
#
# Why not `dart fushi/tool/i18n_merge_driver.dart` directly: git exports
# GIT_DIR (and GIT_INDEX_FILE ...) to merge drivers in a linked worktree, and
# the Flutter SDK launchers misread it as the SDK's own repository -- the
# shared SDK's bin/cache/flutter.version.json ends up claiming this repo's
# version (BUG-5537; mechanism in git_env.sh). The driver itself needs no
# repository: its only git call is `git merge-file` on the three temp files.
#
# Dart: fushi_sdk_dart (git_env.sh) -- the SDK pub get used, its bundled
# binary, no launcher.
. "$(dirname "$0")/git_env.sh"
if ! fushi_drop_git_env; then
  echo "i18n merge driver: git rev-parse --local-env-vars failed; leaving the conflict to resolve by hand" >&2
  exit 2
fi

here=$(cd "$(dirname "$0")/../.." && pwd)
if ! dart=$(fushi_sdk_dart "$here"); then
  echo "i18n merge driver: no Dart SDK found (package_config flutterRoot, FLUTTER_ROOT, flutter / dart on PATH)" >&2
  exit 2
fi

exec "$dart" "$here/fushi/tool/i18n_merge_driver.dart" "$@"
