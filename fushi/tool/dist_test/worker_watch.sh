#!/usr/bin/env bash
# dist_test worker: runs a command that must keep making progress.
#   bash fushi/tool/dist_test/worker_watch.sh <state dir> <what> <command...>
# worker_prepare.sh runs itself under this script, so no line of a prepare is
# outside it.
#
# The command runs as its own process group with its output in
# <state>/watch.log; this script stays in front of it and
#
#   * passes the output on to its own stdout as it comes, and says where the
#     command is every DIST_WATCH_REPORT seconds (30) it printed nothing. Those
#     writes are the probe of the ssh session: one that fails means the
#     coordinator is gone, and the command is killed (exit 77);
#   * counts progress: new output, a new phase, or CPU time used by the
#     process group (DIST_WATCH_CPU, 1 s). A first native build prints and
#     computes for an hour and is fine; a `pub get` on a connection that went
#     dead does neither;
#   * kills the whole group once a phase made no progress for its stall limit
#     or ran past its ceiling, and exits 76 with one `stalled: ...` line on
#     stderr that names the phase;
#   * once the command ended (whichever way, its trap included), says its
#     exit code as the last stdout line, `::fushi-dist exit:: <code>`;
#   * gives the checkout lock its heartbeat only when there was progress, and
#     gives the lock up when it ends the command itself (stall, ceiling, lost
#     session) -- if it is still the run's the step is for.
#
# That run is the caller's (DIST_TENURE; a caller of generation 30 or
# before names none and gets the lock's owner, worker_proc.sh wp_claim),
# never whoever owns the lock when this script starts: the holder entry is written first and the lock is
# checked against it after (worker_proc.sh wp_claim), so a lock taken over
# in between refuses the step (exit 2) instead of it working on as the new
# owner's. (2026-12-04, review of #4872: the checkout ran outside the watch,
# a takeover during it went unseen, and the watch then read the new owner as
# its own.)
#
# The command names its phases through the file in DIST_WATCH_PHASE, one line
# `<stall seconds> <ceiling seconds> <name>` (worker_prepare.sh's `phase`).
# Before the first one the limits are DIST_WATCH_STALL (300) and
# DIST_WATCH_MAX (1800). Where the group's CPU time cannot be read (Git Bash)
# silence alone is weaker evidence, so a stall limit counts four times there.
#
# Nothing but this script holds the ssh channel: a daemon the command leaves
# behind (pub, cargo, gradle) inherits the log file, not the connection.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=worker_proc.sh
. "$here/worker_proc.sh"

EX_STALLED=76
EX_SESSION=77

[ $# -ge 3 ] || { echo "error: usage: worker_watch.sh <state> <what> <command...>" >&2; exit 2; }
state=$1
what=$2
shift 2
[ -d "$state" ] || { echo "error: no state directory '$state'" >&2; exit 2; }
state=$(cd "$state" && pwd)

tick=${DIST_WATCH_TICK:-2}
report=${DIST_WATCH_REPORT:-30}
cpu_min=$(( ${DIST_WATCH_CPU:-1} * 100 ))
stall=${DIST_WATCH_STALL:-300}
max=${DIST_WATCH_MAX:-1800}
log=$state/watch.log
phase_file=$state/watch.phase
# Exits 2 unless the lock is the caller's run's; from here on this script is
# the checkout's holder.
wp_claim "$state" "$what"
owner=$DIST_TENURE

: > "$log"
rm -f "$phase_file"
export DIST_WATCH_PHASE=$phase_file

wp_spawn "$@" > "$log" 2>&1 < /dev/null
child=$wp_child
wp_holder "$state" "$what" "$child"
# A write to a closed session must fail, not end this script before it
# cleaned up. Only from here on: an ignored SIGPIPE is inherited, and the
# command's own pipelines (`... | head -1` under `set -o pipefail`) rely on
# the signal.
trap '' PIPE

phase=
off=0

# The checkout lock is still the run's the step is for (none: nothing to
# give up, as for an old caller's step on an unlocked checkout).
ours() { [ -n "$owner" ] && [ "$(cat "$state/lock/owner" 2>/dev/null)" = "$owner" ]; }

# The step's end, with its exit code as the last stdout line (worker_proc.sh
# wp_exit): the scheduler judges the prepare by it, so a command of its own
# that exits 255 (git, pub, a crashed Dart tool) is a failed prepare and not
# a dropped ssh link (BUG-5974), and ssh's 255 with no such line is the link.
finish() { # <exit code>
  wp_holder_clear "$state"
  rm -f "$phase_file"
  wp_exit "$1"
}

# This script ended the command: the checkout is free for the next run.
# Prints the optional reason ($2) last on stderr, after the child and its
# Windows job have ended, so `stalled: ...` stays the final stderr line.
give_up() { # <exit code> [stderr line]
  wp_kill "$child"
  wp_job_end
  ours && rm -rf "$state/lock"
  [ -z "${2:-}" ] || echo "$2" >&2
  finish "$1"
}

lost_session() { give_up "$EX_SESSION"; }

say() { echo "$*" 2> /dev/null || lost_session; }

# Passes on what the log gained; true when it gained anything.
flush() {
  local size
  size=$(wc -c < "$log" 2>/dev/null | tr -d ' ')
  case "$size" in ''|*[!0-9]*) return 1 ;; esac
  [ "$size" -gt "$off" ] || return 1
  # Not `tail … | head -c`: the log keeps growing, so tail has more to write
  # than head takes, and under pipefail (plus the ignored SIGPIPE above) its
  # EPIPE would read as a lost session. Only head's own write failure counts.
  head -c "$((size - off))" < <(tail -c "+$((off + 1))" "$log" 2> /dev/null) 2> /dev/null ||
    lost_session
  off=$size
  return 0
}

where() { echo "$what${phase:+ ($phase)}"; }

trap 'wp_kill "$child"; wp_job_end; finish 143' TERM INT HUP

say "==> $what under watch: every phase must keep making progress"
started=$(wp_now)
last=$started
said=$started
phase_at=$started
cpu_mark=$(wp_group_cpu "$child")
[ -n "$cpu_mark" ] || stall=$((stall * 4))
phase_seen=

while :; do
  sleep "$tick"
  now=$(wp_now)
  progress=
  if flush; then
    progress=1
    said=$now
  fi
  line=$(cat "$phase_file" 2>/dev/null || true)
  if [ -n "$line" ] && [ "$line" != "$phase_seen" ]; then
    phase_seen=$line
    read -r p_stall p_max p_name <<< "$line"
    case "$p_stall$p_max" in
      ''|*[!0-9]*) ;;
      *)
        stall=$p_stall
        max=$p_max
        phase=$p_name
        [ -n "$cpu_mark" ] || stall=$((stall * 4))
        phase_at=$now
        progress=1 ;;
    esac
  fi
  if [ -n "$cpu_mark" ]; then
    cpu=$(wp_group_cpu "$child")
    case "$cpu" in
      ''|*[!0-9]*) ;;
      *)
        if [ "$cpu" -lt "$cpu_mark" ]; then
          # A member left the group and took its share along.
          cpu_mark=$cpu
        elif [ $((cpu - cpu_mark)) -ge "$cpu_min" ]; then
          cpu_mark=$cpu
          progress=1
        fi ;;
    esac
  fi
  if ! kill -0 "$child" 2>/dev/null; then
    wp_wait "$child"
    rc=$?
    wp_reap "$child"
    flush
    if [ "$rc" -ne 0 ]; then
      reason=$(grep -v '^[[:space:]]*$' "$log" 2>/dev/null | tail -n 1)
      echo "error: $(where) failed (exit $rc): $reason" >&2
    fi
    finish "$rc"
  fi
  if [ -n "$progress" ]; then
    last=$now
    ours && touch -c "$state/lock" 2>/dev/null
  elif [ $((now - last)) -ge "$stall" ]; then
    say "==> $(where): no progress for $((now - last))s, killing it"
    give_up "$EX_STALLED" \
      "stalled: $(where) made no progress for $((now - last))s (no output${cpu_mark:+, no CPU time}) and was killed"
  fi
  if [ "$max" -gt 0 ] && [ $((now - phase_at)) -ge "$max" ]; then
    say "==> $(where): still running after $((now - phase_at))s, killing it"
    give_up "$EX_STALLED" \
      "stalled: $(where) ran past its ${max}s ceiling and was killed"
  fi
  if [ $((now - said)) -ge "$report" ]; then
    said=$now
    say "    .. $(where): $((now - started))s in, $((now - last))s since it last made progress"
  fi
done
