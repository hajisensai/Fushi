#!/usr/bin/env bash
# dist_test worker: who is working on a checkout, and how its work ends.
# Sourced by worker_watch.sh, worker_run.sh, worker_analyze.sh, worker_prepare.sh,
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

# What the work writes has the modes it would have on any other machine:
# Codex's cloud machines start with umask 077, and a hook that `chmod +x` made
# executable was so for its owner only (BUG-6870).
umask 022

WP_ALIVE='::fushi-dist alive::'

# wp_python: the Python 3 this machine has, as a command line on stdout --
# `python3`, `python` (when that is a Python 3), or Windows' launcher
# `py -3` (BUG-5856: wight-win's Git Bash has only `py`, and every prepare
# died at "vendored binaries" with `python: command not found`). Each is
# run, not just looked up: Windows' `python3` / `python` may be the Store
# alias that exits non-zero. Returns 1 with nothing printed when there is
# none. Callers split the line into an array (`read -r -a`), one place for
# worker_prepare.sh (its --missing probe and its phases) and worker_build.sh.
wp_python() {
  local c
  for c in python3 python 'py -3'; do
    # shellcheck disable=SC2086 # `py -3` is split on purpose
    if $c -c 'import sys; sys.exit(sys.version_info[0] != 3)' > /dev/null 2>&1; then
      echo "$c"
      return 0
    fi
  done
  return 1
}
# What the work took (sched_worker_config.dart kDistPeakMarker), written to
# stderr as the work ends: memory accounting only, never a verdict.
WP_PEAK='::fushi-dist peak-mb::'
# No peak was measured (kDistPeakNoneMarker): `<marker> <why>` in its place,
# so "not sampled" never reads as a peak of 0 or as a missing line.
WP_PEAK_NONE='::fushi-dist peak-none::'
# The machine cannot give the work what it needs now (kDistMemShortMarker):
# `<marker> <need> <available> <held> <floor>`, and the script exits
# WP_MEM_SHORT_EXIT before it starts anything (wp_mem_admit).
WP_MEM_SHORT='::fushi-dist mem-short::'
WP_MEM_SHORT_EXIT=77
# The machine admitted the work (kDistMemRoomMarker): `<marker> <MB>`, what
# it could have granted at that moment (available - held - floor), this
# work not counted.
WP_MEM_ROOM='::fushi-dist mem-room::'
# Another work is still at work on the checkout (wp_claim): turned away
# before anything started, `busy: ` on stderr -- the scheduler's
# kDistShimBusy, a "for now", never a verdict on the work.
WP_BUSY_EXIT=75
# How the work ended, the last line on stdout of a script that started work
# (sched_worker_config.dart kDistExitMarker, DistExitLine):
# `<marker> <nonce> <exit code>[ over-cap=<cap>/<seen>][ oom-kill=<n>]`.
# The scheduler judges the work by it and by nothing else, so a 255 of the
# work's own is red and not a dropped link, and a missing line with ssh's
# 255 / -1 is the link or a signal (BUG-5974). Its fields are what makes
# the code no verdict, said in the same line as the code (BUG-5993: the
# sampler's TERM ends `flutter test` with 0, and the stderr line that said
# "over its ceiling" was lost on self-mac's long batches, so 100+ suites
# went down as red): over-cap -- this work's sampler ended it past its
# ceiling (wp_mem_watch: <cap> is the ceiling or the estimate it outgrew
# while the machine ran short, <seen> what it had then); oom-kill -- the
# kernel's OOM killer ended processes on the machine while it ran (Linux
# /proc/vmstat oom_kill before and after). An end by SIGKILL from outside
# (137, or 247: flutter analyze when its analysis server got -9) is in the
# code itself. Written by wp_exit only, the fields from wp_work_end; never
# on a turn-down before the work starts (busy, refused, short of memory),
# whose tags stand. <nonce> is the one the scheduler sent for this
# step (DIST_EXIT_NONCE): taken out of the environment here, before any work
# starts, so nothing the work prints can carry it -- a test or a build log
# that prints a marker line cannot pass for the step's end. No nonce sent
# (a shim, which takes no environment; a scheduler before generation 37):
# no line at all.
WP_EXIT='::fushi-dist exit::'
WP_EXIT_NONCE=
if [[ "${DIST_EXIT_NONCE:-}" =~ ^[0-9a-f]{16,64}$ ]]; then
  WP_EXIT_NONCE=$DIST_EXIT_NONCE
fi
unset DIST_EXIT_NONCE
# worker_run.sh: its batch's temp directory, or what it put there, was gone
# when the batch ended (kDistTmpGoneMarker): `<marker> <what>`; and each
# earlier batch's temp directory it removed before it started
# (kDistSweptMarker): `<marker> <path>` (BUG-5973).
WP_TMP_GONE='::fushi-dist tmp-gone::'
WP_SWEPT='::fushi-dist swept::'

# Loopback never goes through a proxy. Dart's HttpClient has no loopback
# exemption of its own: it sends a request to 127.0.0.1 through http_proxy
# unless no_proxy names the host. flutter_tester reaches `flutter test` over
# a WebSocket on 127.0.0.1 (as do tests that talk to a local server), so on
# a worker whose environment (the account's, prepareEnv, a shim's
# prepare.env) has a proxy and no such entry, every test file failed to load
# with errno 1225 (wight-win 2026-12-02, HTTP_PROXY=http://127.0.0.1:7890,
# BUG-5809). Every step on a checkout sources this file (worker_watch.sh for
# the prepare, worker_run / analyze / build.sh), after its environment is
# set, so the loopback names are added here, to whatever list is there.
wp_loopback_no_proxy() { # <list> -> the list with the loopback names added
  local list="$1" h
  for h in localhost 127.0.0.1 ::1 '[::1]'; do
    case ",$list," in *",$h,"*) ;; *) list="${list:+$list,}$h" ;; esac
  done
  echo "$list"
}
no_proxy=$(wp_loopback_no_proxy "${no_proxy:-}${no_proxy:+${NO_PROXY:+,}}${NO_PROXY:-}")

# On Windows a variable's name has no case: one environment holds one of
# http_proxy / HTTP_PROXY. Git Bash's does not care and hands a child both
# when both are set, and .NET then fails to start any process -- its
# ProcessStartInfo.EnvironmentVariables is a case-blind table, and adding
# the second spelling throws ArgumentException. MSBuild starts CL.exe that
# way, so CMake's compiler check failed and every Windows build died at
# configure (wight-win 2026-12-03..08: the two no_proxy spellings this file
# used to export, BUG-5991). Here each proxy variable leaves with one name,
# upper case as Windows writes it; where both were set, the lower-case value
# wins, as it does for curl and in the shim's prepare.env. Elsewhere names
# have case and tools read either, so both spellings go out.
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    for wp_v in http_proxy:HTTP_PROXY https_proxy:HTTPS_PROXY \
                all_proxy:ALL_PROXY no_proxy:NO_PROXY; do
      wp_u=${wp_v#*:}
      wp_v=${wp_v%%:*}
      if [ -n "${!wp_v+x}" ]; then
        export "$wp_u=${!wp_v}"
        unset "$wp_v"
      fi
    done
    unset wp_v wp_u
    ;;
  *)
    NO_PROXY=$no_proxy
    export no_proxy NO_PROXY
    ;;
esac

# How many processes the kernel's OOM killer has ended since boot (Linux
# /proc/vmstat oom_kill); empty where the machine does not say.
wp_oom_kills() {
  awk '$1 == "oom_kill" { print $2; exit }' /proc/vmstat 2>/dev/null
}

wp_now() { date +%s; }

wp_windows() {
  case "$(uname -s)" in MINGW*|MSYS*) return 0 ;; esac
  return 1
}

# Minimal Windows OS environment entries needed under `env -i` so native
# Windows executables (python.exe, node.exe, build tools) can initialize
# Winsock / BCrypt / CRT and keep temp files inside the isolated directory $1
# instead of falling back to C:\Windows. Populates the array wp_win_env
# (empty off Windows).
wp_win_env_args() { # <isolated tmp dir>
  wp_win_env=()
  wp_windows || return 0
  local tmp_win=$1
  if [ -n "${SYSTEMROOT:-}" ]; then wp_win_env+=("SYSTEMROOT=$SYSTEMROOT"); fi
  if [ -n "${WINDIR:-}" ]; then wp_win_env+=("WINDIR=$WINDIR"); fi
  if command -v cygpath > /dev/null 2>&1; then
    tmp_win=$(cygpath -w "$1" 2>/dev/null || printf '%s' "$1")
  fi
  if [ -n "$tmp_win" ]; then
    wp_win_env+=("TEMP=$tmp_win" "TMP=$tmp_win")
  fi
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

# Memory the process group $1 takes now, in MB, summed over its members.
# Linux: the resident set (/proc/<pid>/stat). macOS: the physical footprint
# top reports (MEM: resident + compressed + swapped of the process), not
# ps's rss -- macOS compresses a busy machine's memory, and a compressed page
# leaves rss: 2026-12-02 self-mac held 14.5 GB in its compressor, and ps
# gave 0.6 MB for each of ten flutter_tester processes top put at 590 MB to
# 926 MB. A measurement that low books the next run far too small. Empty
# where it cannot be read (Git Bash sees only msys processes, not the dart /
# flutter_tester under them).
wp_group_mem_mb() {
  case "$(uname -s)" in
    Linux)
      local page
      page=$(getconf PAGESIZE 2>/dev/null || echo 4096)
      cat /proc/[0-9]*/stat 2>/dev/null |
        awk -v g="$1" -v page="$page" '
          { sub(/^.*\) /, ""); if ($3 == g) t += $22 }
          END { printf "%d\n", t * page / 1048576 }' ;;
    Darwin)
      # `top -l 1` takes about 0.3 s.
      top -l 1 -stats pgrp,mem 2>/dev/null | wp_top_group_mb "$1" ;;
  esac
}

# Sums the MEM column of `top -stats pgrp,mem` lines on stdin for process
# group $1, in MB: a number with a unit (B, K, M, G, T; none: bytes) and
# maybe a trailing +/- of change.
wp_top_group_mb() {
  awk -v g="$1" '
    $1 == g {
      v = $2; sub(/[+-]$/, "", v); u = substr(v, length(v)); n = v + 0
      if (u == "K") n /= 1024
      else if (u == "G") n *= 1024
      else if (u == "T") n *= 1048576
      else if (u != "M") n /= 1048576
      t += n
    }
    END { printf "%d\n", t }'
}

# Memory the machine can give now, in MB: Linux MemAvailable; macOS
# wp_vm_stat_avail_mb over vm_stat. Empty where it cannot be read (Git Bash).
wp_mem_avail_mb() {
  case "$(uname -s)" in
    Linux)
      awk '/^MemAvailable:/ { printf "%d\n", $2 / 1024; exit }' \
        /proc/meminfo 2>/dev/null ;;
    Darwin)
      vm_stat 2>/dev/null | wp_vm_stat_avail_mb ;;
  esac
}

# What a macOS machine hands out without swapping, in MB, from `vm_stat` on
# stdin: the larger of two counts that each leave nothing out that the other
# has --
#   * free + inactive + speculative pages (inactive anonymous pages go to the
#     compressor, which is not swapping);
#   * the kernel's own (XNU memorystatus available pages, what
#     `memory_pressure` reports as free): free + speculative + file-backed
#     pages (active ones too: page cache the kernel drops on demand) +
#     purgeable pages.
# Until 2026-12-07 only the first counted: a 16 GB self-mac with its file
# cache warm read 8.5 GB available while `memory_pressure` said 81% free,
# and its file-backed and purgeable pages never counted (BUG-5917). The two
# overlap (an inactive file page is in both), so they are not added up.
wp_vm_stat_avail_mb() {
  awk '
    /page size of/ { for (i = 1; i < NF; i++) if ($i == "of") ps = $(i + 1) }
    { v = $NF; sub(/\.$/, "", v) }
    /^Pages free:/ { free = v }
    /^Pages inactive:/ { inactive = v }
    /^Pages speculative:/ { spec = v }
    /^File-backed pages:/ { file = v }
    /^Pages purgeable:/ { purge = v }
    END {
      if (ps > 0) {
        a = free + inactive + spec
        k = free + spec + file + purge
        printf "%d\n", (a > k ? a : k) * ps / 1048576
      }
    }'
}

# Machine-wide memory admission. Every work that a scheduler gave an estimate
# (DIST_MEM_NEED_MB, sched_model.dart schedRemoteNeedMb) is admitted only
# when what the machine has available now, less what admitted works still
# hold back, keeps DIST_MEM_FLOOR_MB free after it -- the one place that sees
# every session's work on the machine, other schedulers' and other accounts'
# included, which no scheduler's own booking does (2026-12-02: self-mac and
# self-linux took no batch for 40 minutes while another coordinator held a
# slot, since nobody could tell what that slot used).
#
# An admitted work leaves a reservation in the machine's directory
# (DIST_MEM_DIR, /tmp/fushi-dist-mem): `<pid> <start> <need> <taken>
# <until>`. Until its processes have taken the memory, MemAvailable does not
# show it, so a second admission right after would count it twice as free;
# the reservation holds back need - taken, where taken is what its sampler
# last measured (wp_mem_watch), so once the work has grown into its estimate
# the measurement takes over. It lasts while its script lives and keeps
# renewing it (sampler, heartbeat) within DIST_MEM_TTL seconds (120); a dead
# owner's or a stale one is dropped by the next admission. Admissions take
# the directory's lock, so two never count the same memory.
wp_mem_dir() { echo "${DIST_MEM_DIR:-/tmp/fushi-dist-mem}"; }

wp_mem_lock() {
  until mkdir "$1/lock" 2>/dev/null; do
    # An admission takes milliseconds: a lock a minute old is a dead one's.
    # (Another account's cannot be removed here -- the directory is sticky
    # -- and is waited out like a live one.)
    if [ -n "$(find "$1/lock" -maxdepth 0 -mmin +1 2>/dev/null)" ] &&
      rmdir "$1/lock" 2>/dev/null; then
      continue
    fi
    sleep 1
  done
}

# What the live reservations in $1 still hold back, in MB; drops the dead.
wp_mem_held() {
  local f pid start need taken until now held=0
  now=$(wp_now)
  for f in "$1"/res.*; do
    [ -f "$f" ] || continue
    read -r pid start need taken until < "$f" 2>/dev/null || continue
    case "$need$taken$until" in ''|*[!0-9]*) rm -f "$f" 2>/dev/null; continue ;; esac
    if [ "$until" -lt "$now" ] || ! wp_alive_as "$pid" "$start"; then
      rm -f "$f" 2>/dev/null
      continue
    fi
    [ "$need" -gt "$taken" ] && held=$((held + need - taken))
  done
  echo "$held"
}

# What the machine would have available with no admitted work on it, in MB:
# what it has available now (wp_mem_avail_mb) plus what the live
# reservations in the machine's directory have taken (their works' memory,
# which comes back once they end). The same reading wp_mem_admit judges by,
# so this less DIST_MEM_FLOOR_MB is the most an admission could grant on the
# machine idle of fushi work -- what the scheduler holds its estimates and
# its batches to (`mem_idle_mb` of a trusted probe, sched_model.dart
# schedRemoteRoomMb). Its owner's other programs count against it like they
# count against an admission. Read-only (no lock, nothing dropped: the next
# admission drops the dead); empty where the memory cannot be read.
wp_mem_idle_mb() {
  local avail d f pid start need taken until now sum=0
  avail=$(wp_mem_avail_mb)
  [ -n "$avail" ] || return 0
  d=$(wp_mem_dir)
  now=$(wp_now)
  for f in "$d"/res.*; do
    [ -f "$f" ] || continue
    read -r pid start need taken until < "$f" 2>/dev/null || continue
    case "$need$taken$until" in ''|*[!0-9]*) continue ;; esac
    [ "$until" -ge "$now" ] && wp_alive_as "$pid" "$start" || continue
    sum=$((sum + taken))
  done
  echo $((avail + sum))
}

# Writes this work's reservation: it still needs its estimate, has taken $1
# MB (empty: as last written), renewed for DIST_MEM_TTL seconds.
wp_mem_renew() {
  local taken=${1:-} p
  [ -n "${wp_mem_res:-}" ] || return 0
  if [ -z "$taken" ]; then
    read -r _ _ _ taken _ < "$wp_mem_res" 2>/dev/null || taken=0
  fi
  p="$wp_mem_res.$RANDOM"
  printf '%s %s %s %s %s\n' "$$" "$wp_mem_start" "$wp_mem_need" \
    "${taken:-0}" "$(( $(wp_now) + ${DIST_MEM_TTL:-120} ))" > "$p" 2>/dev/null &&
    mv -f "$p" "$wp_mem_res" 2>/dev/null
}

# Admits this work by DIST_MEM_NEED_MB (none given, or the machine's memory
# unreadable: admitted, the scheduler's own booking stands), or says on
# stderr why not and returns 1. An admission says how much it could have
# granted: whoever held the memory at an earlier refusal -- another
# scheduler, another machine's, the owner's programs -- this is how the
# scheduler learns that it came back (BUG-6441).
wp_mem_admit() {
  local need=${DIST_MEM_NEED_MB:-0} floor=${DIST_MEM_FLOOR_MB:-1024} d avail held
  case "$need" in ''|*[!0-9]*) need=0 ;; esac
  case "$floor" in ''|*[!0-9]*) floor=1024 ;; esac
  wp_mem_res=
  wp_mem_need=0
  [ "$need" -gt 0 ] || return 0
  [ -n "$(wp_mem_avail_mb)" ] || return 0
  d=$(wp_mem_dir)
  if [ ! -d "$d" ]; then
    mkdir -p "$d" 2>/dev/null && chmod 1777 "$d" 2>/dev/null
  fi
  wp_mem_lock "$d"
  avail=$(wp_mem_avail_mb)
  held=$(wp_mem_held "$d")
  if [ $((avail - held - floor)) -lt "$need" ]; then
    rmdir "$d/lock" 2>/dev/null
    echo "$WP_MEM_SHORT $need $avail $held $floor" >&2
    return 1
  fi
  wp_mem_res="$d/res.$$"
  wp_mem_start=$(wp_start $$)
  wp_mem_need=$need
  wp_mem_renew 0
  rmdir "$d/lock" 2>/dev/null
  echo "$WP_MEM_ROOM $((avail - held - floor))" >&2
  return 0
}

# The work's memory sampler (started by wp_spawn for a script that called
# wp_work_begin): while the process group $1 lives, every 0.2 s for its first
# two seconds and every DIST_MEM_EVERY seconds (2) after, keeps the most it
# took in $wp_peak_file and in the work's reservation (wp_mem_admit). The
# first sample, taken as the group starts, is no peak (a process just
# forked: a few MB) and is never kept: it once went down as "peak 1 MB" /
# "peak 6 MB" of works that ended before a second look, measurements far
# below what they took (2026-12-02). A group that cannot be read (Git Bash:
# not its Windows programs) says so in $wp_peak_file.none. It ends the
# group, saying so in $wp_peak_file.over, past DIST_MEM_CAP_MB (the ceiling
# the scheduler sets, sched_model.dart schedRemoteCapMb), and past its estimate once the machine
# has less than half of DIST_MEM_FLOOR_MB left: the work that took more than
# it was admitted for goes, not the kernel's OOM killer's pick of whatever
# runs there (2026-12-02: self-linux, 16 GB without swap, killed 36 of 64
# full analyzes that way).
wp_mem_watch() {
  local g=$1 rss peak avail cap=${DIST_MEM_CAP_MB:-0} floor=${DIST_MEM_FLOOR_MB:-1024}
  local need=${wp_mem_need:-0} n=0
  case "$cap" in ''|*[!0-9]*) cap=0 ;; esac
  case "$floor" in ''|*[!0-9]*) floor=1024 ;; esac
  while wp_group_alive "$g"; do
    rss=$(wp_group_mem_mb "$g")
    if [ -z "$rss" ]; then
      echo "process memory unreadable here" > "$wp_peak_file.none"
      return 0
    fi
    n=$((n + 1))
    peak=$(cat "$wp_peak_file" 2>/dev/null || true)
    if [ "$n" -gt 1 ] && [ "$rss" -gt "${peak:-0}" ]; then
      echo "$rss" > "$wp_peak_file"
    fi
    wp_mem_renew "$rss"
    if [ "$cap" -gt 0 ] && [ "$rss" -gt "$cap" ]; then
      echo "$cap $rss" > "$wp_peak_file.over"
      wp_kill "$g"
      return 0
    fi
    if [ "$need" -gt 0 ] && [ "$rss" -gt "$need" ]; then
      avail=$(wp_mem_avail_mb)
      if [ -n "$avail" ] && [ $((avail * 2)) -lt "$floor" ]; then
        echo "$need $rss" > "$wp_peak_file.over"
        wp_kill "$g"
        return 0
      fi
    fi
    if [ "$n" -le 10 ]; then sleep 0.2; else sleep "${DIST_MEM_EVERY:-2}"; fi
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
  # Looked at every tenth of a second (builtins only): a group that goes on
  # TERM is gone in milliseconds, and a whole second per look made every
  # kill cost one.
  waited=0
  while [ "$waited" -lt $(( ${WP_KILL_GRACE:-10} * 10 )) ]; do
    alive=
    for v in $victims; do
      kill -0 "$v" 2>/dev/null && alive=1
    done
    for p in "$@"; do
      wp_group_alive "$p" && alive=1
    done
    [ -n "$alive" ] || return 0
    sleep 0.1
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
#
# Windows (Git Bash) has no process group for the Windows programs (dart,
# flutter_tester), and wp_kill's `taskkill /T` follows Windows' parent links
# only: a flutter_tester whose flutter tool had already exited hangs off no
# tree at all. 2026-12-10, wight-win: three of them sat for six hours on
# a dead parent, one holding the checkout's
# build/native_assets/windows/sqlite3.dll, so every later run there failed
# its build with "Deletion failed ... sqlite3.dll" and the machine was put
# aside. So there the child is started inside a Windows job object
# (wp_job_hold) before it runs anything: every process it starts is in the
# job whatever becomes of its parent, and the job ends with the work
# (wp_reap, or this script's end).
wp_spawn() {
  local fifo= winpid merge=
  if [ "${1:-}" = --merge-stderr ]; then
    merge=1
    shift
  fi
  wp_job_end
  if wp_windows; then
    [ -n "${wp_job_py_cmd:-}" ] || wp_job_py_cmd=$(wp_python) || wp_job_py_cmd=none
    fifo=$(mktemp -u "${TMPDIR:-/tmp}/wp-job.XXXXXX") && mkfifo "$fifo" || fifo=
  fi
  set -m
  if [ -n "$fifo" ]; then
    # Waits for the holder's word before it runs anything; whatever the
    # word, the work runs (a worker that cannot make the job is no worse
    # off than before it, and says why). Merge stderr only for the command
    # itself so worker diagnostics and wp_job_hold stay on the worker's stderr.
    (
      read -r go reason < "$fifo"
      rm -f "$fifo"
      [ "${go:-}" = go ] || echo "dist worker: no Windows job for the work" \
        "(${reason:-${go:-the holder did not start}}): what it leaves" \
        "running may outlive it" >&2
      [ -z "$merge" ] || exec 2>&1
      exec "$@"
    ) &
  elif [ -n "$merge" ]; then
    "$@" 2>&1 &
  else
    "$@" &
  fi
  wp_child=$!
  set +m
  wp_mem_pid=
  if [ -n "${wp_peak_file:-}" ]; then
    wp_mem_watch "$wp_child" < /dev/null > /dev/null 2>&1 &
    wp_mem_pid=$!
  fi
  if [ -n "$fifo" ]; then
    # Opened after every other fork of this call, so only this script holds
    # the holder's stdin (wp_job_end).
    winpid=$(cat "/proc/$wp_child/winpid" 2>/dev/null) || winpid=
    exec {wp_job_fd}> >(wp_job_hold "$winpid" > "$fifo")
    wp_job_pid=$!
  fi
}

# Ends the job of the last wp_spawn (Windows): tells its holder `end` and
# waits until the holder has ended what was still in it. Nothing when there
# is none. A script that dies before this closes the holder's stdin all the
# same, which ends the job too.
wp_job_end() {
  [ -n "${wp_job_fd:-}" ] || return 0
  ( trap '' PIPE; echo end >&"$wp_job_fd" ) 2> /dev/null
  exec {wp_job_fd}>&-
  wp_job_fd=
  [ -z "${wp_job_pid:-}" ] || wp_wait "$wp_job_pid"
  wp_job_pid=
}

# The Windows job holder of wp_spawn, run by Python (wp_python). It puts the
# process argv[1] (a Windows pid: the work's child, still waiting for the
# word) in a new job, says `go` on stdout and lets go of it, then waits on
# stdin for `end` or its end (wp_job_end, or the script gone). Not for that
# process: an msys program that execs another msys program (`env`, `bash`)
# leaves its Windows process at once, while the work runs on in the next
# one. Then whatever is still in the job -- a flutter_tester its flutter
# tool left, a daemon -- is ended, and said on stderr. The job also ends
# with its last handle: when the holder itself is killed (wp_kill of the
# script's tree, worker_kill.sh, worker_slot.sh's end_tree), Windows ends
# the whole job with it. On any failure it says `fail <why>` instead of
# `go`, and the work runs without a job.
# shellcheck disable=SC2016 # Python, not shell
WP_JOB_PY='
import ctypes, os, sys
from ctypes import wintypes as w

def word(text):
    os.write(1, (text + "\n").encode())
    os.dup2(os.open(os.devnull, os.O_WRONLY), 1)  # lets go of the fifo

k = ctypes.WinDLL("kernel32", use_last_error=True)
k.CreateJobObjectW.restype = w.HANDLE
k.OpenProcess.restype = w.HANDLE
k.CreateJobObjectW.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
k.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
k.SetInformationJobObject.argtypes = [w.HANDLE, ctypes.c_int, ctypes.c_void_p, w.DWORD]
k.QueryInformationJobObject.argtypes = [w.HANDLE, ctypes.c_int, ctypes.c_void_p, w.DWORD, ctypes.c_void_p]
k.AssignProcessToJobObject.argtypes = [w.HANDLE, w.HANDLE]
k.TerminateJobObject.argtypes = [w.HANDLE, w.UINT]

class Basic(ctypes.Structure):
    _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64),
                ("PerJobUserTimeLimit", ctypes.c_int64),
                ("LimitFlags", w.DWORD),
                ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t),
                ("ActiveProcessLimit", w.DWORD),
                ("Affinity", ctypes.c_size_t),
                ("PriorityClass", w.DWORD),
                ("SchedulingClass", w.DWORD)]

class Extended(ctypes.Structure):
    _fields_ = [("Basic", Basic),
                ("Io", ctypes.c_uint64 * 6),
                ("ProcessMemoryLimit", ctypes.c_size_t),
                ("JobMemoryLimit", ctypes.c_size_t),
                ("PeakProcessMemoryUsed", ctypes.c_size_t),
                ("PeakJobMemoryUsed", ctypes.c_size_t)]

class Accounting(ctypes.Structure):
    _fields_ = [("Times", ctypes.c_int64 * 4),
                ("TotalPageFaultCount", w.DWORD),
                ("TotalProcesses", w.DWORD),
                ("ActiveProcesses", w.DWORD),
                ("TotalTerminatedProcesses", w.DWORD)]

def fail(what):
    word("fail %s failed (error %d)" % (what, ctypes.get_last_error()))
    sys.exit(1)

try:
    pid = int(sys.argv[1])
except (IndexError, ValueError):
    word("fail no Windows pid for the child")
    sys.exit(1)
job = k.CreateJobObjectW(None, None) or fail("CreateJobObject")
limits = Extended()
limits.Basic.LimitFlags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
k.SetInformationJobObject(job, 9, ctypes.byref(limits), ctypes.sizeof(limits)) or fail("SetInformationJobObject")
# PROCESS_SET_QUOTA | PROCESS_TERMINATE
proc = k.OpenProcess(0x0100 | 0x0001, False, pid) or fail("OpenProcess")
k.AssignProcessToJobObject(job, proc) or fail("AssignProcessToJobObject")
word("go")
for line in sys.stdin:
    if line.strip() == "end":
        break
acct = Accounting()
if k.QueryInformationJobObject(job, 1, ctypes.byref(acct), ctypes.sizeof(acct), None) and acct.ActiveProcesses:
    sys.stderr.write("dist worker: ending what the work left running (%d Windows process(es) of its job)\n" % acct.ActiveProcesses)
    sys.stderr.flush()
k.TerminateJobObject(job, 1)
'

# wp_job_hold <winpid>: runs WP_JOB_PY for the Windows process <winpid>,
# its word on stdout (wp_spawn's fifo), `end` on stdin (wp_job_end). The
# program goes as an argument with Git Bash's path conversion off, so it
# reaches Python as written; wp_spawn looks the Python command up
# (wp_job_py_cmd) once per script.
wp_job_hold() {
  local -a py
  if [ "${wp_job_py_cmd:-none}" = none ]; then
    echo "fail no Python 3 on this worker"
    return 1
  fi
  read -r -a py <<< "$wp_job_py_cmd"
  MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "${py[@]}" -c "$WP_JOB_PY" "$1"
}

# After the work's child $1 (from wp_spawn) has exited, whichever way: ends
# what is left of its process group (a tester its tool did not stop, a
# daemon it started) and says so on stderr. On Windows its job goes the same
# way (wp_job_end): what is still in it is ended before this returns.
wp_reap() {
  wp_stop "${wp_mem_pid:-}"
  wp_mem_pid=
  wp_job_end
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

# Registers this script ($$) as the checkout's holder $2, then checks that
# the checkout is still locked by the run the step is for (DIST_TENURE, set
# by the shim and the scheduler from the tenure they checked). In that
# order: a run taking the lock over (worker_slot.sh try_lock) first moves the
# lock aside and then looks at the holder, so of the two one always sees the
# other -- never a step at work on a checkout another run has just taken.
# Refused (exit 2, the scheduler's kSchedLockLostMarker): the entry goes
# again and nothing has started.
#
# Without DIST_TENURE the caller is a scheduler of generation 30 or before
# (every generation installs develop's worker scripts on a trusted machine,
# docs/agent/heavy-lease.md): the step is its lock's owner's, as it always
# was. That is safe: such a caller never takes a lock with handover, so its
# lock goes to nobody while it is held. DIST_TENURE is set to that owner
# (possibly none, as before), so the rest reads one way.
#
# One work per checkout, enforced here and nowhere else (BUG-5973): the
# lock's owner is a tenure, which every scheduler of one coordinator shares
# (worker_slot.sh), so "the lock is the caller's" does not say that nothing
# else works on the checkout -- a second step of the same tenure (another
# scheduler there, or the next batch sent while the last one's script still
# runs after its ssh session dropped) passed this check and overwrote the
# holder record, and whatever it then cleared as "a killed batch's" (temp
# directories, peak files) was the live one's. Refused (exit WP_BUSY_EXIT,
# the scheduler's kDistShimBusy, `busy: ` tag) while <state>/holder names
# another process that is alive as itself (wp_alive_as: a reused pid is not
# it); the check and the new record are made under an flock(2) of
# <state>/claim.lock, so of two steps that come at once one sees the other.
wp_claim() {
  local owner hp hs hw
  # The kernel lock, through perl as in worker_slot.sh mutex_take (Git for
  # Windows has no flock(1)): perl locks the open file description fd 8
  # shares, which holds it until fd 8 is closed below -- before anything
  # that could outlive this function is started.
  exec 8>> "$1/claim.lock" ||
    { echo "error: cannot open $1/claim.lock" >&2; exit 2; }
  if ! perl -e 'use Fcntl qw(:flock); open(my $f, ">>&=", 8) or exit 2;
                exit(flock($f, LOCK_EX) ? 0 : 1)'; then
    exec 8>&-
    echo "error: cannot lock $1/claim.lock (perl flock)" >&2
    exit 2
  fi
  if [ -f "$1/holder" ] && read -r hp hs hw _ 2>/dev/null < "$1/holder" &&
     [ "$hp" != "$$" ] && wp_alive_as "$hp" "$hs"; then
    exec 8>&-
    echo "busy: $hw (pid $hp) still works on this checkout" >&2
    exit "$WP_BUSY_EXIT"
  fi
  wp_holder "$1" "$2"
  exec 8>&-
  owner=$(cat "$1/lock/owner" 2>/dev/null)
  if [ -z "${DIST_TENURE:-}" ]; then
    DIST_TENURE=$owner
    export DIST_TENURE
    return 0
  fi
  if [ "$owner" != "$DIST_TENURE" ]; then
    wp_holder_clear "$1"
    echo "error: slot is not locked by $DIST_TENURE (it is ${owner:-nobody}'s now); call lock first" >&2
    exit 2
  fi
}

# For a script whose own stdout is the result stream (a batch, an analyze, a
# build): registers it as the checkout's holder $2 (wp_claim) and starts its
# heartbeat.
# Every DIST_ALIVE_EVERY seconds (30), while this script lives, the heartbeat
# touches the checkout lock and writes one WP_ALIVE line to stderr (the
# coordinator drops those lines); a write that fails means the ssh session is
# gone, and this script gets SIGTERM, whose trap ends the work.
# fd 2 of the loop stays the session on purpose; the loop ends with this
# script, so it cannot keep the channel open on its own. Its `sleep` must
# not have the session at all: wp_work_end ends the loop, not the sleep it is
# in, and sshd keeps a connection open until the last process holding its
# pipes is gone -- every batch would come back up to DIST_ALIVE_EVERY late.
wp_work_begin() {
  local state=$1 main=$$
  wp_claim "$state" "$2"
  # The machine's memory: refused, nothing has started yet.
  wp_mem_admit || { wp_holder_clear "$state"; exit "$WP_MEM_SHORT_EXIT"; }
  wp_peak_file="$state/peak.$$"
  wp_oom_from=$(wp_oom_kills)
  # A peak file (and its .over / .none) whose script is gone is a killed
  # work's; one whose script still runs is that script's (wp_claim keeps a
  # second work off the checkout, but its files are never this one's to
  # remove: BUG-5973).
  wp_sweep_dead "$state" peak.
  touch -c "$state/lock" 2>/dev/null
  (
    trap '' PIPE
    while sleep "${DIST_ALIVE_EVERY:-30}" 2> /dev/null; do
      kill -0 "$main" 2>/dev/null || exit 0
      touch -c "$state/lock" 2>/dev/null
      wp_mem_renew
      if ! echo "$WP_ALIVE" >&2 2> /dev/null; then
        # TERM, not HUP: under a parent that ignores HUP (nohup, a cloud
        # machine's own runner) the shell cannot trap it, and the work would
        # go on with nobody waiting for it.
        kill -TERM "$main" 2>/dev/null
        exit 0
      fi
    done
  ) < /dev/null > /dev/null &
  wp_heartbeat=$!
}

# Waits for the background child $1 (the work's child from wp_spawn, or a
# helper) and returns its exit status. bash 3.2 (macOS) reports a background
# child that a signal ended from inside `wait` itself, on the shell's stderr
# -- "<script>: line N: <pid> Terminated: 15  <command>" -- and the shell's
# stderr is the work's stderr, which the coordinator reads as the step's
# output; bash 4 and later report it for foreground jobs only. The builtin
# writes nothing else there, and the child's own stderr is not the
# builtin's, so the report is all this drops.
wp_wait() { wait "$1" 2>/dev/null; }

# Ends this script's background helper $1 (heartbeat, sampler) and waits
# for it (wp_wait).
wp_stop() {
  [ -n "${1:-}" ] || return 0
  kill "$1" 2>/dev/null
  wp_wait "$1"
  return 0
}

# Writes the report line $1 to stderr for the coordinator. The session may
# be gone (the trap of the heartbeat's TERM ends the work through wp_work_end): the write
# then fails quietly instead of SIGPIPE ending the script before its own
# exit -- every work now reports a line as it ends (a peak or
# WP_PEAK_NONE), so that would turn every such end into a 141.
wp_report() { ( trap '' PIPE; echo "$1" >&2 2> /dev/null ); }

# Ends the script with exit code $1 of the work it started, after the line
# WP_EXIT on stdout -- the last thing there, after all the work printed --
# when the scheduler sent a nonce, with what wp_work_end found about how the
# work ended (wp_end_fields). Quietly when the session is gone (as
# wp_report). Own the line boundary too: a stopped analyzer can leave
# "Analyzing ..." without a final newline. If the work did finish its line,
# the extra empty line is ordinary output, never part of the exit report.
wp_exit() {
  [ -z "$WP_EXIT_NONCE" ] ||
    ( trap '' PIPE; printf '\n%s\n' "$WP_EXIT $WP_EXIT_NONCE $1${wp_end_fields:-}" 2> /dev/null )
  exit "$1"
}

# Whether this work's sampler has ended it past its ceiling (wp_mem_watch):
# whatever ran after that is no verdict, so a script with more steps stops.
wp_over() { [ -n "${wp_peak_file:-}" ] && [ -s "$wp_peak_file.over" ]; }

# wp_rm_tmp <path>: removes what a batch left there. A suite that ended on a
# directory it had closed to itself (chmod 000: what a disk's lost+found looks
# like) leaves one that rm cannot enter, and each such batch another; then it
# is opened first and removed again (BUG-6861). Never through <path> being a
# link itself: chmod -R follows that one.
wp_rm_tmp() {
  rm -rf "$1" 2> /dev/null && return 0
  [ -L "$1" ] && return 1
  chmod -R u+rwX "$1" 2> /dev/null
  rm -rf "$1"
}

# wp_sweep_dead <dir> <prefix> [report]: removes what a work that is gone
# left in <dir> under its own name, `<prefix><pid>[...]` (peak.<pid>,
# peak.<pid>.over, worker_run.sh's tmp-<pid>), and never what a work that is
# still alive has there (BUG-5973: a batch's temp directory was taken from
# under it by a sweep that took every name it matched for a killed one's).
# The owner is judged by the stamp a directory carries (<dir>/<name>/
# .fushi-batch: `pid=<pid> start=<wp_start token> ...`, worker_run.sh),
# exactly; without one, by its pid being alive (this script's own pid only
# names a stamp-less leftover of an earlier process). With [report], each
# removal is said on stderr (WP_SWEPT) with the stamp it had.
wp_sweep_dead() {
  local e rest p start stamp
  for e in "$1/$2"*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    rest=${e#"$1/$2"}
    p=${rest%%[!0-9]*}
    stamp=
    [ -L "$e" ] || [ ! -f "$e/.fushi-batch" ] ||
      stamp=$(tr '\n' ' ' < "$e/.fushi-batch" 2> /dev/null)
    stamp=${stamp% }
    start=$(sed -n 's/^.* start=\([^ ]*\).*$/\1/p' <<< " $stamp")
    if [ -n "$p" ]; then
      if [ -n "$start" ]; then
        wp_alive_as "$p" "$start" && continue
      elif [ "$p" != "$$" ] && kill -0 "$p" 2> /dev/null; then
        continue
      fi
    fi
    [ -z "${3:-}" ] ||
      wp_report "$WP_SWEPT $e (by pid $$; ${stamp:-no stamp}; its process is gone)"
    [ "$2" != tmp- ] || [ -L "$e" ] || [ ! -d "$e" ] || wp_end_users_of "$e"
    wp_rm_tmp "$e"
  done
}

# Each wp_spawn starts a fresh process group. Its leader may already be
# gone when the worker dies, so register both the group and a nonce that
# only this launch passes to descendants. Neither a reused group number
# nor a command line naming the directory establishes ownership (BUG-6274).
wp_spawn_batch() {
  local nonce
  if wp_windows; then
    wp_spawn "$@" # The Windows job owns its descendants.
    return
  fi
  nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d '[:space:]')
  if [[ ! "$nonce" =~ ^[a-f0-9]{32}$ ]]; then
    wp_report "dist worker: cannot register orphan ownership for $TMPDIR"
    wp_spawn "$@"
    return
  fi
  FUSHI_BATCH_OWNER="$nonce" wp_spawn "$@"
  printf '%s %s\n' "$wp_child" "$nonce" >> "$TMPDIR/.fushi-groups" ||
    wp_report "dist worker: could not register group $wp_child"
}

wp_end_users_of() {
  local python registry="$1/.fushi-groups"
  wp_windows && return 0
  if [ ! -f "$registry" ] || [ -L "$registry" ] || ! python=$(wp_python); then
    wp_report "dist worker: ownership unknown for $1; leaving processes alone"
    return 0
  fi
  # Read only the kernel environment of members of registered groups.
  # ps -E concatenates argv and environment (an argument could match).
  "$python" - "$registry" <<'PY' || wp_report "dist worker: could not verify orphan ownership in $1"
import ctypes
import os
import re
import signal
import subprocess
import sys

def environment(pid):
    if sys.platform != 'darwin':
        with open('/proc/%d/environ' % pid, 'rb') as f:
            return f.read().split(b'\0')
    # Darwin KERN_PROCARGS2: argc, executable path, padding, argv, envp.
    mib = (ctypes.c_int * 3)(1, 49, pid)
    buf = ctypes.create_string_buffer(os.sysconf('SC_ARG_MAX'))
    size = ctypes.c_size_t(len(buf))
    if ctypes.CDLL(None).sysctl(mib, 3, buf, ctypes.byref(size), None, 0):
        raise OSError('cannot read process arguments')
    argc = ctypes.c_int.from_buffer(buf).value
    data = buf.raw[4:size.value]
    args = data[data.index(b'\0') + 1:].lstrip(b'\0').split(b'\0')
    return args[argc:args.index(b'', argc)]

def reap(pid, group, nonce):
    # No recursive kill, no delayed second signal to a possibly reused PID.
    # On Linux hold the exact process through the check and signal.
    fd = None
    try:
        if hasattr(os, 'pidfd_open') and hasattr(signal, 'pidfd_send_signal'):
            fd = os.pidfd_open(pid)
        if os.getpgid(pid) != group:
            raise ValueError('group changed')
        env = environment(pid)
        if (b'TMPDIR=' + os.fsencode(os.path.dirname(sys.argv[1])) not in env or
                b'FUSHI_BATCH_OWNER=' + nonce not in env or
                os.getpgid(pid) != group):
            raise ValueError('ownership mismatch')
        if fd is not None:
            signal.pidfd_send_signal(fd, signal.SIGKILL)
        else:
            os.kill(pid, signal.SIGKILL)
        print('dist worker: ended orphan pid %d of group %d' % (pid, group), file=sys.stderr)
    except (ProcessLookupError, FileNotFoundError):
        pass
    except (OSError, ValueError):
        print('dist worker: leaving unverified pid %d alone' % pid, file=sys.stderr)
    finally:
        if fd is not None:
            os.close(fd)

groups = {}
with open(sys.argv[1], 'rb') as f:
    for line in f:
        if re.fullmatch(rb'[1-9][0-9]{0,9} [a-f0-9]{32}\n', line):
            group, nonce = line.split()
            groups[int(group)] = nonce
        else:
            print('dist worker: ignoring invalid ownership record', file=sys.stderr)
for row in subprocess.check_output(['ps', '-A', '-o', 'pid=', '-o', 'pgid=']).splitlines():
    pid, group = map(int, row.split())
    if group in groups and pid > 1:
        reap(pid, group, groups[group])
PY
}

# The end of wp_work_begin, whichever way the work ended; $2: the work's
# exit status when it ran to an end. Its peak goes to stderr (accounting);
# what makes its end no verdict -- ended past its ceiling, the OOM killer
# struck -- goes into wp_end_fields, for the exit line (wp_exit) only.
wp_work_end() {
  local peak over none oom
  wp_end_fields=
  wp_stop "${wp_heartbeat:-}"
  wp_stop "${wp_mem_pid:-}"
  wp_mem_pid=
  if [ -n "${wp_peak_file:-}" ]; then
    over=$(cat "$wp_peak_file.over" 2>/dev/null || true)
    peak=$(cat "$wp_peak_file" 2>/dev/null || true)
    none=$(cat "$wp_peak_file.none" 2>/dev/null || true)
    if [[ "$over" =~ ^([0-9]+)\ ([0-9]+)$ ]]; then
      wp_end_fields+=" over-cap=${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
    fi
    if [ -n "$peak" ]; then
      wp_report "$WP_PEAK $peak"
    else
      wp_report "$WP_PEAK_NONE ${none:-ended before a second look}"
    fi
    rm -f "$wp_peak_file" "$wp_peak_file.over" "$wp_peak_file.none"
  fi
  if [ -n "${wp_oom_from:-}" ]; then
    oom=$(wp_oom_kills)
    if [ -n "$oom" ] && [ "$oom" -gt "$wp_oom_from" ]; then
      wp_end_fields+=" oom-kill=$((oom - wp_oom_from))"
    fi
  fi
  wp_oom_from=
  [ -z "${wp_mem_res:-}" ] || rm -f "$wp_mem_res"
  wp_mem_res=
  wp_holder_clear "$1"
}

# wp_use_sdk_entry <checkout>: the checkout's Flutter SDK entry first on PATH
# (and as FLUTTER_ROOT) for everything this script runs. worker_prepare.sh's
# `bash ci/apply-patches.sh` builds it (fushi/tool/flutter_sdk_store.dart: the
# installed SDK + the snapshot's ci/patches/flutter-sdk and engine overlay,
# content-addressed, so two slots with different patch sets never share or
# rewrite one SDK) and records it in .dart_tool/fushi_flutter_root. The
# activation itself is the snapshot's tool/flutter_sdk_env.sh; a snapshot from
# before the store has none and builds with the PATH SDK as it always did.
# Returns 1 (the record is missing / stale: prepare did not run) otherwise.
wp_use_sdk_entry() {
  [ -f "$1/tool/flutter_sdk_env.sh" ] || return 0
  # shellcheck source=/dev/null
  . "$1/tool/flutter_sdk_env.sh" && fushi_use_sdk_entry "$1"
}
