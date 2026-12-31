#!/usr/bin/env bash
# dist_test worker: who has a checkout (the lock, its heartbeat, takeover).
#
# The scheduler daemons (tool/sched/sched_remote_ssh.dart) are the only
# callers. The schedulers of one machine share a checkout's lock under one
# tenure (the machine's record, sched_remote_claims.dart): it is taken once
# and kept across batches, jobs and schedulers until one of them lets it
# go, so there is no queue here (the ticket queue and `yield` of 2026-11-15
# are gone). Another machine's scheduler is another owner: turned away busy
# while the lock's owner works on the checkout, but given the lock once
# nothing has worked on it for HOLDER_GRACE seconds -- when the owner
# consented to that (`handover`, below).
#
#   take <checkout> <runId> [waitSeconds] [reclaim] [handover]
#       Takes the checkout's lock at once, or exit 75 `busy: in use by
#       dist_test run <id> (<who works on it>)`. Asked again by the run that
#       has it: still its lock, and the heartbeat is refreshed -- and with
#       `reclaim` (the scheduler no longer trusts what ran under it: a step
#       stalled and only its local end was killed, a scheduler died using
#       it), what still works on the checkout is ended first, as for a lock
#       newly taken. Leftovers are ended with the installed worker_kill.sh;
#       without one, or when it fails, the take is refused (exit 2) -- a
#       reclaim keeping its lock, a new lock let go again. A stale lock is
#       taken over (below). `handover`: the caller checks it still owns the
#       lock at every step it sends (trusted: the owner check of each
#       command; shim: `as <runId> <verb>`), so the lock may go to another
#       run while nobody works on the checkout (lock/handover). Without it
#       a refresh takes that consent back. [waitSeconds] is accepted and
#       ignored (older coordinators and shims pass it). Before the lock is
#       judged, worker scripts on the checkout that no ssh session is behind
#       any more are ended (sweep_orphans).
#   drop <checkout> <runId>
#       The run is over here: its ref and its lock (if it has it) go.
#   exes <capability>=<program>,... ...
#       Which host executables this machine has (the scheduler's probe;
#       below, before any checkout is looked at). Starts the sweep of what
#       this machine's caches no longer use (worker_cache.sh `sweep`) in the
#       background: the probe is what also reaches a worker that is short of
#       disk and so gets no work.
#
# State, all under <checkout>/.git/fushi-dist/:
#   lock/handover    present: the owner consented to hand the lock over
#                    between steps (take ... handover). An owner that holds
#                    a checkout between batches only to keep it warm holds
#                    up no other machine for longer than HOLDER_GRACE
#                    seconds of nobody working on it (BUG-5831, 2026-12-04:
#                    another machine's scheduler waited out the owner's
#                    10-minute idle release, then 15 minutes for a stale
#                    lock, turned away busy all along).
#   lock/owner       the run that has the checkout; the directory's mtime is
#                    the heartbeat, given only by the script that works on
#                    the checkout while it lives and makes progress
#                    (worker_proc.sh, worker_watch.sh). Stale, and taken
#                    over, after LOCK_STALE_MIN minutes without one -- or
#                    after HOLDER_GRACE seconds when `holder` names a prepare
#                    that is dead: a coordinator that is alive drops a
#                    checkout whose prepare failed within seconds, so that
#                    lock has nobody behind it.
#   lock.aside.<pid> a lock another run moved aside for a moment to judge
#                    whether it may be taken over (try_lock): put back, or
#                    replaced by the taker's; put back by the next taker
#                    when the one that moved it died.
#   take.lock        flock(2)ed by the taker making or judging a lock right
#                    now (mutex_take); another taker is turned away busy
#                    meanwhile.
#   holder           `<pid> <start> <what> [<child pid> <child start>]`: the
#                    script at work, written by the worker scripts of the
#                    checked-out snapshot. <start> is the process's start
#                    time, so a reused pid is never taken for it.
#
# Reached over stdin (`bash -s -- take ...`) on a trusted machine and as
# ~/.fushi-worker/slot.sh behind the shim, so it reads nothing from the
# checkout and its arguments are checked here.

# The installed worker scripts: DIST_SCRIPTS when the caller names them,
# else the directory this file is in (empty on stdin: none).
if [ -n "${DIST_SCRIPTS:-}" ]; then
  SCRIPTS=$DIST_SCRIPTS
elif [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  SCRIPTS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
else
  SCRIPTS=/nonexistent
fi
set -uo pipefail

EX_BUSY=75
EX_REFUSED=2
LOCK_STALE_MIN=15
HOLDER_GRACE=${DIST_HOLDER_GRACE:-120}
# worker_shim.sh `update` holds this directory while it replaces the
# installed scripts (the shim passes its path; unset when slot.sh is reached
# over stdin on a trusted machine, which has no update). An update lock
# older than UPDATE_STALE_MIN is a killed update's (worker_shim.sh
# UPDATE_STALE_MIN, the same).
UPDATE_LOCK=${FUSHI_DIST_UPDATE_LOCK:-}
UPDATE_STALE_MIN=30

die() { echo "error: $*" >&2; exit "$EX_REFUSED"; }

# The Chrome candidates of tool/test_flow/dist_plan.dart kDistChromeCandidates
# (dist_host_exe_guard_test.dart keeps the lists equal).
chrome_candidates=(
  'C:/Program Files/Google/Chrome/Application/chrome.exe'
  'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe'
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  '/usr/bin/google-chrome'
  '/usr/bin/google-chrome-stable'
  '/usr/bin/chromium'
  '/usr/bin/chromium-browser'
)

# A Chrome that really renders headless: installed is not enough (over ssh
# without a graphical session a Mac's Chrome crashes at start). No
# `timeout` on macOS, so the watchdog is a background sleep.
headless_chrome() {
  local c dir pid dog
  for c in ${CHROME_PATH:+"$CHROME_PATH"} "${chrome_candidates[@]}"; do
    [ -x "$c" ] || continue
    dir=$(mktemp -d 2>/dev/null) || return 1
    "$c" --headless=new --disable-gpu --no-sandbox \
      --do-not-de-elevate --disable-features=MacAppCodeSignClone \
      --user-data-dir="$dir" --dump-dom about:blank \
      > "$dir/out" 2>/dev/null &
    pid=$!
    # The watchdog's output is not the probe's (an ssh session would wait
    # for its sleep), and its end is not reported.
    ( sleep 20; kill -9 "$pid" 2>/dev/null ) > /dev/null 2>&1 &
    dog=$!
    local ok=1
    # A Chrome the watchdog killed is reported by bash 3.2 (macOS) from
    # inside `wait`, on stderr; the builtin writes nothing else
    # (worker_proc.sh wp_wait).
    wait "$pid" 2>/dev/null && grep -q '<html' "$dir/out" && ok=0
    { kill "$dog"; wait "$dog"; } > /dev/null 2>&1
    rm -rf "$dir"
    [ "$ok" = 0 ] && return 0
  done
  return 1
}

# What the system lets this very session do, asked of a native program (Git
# Bash follows a junction by itself, whatever the session enforces). Windows
# only: a machine of any other system has them all, and the scheduler knows
# (dist_plan.dart DistHostExecutable.onlyOn).
on_windows() { case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ;; *) return 1 ;; esac; }

# A directory link made here can be read through here: under RedirectionGuard
# it cannot (errno 448, BUG-5805).
dir_link() {
  on_windows || return 1
  local dir ok=1
  dir=$(mktemp -d 2>/dev/null) || return 1
  mkdir "$dir/to" && echo fushi > "$dir/to/f"
  (
    cd "$dir" && cmd.exe //c 'mklink /J via to' &&
      grep -q fushi < <(cmd.exe //c 'type via\f')
  ) > /dev/null 2>&1 && ok=0
  # The link first, so the delete cannot go through it.
  (cd "$dir" && cmd.exe //c 'rmdir via') > /dev/null 2>&1
  rm -rf "$dir"
  return $ok
}

# The same commands as sched_exes.dart kSchedWindowsProbes
# (dist_host_exe_guard_test.dart keeps them equal).
windows_probe() {
  on_windows &&
    timeout 20 powershell.exe -NoProfile -NonInteractive -Command "$1" \
      > /dev/null 2>&1 < /dev/null
}
dpapi_probe='Add-Type -AssemblyName System.Security -ErrorAction Stop; [void][Security.Cryptography.ProtectedData]::Protect([byte[]](1), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)'
wmi_probe='if (-not (Get-CimInstance Win32_Process -ErrorAction Stop)) { exit 1 }'

# Program $1 is a command here that starts. Windows puts stand-ins that only
# open the Store under WindowsApps, beside programs that do come from there;
# every Mac has a /usr/bin/javac that only says there is no Java (BUG-6871).
runnable() {
  local at
  at=$(command -v "$1" 2>/dev/null) || return 1
  if [ "$1" = javac ]; then
    javac -version > /dev/null 2>&1 < /dev/null
    return
  fi
  case "$at" in
    */WindowsApps/*) "$1" --version > /dev/null 2>&1 < /dev/null ;;
  esac
}

# Cloud-only probes for versions of worker_guest.sh that reproduce project
# builds. A regular SSH hello never requests them. Keep the probe names
# distinct from ordinary commands (e.g. the old javac-only JDK check).
guest_parser() (
  [ -r "$SCRIPTS/worker_proc.sh" ] || exit 1
  # shellcheck source=worker_proc.sh
  . "$SCRIPTS/worker_proc.sh"
  wp_python >/dev/null
)

guest_compilers() (
  # The worker configures Unix Makefiles from scratch. Check compilation
  # and linking, including headers, not just the names of the compilers.
  timeout 5 make --version >/dev/null || exit 1
  local dir
  dir=$(mktemp -d) || exit 1
  trap 'rm -f "$dir/c" "$dir/cxx"; rmdir "$dir"' EXIT
  printf '#include <stdio.h>\nint main(void) { return 0; }\n' |
    timeout 10 cc -x c -o "$dir/c" - && [ -s "$dir/c" ] &&
    printf '#include <vector>\nint main() { std::vector<int> v; return v.size(); }\n' |
      timeout 10 c++ -x c++ -o "$dir/cxx" - && [ -s "$dir/cxx" ]
)

guest_tool() {
  local sdks
  case "$1" in
    go)
      GOTOOLCHAIN=local timeout 10 go version &&
        GOTOOLCHAIN=local timeout 10 go tool compile -V ;;
    dotnet-sdk)
      # A runtime-only host can return success with an empty list.
      sdks=$(timeout 10 dotnet --list-sdks) &&
        grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]* +\[[^]]+\][[:space:]]*$' <<< "$sdks" &&
        timeout 10 dotnet --version ;;
    cmake) timeout 5 cmake --version ;;
    ctest) timeout 5 ctest --version ;;
    c-cpp) guest_compilers ;;
    jdk) timeout 10 java -version && timeout 10 javac -version ;;
    gradle) timeout 15 gradle --offline --no-daemon --version ;;
    *) return 1 ;;
  esac
}

# The installed worker_cache.sh: beside this file, or on a trusted machine
# (this file on stdin) the scheduler's newest install there.
start_sweep() {
  local cache="$SCRIPTS/worker_cache.sh"
  [ -f "$cache" ] ||
    cache=$(ls -1t "$HOME"/.fushi-dist/scripts/*/worker_cache.sh 2>/dev/null | sed -n 1p)
  [ -n "$cache" ] || return 0
  # Every shell in between lets go of the probe's output first, or the ssh
  # session waits for the sweep.
  (
    exec < /dev/null > /dev/null 2>&1
    cd "$HOME" || exit 0
    nohup bash "$cache" sweep &
  )
}

#   exes <capability>=<program>[,<program>...] | <capability>=:chrome ...
#       Prints `exes=<capability>,...`: the host executables this machine
#       has (the scheduler daemon's probe, tool/test_flow/dist_plan.dart
#       kDistHostExecutables builds the arguments). A program counts when
#       it is a command on PATH; :chrome when a Chrome renders headless;
#       .dir-link / .dpapi / .wmi when this session may do that (above).
if [ "${1:-}" = exes ]; then
  shift
  found=()
  parser=
  for spec in "$@"; do
    grep -Eq '^[a-z0-9_-]+=(:chrome|[A-Za-z0-9_.,+-]+)$' <<< "$spec" ||
      die "bad exes spec '$spec'"
    cap=${spec%%=*}
    progs=${spec#*=}
    if [ "$progs" = :chrome ]; then
      headless_chrome && found+=("$cap")
      continue
    fi
    case "$progs" in
      .guest-*)
        if [ -z "$parser" ]; then
          parser=no
          guest_parser </dev/null >/dev/null 2>&1 && parser=yes
        fi
        if [ "$parser" = yes ] && [ "$progs" = ".$cap" ] &&
          guest_tool "${cap#guest-}" </dev/null >/dev/null 2>&1; then
          found+=("$cap")
        fi
        continue ;;
      .dir-link) dir_link && found+=("$cap"); continue ;;
      .dpapi) windows_probe "$dpapi_probe" && found+=("$cap"); continue ;;
      .wmi) windows_probe "$wmi_probe" && found+=("$cap"); continue ;;
    esac
    IFS=, read -r -a names <<< "$progs"
    for name in "${names[@]}"; do
      if runnable "$name"; then
        found+=("$cap")
        break
      fi
    done
  done
  (IFS=,; echo "exes=${found[*]+"${found[*]}"}")
  start_sweep
  exit 0
fi

verb=${1:-}
dir=${2:-}
run=${3:-}
[ -n "$dir" ] && [ -d "$dir/.git" ] || die "no checkout at '$dir'"
grep -Eq '^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$' <<< "$run" ||
  die "bad run id '$run'"
cd "$dir" || die "cannot enter $dir"
state=.git/fushi-dist
mkdir -p "$state" || die "cannot create $state"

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
        grep -Eq "$WORKER_SCRIPT" < <(cmdline_of "$p") && echo "$p"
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
  # Looked at every tenth of a second (builtins only), up to 2 s: one that
  # goes on TERM does in milliseconds.
  while [ "$n" -lt 20 ]; do
    alive=
    for v in $victims; do
      kill -0 "$v" 2>/dev/null && alive=1
    done
    [ -n "$alive" ] || return 0
    sleep 0.1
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
    grep -Eq "$WORKER_SCRIPT" <<< "$cmd" || continue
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

# Why the lock in directory $1 (the checkout's, moved aside) may be taken
# over, on stdout; false when it may not.
#   * no heartbeat for LOCK_STALE_MIN minutes;
#   * its prepare died HOLDER_GRACE seconds ago (a coordinator that is alive
#     drops a checkout whose prepare failed within seconds);
#   * consented to (lock/handover) and nobody works on it: no holder alive,
#     no heartbeat for HOLDER_GRACE seconds (each step refreshes it, so a
#     batch between two of its steps is not taken from).
takeable() {
  local idle
  idle=$(( $(now) - $(mtime "$1") ))
  if [ "$idle" -gt $((LOCK_STALE_MIN * 60)) ]; then
    echo "no heartbeat for ${LOCK_STALE_MIN} minutes"
    return 0
  fi
  [ "$idle" -gt "$HOLDER_GRACE" ] || return 1
  if holder && [ "$h_what" = prepare ] && [ -z "$h_alive" ]; then
    echo "its prepare died ${idle}s ago"
    return 0
  fi
  if [ -f "$1/handover" ] && ! { holder && [ -n "$h_alive" ]; }; then
    echo "nobody worked on it for ${idle}s"
    return 0
  fi
  return 1
}

# The takers' lock: flock(2) on <state>/take.lock, held on fd 9 of this
# script. Making a new lock and moving one aside, judging and putting it
# back run under it, one taker at a time (2026-12-04, second review of
# #4872: with the spot empty while a lock was judged, another taker's plain
# mkdir got a lock of its own, the put back merged the moved one into it,
# and that taker's end_leftovers killed the owner's live work). The owner's
# steps never take it: they only read the lock. Held: busy (the critical
# part takes milliseconds). A kernel lock, so whoever holds it holds it
# until this script lets go or ends, however it ends -- nothing to judge
# about a holder that died (third review of #4872: a mutex directory with a
# pid file let two takers in when its holder died or was just letting go).
# Taken through perl's flock: Git for Windows has no flock(1), and perl is
# there as on macOS and Linux -- one way on every worker. Nothing that
# outlives the critical part is started under it (fd 9 would keep it held).
mutex_take() {
  exec 9>> "$state/take.lock" || die "cannot open $state/take.lock"
  perl -e 'use Fcntl qw(:flock); open(my $f, ">>&=", 9) or exit 2;
           exit(flock($f, LOCK_EX | LOCK_NB) ? 0 : 1)'
  case $? in
    0) return 0 ;;
    1) exec 9>&-; return 1 ;;
    *) exec 9>&-; die "cannot lock $state/take.lock (perl flock)" ;;
  esac
}

mutex_drop() { exec 9>&-; }

# Puts the lock moved aside to $1 back: a plain rename onto the empty spot,
# never into a lock that is there (under the mutex nobody makes one; one
# there all the same is left alone, and so is this one -- a lock is never
# merged into another or dropped).
put_back() {
  if [ -e "$state/lock" ]; then
    echo "error: a lock appeared while the one moved to $1 was judged; both left as they are" >&2
    return 1
  fi
  mv "$1" "$state/lock"
}

# A lock a taker moved aside and died with (between the move and the put
# back): put back on the empty spot, its owner's as before. Under the mutex,
# so no live taker has one aside.
clear_asides() {
  local a p
  for a in "$state"/lock.aside.*; do
    [ -d "$a" ] || continue
    p=${a##*.}
    [ "$p" != "$$" ] || continue
    kill -0 "$p" 2>/dev/null && continue
    put_back "$a" && echo "put back the lock a run that died had moved aside to judge it"
  done
}

# 0: a lock made for this run (new, or taken over); 3: the lock is this
# run's own after all (put back by clear_asides); 1: busy; 2: another taker
# is at it right now.
try_lock() {
  local rc=1 why was aside need
  mutex_take || return 2
  clear_asides
  if mkdir "$state/lock" 2>/dev/null; then
    rc=0
  elif [ "$(owner)" = "$run" ]; then
    rc=3
  else
    # Every way to take a lock over wants HOLDER_GRACE seconds without a
    # heartbeat (LOCK_STALE_MIN minutes when that is shorter): a lock in
    # use is never moved, so its owner's steps never find it gone.
    need=$HOLDER_GRACE
    [ "$need" -lt $((LOCK_STALE_MIN * 60)) ] || need=$((LOCK_STALE_MIN * 60))
    if [ $(( $(now) - $(mtime "$state/lock") )) -gt "$need" ]; then
      # Judged on the lock moved aside, not in place (2026-12-04, review
      # of #4872): between a look at the lock and a takeover its owner may
      # start a step, which writes the holder first and checks the lock
      # after (worker_proc.sh wp_claim). Moved, the lock is gone for any
      # step starting now, and a step that started before is seen -- as
      # its holder, or as the heartbeat its owner check gave. The move
      # keeps the directory's mtime (rename(2) changes only its ctime).
      aside="$state/lock.aside.$$"
      if mv "$state/lock" "$aside" 2>/dev/null; then
        if why=$(takeable "$aside"); then
          was=$(cat "$aside/owner" 2>/dev/null)
          rm -rf "$aside"
          if mkdir "$state/lock" 2>/dev/null; then
            echo "took the lock over from dist_test run ${was:-unknown}: $why"
            rc=0
          fi
        else
          put_back "$aside"
        fi
      fi
    fi
  fi
  mutex_drop
  return "$rc"
}

# Ends what still works on the checkout: the installed worker_kill.sh
# (beside this file behind the shim; DIST_SCRIPTS, the scheduler's install,
# on a trusted machine that gets this on stdin), never a snapshot's. Only
# once the lock is the caller's: before that it may be another live run's.
# Fails (status 1, why on stderr) when there is no worker_kill.sh to run
# or it fails: a lock is never handed out over what may still run there.
end_leftovers() {
  if [ ! -f "$SCRIPTS/worker_kill.sh" ]; then
    echo "no worker_kill.sh in $SCRIPTS to end what is left" >&2
    return 1
  fi
  DIST_CHECKOUT="$(pwd)" bash "$SCRIPTS/worker_kill.sh" ||
    { echo "worker_kill.sh failed (exit $?)" >&2; return 1; }
}

# Its own lock asked for again: a refresh (or a lost answer), or a reclaim,
# whose leftovers go before the lock is handed back. Exits.
own_lock() {
  touch -c "$state/lock"
  # Not ended: refused, the lock still its own, so the caller's next take
  # reclaims again (never "locked" over what still runs there).
  if [ -n "$reclaim" ] && ! end_leftovers; then
    die "reclaim of $dir: what is left there was not ended"
  fi
  consent
  echo "locked $dir"
  exit 0
}

# Records whether the owner consents to hand the lock over ($handover).
consent() {
  if [ -n "$handover" ]; then
    : > "$state/lock/handover"
  else
    rm -f "$state/lock/handover"
  fi
}

cmd_take() {
  local wait=${1:-0} mode reclaim= handover=
  case "$wait" in ''|*[!0-9]*) die "bad wait '$wait'" ;; esac
  shift
  for mode in "$@"; do
    case "$mode" in
      reclaim) reclaim=1 ;;
      handover) handover=1 ;;
      *) die "bad take mode '$mode'" ;;
    esac
  done
  sweep_orphans
  if [ "$(owner)" = "$run" ] && [ -d "$state/lock" ]; then
    own_lock
  fi
  local rc=0
  try_lock || rc=$?
  [ "$rc" != 3 ] || own_lock
  if [ "$rc" = 2 ]; then
    echo "busy: another run is taking the checkout over right now; ask again" >&2
    exit "$EX_BUSY"
  fi
  if [ "$rc" = 0 ]; then
    # The shim turned the run down if an update was working, but one may
    # have started since: looked at again now that the lock is held. The
    # update checks the checkout locks right before it replaces anything,
    # so one of the two always sees the other.
    if [ -n "$UPDATE_LOCK" ] && [ -d "$UPDATE_LOCK" ] &&
       [ -n "$(find "$UPDATE_LOCK" -maxdepth 0 -mmin -$UPDATE_STALE_MIN 2>/dev/null)" ]; then
      rm -rf "$state/lock"
      echo "busy: updating its worker scripts" >&2
      exit "$EX_BUSY"
    fi
    echo "$run" > "$state/lock/owner"
    # Leftover batch processes are only killed once the lock is ours. Not
    # ended: the lock goes again (this run has no record of it) and the
    # take is refused.
    if ! end_leftovers; then
      rm -rf "$state/lock"
      die "take of $dir: what is left there was not ended"
    fi
    consent
    echo "locked $dir"
    exit 0
  fi
  if [ -d "$state/lock" ]; then
    echo "busy: in use by dist_test run $(owner) ($(occupant))" >&2
  else
    echo "busy: given up just now by the run that had it; ask again" >&2
  fi
  exit "$EX_BUSY"
}

cmd_drop() {
  git update-ref -d "refs/dist/$run" 2>/dev/null
  if [ "$(owner)" = "$run" ]; then
    rm -rf "$state/lock"
  fi
  exit 0
}

case "$verb" in
  take) cmd_take "${4:-0}" "${@:5}" ;;
  drop) cmd_drop ;;
  *) die "usage: worker_slot.sh take|drop <checkout> <runId> [waitSeconds] [reclaim] [handover]" ;;
esac
