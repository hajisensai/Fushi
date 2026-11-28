#!/usr/bin/env bash
# dist_test worker: who has a checkout, one batch at a time (2026-11-15).
#
# A checkout used to belong to one run from its `lock` to its `finish`: a
# full-suite run kept every slot of the Mac for its whole length, and a
# 7-second run of another session was turned away (59% of 281 asks) and went
# back to the requester's own machine. Now:
#
#   take <checkout> <runId> <waitSeconds>
#       Queues for the checkout and takes its lock when this run is the
#       oldest one waiting and the lock is free. Waits up to <waitSeconds>
#       (0: one look), then exit 75 `busy: ...`; the ticket stays, so asking
#       again keeps the place in the queue. The busy line says which it was:
#       `in use by dist_test run <id> (<who works on it>; N other run(s)
#       waiting)`, or `free, but N run(s) that asked earlier go first`.
#       Before the lock is judged, worker scripts on the checkout that no
#       ssh session is behind any more are ended (sweep_orphans).
#   yield <checkout> <runId>
#       After a batch: gives the lock up when another run waits (prints
#       `yielded`; the run's ref stays, it queues again with `take`), else
#       keeps it (`kept`). `lost` when the lock is no longer this run's.
#   drop <checkout> <runId>
#       The run is over here: ticket, ref and lock (if it is this run's) go.
#
# State, all under <checkout>/.git/fushi-dist/:
#   lock/owner       the run that has the checkout; the directory's mtime is
#                    the heartbeat, given only by the script that works on
#                    the checkout while it lives and makes progress
#                    (worker_proc.sh, worker_watch.sh). Stale, and taken
#                    over, after LOCK_STALE_MIN minutes without one -- or
#                    after HOLDER_GRACE seconds when `holder` names a prepare
#                    that is dead: a coordinator that is alive drops a
#                    checkout whose prepare failed within seconds, so that
#                    lock has nobody behind it.
#   holder           `<pid> <start> <what> [<child pid> <child start>]`: the
#                    script at work, written by the worker scripts of the
#                    checked-out snapshot. <start> is the process's start
#                    time, so a reused pid is never taken for it.
#   queue/<runId>    a waiting run: the content is when it queued (epoch
#                    seconds, kept across asks), the mtime its last sign of
#                    life. Only a ticket touched within the last PRESENT
#                    seconds counts (its run is asking right now); one silent
#                    for TICKET_STALE seconds is removed.
#
# Reached over stdin (`bash -s -- take ...`) on a trusted machine and as
# ~/.fushi-worker/slot.sh behind the shim, so it reads nothing from the
# checkout and its arguments are checked here.
set -uo pipefail

EX_BUSY=75
EX_REFUSED=2
LOCK_STALE_MIN=15
HOLDER_GRACE=${DIST_HOLDER_GRACE:-120}
PRESENT=20
TICKET_STALE=90
MAX_WAIT=120

die() { echo "error: $*" >&2; exit "$EX_REFUSED"; }

verb=${1:-}
dir=${2:-}
run=${3:-}
[ -n "$dir" ] && [ -d "$dir/.git" ] || die "no checkout at '$dir'"
printf '%s\n' "$run" | grep -Eq '^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$' ||
  die "bad run id '$run'"
cd "$dir" || die "cannot enter $dir"
state=.git/fushi-dist
queue=$state/queue
ticket=$queue/$run
mkdir -p "$queue" || die "cannot create $queue"

now() { date +%s; }

# GNU stat (Linux, Git Bash) first: BSD stat's -f means something else there.
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

owner() { cat "$state/lock/owner" 2>/dev/null; }

# When process $1 started (worker_proc.sh wp_start; this script reaches a
# machine alone, on stdin or as ~/.fushi-worker/slot.sh).
started() {
  if [ -r "/proc/$1/stat" ]; then
    sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f20
  else
    ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' '_'
  fi
}

# Reads <state>/holder into h_pid / h_what / h_alive (1 or empty) / h_child
# (the pid of the child that does the work, when the script is alive and
# named one); false when nobody says it works on the checkout.
holder() {
  local start child
  h_pid= h_what= h_alive= h_child=
  [ -f "$state/holder" ] || return 1
  read -r h_pid start h_what child _ 2>/dev/null < "$state/holder" || return 1
  case "$h_pid" in ''|*[!0-9]*) return 1 ;; esac
  if kill -0 "$h_pid" 2>/dev/null && [ "$(started "$h_pid")" = "$start" ]; then
    h_alive=1
    case "$child" in ''|*[!0-9]*) ;; *) h_child=$child ;; esac
  fi
  return 0
}

# Git Bash (a Windows worker): no `ps -o`, no pgrep; msys processes have
# /proc/<pid>/{ppid,pgid,exename,cmdline,cwd,winpid}.
os=$(uname -s)
windows() {
  case "$os" in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac
  return 1
}

# Parent, process group, program and command line of process $1; empty when
# it is gone or cannot be read.
ppid_of() {
  if [ -r "/proc/$1/ppid" ]; then
    cat "/proc/$1/ppid" 2>/dev/null
  else
    ps -o ppid= -p "$1" 2>/dev/null | tr -d ' '
  fi
}

pgid_of() {
  if [ -r "/proc/$1/pgid" ]; then
    cat "/proc/$1/pgid" 2>/dev/null
  else
    ps -o pgid= -p "$1" 2>/dev/null | tr -d ' '
  fi
}

comm_of() {
  if [ -r "/proc/$1/exename" ]; then
    cat "/proc/$1/exename" 2>/dev/null
  else
    ps -o comm= -p "$1" 2>/dev/null
  fi
}

cmdline_of() {
  if [ -r "/proc/$1/cmdline" ]; then
    tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null
  else
    ps -o args= -p "$1" 2>/dev/null
  fi
}

# Windows processes, one `<pid> <parent pid> <created, ticks> <name>` a line;
# read once per sweep, and only when a candidate has to be judged.
win_procs=
win_table() {
  [ -z "$win_procs" ] || return 0
  win_procs=$(powershell.exe -NoProfile -NonInteractive -Command \
    "Get-CimInstance Win32_Process | ForEach-Object { '{0} {1} {2} {3}' -f \$_.ProcessId, \$_.ParentProcessId, [int64](\$_.CreationDate.Ticks), \$_.Name }" \
    2>/dev/null < /dev/null | tr -d '\r')
  [ -n "$win_procs" ]
}

# The same question as in_session for the Windows process $1 (a winpid),
# asked of the Windows parent chain: sshd is no msys process, so the msys
# chain ends below it. A parent that is gone, or was created after its child
# (its pid was reused), ends the chain: orphaned.
win_in_session() {
  win_table || return 0
  case "$(printf '%s\n' "$win_procs" | awk -v start="$1" \
      -v session="${DIST_SESSION_COMM:-sshd}" '
    { ppid[$1] = $2; born[$1] = $3; name[$1] = tolower($4) }
    END {
      p = start
      if (!(p in ppid)) { print "unknown"; exit }
      for (n = 0; n < 64; n++) {
        if (index(name[p], tolower(session))) { print "session"; exit }
        q = ppid[p]
        if (q == 0 || !(q in ppid) || born[q] > born[p]) { print "orphan"; exit }
        p = q
      }
      print "unknown"
    }')" in
    orphan) return 1 ;;
  esac
  return 0
}

# Process $1 still hangs off an ssh session (an sshd among its ancestors).
# True as well when that cannot be told (the process went away, no way to
# read its ancestors): what cannot be shown to be orphaned is left alone.
in_session() {
  local p=$1 pp comm n=0 winpid
  while [ "$n" -lt 32 ]; do
    comm=$(comm_of "$p")
    [ -n "$comm" ] || return 0
    case "$comm" in *"${DIST_SESSION_COMM:-sshd}"*) return 0 ;; esac
    pp=$(ppid_of "$p")
    case "$pp" in
      ''|*[!0-9]*) return 0 ;;
      0|1)
        windows || return 1
        # The top of the msys chain: started by a Windows process (sshd's
        # shell) or left behind by an msys parent that is gone.
        winpid=$(cat "/proc/$p/winpid" 2>/dev/null)
        case "$winpid" in ''|*[!0-9]*) return 0 ;; esac
        win_in_session "$winpid"
        return ;;
    esac
    p=$pp
    n=$((n + 1))
  done
  return 0
}

# Process $1 belongs to the script that works on the checkout right now
# (<state>/holder, alive as itself): the script, its descendants, its process
# group, or the group of the child it runs (worker_watch.sh gives a prepare
# its own). Call holder first.
of_holder() {
  local p=$1 n=0 g
  [ -n "$h_alive" ] || return 1
  g=$(pgid_of "$p")
  if [ -n "$g" ]; then
    [ "$g" != "$(pgid_of "$h_pid")" ] || return 0
    [ -z "$h_child" ] || [ "$g" != "$(pgid_of "$h_child")" ] || return 0
  fi
  while [ "$n" -lt 32 ]; do
    [ "$p" != "$h_pid" ] || return 0
    p=$(ppid_of "$p")
    case "$p" in ''|*[!0-9]*|0|1) return 1 ;; esac
    n=$((n + 1))
  done
  return 1
}

# The worker scripts that do work on a checkout (a batch, an analyze, a
# build, a prepare and its watch); a subshell of one has its command line.
WORKER_SCRIPT='worker_(prepare|run|analyze|build|watch)\.sh'

# The pids of worker scripts whose working directory is inside this checkout
# -- found by what the processes themselves say, so one whose pid file is
# long gone is found too. Linux and Git Bash read /proc/<pid>/cwd; macOS has
# no /proc and asks lsof for the cwd of the processes pgrep found.
checkout_scripts() {
  local root p cwd pids
  root=$(pwd -P)
  if [ -e /proc/self/cwd ]; then
    # One `ls` for every process: a process started per pid costs seconds
    # under Git Bash.
    # shellcheck disable=SC2012 # the link targets are what is read
    ls -l /proc/[0-9]*/cwd 2>/dev/null |
      sed -n 's|^.* /proc/\([0-9]*\)/cwd -> \(.*\)$|\1 \2|p' |
      while read -r p cwd; do
        case "$cwd/" in "$root"/*) ;; *) continue ;; esac
        cmdline_of "$p" | grep -Eq "$WORKER_SCRIPT" && echo "$p"
      done
  else
    pids=$(pgrep -f "$WORKER_SCRIPT" 2>/dev/null | paste -sd, -)
    [ -n "$pids" ] || return 0
    lsof -a -d cwd -p "$pids" -Fpn 2>/dev/null | awk -v root="$root" '
      /^p/ { p = substr($0, 2) }
      /^n/ { if (index(substr($0, 2) "/", root "/") == 1) print p }'
  fi
}

children() {
  local f pp
  if command -v pgrep > /dev/null 2>&1; then
    pgrep -P "$1" 2>/dev/null
    return 0
  fi
  for f in /proc/[0-9]*/ppid; do
    pp=
    read -r pp 2>/dev/null < "$f" || true
    [ "$pp" = "$1" ] || continue
    f=${f%/ppid}
    echo "${f#/proc/}"
  done
}

descendants() {
  local child
  echo "$1"
  for child in $(children "$1"); do
    descendants "$child"
  done
}

# Ends process $1 with its descendants: TERM, up to 2 s to go, then KILL. On
# Windows each msys descendant's Windows tree goes too (worker_proc.sh
# wp_kill has the why: dart / flutter_tester are only in the Windows tree,
# an exec'd msys program only in the msys one; `taskkill.exe` by its full
# name because a stray file called `taskkill` would be run instead).
end_tree() {
  local victims v winpid alive n=0
  victims=$(descendants "$1")
  if windows; then
    for v in $victims; do
      winpid=$(cat "/proc/$v/winpid" 2>/dev/null) &&
        taskkill.exe //F //T //PID "$winpid" > /dev/null 2>&1
    done
  fi
  # shellcheck disable=SC2086 # one pid per word
  kill -TERM $victims 2>/dev/null
  while [ "$n" -lt 2 ]; do
    alive=
    for v in $victims; do
      kill -0 "$v" 2>/dev/null && alive=1
    done
    [ -n "$alive" ] || return 0
    sleep 1
    n=$((n + 1))
  done
  # shellcheck disable=SC2086
  kill -KILL $victims 2>/dev/null
}

# Ends the worker scripts on this checkout that nobody is behind any more,
# before the lock is judged. A worker script is tied to the ssh session that
# asked for it (worker_proc.sh), so one with no sshd among its ancestors has
# nobody to report to. Snapshots from before 2026-11-29 were not tied: a
# prepare or batch whose coordinator was gone ran on as a child of init, and
# its detached heartbeat (`while sleep 60; do touch lock`, a subshell of the
# script) touched whatever lock the checkout had -- also the next run's, and
# a dead run's for ever (seen: a prepare 80 minutes old, and two batch trees
# whose pid files were long deleted, keeping "in use" alive for every later
# run). The lock such a script kept fresh then goes stale like any other.
#
# Found two ways, both judged the same:
#   * by the process: a worker script (or a subshell of one) whose working
#     directory is inside this checkout (checkout_scripts);
#   * by the pid files those snapshots wrote (`prepare.pid`, `runner.pid`),
#     when the pid still is a worker script.
# Never touched: what belongs to the script that works on the checkout right
# now (of_holder), and what still hangs off a session or cannot be judged
# (in_session).
sweep_orphans() {
  local f p cmd seen=' ' found=
  for f in prepare.pid runner.pid; do
    p=$(cat "$state/$f" 2>/dev/null)
    case "$p" in ''|*[!0-9]*) continue ;; esac
    found="$found $p"
  done
  found="$found $(checkout_scripts)"
  holder || true
  for p in $found; do
    case "$seen" in *" $p "*) continue ;; esac
    seen="$seen$p "
    # Gone already, also with the tree of one ended just before.
    kill -0 "$p" 2>/dev/null || continue
    cmd=$(cmdline_of "$p")
    printf '%s\n' "$cmd" | grep -Eq "$WORKER_SCRIPT" || continue
    of_holder "$p" && continue
    in_session "$p" && continue
    end_tree "$p"
    cmd=${cmd##*worker_}
    echo "ended an orphaned ${cmd%% *} (pid $p): its ssh session was gone"
  done
  for f in prepare.pid runner.pid; do
    p=$(cat "$state/$f" 2>/dev/null)
    case "$p" in ''|*[!0-9]*) continue ;; esac
    kill -0 "$p" 2>/dev/null || rm -f "$state/$f"
  done
}

# Who works on the locked checkout, for the run that is turned away.
occupant() {
  local age phase=
  age=$(( $(now) - $(mtime "$state/lock") ))
  if holder; then
    if [ "$h_what" = prepare ]; then
      phase=$(cut -d' ' -f3- "$state/watch.phase" 2>/dev/null)
    fi
    echo "$h_what${phase:+ at '$phase'}, pid $h_pid $([ -n "$h_alive" ] && echo alive || echo dead), last progress ${age}s ago"
  else
    echo "between steps, last heartbeat ${age}s ago"
  fi
}

# Why this run was turned away: a run has the checkout (who, at what, how
# long since it last showed life), or the checkout is free and runs that
# asked earlier go first.
turned_away() {
  local line others=0 ahead=0 mine=
  while read -r _ line; do
    [ -n "$line" ] || continue
    if [ "$line" = "$run" ]; then
      mine=1
    else
      others=$((others + 1))
      [ -n "$mine" ] || ahead=$((ahead + 1))
    fi
  done <<< "$(waiting)"
  if [ -d "$state/lock" ]; then
    echo "in use by dist_test run $(owner) ($(occupant); $others other run(s) waiting)"
  elif [ "$ahead" -gt 0 ]; then
    echo "free, but $ahead run(s) that asked earlier go first ($others other run(s) waiting)"
  else
    # The lock went while this was being written.
    echo "given up just now by the run that had it; ask again"
  fi
}

# The runs asking right now, oldest first, one `<queued-at> <runId>` a line.
waiting() {
  local f t age at
  t=$(now)
  for f in "$queue"/*; do
    [ -f "$f" ] || continue
    age=$(( t - $(mtime "$f") ))
    if [ "$age" -gt "$TICKET_STALE" ]; then
      rm -f "$f"
      continue
    fi
    [ "$age" -le "$PRESENT" ] || continue
    at=$(cat "$f" 2>/dev/null)
    case "$at" in ''|*[!0-9]*) at=0 ;; esac
    echo "$at ${f##*/}"
  done | sort -k1,1n -k2,2
}

# A new ticket: queued now, and always after every ticket already there (the
# clock has whole seconds; a run that gave the checkout up and asks again
# within the same second must not sort ahead of the one it gave it to).
enqueue() {
  local at last=0 f v
  at=$(now)
  for f in "$queue"/*; do
    [ -f "$f" ] || continue
    v=$(cat "$f" 2>/dev/null)
    case "$v" in ''|*[!0-9]*) continue ;; esac
    [ "$v" -lt "$last" ] || last=$v
  done
  [ "$at" -gt "$last" ] || at=$(( last + 1 ))
  echo "$at" > "$ticket"
}

try_lock() {
  mkdir "$state/lock" 2>/dev/null && return 0
  [ "$(owner)" = "$run" ] && return 0
  if [ -n "$(find "$state/lock" -maxdepth 0 -mmin +$LOCK_STALE_MIN 2>/dev/null)" ]; then
    rm -rf "$state/lock" && mkdir "$state/lock" 2>/dev/null && return 0
  fi
  if holder && [ "$h_what" = prepare ] && [ -z "$h_alive" ] &&
     [ $(( $(now) - $(mtime "$state/lock") )) -gt "$HOLDER_GRACE" ]; then
    rm -rf "$state/lock" && mkdir "$state/lock" 2>/dev/null && return 0
  fi
  return 1
}

cmd_take() {
  local wait=${1:-0}
  case "$wait" in ''|*[!0-9]*) die "bad wait '$wait'" ;; esac
  [ "$wait" -le "$MAX_WAIT" ] || wait=$MAX_WAIT
  local deadline=$(( $(now) + wait )) first
  sweep_orphans
  # Queued at the first ask; a later ask finds the ticket and keeps its place.
  [ -f "$ticket" ] || enqueue
  while :; do
    # Dropped meanwhile (the requester gave this worker up): stop asking.
    [ -f "$ticket" ] || { echo "busy: this run gave the checkout up" >&2; exit "$EX_BUSY"; }
    touch "$ticket"
    first=$(waiting | head -1 | cut -d' ' -f2)
    if [ "$first" = "$run" ] && try_lock; then
      echo "$run" > "$state/lock/owner"
      # A drop that came between the look above and the lock: give it back.
      if [ ! -f "$ticket" ]; then
        rm -rf "$state/lock"
        echo "busy: this run gave the checkout up" >&2
        exit "$EX_BUSY"
      fi
      rm -f "$ticket"
      # Leftover batch processes are only killed once the lock is ours:
      # before that they may be another live run's.
      if [ -f fushi/tool/dist_test/worker_kill.sh ]; then
        bash fushi/tool/dist_test/worker_kill.sh
      fi
      echo "locked $dir"
      exit 0
    fi
    [ "$(now)" -lt "$deadline" ] || break
    sleep 1
  done
  echo "busy: $(turned_away)" >&2
  exit "$EX_BUSY"
}

cmd_yield() {
  if [ "$(owner)" != "$run" ]; then
    echo lost
    exit 0
  fi
  if [ -n "$(waiting | grep -v " $run\$" | head -1)" ]; then
    rm -rf "$state/lock"
    echo yielded
  else
    touch -c "$state/lock"
    echo kept
  fi
}

cmd_drop() {
  rm -f "$ticket"
  git update-ref -d "refs/dist/$run" 2>/dev/null
  if [ "$(owner)" = "$run" ]; then
    rm -rf "$state/lock"
  fi
  exit 0
}

case "$verb" in
  take) cmd_take "${4:-0}" ;;
  yield) cmd_yield ;;
  drop) cmd_drop ;;
  *) die "usage: worker_slot.sh take|yield|drop <checkout> <runId> [waitSeconds]" ;;
esac
