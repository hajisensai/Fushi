#!/usr/bin/env bash
# dist_test worker: run one batch.
#   bash fushi/tool/dist_test/worker_run.sh <concurrency|0> [flutter test args...]
#   bash fushi/tool/dist_test/worker_run.sh itest
# Test files arrive one per line on stdin; each must look like
# test/<...>_test.dart (integration_test/<...>_test.dart in itest mode) and
# exist, nothing else is accepted. stdout is the `flutter test --reporter json`
# event stream, the exit code is flutter's; once the batch has started, the
# last stdout line is `::fushi-dist exit:: <nonce> <code>[ <fields>]`
# (worker_proc.sh wp_exit): a batch its sampler ended past its memory ceiling
# says so there (`over-cap=`), whatever flutter's own code (BUG-5993).
#
# Two options are this script's own, taken off before the runner starts
# (they reach it through any shim as plain `--name[=value]` options):
#   --fushi-package=<name>  the batch is packages/<name>'s suites; a pure Dart
#                           package (no Flutter SDK dependency) runs under
#                           `dart test`, as on CI.
#   --coverage              each runner process writes lcov to a file here,
#                           which then goes out on stdout as one
#                           {"type":"fushiCoverage","lcov":"<base64>"} line
#                           (the coordinator merges them; nothing else of
#                           this machine's files leaves it).
#
# itest mode (macOS and Linux; Windows integration tests run on the
# coordinator's own machine through tool/run_windows_itest.ps1): the app is built once per
# checkout state from the generated entry (itest_entry.sh), then each file is
# one `flutter drive` launch of that binary, off-screen (FUSHI_TEST_HIDDEN),
# under a fresh data root (FUSHI_TEST_ROOT) so it never sees the owner's own
# Fushi data. stdout then carries one `{"type":"fushiItest",...}` line per
# file (exit code, wall time, base64 output tail), which the coordinator turns
# into events; drive's own output goes to stderr. A Linux worker has no
# desktop: each launch gets an X server (Xvfb) and a session bus of its own,
# which end with it. worker_shim.sh only ever
# passes a number here, so this mode is out of reach through the shim.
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
cd fushi || exit 2
# shellcheck source=worker_proc.sh
. "$WD/worker_proc.sh"
wp_use_sdk_entry "$DIST_CHECKOUT" || exit 2
state="$(cd .. && pwd)/.git/fushi-dist"
mkdir -p "$state"

concurrency=$1
shift
pkg=
coverage=
own=()
for a in "$@"; do
  case "$a" in
    --fushi-package=*) pkg=${a#--fushi-package=} ;;
    --coverage) coverage=1 ;;
    *) own+=("$a") ;;
  esac
done
set -- ${own[@]+"${own[@]}"}
itest=
if [ "$concurrency" = itest ]; then
  itest=1
  concurrency=0
  # What `flutter build` / `-d` call this platform, the app that build
  # leaves, and what a launch of it runs under.
  itest_under=()
  case "$(uname -s)" in
    Darwin)
      itest_os=macos
      itest_app=build/macos/Build/Products/Debug/fushi.app ;;
    Linux)
      itest_os=linux
      case "$(uname -m)" in aarch64|arm64) itest_arch=arm64 ;; *) itest_arch=x64 ;; esac
      itest_app=build/linux/$itest_arch/debug/bundle/fushi
      for t in xvfb-run dbus-run-session; do
        command -v "$t" > /dev/null || {
          echo "toolchain: no $t on this worker, which integration tests need" >&2
          exit 78
        }
      done
      itest_under=(env -u WAYLAND_DISPLAY GDK_BACKEND=x11
        xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session --) ;;
    *)
      echo "error: itest mode runs on macOS and Linux workers only" >&2
      exit 2 ;;
  esac
fi
case "$concurrency" in
  ''|*[!0-9]*) echo "error: bad concurrency '$concurrency'" >&2; exit 2 ;;
esac
path_re='^test/[A-Za-z0-9_./-]+_test\.dart$'
[ -n "$itest" ] && path_re='^integration_test/[A-Za-z0-9_./-]+_test\.dart$'
runner=flutter
if [ -n "$pkg" ]; then
  if [ -n "$itest" ] || ! grep -Eq '^[a-z0-9_]+$' <<< "$pkg" ||
     [ ! -f "../packages/$pkg/pubspec.yaml" ]; then
    echo "error: rejected package '$pkg'" >&2
    exit 2
  fi
  cd "../packages/$pkg" || exit 2
  grep -Eq '^[[:space:]]+sdk:[[:space:]]*flutter[[:space:]]*$' pubspec.yaml ||
    runner=dart
fi
if [ -n "$coverage" ] && { [ -n "$itest" ] || [ "$runner" = dart ]; }; then
  echo "error: --coverage is for flutter test batches only" >&2
  exit 2
fi

files=()
while IFS= read -r f || [ -n "$f" ]; do
  [ -z "$f" ] && continue
  case "$f" in
    *..*) echo "error: rejected test path '$f'" >&2; exit 2 ;;
  esac
  if ! grep -Eq "$path_re" <<< "$f"; then
    echo "error: rejected test path '$f'" >&2
    exit 2
  fi
  if [ ! -f "$f" ]; then
    echo "error: no such test file '$f'" >&2
    exit 2
  fi
  files+=("$f")
done
if [ "${#files[@]}" -eq 0 ]; then
  echo "error: empty batch" >&2
  exit 2
fi

windows=
case "$(uname -s)" in MINGW*|MSYS*) windows=1 ;; esac

pid=
# Per-batch temp root, removed whichever way the batch ends: every
# `flutter test` leaves a ~1 GB flutter_tools.* behind and suites leak their
# own temp dirs, which piled up to 30 GB under a worker account's system
# TMPDIR.
#
# It sits in the node's scratch directory, never in the checkout:
# flutter_tools writes the batch's whole-program kernel there (~450 MB; one per
# test FILE before BUG-7027, and twice each before BUG-6915, so a batch of 200
# files streamed 85-170 GB of throwaway data through it), and the
# suites' own SQLite files and fsyncs live there too. On self-linux, whose
# checkout disk is a virtual disk mounted with online discard, that stream
# held the disk at ~400 MB/s with ~150 ms per write, and fsync-heavy suites
# went from 4-6 s to 12-30 s (2026-12-08, BUG-5971).
#
# The scratch directory is the node's to declare, never guessed from
# TMPDIR / /tmp (BUG-5982): self-linux's /tmp is a 9.8 GB tmpfs with
# usrquota (systemd puts a per-user quota on it), and its kernels went past
# the quota -- `Disk quota exceeded` copying test.dart_NNN.dill, 14 suites
# failed to load. It is, in order: DIST_SCRATCH_DIR; the first line of
# ~/.fushi-dist/scratch-dir (the node owner's setting, for trusted and shim
# workers alike); else /var/tmp (on disk; a Linux tmpfs is refused below),
# on Windows the user's own %TEMP% (TMPDIR). Before every batch the
# directory must be on disk (not tmpfs / ramfs), have DIST_SCRATCH_MIN_MB
# (default 6144) free, and -- on a mount with user quotas -- be able to
# take that much for this account (an fallocate probe, metadata only on a
# disk filesystem). Short of any of these the batch is refused with an
# `error: scratch ...` line before it starts (the scheduler sends it
# elsewhere as a failure of this node), never left to fail inside a test.
#
# One directory per checkout (keyed by its path), private to this account
# and kept across batches. The scratch directory may be shared and the name
# is predictable, so a name found there is used only when it is a real
# directory (never a symlink: `find -P` reports a link as type l), owned by
# this uid, mode 700 -- in a sticky directory nobody else can then rename or
# replace it. If another account took the name first, a fresh mktemp
# directory is used and its path kept in <state>/batch-tmp-root for the next
# batches (checked the same way, and only while it is under the scratch
# directory still declared). Windows: %TEMP% is the user's own, which msys
# reports without POSIX modes, so only the type and the absence of a link
# are checked there.
tmp_root_ok() {
  [ -n "$1" ] && [ ! -L "$1" ] || return 1
  if [ -n "$windows" ]; then
    [ -d "$1" ]
  else
    [ -n "$(find "$1" -maxdepth 0 -type d -user "$(id -u)" -perm 700 2> /dev/null)" ]
  fi
}
scratch_refuse() { echo "error: scratch $*" >&2; exit 2; }
if [ -n "${DIST_SCRATCH_DIR:-}" ]; then
  sys_tmp=$DIST_SCRATCH_DIR
  scratch_from=DIST_SCRATCH_DIR
elif [ -s "$HOME/.fushi-dist/scratch-dir" ]; then
  sys_tmp=$(sed -n 1p "$HOME/.fushi-dist/scratch-dir")
  sys_tmp=${sys_tmp%$'\r'}
  scratch_from="$HOME/.fushi-dist/scratch-dir"
elif [ -n "$windows" ]; then
  sys_tmp=${TMPDIR:-/tmp}
  scratch_from=TMPDIR
else
  sys_tmp=/var/tmp
  scratch_from=default
fi
sys_tmp=${sys_tmp%/}
[ -n "$sys_tmp" ] && [ -d "$sys_tmp" ] ||
  scratch_refuse "directory '$sys_tmp' ($scratch_from) does not exist"
scratch_need=${DIST_SCRATCH_MIN_MB:-6144}
case "$scratch_need" in
  ''|*[!0-9]*) scratch_refuse "bad DIST_SCRATCH_MIN_MB '$scratch_need'" ;;
esac
if [ "$(uname -s)" = Linux ]; then
  case "$(stat -f -c %T "$sys_tmp" 2> /dev/null)" in
    tmpfs|ramfs)
      scratch_refuse "directory $sys_tmp ($scratch_from) is on $(stat -f -c %T "$sys_tmp"): RAM, and systemd puts a per-user quota on it; name a directory on disk in ~/.fushi-dist/scratch-dir" ;;
  esac
fi
scratch_free=$(df -Pk "$sys_tmp" 2> /dev/null | awk 'NR == 2 { print int($4 / 1024) }')
case "$scratch_free" in
  ''|*[!0-9]*) scratch_refuse "directory $sys_tmp ($scratch_from): free space unreadable" ;;
esac
[ "$scratch_free" -ge "$scratch_need" ] ||
  scratch_refuse "directory $sys_tmp ($scratch_from) has $scratch_free MB free, a batch needs $scratch_need MB (DIST_SCRATCH_MIN_MB)"
tmp_root=$(cat "$state/batch-tmp-root" 2> /dev/null)
case "$tmp_root" in
  "$sys_tmp"/fushi-dist-*) ;;
  *) tmp_root= ;;
esac
if ! tmp_root_ok "$tmp_root"; then
  tmp_root="$sys_tmp/fushi-dist-$(id -u)-$(printf '%s' "$DIST_CHECKOUT" | cksum | cut -d' ' -f1)"
  mkdir -m 700 "$tmp_root" 2> /dev/null
  if ! tmp_root_ok "$tmp_root"; then
    tmp_root=$(mktemp -d "$sys_tmp/fushi-dist-$(id -u)-XXXXXXXX") &&
      tmp_root_ok "$tmp_root" ||
      scratch_refuse "no private temp root under $sys_tmp ($scratch_from)"
  fi
  echo "$tmp_root" > "$state/batch-tmp-root"
fi
# A per-user quota is not in df: where the mount has one, ask the
# filesystem for the space as this account.
if [ "$(uname -s)" = Linux ] && command -v fallocate > /dev/null 2>&1 &&
   grep -Eq '(^|,)(usr|u|grp|g|prj)?quota(,|$)' < <(findmnt -n -o OPTIONS -T "$sys_tmp" 2> /dev/null); then
  probe="$tmp_root/.space-probe.$$"
  if ! fallocate -l "${scratch_need}M" "$probe" 2> /dev/null; then
    rm -f "$probe"
    scratch_refuse "directory $sys_tmp ($scratch_from) cannot take $scratch_need MB for uid $(id -u) (quota)"
  fi
  rm -f "$probe"
fi
tmp="$tmp_root/tmp-$$"
tmp_made=
# Whether this batch's temp directory is still there, as the batch ends
# (BUG-5973: a batch's session directory under it vanished mid-run): says
# on stderr what is gone -- the checkout's temp root, the batch's TMPDIR, or
# only the stamp this script put in it (the TMPDIR was emptied).
batch_tmp_check() {
  [ -n "$tmp_made" ] || return 0
  if [ ! -d "$tmp_root" ]; then
    wp_report "$WP_TMP_GONE $tmp_root (the checkout's temp root)"
  elif [ ! -d "$tmp" ]; then
    wp_report "$WP_TMP_GONE $tmp (the batch's TMPDIR)"
  elif [ ! -f "$tmp/.fushi-batch" ]; then
    wp_report "$WP_TMP_GONE $tmp/.fushi-batch (the batch's TMPDIR was emptied)"
  fi
}
# worker_kill.sh, or the heartbeat once the ssh session is gone, stops this
# script; its trap takes the test tree down, so no further chunk / file
# starts (worker_proc.sh: the holder record and the lock's heartbeat).
trap '[ -n "$pid" ] && wp_kill "$pid"; batch_tmp_check; wp_work_end "$state"; wp_rm_tmp "$tmp"; wp_exit 143' TERM INT HUP
wp_work_begin "$state" run
# Only now, holding the checkout, may another batch's temp dirs go, and only
# those of batches that are gone (wp_sweep_dead: judged by the stamp each
# one carries, never by the name alone). An invocation that is turned away
# (lock lost, memory short, another work still on the checkout) has removed
# nothing; a batch that still runs keeps its directory whoever sweeps
# (BUG-5973). Each removal is said on stderr with the stamp it had.
wp_sweep_dead "$state" tmp- report
wp_sweep_dead "$tmp_root" tmp- report
mkdir -p "$tmp"
# The stamp the sweep judges this directory's owner by: this script, as the
# kernel knows it (wp_start), so a later process with the same pid is not it.
printf 'pid=%s start=%s started=%s\n' "$$" "$(wp_start $$)" "$(date +%s)" \
  > "$tmp/.fushi-batch"
tmp_made=1
export TMPDIR="$tmp"
if [ -n "$windows" ]; then
  # Dart reads TEMP / TMP on Windows.
  TEMP=$(cygpath -w "$tmp")
  TMP=$TEMP
  export TEMP TMP
fi

# This worker's own controls (DIST_CHECKOUT, DIST_TENURE, DIST_MEM_*, ...)
# stay out of the work: a suite that runs the worker scripts on a fake
# checkout (dist_shim_test, dist_worker_watch_test) inherited DIST_CHECKOUT
# and its scripts went to work on this real one instead -- removed this
# batch's TMPDIR and ended its holder, so the batch died with exit 143
# (2026-12-07, PR #5003 on self-mac).
unset_own=()
for v in $(compgen -e); do
  case "$v" in DIST_*) unset_own+=(-u "$v") ;; esac
done

# Runs "$@" in the background as the killable child (a process group of its
# own: wp_spawn) and waits for it; then ends whatever it left running.
run_child() {
  local status
  wp_spawn_batch env ${unset_own[@]+"${unset_own[@]}"} "$@" < /dev/null
  pid=$wp_child
  wp_holder "$state" run "$pid"
  wp_wait "$pid"
  status=$?
  wp_reap "$pid"
  return "$status"
}

rc=0
if [ -n "$itest" ]; then
  entry=integration_test/.dist/entry.dart
  app=$itest_app
  log="$tmp/itest.log"
  mkdir -p "$(dirname "$entry")"
  if ! bash tool/dist_test/itest_entry.sh > "$tmp/entry.new"; then
    batch_tmp_check
    wp_work_end "$state" 2
    wp_rm_tmp "$tmp"
    wp_exit 2
  fi
  cmp -s "$tmp/entry.new" "$entry" || cp "$tmp/entry.new" "$entry"
  # Built once per checkout state: the prepared commit plus the entry.
  stamp="$(git rev-parse HEAD) $(cksum < "$entry")"
  built=
  if [ "$(cat "$state/itest-built" 2>/dev/null)" != "$stamp" ]; then
    rm -f "$state/itest-built"
    echo "== building $app" >&2
    run_child flutter build "$itest_os" --debug --no-pub -t "$entry" > "$log" 2>&1
    status=$?
    cat "$log" >&2
    if [ "$status" -eq 0 ]; then
      echo "$stamp" > "$state/itest-built"
    else
      built="build failed (exit $status)"
    fi
  fi
  for f in "${files[@]}"; do
    # Ended past its memory ceiling: the rest is no verdict either.
    wp_over && break
    start=$(date +%s)
    if [ -n "$built" ]; then
      status=1
    else
      root="$tmp/itest-root"
      rm -rf "$root" && mkdir -p "$root"
      echo "== $f" >&2
      FUSHI_TEST_HIDDEN=1 FUSHI_TEST_ROOT="$root" \
        FUSHI_TEST_RUN_ID="dist-itest-$$" FUSHI_DIST_ITEST="$f" \
        run_child ${itest_under[@]+"${itest_under[@]}"} \
        flutter drive --no-pub -d "$itest_os" \
        --driver=test_driver/integration_test.dart -t "$entry" \
        "--use-application-binary=$app" > "$log" 2>&1
      status=$?
      cat "$log" >&2
    fi
    [ "$rc" -eq 0 ] && rc=$status
    # The app's progress lines (tests run / skipped) plus the end of output.
    tail=$({ grep -E '^(flutter: )?[0-9]+:[0-9]+ \+' "$log"; echo ...; tail -n 40 "$log"; } |
      base64 | tr -d '\n')
    printf '{"type":"fushiItest","path":"%s","exitCode":%d,"ms":%d,"tail":"%s"}\n' \
      "$f" "$status" "$(( ($(date +%s) - start) * 1000 ))" "$tail"
  done
else
  args=(test --reporter json)
  [ "$runner" = flutter ] && args+=(--no-pub)
  # Coverage: one suite at a time, or every suite started before the first
  # one's report is merged pays the whole collection cost again
  # (kDistCoverageConcurrency).
  [ -n "$coverage" ] && concurrency=1
  if [ "$concurrency" -gt 0 ]; then
    args+=("--concurrency=$concurrency")
  fi
  cov="$tmp/coverage.info"
  covarg=()
  if [ -n "$coverage" ]; then
    # flutter on Windows takes a Windows path.
    covpath=$cov
    [ -n "$windows" ] && covpath=$(cygpath -m "$cov")
    covarg=(--coverage "--coverage-path=$covpath")
  fi
  # Windows caps a command line at 32767 characters: a big batch runs as
  # several back-to-back processes, whose event streams the coordinator splits
  # again at each `start` event (as for its own local worker). The coordinator
  # sizes batch timeouts by the same count (kRemoteWindowsMaxCommandChars).
  max_chars=0
  [ -n "$windows" ] && max_chars=24000
  # Start index of each chunk in files (plain arrays: macOS ships bash 3.2).
  starts=(0)
  len=0
  for i in "${!files[@]}"; do
    f=${files[$i]}
    if [ "$max_chars" -gt 0 ] && [ "$len" -gt 0 ] &&
       [ $(( len + ${#f} + 1 )) -gt "$max_chars" ]; then
      starts+=("$i")
      len=0
    fi
    len=$(( len + ${#f} + 1 ))
  done
  starts+=("${#files[@]}")
  # What each suite looks at on the file system, for the coordinator's cache of
  # green suites: the checkout's own recorder, so that it and what reads its
  # lines are of one commit. It says nothing where it cannot record.
  recorder="$DIST_CHECKOUT/fushi/tool/test_flow/suite_reads.sh"
  reads=()
  runs=0
  if [ -z "$coverage" ] && [ -z "$windows" ] && [ -f "$recorder" ]; then
    mkdir "$tmp/suite_reads"
    while IFS= read -r line; do
      reads+=("$line")
    done < <(bash "$recorder" begin "$tmp/suite_reads" "$DIST_CHECKOUT" "$runner")
  fi
  for (( c = 0; c + 1 < ${#starts[@]}; c++ )); do
    # Ended past its memory ceiling: the rest is no verdict either.
    wp_over && break
    from=${starts[$c]}
    count=$(( ${starts[$((c + 1))]} - from ))
    rm -f "$cov"
    runs=$((runs + 1))
    run_child ${reads[@]+"${reads[@]}"} \
      "$runner" "${args[@]}" ${covarg[@]+"${covarg[@]}"} "$@" \
      "${files[@]:$from:$count}"
    status=$?
    [ "$rc" -eq 0 ] && rc=$status
    if [ -n "$coverage" ] && [ -s "$cov" ]; then
      printf '{"type":"fushiCoverage","lcov":"'
      base64 < "$cov" | tr -d '\n'
      printf '"}\n'
    fi
  done
  if [ "${#reads[@]}" -gt 0 ]; then
    if [ "$runner" = dart ]; then
      bash "$recorder" collect "$tmp/suite_reads" "$DIST_CHECKOUT" "$runs"
    else
      bash "$recorder" collect "$tmp/suite_reads" "$DIST_CHECKOUT"
    fi
  fi
fi
batch_tmp_check
wp_work_end "$state" "$rc"
wp_rm_tmp "$tmp"
wp_exit "$rc"
