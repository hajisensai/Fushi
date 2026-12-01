#!/usr/bin/env bash
# dist_test worker: who is working on a checkout, and how its work ends.
# Sourced by worker_watch.sh, worker_run.sh, worker_analyze.sh,
# worker_build.sh and worker_kill.sh (always the copies of one snapshot).
#
# One rule for everything that runs on a worker checkout (2026-11-29: stuck
# prepares were found 17-37 minutes old with CPU at 0, a dozen of them as
# children of init, each one's heartbeat keeping the checkout lock fresh so
# the machine answered "in use" to every later run):
#
#   * The work is tied to the ssh session that asked for it. The session is
#     probed by writing to it; once that fails the work is killed.
#   * The checkout lock's heartbeat (its mtime, worker_slot.sh) is only given
#     by the script that does the work, while that script lives. Nothing
#     touches the lock from a detached loop that could outlive it.
#   * Whoever works on the checkout says so in <state>/holder:
#         <pid> <start> <what> [<child pid> <child start>]
#     <start> is the process's start time as the kernel has it, so a pid that
#     was reused after a reboot or a wrap is never taken for the holder.
#     worker_kill.sh ends exactly those processes; worker_slot.sh reads the
#     file to tell a run who has the checkout.

WP_ALIVE='::fushi-dist alive::'
# What the work took (sched_worker_config.dart kDistPeakMarker /
# kDistOverCapMarker), written to stderr as the work ends.
WP_PEAK='::fushi-dist peak-mb::'
WP_OVER_CAP='::fushi-dist over-cap::'

wp_now() { date +%s; }

wp_windows() {
  case "$(uname -s)" in MINGW*|MSYS*) return 0 ;; esac
  return 1
}

# When process $1 started: a token that differs for another process that
# later got the same pid. Empty when there is no such process.
wp_start() {
  if [ -r "/proc/$1/stat" ]; then
    # starttime is field 22; counted after the last ')' because the command
    # name in field 2 may hold spaces and parentheses.
    sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f20
  else
    ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' '_'
  fi
}

# Process $1 is alive and is the one that started at $2.
wp_alive_as() {
  [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
  kill -0 "$1" 2>/dev/null || return 1
  [ "$(wp_start "$1")" = "$2" ]
}

# The command line of process $1 (for pid files written before <state>/holder
# existed, which carry no start time).
wp_cmdline() {
  if [ -r "/proc/$1/cmdline" ]; then
    tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null
  else
    ps -o args= -p "$1" 2>/dev/null
  fi
}

# The children of process $1. Git Bash has no pgrep; its msys processes say
# their parent in /proc/<pid>/ppid.
wp_children() {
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

# $1 and every descendant of it, one pid per line.
wp_tree() {
  local child
  echo "$1"
  for child in $(wp_children "$1"); do
    wp_tree "$child"
  done
}

# CPU time the process group $1 has used so far, in 1/100 s, summed over its
# live members; empty where it cannot be read (Git Bash sees only msys
# processes: the dart / flutter_tester under them are invisible there).
wp_group_cpu() {
  case "$(uname -s)" in
    Linux)
      local hz
      hz=$(getconf CLK_TCK 2>/dev/null || echo 100)
      cat /proc/[0-9]*/stat 2>/dev/null |
        awk -v g="$1" -v hz="$hz" '
          { sub(/^.*\) /, ""); if ($3 == g) t += $12 + $13 }
          END { printf "%d\n", t * 100 / hz }' ;;
    Darwin)
      ps -A -o pgid=,time= 2>/dev/null |
        awk -v g="$1" '
          $1 == g {
            n = split($2, p, ":"); s = 0
            for (i = 1; i <= n; i++) s = s * 60 + p[i]
            t += s
          }
          END { printf "%d\n", t * 100 }' ;;
  esac
}

# Resident memory of the process group $1 now, in MB: every member's
# resident set, summed. Empty where it cannot be read (Git Bash sees only
# msys processes, not the dart / flutter_tester under them).
wp_group_rss_mb() {
  case "$(uname -s)" in
    Linux)
      local page
      page=$(getconf PAGESIZE 2>/dev/null || echo 4096)
      cat /proc/[0-9]*/stat 2>/dev/null |
        awk -v g="$1" -v page="$page" '
          { sub(/^.*\) /, ""); if ($3 == g) t += $22 }
          END { printf "%d\n", t * page / 1048576 }' ;;
    Darwin)
      ps -A -o pgid=,rss= 2>/dev/null |
        awk -v g="$1" '$1 == g { t += $2 } END { printf "%d\n", t / 1024 }' ;;
  esac
}

# The work's memory sampler (started by wp_spawn for a script that called
# wp_work_begin): every DIST_MEM_EVERY seconds (2) while the process group $1
# lives, keeps the most it took in $wp_peak_file; past DIST_MEM_CAP_MB (the
# ceiling the scheduler sets, sched_model.dart schedRemoteCapMb) it says so
# in $wp_peak_file.over and ends the group -- the work is reported as over
# its ceiling instead of the kernel's OOM killer taking it, or whatever else
# runs on the machine (2026-12-02: self-linux, 16 GB without swap, killed 36
# of 64 full analyzes that way).
wp_mem_watch() {
  local g=$1 rss peak cap=${DIST_MEM_CAP_MB:-0}
  case "$cap" in ''|*[!0-9]*) cap=0 ;; esac
  while wp_group_alive "$g"; do
    rss=$(wp_group_rss_mb "$g")
    [ -n "$rss" ] || return 0
    peak=$(cat "$wp_peak_file" 2>/dev/null || true)
    [ "$rss" -gt "${peak:-0}" ] && echo "$rss" > "$wp_peak_file"
    if [ "$cap" -gt 0 ] && [ "$rss" -gt "$cap" ]; then
      echo "$cap $rss" > "$wp_peak_file.over"
      wp_kill "$g"
      return 0
    fi
    sleep "${DIST_MEM_EVERY:-2}"
  done
}

# Some member of the process group $1 is alive.
wp_group_alive() { kill -0 -- "-$1" 2>/dev/null; }

# Ends each given process with its descendants and its process group (a
# wp_spawn child's pid is its group's id): TERM,
# up to WP_KILL_GRACE seconds (10) to go, then KILL. A parent that dies hands
# its children to init, so every victim is gathered before the first signal.
wp_kill() {
  local p winpid victims v waited alive
  [ $# -gt 0 ] || return 0
  victims=$(for p in "$@"; do wp_tree "$p"; done | sort -u)
  if wp_windows; then
    # Git Bash: two trees, and neither holds the other. Windows programs
    # (dart, flutter_tester) hang off an msys process's Windows pid, where
    # only taskkill /F /T reaches them; an msys program that was exec'd (a
    # script that ends in `exec`) is a new Windows process whose Windows
    # parent is gone, so only the msys tree still has it (measured: taskkill
    # /T on a subshell left the `sleep` its child had exec'd). So every msys
    # descendant is ended by both.
    # taskkill is named with its extension: bash takes a file called just
    # `taskkill` on the PATH first, and a stray empty one in system32 (seen
    # 2026-11-29, left by a redirect) turns the kill into a silent no-op
    # that exits 0.
    for v in $victims; do
      winpid=$(cat "/proc/$v/winpid" 2>/dev/null) &&
        taskkill.exe //F //T //PID "$winpid" > /dev/null 2>&1
    done
    for p in "$@"; do kill -KILL -- "-$p" 2>/dev/null; done
    # shellcheck disable=SC2086 # one pid per word
    kill -KILL $victims 2>/dev/null
    return 0
  fi
  # shellcheck disable=SC2086 # one pid per word
  kill -TERM $victims 2>/dev/null
  for p in "$@"; do kill -TERM -- "-$p" 2>/dev/null; done
  # TERM is not enough: the flutter tool handles it in Dart, and with
  # --coverage it merges the VM's report in one synchronous loop that runs for
  # minutes at 100% CPU, so the handler only gets its turn after that. Seen
  # 2026-10-30: a timed-out batch's flutter tool outlived the kill by 30 min.
  waited=0
  while [ "$waited" -lt "${WP_KILL_GRACE:-10}" ]; do
    alive=
    for v in $victims; do
      kill -0 "$v" 2>/dev/null && alive=1
    done
    for p in "$@"; do
      wp_group_alive "$p" && alive=1
    done
    [ -n "$alive" ] || return 0
    sleep 1
    waited=$((waited + 1))
  done
  # shellcheck disable=SC2086
  kill -KILL $victims 2>/dev/null
  for p in "$@"; do kill -KILL -- "-$p" 2>/dev/null; done
  return 0
}

# Starts "$@" in the background as the work's child, in a process group of
# its own (job control on for the fork only), and sets wp_child to its pid,
# which is also the group's id. Everything the work starts stays in that
# group unless it leaves on purpose, so wp_kill / wp_reap / worker_kill.sh
# reach the whole tree by the group, even the parts whose parent is gone.
# Redirect the call (`wp_spawn cmd < /dev/null > log`): the child inherits.
# 2026-12-02: the children were started with a plain `&`, which in a script
# leaves them in the script's (or the ssh login shell's) group, so every
# `kill -- -<child>` hit nothing and only the tree gathered at kill time was
# ended; a flutter_tester whose flutter tool was already gone sat on
# self-linux as a child of init for a day and a half (0.9 GB).
wp_spawn() {
  set -m
  "$@" &
  wp_child=$!
  set +m
  wp_mem_pid=
  if [ -n "${wp_peak_file:-}" ]; then
    wp_mem_watch "$wp_child" < /dev/null > /dev/null 2>&1 &
    wp_mem_pid=$!
  fi
}

# After the work's child $1 (from wp_spawn) has exited, whichever way: ends
# what is left of its process group (a tester its tool did not stop, a
# daemon it started) and says so on stderr.
wp_reap() {
  wp_stop "${wp_mem_pid:-}"
  wp_mem_pid=
  [ -n "${1:-}" ] || return 0
  wp_group_alive "$1" || return 0
  echo "dist worker: ending what the work left running (process group $1)" >&2
  wp_kill "$1"
}

# Says in <state>/holder that this script ($$) works on the checkout as $2,
# with the child $3 (if any) doing the work.
wp_holder() {
  local child=${3:-}
  printf '%s %s %s%s\n' "$$" "$(wp_start $$)" "$2" \
    "${child:+ $child $(wp_start "$child")}" > "$1/holder.$$" &&
    mv -f "$1/holder.$$" "$1/holder"
}

# Takes this script's entry out of <state>/holder (another script's stays).
wp_holder_clear() {
  local hp
  [ -f "$1/holder" ] || return 0
  read -r hp _ 2>/dev/null < "$1/holder" || return 0
  [ "$hp" != "$$" ] || rm -f "$1/holder"
}

# For a script whose own stdout is the result stream (a batch, an analyze, a
# build): registers it as the checkout's holder $2 and starts its heartbeat.
# Every DIST_ALIVE_EVERY seconds (30), while this script lives, the heartbeat
# touches the checkout lock and writes one WP_ALIVE line to stderr (the
# coordinator drops those lines); a write that fails means the ssh session is
# gone, and this script gets SIGHUP, whose trap ends the work.
# fd 2 of the loop stays the session on purpose; the loop ends with this
# script, so it cannot keep the channel open on its own. Its `sleep` must
# not have the session at all: wp_work_end ends the loop, not the sleep it is
# in, and sshd keeps a connection open until the last process holding its
# pipes is gone -- every batch would come back up to DIST_ALIVE_EVERY late.
wp_work_begin() {
  local state=$1 main=$$
  wp_peak_file="$state/peak.$$"
  # One work per checkout at a time: any other peak file is a killed one's.
  rm -f "$state"/peak.*
  wp_holder "$state" "$2"
  touch -c "$state/lock" 2>/dev/null
  (
    trap '' PIPE
    while sleep "${DIST_ALIVE_EVERY:-30}" 2> /dev/null; do
      kill -0 "$main" 2>/dev/null || exit 0
      touch -c "$state/lock" 2>/dev/null
      if ! echo "$WP_ALIVE" >&2 2> /dev/null; then
        kill -HUP "$main" 2>/dev/null
        exit 0
      fi
    done
  ) < /dev/null > /dev/null &
  wp_heartbeat=$!
}

# Ends this script's background helper $1 (heartbeat, sampler) and waits
# for it, so bash 3.2 (macOS) prints no "Terminated" line for it.
wp_stop() {
  [ -n "${1:-}" ] || return 0
  kill "$1" 2>/dev/null
  wait "$1" 2>/dev/null
  return 0
}

# The end of wp_work_begin, whichever way the work ended.
wp_work_end() {
  local peak over
  wp_stop "${wp_heartbeat:-}"
  wp_stop "${wp_mem_pid:-}"
  wp_mem_pid=
  if [ -n "${wp_peak_file:-}" ]; then
    over=$(cat "$wp_peak_file.over" 2>/dev/null || true)
    peak=$(cat "$wp_peak_file" 2>/dev/null || true)
    [ -z "$over" ] || echo "$WP_OVER_CAP $over" >&2 2> /dev/null
    [ -z "$peak" ] || echo "$WP_PEAK $peak" >&2 2> /dev/null
    rm -f "$wp_peak_file" "$wp_peak_file.over"
  fi
  wp_holder_clear "$1"
}
