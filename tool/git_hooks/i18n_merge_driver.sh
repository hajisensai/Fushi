#!/bin/sh
# Git merge driver entry for fushi/lib/i18n/*.i18n.json (registered by
# tool/git_hooks/install.sh):
#
#   git config merge.fushi-i18n-json.driver \
#     "sh tool/git_hooks/i18n_merge_driver.sh %O %A %B"
#
# Runs fushi/tool/i18n_merge_driver.dart (exit code passed through: 0 merged,
# 1 conflict) through run_repo_dart.sh, which removes the git repository
# environment first -- see that script's header for why.
exec sh "$(dirname "$0")/run_repo_dart.sh" fushi/tool/i18n_merge_driver.dart "$@"
