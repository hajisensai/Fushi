#!/bin/sh
# Git merge driver entry for docs/BUGS.md (registered by
# tool/git_hooks/install.sh):
#
#   git config merge.fushi-bugs-index.driver \
#     "sh tool/git_hooks/bugs_index_merge_driver.sh %O %A %B"
#
# Runs `tool/bug.dart merge-index` (exit code passed through: 0 merged,
# 1 conflict): a three-way merge keyed by index row, with the row order and the
# count line regenerated. The line-level `merge=union` it replaces kept both
# sides' count lines and duplicated rows that both sides brought in. Goes
# through run_repo_dart.sh, which removes the git repository environment first.
exec sh "$(dirname "$0")/run_repo_dart.sh" tool/bug.dart merge-index "$@"
