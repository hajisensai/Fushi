#!/usr/bin/env bash
# Refuses a commit that changes the scheduler and leaves the record of it
# (fushi/tool/sched/sched_generation.json) behind: what is asked, and what to do
# about it, is in fushi/tool/sched_generation.dart. Of the index, not of the
# working tree: that is what will be committed. Called by secret_guard.sh
# `staged`, which every installed pre-commit / pre-merge-commit runs.
set -euo pipefail

# The scheduler is made of files under fushi/tool only.
if git diff --cached --quiet -- 'fushi/tool/*.dart' 'fushi/tool/dist_test/*' 'fushi/tool/sched/*'; then
  exit 0
fi
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
top="$(git rev-parse --show-toplevel)"
(cd "$top" && git ls-files -z -- fushi/tool | git checkout-index -z --stdin --prefix="$tmp/")

. "$here/tool/git_hooks/git_env.sh"
fushi_drop_git_env
if ! dart="$(fushi_sdk_dart "$here")"; then
  echo "scheduler generation: no Dart SDK found, cannot check fushi/tool/sched/sched_generation.json (run tool/bootstrap first)" >&2
  exit 1
fi
tool="$tmp/fushi/tool"
if command -v cygpath >/dev/null 2>&1; then tool="$(cygpath -m "$tool")"; fi
"$dart" "$here/fushi/tool/sched_generation.dart" "$tool"
