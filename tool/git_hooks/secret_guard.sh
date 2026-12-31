#!/usr/bin/env bash
# Keeps baked-in secrets out of git: the rules and modes are in
# tool/git_hooks/secret_guard.py (Dart-aware lexing needs more than grep).
# This wrapper is the one entry point the git hooks (tool/git_hooks/install.sh:
# pre-commit / pre-merge-commit run `staged`) and CI (history-guard.yml runs
# `ci <base>`) call.
#
#   bash tool/git_hooks/secret_guard.sh staged | tree | range BASE HEAD | ci BASE
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The installed hooks call this script by name and are rewritten only when
# someone runs install.sh again, so what else a commit has to pass starts here.
if [ "${1:-}" = staged ]; then
  bash "$here/sched_generation_guard.sh"
  bash "$here/dart_format_staged.sh"
fi
# python3 first; on Windows `python3` may be the Store stub, so probe each.
for py in python3 python; do
  if command -v "$py" >/dev/null 2>&1 && "$py" -c 'import sys; sys.exit(sys.version_info < (3, 8))' >/dev/null 2>&1; then
    exec "$py" "$here/secret_guard.py" "$@"
  fi
done
if command -v py >/dev/null 2>&1 && py -3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' >/dev/null 2>&1; then
  exec py -3 "$here/secret_guard.py" "$@"
fi
echo "secret guard: no Python 3.8+ found (python3 / python / py -3); cannot check for baked-in secrets" >&2
exit 1
