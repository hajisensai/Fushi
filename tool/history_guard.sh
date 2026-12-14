#!/usr/bin/env bash
# Rejects a branch that carries pre-2026-11-01 history.
#
# On 2026-11-01 the history was rewritten (git filter-repo): authors unified,
# the generated strings file (37 MB x ~2000 versions) and the vendored
# binaries purged from every commit. A branch cut from an old clone still
# carries that history (new SHAs share nothing with it), and merging or
# pushing it would bring the whole ~3 GB back.
#
# The mark: every old branch's history touches the generated i18n file, under
# the app directory's current name or the one it had before the rename; no
# rewritten commit does (the file is gitignored). So a commit in HEAD's
# history that touches either path is old history.
#
# The one copy of this rule. .github/workflows/history-guard.yml runs it on
# every pull request and push; fushi/tool/pre_push_check.dart runs the same
# command line, read from that workflow step (test_flow/pre_push_ci_gates.dart).
# Needs the full history (the workflow checks out with fetch-depth: 0).
#
#   bash tool/history_guard.sh          exit 0 clean, 1 old history found
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# The second path is the pre-rename one and has to be spelled as it was
# (fushi/test/tools/fushi_rename_guard_test.dart allows it here only).
old="$(git rev-list -n 1 HEAD -- fushi/lib/i18n/strings.g.dart hibiki/lib/i18n/strings.g.dart)"
if [ -n "$old" ]; then
  message="This branch contains pre-rewrite history (commit $old touches the generated strings.g.dart). Rebase your own commits onto the current origin/develop (git rebase --onto origin/develop <old-develop> <branch>) or re-clone; see tool/history_guard.sh."
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::error title=History guard::$message"
  else
    echo "history guard: $message" >&2
  fi
  exit 1
fi
echo "history guard: no pre-rewrite history in HEAD"
