#!/usr/bin/env bash
# dist_test worker: one whole native test suite of this checkout, for
# tool/rust_test.sh / tool/cpp_test.sh / `cargo test` of a machine that has
# better things to do than compile.
#   bash fushi/tool/dist_test/worker_native.sh shards <crate> [options]
#   bash fushi/tool/dist_test/worker_native.sh cargo  <crate> [options]
#   bash fushi/tool/dist_test/worker_native.sh ctest  <crate>
# Crate and options are held to the same as tool/sched/sched_work.dart
# SchedNativeWork; anything else is refused (exit 2). stdout is the suite's
# log, the exit code the suite's (its last stdout line is
# `::fushi-dist exit:: <nonce> <code>[ <fields>]`, worker_proc.sh wp_exit).
# Exit 78: part of the toolchain is missing, nothing ran (the coordinator
# tries another machine; it is not a red suite).
set -uo pipefail
# The worker scripts' directory and the checkout to work on, as in
# worker_build.sh.
WD=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "${DIST_CHECKOUT:-$WD/../../..}" || { echo "error: no checkout ${DIST_CHECKOUT:-}" >&2; exit 2; }
DIST_CHECKOUT=$(pwd)
export DIST_CHECKOUT
# shellcheck source=worker_proc.sh
. "$WD/worker_proc.sh"
state="$(git rev-parse --absolute-git-dir)/fushi-dist"
mkdir -p "$state"

refuse() { echo "error: $*" >&2; exit 2; }
lack() { echo "toolchain: $*" >&2; exit 78; }

suite=${1:-}
crate=${2:-}
[ $# -ge 2 ] || refuse "usage: worker_native.sh <shards|cargo|ctest> <crate> [options]"
shift 2
grep -Eq '^[a-z0-9_]+$' <<< "$crate" || refuse "bad crate '$crate'"
[ -d "native/$crate" ] || refuse "no crate at native/$crate"
for o in "$@"; do
  grep -Eq '^(--release|--locked|--lib|--tests|--profile=(quick|release)|--features=[a-z0-9_,]+)$' <<< "$o" ||
    refuse "rejected option '$o'"
done

case "$suite" in
  shards)
    # rust_test.sh takes an option and its value as two words.
    args=()
    for o in "$@"; do
      case "$o" in
        --features=*|--profile=*) args+=("${o%%=*}" "${o#*=}") ;;
        *) refuse "rejected option '$o'" ;;
      esac
    done
    command -v cargo > /dev/null 2>&1 || lack "cargo"
    run=(bash tool/rust_test.sh "$crate" ${args[@]+"${args[@]}"}) ;;
  cargo)
    command -v cargo > /dev/null 2>&1 || lack "cargo"
    cd "native/$crate" || exit 2
    run=(cargo test "$@") ;;
  ctest)
    [ "$crate" = fushidicts ] && [ $# -eq 0 ] || refuse "no ctest suite '$crate $*'"
    command -v cmake > /dev/null 2>&1 || lack "cmake"
    if [ "$(uname -s)" = Linux ] && [ -z "${CXX:-}" ]; then
      # C++23 std::expected (native/fushidicts/tests/run_all.sh).
      for v in 15 14; do
        if command -v "g++-$v" > /dev/null 2>&1; then
          export CC="gcc-$v" CXX="g++-$v"
          break
        fi
      done
      major=$("${CXX:-g++}" -dumpversion 2>/dev/null | cut -d. -f1)
      [ "${major:-0}" -ge 14 ] || lack "g++ 14 or later"
    fi
    export FUSHI_TEST_BUILD_DIR="$state/ctest"
    run=(bash "$DIST_CHECKOUT/native/fushidicts/tests/run_all.sh") ;;
  *) refuse "bad suite '$suite'" ;;
esac

# This is the scheduler's far end: what runs here asks no scheduler.
export FUSHI_HEAVY=off

# The holder record and the heartbeat of the checkout lock, as in
# worker_run.sh (worker_proc.sh).
pid=
trap '[ -n "$pid" ] && wp_kill "$pid"; wp_work_end "$state"; wp_exit 143' TERM INT HUP
wp_work_begin "$state" native
wp_spawn --merge-stderr "${run[@]}" < /dev/null
pid=$wp_child
wp_holder "$state" native "$pid"
wp_wait "$pid"
rc=$?
wp_reap "$pid"
wp_work_end "$state" "$rc"
wp_exit "$rc"
