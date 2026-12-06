#!/usr/bin/env bash
# dist_test worker: end whatever still works on this checkout -- a batch, an
# analyze, a build (timeout or Ctrl-C on the coordinator) or anything a run
# that is gone left behind (worker_slot.sh calls this once the next run has
# the lock). Only processes this checkout's own state names are touched, and
# only when they are provably the ones it named.
set -uo pipefail
# The worker scripts' directory (installed: ~/.fushi-worker, the official
# develop's copies, worker_files.txt; in a checkout: fushi/tool/dist_test) and
# the checkout to work on: DIST_CHECKOUT (the shim / scheduler sets it), else
# the checkout this copy sits in. Never a snapshot's own scripts: the
# scheduler's protocol (heartbeat, holder, peaks, process groups) must not
# depend on which commit a run pushed.
WD=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "${DIST_CHECKOUT:-$WD/../../..}" || { echo "error: no checkout ${DIST_CHECKOUT:-}" >&2; exit 2; }
DIST_CHECKOUT=$(pwd)
export DIST_CHECKOUT
# shellcheck source=worker_proc.sh
. "$WD/worker_proc.sh"
state=.git/fushi-dist

pids=
# <state>/holder (worker_proc.sh): the script at work and its child, each
# with its start time. The script goes first: its trap takes the work down
# and it starts no further chunk; the child is named too because a script
# that was killed outright leaves it running.
if [ -f "$state/holder" ] && read -r hp hs _ hc hcs 2>/dev/null < "$state/holder"; then
  wp_alive_as "$hp" "$hs" && pids="$pids $hp"
  # The child leads a process group of its own (wp_spawn): when it is gone
  # but its group is not (a tester its tool left), the group is still the
  # work's -- the kernel hands out no pid that is in use as a group's id.
  if [ -n "${hc:-}" ]; then
    if kill -0 "$hc" 2>/dev/null; then
      wp_alive_as "$hc" "${hcs:-}" && pids="$pids $hc"
    elif wp_group_alive "$hc"; then
      pids="$pids $hc"
    fi
  fi
fi
# Pid files of scripts from a snapshot older than <state>/holder (the
# checkout may have run any commit): a bare pid, so the command line has to
# say it still is what the file was written for. A prepare of that age was
# left to run on by its coordinator and kept the lock fresh for as long as
# it hung; it is ended like the rest.
for f in runner.pid run.pid prepare.pid; do
  p=$(cat "$state/$f" 2>/dev/null || true)
  case "$p" in
    ''|*[!0-9]*) continue ;;
  esac
  kill -0 "$p" 2>/dev/null || continue
  if grep -Eq 'worker_(run|analyze|build|prepare)\.sh|flutter|dart' < <(wp_cmdline "$p"); then
    pids="$pids $p"
  fi
done
rm -f "$state/holder" "$state/runner.pid" "$state/run.pid" "$state/prepare.pid"
[ -n "$pids" ] || exit 0
# shellcheck disable=SC2086 # one pid per word
wp_kill $pids
exit 0
