#!/usr/bin/env bash
# dist_test worker: check the run's snapshot out and get the checkout ready
# for `flutter test --no-pub`.
#   worker_prepare.sh <commit>     (DIST_TENURE: the run the lock is for)
#   worker_prepare.sh              (a scheduler of generation 30 or before,
#                                   which checked the snapshot out itself)
#   worker_prepare.sh --missing
# Run over ssh by the scheduler (sched_remote_ssh.dart) or the shim's
# `prepare` (docs/specs/2026-10-24-distributed-unit-tests.md §2). Each step
# after the checkout is keyed by a content hash under .git/fushi-dist/ and
# skipped when unchanged.
#
# The whole script runs under worker_watch.sh (it starts itself there), the
# checkout first among its phases: tied to the ssh session that asked for
# it, killed with its process group once a phase makes no progress for its
# stall limit or runs past its ceiling, and the checkout lock gets its
# heartbeat only while there is progress. The watch is the checkout's holder
# from its first command on, so a lock taken with handover never goes to
# another run while the work tree changes (2026-12-04, review of #4872: the
# checkout ran before the watch, with nothing alive on record for up to 15
# minutes). Every phase below names itself and its limits with `phase`.
set -euo pipefail
# The worker scripts' directory (installed: ~/.fushi-worker, the official
# develop's copies, worker_files.txt; in a checkout: fushi/tool/dist_test) and
# the checkout to work on: DIST_CHECKOUT (the shim / scheduler sets it), else
# the checkout this copy sits in. Never a snapshot's own scripts: the
# scheduler's protocol (heartbeat, holder, peaks, process groups) must not
# depend on which commit a run pushed.
WD=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=worker_proc.sh
. "$WD/worker_proc.sh"

# `worker_prepare.sh --missing`: what this script needs that the machine
# lacks, comma-separated, empty when nothing (the shim's hello and the
# scheduler's probe of a trusted worker report it as `prepare_missing`; the
# scheduler gives such a machine no work and says why, instead of sending it
# prepares that fail -- 2026-12-02: wight-win, no python, failed every
# prepare at "vendored binaries"). Python: tool/vendored_binaries.py and
# tool/native_crates.py below, on every platform, found by wp_python
# (worker_proc.sh: python3, python or Windows' `py -3`).
prepare_missing() {
  local -a miss=()
  wp_python > /dev/null || miss+=(python)
  # bash < 4.4 under set -u calls an empty array unbound: count first.
  [ ${#miss[@]} -gt 0 ] || { echo; return 0; }
  local IFS=,
  echo "${miss[*]}"
}
if [ "${1:-}" = --missing ]; then
  prepare_missing
  exit 0
fi
# The Python every phase below runs (`py -3` is two words: an array).
py_cmd=$(wp_python) || {
  echo "error: no Python 3 on this worker (tried python3, python, py -3)" >&2
  exit 3
}
read -r -a py <<< "$py_cmd"
cd "${DIST_CHECKOUT:-$WD/../../..}" || { echo "error: no checkout ${DIST_CHECKOUT:-}" >&2; exit 2; }
DIST_CHECKOUT=$(pwd)
export DIST_CHECKOUT

commit=${1:-}
if [ -n "$commit" ] && ! grep -Eq '^[0-9a-f]{40}$' <<< "$commit"; then
  echo "error: usage: worker_prepare.sh [<commit>] (got '$commit')" >&2
  exit 2
fi

state=.git/fushi-dist
mkdir -p "$state"
if [ -z "${DIST_WATCH_PHASE:-}" ]; then
  # The watch writes the step's exit line (worker_watch.sh finish): it gets
  # the nonce worker_proc.sh took out of this script's environment; the
  # prepare it runs never does.
  [ -z "$WP_EXIT_NONCE" ] || export DIST_EXIT_NONCE="$WP_EXIT_NONCE"
  exec bash "$WD/worker_watch.sh" "$state" prepare \
    bash "$WD/worker_prepare.sh" ${commit:+"$commit"}
fi

# phase <name> <stall seconds> <ceiling seconds>: what comes next, how long
# it may go without progress (output or CPU time) and how long in all.
phase() {
  printf '%s %s %s\n' "$2" "$3" "$1" > "$DIST_WATCH_PHASE.new"
  mv -f "$DIST_WATCH_PHASE.new" "$DIST_WATCH_PHASE"
  echo "==> $1"
}

# The snapshot onto the work tree. Its failure is no failure of the
# snapshot's dependencies: exit 2, as a refused step. DIST_CHECKOUT_MAX: the
# ceiling (900 s) for an owner whose disk is slow.
# No commit: the caller checked it out already (generation 30 or before).
if [ -n "$commit" ]; then
  phase checkout 300 "${DIST_CHECKOUT_MAX:-900}"
  if ! { git checkout -q --detach --force "$commit" &&
         git clean -qfd -e 'native/*/prebuilt/' -e 'native/*/target/'; }; then
    echo "error: checkout $commit failed" >&2
    exit 2
  fi
fi

# `flutter --version` downloads the Dart SDK / engine artifacts of a freshly
# switched SDK: a network step like pub get.
phase "flutter sdk" 300 1800
want=$(sed -n 's/.*"flutter": *"\([^"]*\)".*/\1/p' fushi/.fvmrc)
have=$(flutter --version | sed -n 's/^Flutter \([^ ]*\).*/\1/p' | sed -n 1p)
if [ "$want" != "$have" ]; then
  echo "error: this worker runs Flutter '$have', fushi/.fvmrc pins '$want'" >&2
  exit 3
fi

# Housekeeping of this checkout's objects here, not inside the next push:
# receive-pack's auto gc runs after the ref report and before the push
# returns, printing nothing, and the coordinator kills a push that is silent
# for two minutes (sched_worker_config.dart kDistPushStall). This script comes with
# the snapshot, so it also reaches workers whose shim predates that setting.
git config receive.autogc false
phase "git gc --auto" 600 1800
git gc --auto --quiet || echo "warning: git gc --auto failed (exit $?)" >&2
# Flutter's per-configuration build caches, which `git clean` keeps and
# Flutter only adds to: the most recent few stay (worker_cache.sh
# flutter-caches; 2026-12-02 they had grown to 13 GB on one checkout).
phase "flutter caches" 300 900
bash "$WD/worker_cache.sh" flutter-caches fushi
# The asset bundle `flutter test` leaves there is of the snapshot before.
bash "$WD/worker_cache.sh" bundles "$state"

# Patched pub packages + the Flutter SDK entry, every prepare and before pub
# get. The root pubspec overrides the patched packages with paths under
# .dart_tool/fushi_patched/, links fushi/tool/patched_pub.dart points at
# content-addressed copies outside the shared pub cache (keyed by package,
# version and patch content), so another slot's snapshot with a different
# patch set gets its own copies instead of rewriting this one's. It also puts
# back pub-cache packages an older snapshot's apply-patches.sh overwrote. The
# SDK works the same way (fushi/tool/flutter_sdk_store.dart): an entry per
# patch set, built once per machine, never the installed SDK patched in place;
# everything after this runs on the entry (wp_use_sdk_entry).
phase "patches (patched packages + Flutter SDK entry)" 300 1800
bash ci/apply-patches.sh
wp_use_sdk_entry "$DIST_CHECKOUT" || exit 2

# Dependencies: pub get + one tiny test run, which builds the native-asset
# hooks (sqlite3, pdfium download) while prepareEnv (proxy) is still set; the
# batches then run against the warm hook cache. The key covers the patch
# content (ci/patches) too: a patched package is a path dependency, and the
# warmed hooks are kept per dependency set.
pub_key=$(git ls-files -s -- ':(glob)**/pubspec.yaml' ':(glob)**/pubspec.lock' \
  ci/patches ci/apply-patches.sh fushi/tool/patched_pub.dart \
  fushi/tool/flutter_sdk_store.dart fushi/tool/test_flow/flutter_sdk_paths.dart \
  fushi/tool/test_flow/said_lock.dart fushi/tool/test_flow/self_program.dart \
  fushi/tool/test_flow/sha256_hex.dart | git hash-object --stdin)
deps_changed=
if [ "$(cat "$state/pub.key" 2>/dev/null || true)" != "$pub_key" ]; then
  phase "pub get" 300 1800
  (cd fushi && flutter pub get --enforce-lockfile)
  # Packages outside the workspace resolution (the analyzer plugin's gate and
  # tests run from its own package_config); their lockfiles are in pub_key.
  bash tool/pub_get_standalone.sh --enforce-lockfile
  deps_changed=1
else
  phase "dependencies unchanged" 300 600
fi
# fushi/lib/i18n/strings.g.dart is not tracked and `git clean` (no -x) keeps
# the previous snapshot's copy: regenerate on every prepare. gen_i18n.dart is
# stamped on the json / lockfile / SDK and the output's own hash, so an
# unchanged snapshot costs a hash, a changed one a fresh slang + format.
phase "i18n (fushi/tool/gen_i18n.dart)" 300 900
"$(dirname "$(command -v flutter)")/dart" fushi/tool/gen_i18n.dart
# The hook outputs under .dart_tool/hooks_runner are kept per hook input, so
# a checkout that goes back to dependencies it warmed before (two runs taking
# turns batch by batch, worker_slot.sh) finds them there: worker_cache.sh
# remembers which dependency keys were warmed and runs the test only for a
# new one.
# Its output stays in the log: it is the progress the watch counts, and what
# a run that hangs there (2026-11-29, a machine with 3.4 GB of memory) leaves
# to look at.
if [ -n "$deps_changed" ]; then
  phase "warm native-asset hooks" 300 1200
  bash "$WD/worker_cache.sh" warm "$state" "$pub_key" \
    sh -c 'cd fushi && flutter test --no-pub test/tools/test_file_shards_test.dart'
  echo "$pub_key" > "$state/pub.key"
fi

# Prebuilt third-party binaries are not in git (tool/vendored_binaries.json);
# many unit tests read them (libmpv archives, FFmpegKit AAR / xcframeworks,
# LunaHook, libplacebo). Files that already match cost one sha256 pass; misses
# come from the per-user cache shared by every slot on this machine, else the
# release (prepareEnv's proxy applies). Runs before the Windows early exit.
phase "vendored binaries" 300 3600
"${py[@]}" tool/vendored_binaries.py fetch

# Native hard dependencies of this host: what `flutter test` loads (the Rust
# crates and the C++ dictionary engine fushidicts, registry host_test_lib) and what
# `flutter build <host>` refuses to build without (native/crates.json via
# tool/native_crates.py `list --host-local` -- the same list and the same source
# key as tool/native_libs.ps1 / tool/bootstrap.sh), keyed by the crate's source
# key in this snapshot. A crate that fails to build fails the prepare step.
case "$(uname -s)" in
  Darwin) host=macos ;;
  Linux) host=linux ;;
  MINGW*|MSYS*) host=windows ;;
  *) echo "error: unsupported worker OS $(uname -s)" >&2; exit 3 ;;
esac
native_crates="$("${py[@]}" tool/native_crates.py list --host-local "$host" | tr '\n' ' ')"
# A crate's registry `test_features` (fushi_fsrs: `raw_sql`, the raw SQL channel
# that fushi_engine / fushi tests use to poke the database; release builds leave
# it out) are part of the key (`key --features`), so a library built without
# them (an older worker state) is rebuilt. The key covers the crate directory
# and the sources it pulls in from outside it (registry external_sources:
# fushi_music compiles native/fushi_compute/src/legacy_text.rs in, BUG-4988).
# The features reach the build script through the variables `build-env` derives
# from the crate name (one NAME=VALUE per line, values carry no whitespace).
native_key() {
  build_env="$("${py[@]}" tool/native_crates.py build-env "$1")"
  key="$("${py[@]}" tool/native_crates.py key "$1" --features)"
}
# Each library set is kept under its key (worker_cache.sh): two runs that
# take turns on this checkout batch by batch (worker_slot.sh) with different
# crate trees copy their set back instead of building it on every turn.
case "$(uname -s)" in
  Darwin) plat=macos ;;
  Linux) plat=linux-x64 ;;
  MINGW*|MSYS*)
    # A Windows worker runs this under Git Bash; tool/native_libs.ps1 keeps
    # its own per-crate stamps (and copies from a sibling checkout, e.g. the
    # first slot, when the source tree matches). This checkout's per-key
    # cache (worker_cache.sh) goes first: the library sets come back with
    # their stamps, and native_libs.ps1 then finds them current.
    plat=windows-x64
    for crate in $native_crates; do
      native_key "$crate"
      bash "$WD/worker_cache.sh" native-restore "$state" "$crate" "$key" "$plat" || true
    done
    phase "native libraries (tool/native_libs.ps1)" 600 5400
    powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
      -File tool/native_libs.ps1
    for crate in $native_crates; do
      native_key "$crate"
      bash "$WD/worker_cache.sh" native-store "$state" "$crate" "$key" "$plat"
    done
    echo "==> ready (this script: ${SECONDS}s; the rest of the step is checkout and ssh)"
    exit 0 ;;
esac
# Missing from this checkout's cache: a secondary slot (DIST_NATIVE_PEER = the
# primary checkout, prepared first) copies a set built from the same source
# tree, else the crate is built here.
for crate in $native_crates; do
  # A first build of a crate goes on for a long time, compiling and printing
  # all the way; the last link step is silent but busy.
  phase "native/$crate" 600 5400
  native_key "$crate"
  script="$("${py[@]}" tool/native_crates.py get "$crate" "build.$host")"
  # shellcheck disable=SC2086
  bash "$WD/worker_cache.sh" native "$state" "$crate" "$key" "$plat" \
    "${DIST_NATIVE_PEER:-}" \
    env $build_env bash -c \
    'echo "    build native/$1${3:+ ($3)}" &&
      bash "native/$1/$2"' build "$crate" "$script" "$(printf '%s' "$build_env" | tr '\n' ' ')"
done
echo "==> ready (this script: ${SECONDS}s; the rest of the step is checkout and ssh)"
