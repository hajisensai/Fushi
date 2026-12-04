#!/usr/bin/env bash
# dist_test worker shim: the only thing a dist_test key may run on a machine
# that is not yours (docs/specs/2026-10-24-distributed-unit-tests.md §7.2).
#
# The machine's owner installs it once (worker_setup.sh / worker_setup.ps1
# copy it to ~/.fushi-worker/shim) and pins the key to it in authorized_keys:
#
#   restrict,command="bash ~/.fushi-worker/shim" ssh-ed25519 AAAA... fushi-dist
#
# sshd then runs this script for every connection with the client's command in
# SSH_ORIGINAL_COMMAND, whatever the client asked for. Only these are accepted,
# every argument checked against a fixed pattern:
#
#   hello [<cap>=<prog>,... ...]       platform, Flutter, cores, memory, pause,
#                                      toolchains for compile checks; with
#                                      arguments also `exes=` (slot.sh `exes`:
#                                      the host executables this machine has)
#   lock <slot> <runId> [wait] [handover]
#                                      take checkout <slot> now or turn the
#                                      request down busy (slot.sh `take`;
#                                      [wait] is accepted and ignored;
#                                      handover: the lock may go to another
#                                      run while nobody works on it, and the
#                                      caller sends its steps as `as`)
#   git-receive-pack '<work|work-N>'   receive the run's snapshot commit
#   prepare <slot> <sha>               check it out, pub get, native libraries
#   run <slot> <concurrency> [args]    one batch; test files on stdin
#   analyze <slot> [--[no-]fatal-*]    flutter / dart analyze; `<tool> <dir>`
#                                      then paths on stdin (worker_analyze.sh)
#   build <slot> flutter|gradle ...    compile check (worker_build.sh); only
#                                      its log comes back, never what it built
#   as <runId> prepare|run|analyze|build ...
#                                      that step, refused unless <runId>
#                                      still holds the slot's lock
#   kill <slot>                        stop that slot's batch / analyze / build
#   finish <slot> <runId>              drop the run's ref and lock
#   update                             only with the owner's AUTO_UPDATE=1:
#                                      fetch the installed worker files
#                                      (worker_files.txt) from the official
#                                      repository's develop branch (fixed
#                                      below, never from the request) and
#                                      replace them; see do_update
#
# Anything else is refused. Nothing outside $FUSHI_WORKER_HOME is written by
# the shim itself; the tests and builds it runs are the requester's code (that
# part is trust between friends, see the spec), run as this account.
#
# Run by hand (no SSH_ORIGINAL_COMMAND) it is the owner's switch:
#   bash ~/.fushi-worker/shim pause    # refuse new work (a running batch is
#                                      # killed with `kill`, or just let it end)
#   bash ~/.fushi-worker/shim resume
#   bash ~/.fushi-worker/shim status
#   bash ~/.fushi-worker/shim update   # fetch the official scripts now, even
#                                      # with AUTO_UPDATE off
#
# Owner settings, all optional, in ~/.fushi-worker/limits (KEY=number lines):
#   MAX_SLOTS          checkouts / parallel flutter test processes (default 1)
#   MAX_CONCURRENCY    cap on flutter test --concurrency (default cores / 2)
#   MIN_FREE_MEM_MB    refuse a batch below this much free memory (4096)
#   MIN_FREE_DISK_GB   refuse a run below this much free disk (20)
#   ALLOW_BUILD        0 turns compile checks (`build`) off (default 1)
#   AUTO_UPDATE        1 lets the requester ask for `update` (default 0:
#                      the installed scripts change only when the owner
#                      reruns worker_setup or runs `shim update` by hand)
# ~/.fushi-worker/path (one directory per line: Flutter's bin, cargo's bin;
# sshd's non-interactive shell does not read the login profile), and
# ~/.fushi-worker/prepare.env (KEY=value lines, a key of letters, digits
# and `_` in any case) for the prepare and build steps only, e.g.
# HTTPS_PROXY / https_proxy for pub / cargo / Gradle downloads, or
# ANDROID_HOME / JAVA_HOME; a line that is not KEY=value is ignored and
# hello / `status` say which (`prepare_env_ignored=`). Of it, `update` uses
# the proxy variables only (safe_git). The requester can set none of them.
#
# The scripts a step runs (worker_files.txt: worker_prepare.sh,
# worker_run.sh, ... and what they source) are the installed copies in
# ~/.fushi-worker, the official develop's -- never the ones in the snapshot
# the requester pushed.
set -uo pipefail
# slot.sh (every call of it below) finds the job scripts next to itself,
# ~/.fushi-worker; never where an inherited DIST_SCRIPTS points (that is the
# trusted scheduler's way to name its install, not a shim worker's).
unset DIST_SCRIPTS

W="${FUSHI_WORKER_HOME:-$HOME/.fushi-worker}"
EX_BUSY=75
EX_REFUSED=2

if [ -f "$W/path" ]; then
  while IFS= read -r p || [ -n "$p" ]; do
    p=${p%$'\r'}
    case "$p" in ''|'#'*|*:*) continue ;; esac
    [ -d "$p" ] && PATH="$p:$PATH"
  done < "$W/path"
  export PATH
fi

die() { echo "error: $*" >&2; exit "$EX_REFUSED"; }
busy() { echo "busy: $*" >&2; exit "$EX_BUSY"; }

os_kind() {
  case "$(uname -s)" in
    Darwin) echo macos ;;
    Linux) echo linux ;;
    MINGW*|MSYS*|CYGWIN*) echo windows ;;
    *) echo unknown ;;
  esac
}

cores() {
  case "$(os_kind)" in
    macos) sysctl -n hw.ncpu ;;
    windows) echo "${NUMBER_OF_PROCESSORS:-$(nproc)}" ;;
    *) nproc ;;
  esac
}

free_mem_mb() {
  case "$(os_kind)" in
    macos)
      vm_stat | awk '
        /page size of/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+$/) ps = $i }
        /^Pages (free|inactive|speculative):/ { gsub(/\./, "", $NF); n += $NF }
        END { printf "%d\n", n * ps / 1048576 }' ;;
    linux) awk '/^MemAvailable:/ { printf "%d\n", $2 / 1024 }' /proc/meminfo ;;
    # Git Bash's /proc/meminfo, filled by the msys runtime from the kernel's
    # performance counters: MemFree is Windows' available memory (the same
    # number as FreePhysicalMemory). Not WMI: under sshd a standard account
    # is denied Get-CimInstance, which read as 0 and turned every batch busy.
    windows) awk '/^MemFree:/ { printf "%d\n", $2 / 1024 }' /proc/meminfo ;;
    *) echo 0 ;;
  esac
}

# The machine's RAM, from which the scheduler derives this worker's memory
# budget (sched_model.dart SchedNode.memBudgetMb); 0 when unknown.
total_mem_mb() {
  case "$(os_kind)" in
    macos) echo $(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1048576 )) ;;
    linux|windows) awk '/^MemTotal:/ { printf "%d\n", $2 / 1024 }' /proc/meminfo ;;
    *) echo 0 ;;
  esac
}

free_disk_gb() {
  mkdir -p "$W"
  df -Pk "$W" | awk 'NR == 2 { printf "%d\n", $4 / 1048576 }'
}

# KEY=number lines only; anything else in the file is ignored, never executed.
limit() {
  local key=$1 default=$2 v=
  if [ -f "$W/limits" ]; then
    v=$(sed -n "s/^[[:space:]]*$key[[:space:]]*=[[:space:]]*\([0-9][0-9]*\)[[:space:]]*\$/\1/p" \
      "$W/limits" | tail -1)
  fi
  echo "${v:-$default}"
}

max_slots() { limit MAX_SLOTS 1; }
max_concurrency() {
  local c
  c=$(cores)
  limit MAX_CONCURRENCY $(( c / 2 > 0 ? c / 2 : 1 ))
}

paused() { [ -e "$W/pause" ]; }

slot_dir() {
  case "$1" in
    1) echo "$W/work" ;;
    *) echo "$W/work-$1" ;;
  esac
}

check_slot() {
  case "$1" in
    ''|*[!0-9]*) die "bad slot '$1'" ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le "$(max_slots)" ] ||
    die "slot $1 not offered (MAX_SLOTS=$(max_slots))"
}

check_run_id() {
  grep -Eq '^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$' <<< "$1" ||
    die "bad run id '$1'"
}

# The lock this run took in `lock`; every later step needs it.
# The checkout is locked -- by $as_run when the step came as `as <runId>
# <verb>`: a lock taken with `handover` may have gone to another run while
# nobody worked on it (slot.sh), and a step of the run that had it must not
# run on the other's checkout. A step of its owner refreshes the heartbeat.
as_run=
check_owner() {
  local owner
  owner=$(cat "$1/.git/fushi-dist/lock/owner" 2>/dev/null)
  [ -n "$owner" ] || die "slot is not locked; call lock first"
  if [ -n "$as_run" ]; then
    [ "$owner" = "$as_run" ] ||
      die "slot is not locked by $as_run (it is $owner's now); call lock first"
    touch -c "$1/.git/fushi-dist/lock"
  fi
}

# flutter test options the requester may pass: --name or --name=value with a
# plain value, or a plain value after one (`--exclude-tags golden`). No paths,
# no quoting, no shell characters.
check_flutter_arg() {
  grep -Eq '^(--[a-z][a-z-]*(=[A-Za-z0-9_,.:+-]*)?|[A-Za-z0-9_,.:+][A-Za-z0-9_,.:+-]*)$' <<< "$1" ||
    die "rejected flutter test argument '$1'"
}

STALE_MIN=15

# What load_prepare_env takes, and what it skips without a word (bash
# regexes, in variables so every bash reads them the same).
PREP_ENV_LINE='^[A-Za-z_][A-Za-z0-9_]*='
PREP_ENV_SKIP='^[[:space:]]*(#|$)'

# The owner's prepare.env as KEY=value words in the array prep_env (only
# well-formed lines: a key of letters, digits and `_` in any case -- proxy
# variables are as often lower case -- then `=`; nothing in the file is
# executed), and in prep_env_ignored the numbers of the other lines that are
# not blank or `#` comments (hello says them: a lower-case https_proxy= line
# used to be dropped without a word, 2026-12-02).
load_prepare_env() {
  prep_env=()
  prep_env_ignored=()
  [ -f "$W/prepare.env" ] || return 0
  local line n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    if [[ $line =~ $PREP_ENV_LINE ]]; then
      prep_env+=("$line")
    elif ! [[ $line =~ $PREP_ENV_SKIP ]]; then
      prep_env_ignored+=("$n")
    fi
  done < "$W/prepare.env"
}

# The prepare.env lines load_prepare_env ignores, as `line 3, line 7`; empty
# when none.
prepare_env_ignored() {
  load_prepare_env
  local out= n
  for n in ${prep_env_ignored[@]+"${prep_env_ignored[@]}"}; do
    out+="${out:+, }line $n"
  done
  echo "$out"
}

# The installed copy of worker script $1 (worker_files.txt), or refuse: a
# setup older than the list that installs them has none, and a snapshot's
# own copy is never run instead.
installed_script() {
  [ -f "$W/$1" ] ||
    die "worker script $1 is not installed here; its owner has to rerun worker_setup"
  echo "$W/$1"
}

# The Android SDK this account would build with, if any.
android_sdk() {
  local d local_appdata=
  [ -n "${LOCALAPPDATA:-}" ] && local_appdata=$(cygpath -u "$LOCALAPPDATA" 2>/dev/null)
  for d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" \
           "$HOME/Android/Sdk" "${local_appdata:+$local_appdata/Android/Sdk}"; do
    if [ -n "$d" ] && [ -d "$d/platforms" ]; then
      echo "$d"
      return 0
    fi
  done
  return 1
}

# Toolchains a compile check could use here, comma-separated (a quick look;
# worker_build.sh checks exactly what a build needs and exits 78 short of
# it), or `off` when the owner turned builds off.
build_toolchains() {
  if [ "$(limit ALLOW_BUILD 1)" = 0 ]; then
    echo off
    return
  fi
  local -a have=()
  local sdk
  if sdk=$(android_sdk) && [ -n "$(ls "$sdk/ndk" 2>/dev/null)" ] &&
     cargo ndk --version > /dev/null 2>&1; then
    have+=(android)
  fi
  case "$(os_kind)" in
    windows)
      local vswhere="/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe"
      if [ -x "$vswhere" ] &&
         [ -n "$("$vswhere" -latest -products '*' \
           -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 \
           -property installationPath 2>/dev/null)" ]; then
        have+=(windows)
      fi ;;
    macos)
      if xcodebuild -version > /dev/null 2>&1 &&
         command -v pod > /dev/null 2>&1; then
        have+=(macos)
      fi ;;
  esac
  local IFS=,
  echo "${have[*]}"
}

cmd_hello() {
  echo "os=$(os_kind)"
  echo "flutter=$(flutter --version 2>/dev/null | sed -n 's/^Flutter \([^ ]*\).*/\1/p' | head -1)"
  echo "cores=$(cores)"
  echo "free_mem_mb=$(free_mem_mb)"
  echo "mem_total_mb=$(total_mem_mb)"
  echo "free_disk_gb=$(free_disk_gb)"
  echo "min_free_disk_gb=$(limit MIN_FREE_DISK_GB 20)"
  echo "max_slots=$(max_slots)"
  echo "max_concurrency=$(max_concurrency)"
  echo "paused=$(paused && echo yes || echo no)"
  echo "analyze=yes"
  echo "queue=$([ -f "$W/slot.sh" ] && echo yes || echo no)"
  # `lock ... handover` and `as <runId> <verb>` (BUG-5831).
  echo "handover=yes"
  # With the owner's prepare.env, which a build runs under too.
  echo "build=$(
    load_prepare_env
    for kv in ${prep_env[@]+"${prep_env[@]}"}; do export "${kv?}"; done
    build_toolchains
  )"
  # The scheduler names the host executables it asks about (slot.sh checks
  # each argument); an older slot.sh prints nothing, and no `exes=` line is
  # read as none.
  if [ $# -gt 0 ] && [ -f "$W/slot.sh" ]; then
    bash "$W/slot.sh" exes "$@" 2>/dev/null
  fi
  # Which worker files are installed (empty: a setup older than
  # worker_files.txt), where they came from, whether the owner allows
  # `update`, and why the last update failed, if it did.
  echo "scripts_version=$(scripts_version_of "$W" "$W/files.txt")"
  echo "scripts_from=$(head -1 "$W/update/from" 2>/dev/null | tr -d '\r')"
  echo "auto_update=$(auto_update_on && echo yes || echo no)"
  # What worker_prepare.sh needs that this machine lacks (the scheduler
  # gives it no work while anything is), and the prepare.env lines that are
  # not KEY=value.
  if [ -f "$W/worker_prepare.sh" ]; then
    echo "prepare_missing=$(bash "$W/worker_prepare.sh" --missing 2>/dev/null < /dev/null)"
  fi
  echo "prepare_env_ignored=$(prepare_env_ignored)"
  if [ -s "$W/update/error" ]; then
    echo "update_error=$(head -1 "$W/update/error" | tr -d '\r')"
  fi
}

cmd_lock() {
  [ $# -ge 2 ] && [ $# -le 4 ] || die "usage: lock <slot> <runId> [wait] [handover]"
  check_slot "$1"
  check_run_id "$2"
  local wait=${3:-0} handover=${4:-}
  case "$wait" in ''|*[!0-9]*) die "bad wait '$wait'" ;; esac
  case "$handover" in ''|handover) ;; *) die "bad lock mode '$handover'" ;; esac
  paused && busy "paused by the owner"
  updating && busy "updating its worker scripts"
  local disk need
  disk=$(free_disk_gb)
  need=$(limit MIN_FREE_DISK_GB 20)
  [ "$disk" -ge "$need" ] || busy "only ${disk} GB free disk (MIN_FREE_DISK_GB=$need)"
  local dir
  dir=$(slot_dir "$1")
  mkdir -p "$dir" && cd "$dir" || die "cannot create $dir"
  [ -d .git ] || git init -q || die "git init failed"
  # Pack and build paths under a Windows profile pass MAX_PATH easily.
  [ "$(os_kind)" = windows ] && git config core.longpaths true
  # No gc inside receive-pack: it runs after the ref report and before the
  # push returns, silent, and the coordinator kills a push that prints
  # nothing for two minutes. worker_prepare.sh runs `git gc --auto` instead.
  git config receive.autogc false
  # Borrow objects so a push only carries what is new: secondary slots from
  # the first checkout, the first one from the owner's seed clone
  # (worker_setup clones the public repo there), if any.
  local borrow=
  if [ "$1" != 1 ]; then
    borrow="$W/work/.git/objects"
  elif [ -d "$W/seed/.git/objects" ]; then
    borrow="$W/seed/.git/objects"
  elif [ -d "$W/seed/objects" ]; then
    borrow="$W/seed/objects"
  fi
  if [ -n "$borrow" ] && [ -d "$borrow" ] &&
     [ ! -s .git/objects/info/alternates ]; then
    if [ "$(os_kind)" = windows ]; then
      cygpath -m "$borrow" > .git/objects/info/alternates
    else
      echo "$borrow" > .git/objects/info/alternates
    fi
  fi
  mkdir -p .git/fushi-dist
  # worker_setup installs worker_slot.sh as slot.sh: the lock, its
  # heartbeat and the takeover of a stale one. An update that started after
  # the `updating` check above is seen there once the lock is taken
  # (FUSHI_DIST_UPDATE_LOCK: the lock is given back, busy).
  if [ -f "$W/slot.sh" ]; then
    export FUSHI_DIST_UPDATE_LOCK="$W/update/lock"
    exec bash "$W/slot.sh" take "$dir" "$2" "$wait" $handover
  fi
  if ! mkdir .git/fushi-dist/lock 2>/dev/null; then
    if [ -n "$(find .git/fushi-dist/lock -maxdepth 0 -mmin +$STALE_MIN)" ]; then
      rm -rf .git/fushi-dist/lock && mkdir .git/fushi-dist/lock ||
        busy "lock race"
    else
      busy "in use by dist_test run $(cat .git/fushi-dist/lock/owner 2>/dev/null)"
    fi
  fi
  # Looked at again with the lock held: an update checks the locks right
  # before it replaces anything, so one of the two always sees the other.
  if updating; then
    rm -rf .git/fushi-dist/lock
    busy "updating its worker scripts"
  fi
  echo "$2" > .git/fushi-dist/lock/owner
  if [ -f "$W/worker_kill.sh" ]; then
    DIST_CHECKOUT="$dir" bash "$W/worker_kill.sh"
  fi
  echo "locked $dir"
}

cmd_receive() {
  # git push sends: git-receive-pack 'work' (or 'work-N').
  local rel
  rel=$(printf '%s\n' "$1" | sed -n "s/^git-receive-pack '\(work\(-[0-9]\)\{0,1\}\)'\$/\1/p")
  [ -n "$rel" ] || die "rejected: $1"
  local slot=1
  case "$rel" in work-*) slot=${rel#work-} ;; esac
  check_slot "$slot"
  local dir
  dir=$(slot_dir "$slot")
  check_owner "$dir"
  exec git -c receive.autogc=false receive-pack "$dir"
}

checkout_snapshot() {
  git checkout -q --detach --force "$1" &&
    git clean -qfd -e 'native/*/prebuilt/' -e 'native/*/target/'
}

# Process $1 and every descendant of it, one pid per line (Git Bash has no
# pgrep; its msys processes say their parent in /proc/<pid>/ppid).
tree_of() {
  local child f pp
  echo "$1"
  if command -v pgrep > /dev/null 2>&1; then
    for child in $(pgrep -P "$1" 2>/dev/null); do
      tree_of "$child"
    done
    return 0
  fi
  for f in /proc/[0-9]*/ppid; do
    pp=
    read -r pp 2>/dev/null < "$f" || true
    [ "$pp" = "$1" ] || continue
    f=${f%/ppid}
    tree_of "${f#/proc/}"
  done
}

# Runs <command...> (a shell function; the checkout's directory is the
# current one), a step that prints nothing while it works and has no watch
# in front of it. So the step is bound here, like a prepare is by its
# watch:
#   * every DIST_ALIVE_EVERY seconds (30) one line says it is still at it --
#     the coordinator's silence limit counts from that line on, and a write
#     that fails means the coordinator is gone;
#   * after DIST_CHECKOUT_MAX seconds (900, the ceiling the same step has
#     for a trusted worker) it has hung.
# Either way the step is killed, the run's lock is given up, and the shim
# leaves with 76 `stalled: ...` / 77. Otherwise: the command's exit code.
quiet_step() { # <what> <command...>
  local what=$1 max=${DIST_CHECKOUT_MAX:-900} every=${DIST_ALIVE_EVERY:-30}
  local state=.git/fushi-dist owner pid dog rc why winpid victims v
  shift
  owner=$(cat "$state/lock/owner" 2>/dev/null)
  rm -f "$state/step.ended"
  "$@" < /dev/null &
  pid=$!
  (
    trap '' PIPE
    t=0
    # The sleep has no part of the session: it may outlive this loop.
    while sleep "$every" > /dev/null 2>&1; do
      t=$((t + every))
      if [ "$t" -ge "$max" ]; then
        echo stalled > "$state/step.ended"
      elif ! echo "    .. $what: ${t}s in" 2> /dev/null; then
        echo session > "$state/step.ended"
      else
        continue
      fi
      # Gathered before the first signal: a parent that dies hands its
      # children on. On Windows each msys descendant's Windows tree goes too
      # (git.exe and what it starts are only there; an exec'd msys program
      # only in the msys tree) -- `taskkill.exe` by its full name, a stray
      # file called `taskkill` on the PATH would be run instead.
      victims=$(tree_of "$pid")
      if [ "$(os_kind)" = windows ]; then
        for v in $victims; do
          winpid=$(cat "/proc/$v/winpid" 2>/dev/null) &&
            taskkill.exe //F //T //PID "$winpid" > /dev/null 2>&1
        done
      fi
      # shellcheck disable=SC2086 # one pid per word
      kill -TERM $victims 2>/dev/null
      sleep 2 > /dev/null 2>&1
      # shellcheck disable=SC2086
      kill -KILL $victims 2>/dev/null
      exit 0
    done
  ) < /dev/null &
  dog=$!
  # bash 3.2 (macOS) reports a child a signal ended from inside `wait`, on
  # the step's stderr; the builtin writes nothing else (worker_proc.sh
  # wp_wait, which this standalone script does not source).
  wait "$pid" 2>/dev/null
  rc=$?
  why=$(cat "$state/step.ended" 2>/dev/null)
  if [ -z "$why" ]; then
    kill "$dog" 2>/dev/null
    return "$rc"
  fi
  # The watchdog ended the step: let it finish (KILL after TERM).
  wait "$dog" 2>/dev/null
  rm -f "$state/step.ended"
  if [ -n "$owner" ] && [ "$(cat "$state/lock/owner" 2>/dev/null)" = "$owner" ]; then
    rm -rf "$state/lock"
  fi
  [ "$why" = stalled ] || exit 77
  echo "stalled: $what ran past its ${max}s ceiling and was killed" >&2
  exit 76
}

cmd_prepare() {
  [ $# -eq 2 ] || die "usage: prepare <slot> <sha>"
  check_slot "$1"
  grep -Eq '^[0-9a-f]{40}$' <<< "$2" || die "bad commit '$2'"
  local dir
  dir=$(slot_dir "$1")
  check_owner "$dir"
  cd "$dir" || die "no checkout"
  local prepare
  prepare=$(installed_script worker_prepare.sh) || exit "$EX_REFUSED"
  quiet_step checkout checkout_snapshot "$2" || die "checkout $2 failed"
  load_prepare_env
  local -a env=(${prep_env[@]+"${prep_env[@]}"})
  [ "$1" != 1 ] && env+=("DIST_NATIVE_PEER=$W/work")
  # The prepare runs in front of this connection under worker_watch.sh: the
  # watch passes the output on as it comes, keeps the command's own output
  # (and any daemon it leaves behind) on a file, and ends the prepare once
  # the connection is gone.
  exec env ${env[@]+"${env[@]}"} DIST_CHECKOUT="$dir" bash "$prepare" < /dev/null
}

cmd_run() {
  [ $# -ge 2 ] || die "usage: run <slot> <concurrency> [flutter test args]"
  check_slot "$1"
  local dir
  dir=$(slot_dir "$1")
  check_owner "$dir"
  shift
  local concurrency=$1
  shift
  case "$concurrency" in ''|*[!0-9]*) die "bad concurrency '$concurrency'" ;; esac
  local cap
  cap=$(max_concurrency)
  if [ "$concurrency" -eq 0 ] || [ "$concurrency" -gt "$cap" ]; then
    concurrency=$cap
  fi
  local a
  for a in "$@"; do check_flutter_arg "$a"; done
  paused && busy "paused by the owner"
  local mem need
  mem=$(free_mem_mb)
  need=$(limit MIN_FREE_MEM_MB 4096)
  [ "$mem" -ge "$need" ] || busy "low memory: ${mem} MB free (MIN_FREE_MEM_MB=$need)"
  local script
  script=$(installed_script worker_run.sh) || exit "$EX_REFUSED"
  cd "$dir" || die "no checkout"
  # worker_run.sh reads the test files from stdin and accepts only
  # test/<...>_test.dart paths that exist in this checkout.
  DIST_CHECKOUT="$dir" exec bash "$script" "$concurrency" "$@"
}

cmd_analyze() {
  [ $# -ge 1 ] || die "usage: analyze <slot> [--[no-]fatal-infos|--[no-]fatal-warnings]"
  check_slot "$1"
  local dir
  dir=$(slot_dir "$1")
  check_owner "$dir"
  shift
  local a
  for a in "$@"; do
    case "$a" in
      --fatal-infos|--no-fatal-infos|--fatal-warnings|--no-fatal-warnings) ;;
      *) die "rejected analyze option '$a'" ;;
    esac
  done
  paused && busy "paused by the owner"
  local mem need
  mem=$(free_mem_mb)
  need=$(limit MIN_FREE_MEM_MB 4096)
  [ "$mem" -ge "$need" ] || busy "low memory: ${mem} MB free (MIN_FREE_MEM_MB=$need)"
  local script
  script=$(installed_script worker_analyze.sh) || exit "$EX_REFUSED"
  cd "$dir" || die "no checkout"
  # worker_analyze.sh reads `<flutter|dart> <fushi|packages/<name>>` and then
  # the paths from stdin, and accepts only existing paths inside fushi/ or
  # packages/<name>/ of this checkout (dist_plan.dart
  # kDistAnalyzeRepoPathPattern).
  DIST_CHECKOUT="$dir" exec bash "$script" "$@"
}

cmd_build() {
  [ $# -ge 3 ] || die "usage: build <slot> flutter <target> [options] | build <slot> gradle <task...>"
  check_slot "$1"
  local dir
  dir=$(slot_dir "$1")
  check_owner "$dir"
  shift
  [ "$(limit ALLOW_BUILD 1)" != 0 ] || die "builds turned off by the owner (ALLOW_BUILD=0)"
  case "$1" in flutter|gradle) ;; *) die "rejected build tool '$1'" ;; esac
  # The words worker_build.sh knows; it checks how they go together.
  local a
  for a in "${@:2}"; do
    grep -Eq '^(apk|appbundle|windows|macos|--debug|--profile|--release|--split-per-abi|--(no-)?tree-shake-icons|(--target-platform=|-Ptarget-platform=)android-(arm|arm64|x64)(,android-(arm|arm64|x64))*|(:app:)?(assemble|bundle)(Debug|Profile|Release))$' <<< "$a" ||
      die "rejected build argument '$a'"
  done
  paused && busy "paused by the owner"
  local mem need
  mem=$(free_mem_mb)
  need=$(limit MIN_FREE_MEM_MB 4096)
  [ "$mem" -ge "$need" ] || busy "low memory: ${mem} MB free (MIN_FREE_MEM_MB=$need)"
  local script
  script=$(installed_script worker_build.sh) || exit "$EX_REFUSED"
  cd "$dir" || die "no checkout"
  load_prepare_env
  exec env ${prep_env[@]+"${prep_env[@]}"} DIST_CHECKOUT="$dir" bash "$script" "$@"
}

cmd_kill() {
  [ $# -eq 1 ] || die "usage: kill <slot>"
  check_slot "$1"
  local dir
  dir=$(slot_dir "$1")
  [ -d "$dir/.git" ] && [ -f "$W/worker_kill.sh" ] || exit 0
  cd "$dir" && DIST_CHECKOUT="$dir" exec bash "$W/worker_kill.sh"
}

cmd_finish() {
  [ $# -eq 2 ] || die "usage: finish <slot> <runId>"
  check_slot "$1"
  check_run_id "$2"
  local dir
  dir=$(slot_dir "$1")
  [ -d "$dir/.git" ] || exit 0
  if [ -f "$W/slot.sh" ]; then
    exec bash "$W/slot.sh" drop "$dir" "$2"
  fi
  cd "$dir" 2>/dev/null || exit 0
  git update-ref -d "refs/dist/$2" 2>/dev/null
  if [ "$(cat .git/fushi-dist/lock/owner 2>/dev/null)" = "$2" ]; then
    rm -rf .git/fushi-dist/lock
  fi
  exit 0
}

# ---------------------------------------------------------------- update
#
# The installed worker files (worker_files.txt: this shim, slot.sh, the list
# itself) are replaced from ONE source, fixed here: the official repository's
# develop branch. The request carries no URL, branch or commit -- `update`
# takes no argument -- and nothing a requester pushed (`git-receive-pack`
# writes the checkouts: test code) is ever installed from. The owner allows
# it with AUTO_UPDATE=1 in limits (worker_setup --auto-update); without it
# only the owner's own `bash ~/.fushi-worker/shim update` does.
UPDATE_URL=https://github.com/hajisensai/Fushi
UPDATE_BRANCH=develop
UPDATE_DIR=fushi/tool/dist_test
UPDATE_MANIFEST=worker_files.txt
# A request reaches the official repository at most this often.
UPDATE_EVERY_S=600
# An update lock older than this is a killed update's.
UPDATE_STALE_MIN=30
# The new shim gets this long to answer hello before it is judged broken.
UPDATE_SMOKE_MAX_S=${UPDATE_SMOKE_MAX_S:-120}

auto_update_on() { [ "$(limit AUTO_UPDATE 0)" = 1 ]; }

# The update lock is still the one this update ($1, its owner line) took.
update_mine() { [ "$(cat "$W/update/lock/owner" 2>/dev/null)" = "$1" ]; }

# Removes the update lock if it is still this update's ($1).
update_unlock() { update_mine "$1" && rm -rf "$W/update/lock"; return 0; }

# git for `update` and the version, in a scrubbed environment and with no
# configuration but its command line. None of the caller's variables
# (GIT_DIR, GIT_CONFIG_*, GIT_OBJECT_DIRECTORY,
# GIT_ALTERNATE_OBJECT_DIRECTORIES ... would each let the environment pick
# what gets installed) and no config file: not the system one
# (GIT_CONFIG_NOSYSTEM), not the account's (GIT_CONFIG_GLOBAL is the empty
# /dev/null -- Git for Windows reads it as NUL -- and HOME / the Windows
# profile variables are not passed either, so a git too old for
# GIT_CONFIG_GLOBAL finds no ~/.gitconfig). A config file could otherwise
# outrank the command line: its protocol.file.allow=always is more specific
# than -c protocol.allow=never, its url.<x>.insteadOf rewrites the URL.
# Kept: GIT_ENV_KEEP (PATH, what Windows needs to open a socket) and the
# proxy variables GIT_ENV_PROXY in any case, from this process and from the
# owner's prepare.env (where a proxy goes: https_proxy=...; it wins) -- the
# same two lists as the scheduler's own read of develop
# (sched_worker_scripts.dart kWorkerGitEnvKeep / kWorkerGitEnvProxy; a test
# holds them together). Nothing else of prepare.env. Only https may be
# fetched, no credential is asked for or stored, and every repository is
# named with --git-dir, never discovered.
GIT_ENV_KEEP='PATH SYSTEMROOT WINDIR TEMP TMP'
GIT_ENV_PROXY='HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY'

# $1 (a variable name) is one of GIT_ENV_PROXY, in any case. No process
# per call: safe_git asks it of every variable of the environment.
proxy_env_name() {
  local p hit=1 was=
  shopt -q nocasematch && was=1
  shopt -s nocasematch
  for p in $GIT_ENV_PROXY; do
    [[ $1 == "$p" ]] && { hit=0; break; }
  done
  [ -n "$was" ] || shopt -u nocasematch
  return $hit
}

safe_git() {
  local -a keep=()
  local v kv
  for v in $GIT_ENV_KEEP; do
    [ -n "${!v:-}" ] && keep+=("$v=${!v}")
  done
  for v in $(compgen -e); do
    proxy_env_name "$v" && keep+=("$v=${!v}")
  done
  load_prepare_env
  for kv in ${prep_env[@]+"${prep_env[@]}"}; do
    proxy_env_name "${kv%%=*}" && keep+=("$kv")
  done
  env -i "${keep[@]}" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    GIT_TERMINAL_PROMPT=0 \
    git -c protocol.allow=never -c protocol.https.allow=always \
    -c credential.helper= \
    -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 "$@"
}

# The "<source> <installed name>" lines of manifest <file>, checked. The
# rule (sched_worker_scripts.dart parseWorkerFiles is the same, and a test
# holds the two together): a trailing CR goes; words are separated by
# spaces / tabs; a line with no word, or whose first word starts with `#`,
# is skipped; any other line is exactly two words, a source (a
# worker_*.sh|txt file of fushi/tool/dist_test) and an installed name
# (`shim` or a plain <name>.sh|txt) -- never one of the owner's files
# (limits, path, prepare.env, pause), never a path. Fails on anything else.
manifest_entries() { # <file>
  local line src dest rest
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    IFS=$' \t' read -r src dest rest <<< "$line"
    case "$src" in ''|'#'*) continue ;; esac
    [ -z "$rest" ] || return 1
    grep -Eq '^worker_[a-z_]+\.(sh|txt)$' <<< "$src" || return 1
    grep -Eq '^(shim|[a-z][a-z_]*\.(sh|txt))$' <<< "$dest" || return 1
    echo "$src $dest"
  done < "$1"
}

# The version of the worker files in <dir> listed by <manifest>: the git
# object id of the "<installed name> <git blob id>" lines, one per entry in
# the manifest's order (sched_worker_scripts.dart computes the same from the
# scheduler's own copies). Nothing when there is no manifest (a setup older
# than it); `invalid` when the manifest breaks the rule; `unreadable` when
# git could not hash the files that are there (never a version: a failure
# must not read as other files). An entry not installed counts as
# `missing`. hash-object is given --git-dir=/dev/null (never a repository,
# so none is looked for in the working directory or above it, and no
# repository config is read), and all the files at once: one git per hello,
# not one per file (2026-12-02: a dozen per hello made it slow on Windows,
# and one of them failing under load changed the version).
scripts_version_of() { # <dir> <manifest>
  [ -f "$2" ] || return 0
  local entries src dest out line lines= i=0
  local -a present=() blobs=()
  entries=$(manifest_entries "$2") || { echo invalid; return 0; }
  while read -r src dest; do
    [ -n "$dest" ] && [ -f "$1/$dest" ] && present+=("$1/$dest")
  done <<< "$entries"
  if [ ${#present[@]} -gt 0 ]; then
    out=$(safe_git --git-dir=/dev/null hash-object --no-filters -- "${present[@]}" 2>/dev/null < /dev/null) ||
      { echo unreadable; return 0; }
    # No mapfile: macOS's /bin/bash is 3.2.
    while IFS= read -r line; do blobs+=("$line"); done <<< "$out"
    [ ${#blobs[@]} -eq ${#present[@]} ] || { echo unreadable; return 0; }
  fi
  while read -r src dest; do
    [ -n "$dest" ] || continue
    if [ -f "$1/$dest" ]; then
      lines+="$dest ${blobs[$i]}"$'\n'
      i=$((i + 1))
    else
      lines+="$dest missing"$'\n'
    fi
  done <<< "$entries"
  printf '%s' "$lines" | safe_git --git-dir=/dev/null hash-object --stdin
}

# A checkout lock someone holds now: its heartbeat is younger than the
# takeover age (worker_slot.sh LOCK_STALE_MIN). A run spans several
# connections (lock, prepare, run, finish / kill) that each start the
# installed shim and slot.sh, so they are replaced only between runs.
slot_locked() {
  local d
  for d in "$W/work" "$W"/work-*; do
    [ -d "$d/.git/fushi-dist/lock" ] || continue
    [ -n "$(find "$d/.git/fushi-dist/lock" -maxdepth 0 -mmin -$STALE_MIN 2>/dev/null)" ] &&
      return 0
  done
  return 1
}

# An update is replacing the installed files now (cmd_lock turns a run
# down meanwhile); one older than UPDATE_STALE_MIN was killed.
updating() {
  [ -d "$W/update/lock" ] &&
    [ -n "$(find "$W/update/lock" -maxdepth 0 -mmin -$UPDATE_STALE_MIN 2>/dev/null)" ]
}

# <name> <text>: replaces $W/update/<name> whole (write, then rename).
update_note() {
  printf '%s\n' "$2" > "$W/update/.$1.new" && mv -f "$W/update/.$1.new" "$W/update/$1"
}

update_failed() {
  local why=$* ignored
  # A proxy line the shim could not read is the likely cause of a fetch
  # that fails: said with the failure.
  ignored=$(prepare_env_ignored)
  [ -z "$ignored" ] || why+=" (prepare.env: ignored $ignored, not KEY=value)"
  update_note error "$(date -u +%Y-%m-%dT%H:%M:%SZ) $why"
  echo "error: update: $why" >&2
  exit 1
}

# Runs <command...> for at most <seconds> in a process group of its own and
# returns its exit status, or 124 once it ran that long and was ended with
# everything it started (macOS has no `timeout`). Redirect the call; the
# command inherits.
limited() { # <seconds> <command...>
  local max=$1 pid t=0 winpid
  shift
  set -m
  "$@" &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$t" -ge "$max" ]; then
      if [ "$(os_kind)" = windows ]; then
        winpid=$(cat "/proc/$pid/winpid" 2>/dev/null) &&
          taskkill.exe //F //T //PID "$winpid" > /dev/null 2>&1
      fi
      kill -KILL -- "-$pid" 2>/dev/null
      kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 1
    t=$((t + 1))
  done
  wait "$pid" 2>/dev/null
}

# Fetches develop's worker files, checks them and installs them when they
# differ from what is installed. <force> 1 (the owner by hand) skips the
# request throttle.
#
# Never while a checkout is locked (slot_locked: busy, 75), and runs are
# turned down while it works (cmd_lock checks `updating`); the locks are
# looked at again right before the files change. Atomic per file: every new
# file is fetched and syntax-checked (bash -n), and the new shim must answer
# `hello` here, first; then each is renamed over the installed one. Any
# failure before the renames leaves every installed file as it was and
# says why in hello (`update_error=`).
do_update() { # <force>
  local u="$W/update" now checked tmp me
  mkdir -p "$u" || die "cannot create $u"
  if ! mkdir "$u/lock" 2>/dev/null; then
    if updating; then
      busy "another update is running"
    fi
    rm -rf "$u/lock"
    mkdir "$u/lock" 2>/dev/null || busy "another update is running"
  fi
  # The lock says whose it is: an update that outlived UPDATE_STALE_MIN and
  # was taken over must not remove its successor's lock on its way out, nor
  # replace anything after it.
  me="$$ $(date +%s) $RANDOM"
  echo "$me" > "$u/lock/owner"
  tmp=$(mktemp -d "$u/fetch.XXXXXX") || { update_unlock "$me"; die "no temp dir"; }
  # shellcheck disable=SC2064 # expanded now, on purpose
  trap "rm -rf '$tmp'; update_unlock '$me'" EXIT
  slot_locked && busy "a checkout is locked by a run; the scripts change between runs"
  now=$(date +%s)
  checked=$(head -1 "$u/checked" 2>/dev/null | tr -cd '0-9')
  if [ "$1" != 1 ] && [ -n "$checked" ] && [ $((now - checked)) -lt $UPDATE_EVERY_S ]; then
    echo "checked $((now - checked))s ago; scripts $(scripts_version_of "$W" "$W/files.txt")"
    return 0
  fi
  update_note checked "$now"
  # Only the trees of develop's tip, then the few files: a few MB. A
  # transfer that stalls for a minute is given up (macOS has no `timeout`).
  local repo="$tmp/repo"
  safe_git clone --quiet --bare --depth 1 --filter=blob:none --single-branch \
    --branch "$UPDATE_BRANCH" "$UPDATE_URL" "$repo" < /dev/null > "$tmp/git.log" 2>&1 ||
    update_failed "fetching $UPDATE_URL $UPDATE_BRANCH failed: $(tail -1 "$tmp/git.log" | tr -d '\r')"
  local commit
  commit=$(safe_git --git-dir="$repo" rev-parse --verify -q 'HEAD^{commit}' < /dev/null) ||
    update_failed "$UPDATE_BRANCH has no commit"
  mkdir "$tmp/new" || update_failed "no temp dir"
  safe_git --git-dir="$repo" show "$commit:$UPDATE_DIR/$UPDATE_MANIFEST" \
    > "$tmp/manifest" 2> "$tmp/git.log" < /dev/null ||
    update_failed "$UPDATE_BRANCH $commit has no $UPDATE_DIR/$UPDATE_MANIFEST"
  local entries src dest
  entries=$(manifest_entries "$tmp/manifest") ||
    update_failed "$UPDATE_MANIFEST at $commit lists something that is not a worker file"
  if ! grep -qx "worker_shim.sh shim" <<< "$entries" ||
     ! grep -qx "$UPDATE_MANIFEST files.txt" <<< "$entries"; then
    update_failed "$UPDATE_MANIFEST at $commit does not list the shim and itself"
  fi
  while read -r src dest; do
    safe_git --git-dir="$repo" show "$commit:$UPDATE_DIR/$src" > "$tmp/new/$dest" \
      2> "$tmp/git.log" < /dev/null ||
      update_failed "$commit has no $UPDATE_DIR/$src"
    case "$dest" in
      shim|*.sh)
        bash -n "$tmp/new/$dest" 2> "$tmp/syntax.log" ||
          update_failed "$src at $commit does not parse: $(head -1 "$tmp/syntax.log" | tr -d '\r')" ;;
    esac
  done <<< "$entries"
  local old new
  old=$(scripts_version_of "$W" "$W/files.txt")
  new=$(scripts_version_of "$tmp/new" "$tmp/new/files.txt")
  case $new in
    '' | invalid | unreadable) update_failed "the new worker files have no version ($new)" ;;
  esac
  if [ "$old" = "$new" ]; then
    rm -f "$u/error"
    update_note from "$commit"
    echo "current: scripts $new ($UPDATE_BRANCH $commit)"
    return 0
  fi
  # The new shim must answer `hello` on this machine before it replaces the
  # one every connection starts: parsing is not enough (a shim that dies at
  # start would lock the requester out until the owner reinstalls it).
  # Within UPDATE_SMOKE_MAX_S: one that hangs holds the update lock, which
  # turns every run down.
  limited "$UPDATE_SMOKE_MAX_S" env FUSHI_WORKER_HOME="$W" SSH_ORIGINAL_COMMAND=hello \
    bash "$tmp/new/shim" < /dev/null > "$tmp/smoke.log" 2>&1
  local smoke=$?
  if [ "$smoke" = 124 ]; then
    update_failed "the shim at $commit did not answer hello within ${UPDATE_SMOKE_MAX_S}s"
  fi
  if [ "$smoke" != 0 ] || ! grep -q '^scripts_version=' "$tmp/smoke.log"; then
    update_failed "the shim at $commit does not answer hello (exit $smoke): $(tail -1 "$tmp/smoke.log" | tr -d '\r')"
  fi
  slot_locked && busy "a checkout was locked meanwhile; the scripts change between runs"
  update_mine "$me" || busy "another update took over this one's lock"
  # The shim last but one and the list last: a failure in between leaves
  # the list naming the old set, so the version shows something is off.
  local order
  order=$(grep -v -e ' shim$' -e ' files\.txt$' <<< "$entries"
    grep -e ' shim$' <<< "$entries"
    grep -e ' files\.txt$' <<< "$entries")
  while read -r src dest; do
    [ -n "$dest" ] || continue
    mv -f "$tmp/new/$dest" "$W/$dest" || update_failed "could not replace $W/$dest"
  done <<< "$order"
  rm -f "$u/error"
  update_note from "$commit"
  echo "updated: scripts ${old:-none} -> $new ($UPDATE_BRANCH $commit)"
}

cmd_update() {
  [ $# -eq 0 ] || die "update takes no arguments (the source is fixed)"
  auto_update_on ||
    die "auto-update is off on this machine; its owner turns it on with worker_setup --auto-update"
  paused && busy "paused by the owner"
  do_update 0
}

if [ -z "${SSH_ORIGINAL_COMMAND+x}" ]; then
  mkdir -p "$W"
  case "${1:-}" in
    pause) touch "$W/pause"; echo "paused: new dist_test work is refused" ;;
    resume) rm -f "$W/pause"; echo "resumed" ;;
    status) cmd_hello ;;
    update) do_update 1 ;;
    *) echo "usage: bash $0 pause|resume|status|update" >&2; exit "$EX_REFUSED" ;;
  esac
  exit 0
fi

request=$SSH_ORIGINAL_COMMAND
case "$request" in
  git-receive-pack\ *) cmd_receive "$request" ;;
esac
# Plain words only: no quotes, globs or shell syntax reach any command.
grep -Eq '^[A-Za-z0-9_ ,.:=+-]+$' <<< "$request" ||
  die "rejected request"
read -r -a words <<< "$request"
verb=${words[0]:-}
args=("${words[@]:1}")
case "$verb" in
  hello) cmd_hello ${args[@]+"${args[@]}"} ;;
  lock) cmd_lock ${args[@]+"${args[@]}"} ;;
  prepare) cmd_prepare ${args[@]+"${args[@]}"} ;;
  run) cmd_run ${args[@]+"${args[@]}"} ;;
  analyze) cmd_analyze ${args[@]+"${args[@]}"} ;;
  build) cmd_build ${args[@]+"${args[@]}"} ;;
  kill) cmd_kill ${args[@]+"${args[@]}"} ;;
  finish) cmd_finish ${args[@]+"${args[@]}"} ;;
  update) cmd_update ${args[@]+"${args[@]}"} ;;
  as)
    # A step of the run that holds the lock: refused unless it still does.
    [ ${#args[@]} -ge 2 ] || die "usage: as <runId> <verb> ..."
    check_run_id "${args[0]}"
    as_run=${args[0]}
    rest=("${args[@]:2}")
    case "${args[1]}" in
      prepare) cmd_prepare ${rest[@]+"${rest[@]}"} ;;
      run) cmd_run ${rest[@]+"${rest[@]}"} ;;
      analyze) cmd_analyze ${rest[@]+"${rest[@]}"} ;;
      build) cmd_build ${rest[@]+"${rest[@]}"} ;;
      *) die "not allowed as a step: ${args[1]}" ;;
    esac
    ;;
  *) die "not allowed: $verb" ;;
esac
# Nothing below: `update` may have replaced this file while it ran.
exit
