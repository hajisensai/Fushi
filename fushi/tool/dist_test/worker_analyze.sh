#!/usr/bin/env bash
# dist_test worker: one analyze job of this checkout (tool/heavy.dart's
# offload, tool/dist_test.dart --analyze): the analyzer that was typed, run
# from the package directory it was typed in, over the paths it was given
# (dist_plan.dart DistAnalyze).
#   bash fushi/tool/dist_test/worker_analyze.sh [--[no-]fatal-infos] [--[no-]fatal-warnings]
# stdin: the line `<flutter|dart> <fushi|packages/<name>>`, then one path per
# line relative to the checkout root, inside fushi/ or packages/<name>/
# (none: that directory itself). Every path must exist and match the pattern
# below (kDistAnalyzeRepoPathPattern); nothing else is accepted. Each path is
# passed to the analyzer relative to the directory it runs in
# (distAnalyzeRelative), so its output reads as it does on the machine that
# asked. stdout and the exit code are the analyzer's (once the analyze has
# started, its last stdout line is `::fushi-dist exit:: <nonce> <code>[ <fields>]`,
# worker_proc.sh wp_exit); its stderr joins its
# stdout in order, as on a terminal: on a red run flutter analyze says its
# verdict (`N issues found.`) on stderr, and the asking machine hears only
# stdout as the work's output -- the worker's stderr is its diagnostics
# (sched_remote_ssh.dart). 2026-12-02 a part of a split analyze run on
# self-mac came back with its issue but without that line, so it counted as
# no verdict (heavy_analyze_split.dart heavyAnalyzePartConcluded).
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
root="$(cd .. && pwd)"
state="$root/.git/fushi-dist"
mkdir -p "$state"

for a in "$@"; do
  case "$a" in
    --fatal-infos|--no-fatal-infos|--fatal-warnings|--no-fatal-warnings) ;;
    *) echo "error: rejected analyze option '$a'" >&2; exit 2 ;;
  esac
done

head_re='^(flutter|dart) (fushi|packages/[a-z0-9_]+)$'
path_re='^(fushi|packages/[a-z0-9_]+)(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$'
header=
IFS= read -r header || true
header=${header%$'\r'}
if ! grep -Eq "$head_re" <<< "$header"; then
  echo "error: rejected analyze request '$header' (want '<flutter|dart> <fushi|packages/<name>>' first)" >&2
  exit 2
fi
tool=${header%% *}
dir=${header#* }
if [ ! -f "$root/$dir/pubspec.yaml" ]; then
  echo "error: no package at '$dir'" >&2
  exit 2
fi
# The way from $dir back to the checkout root (distAnalyzeRelative).
up=
rest=$dir
while [ -n "$rest" ]; do
  up="../$up"
  case "$rest" in */*) rest=${rest#*/} ;; *) rest= ;; esac
done

app=no
[ "$dir" = fushi ] && app=yes
paths=()
while IFS= read -r f || [ -n "$f" ]; do
  f=${f%$'\r'}
  [ -z "$f" ] && continue
  if ! grep -Eq "$path_re" <<< "$f"; then
    echo "error: rejected path '$f'" >&2
    exit 2
  fi
  if [ ! -e "$root/$f" ]; then
    echo "error: no such path '$f'" >&2
    exit 2
  fi
  case "$f" in fushi|fushi/*) app=yes ;; esac
  if [ "$f" = "$dir" ]; then
    paths+=(".")
  elif [ "${f#"$dir"/}" != "$f" ]; then
    paths+=("${f#"$dir"/}")
  else
    paths+=("$up$f")
  fi
done

# The holder record and the heartbeat of the checkout lock, as in
# worker_run.sh (worker_proc.sh).
pid=
trap '[ -n "$pid" ] && wp_kill "$pid"; wp_work_end "$state"; wp_exit 143' TERM INT HUP
wp_work_begin "$state" analyze

dart_bin="$(dirname "$(command -v flutter)")/dart"
if [ "$app" = yes ]; then
  # The app's pubspec.yaml lists the Flutter GPU shader bundles
  # (build/shaderbundles/, untracked hook output) as assets and analyze runs
  # no build hook: build them with the app's own hook first, its output on
  # stderr so stdout stays the analyzer's (tool/gen_shader_bundles.dart).
  wp_spawn "$dart_bin" tool/gen_shader_bundles.dart >&2 < /dev/null
  pid=$wp_child
  wp_holder "$state" analyze "$pid"
  wp_wait "$pid"
  gen=$?
  wp_reap "$pid"
  if [ "$gen" -ne 0 ]; then
    echo "error: tool/gen_shader_bundles.dart failed (exit $gen)" >&2
    wp_work_end "$state"
    wp_exit "$gen"
  fi
fi

cd "$root/$dir" || { wp_work_end "$state" 2; wp_exit 2; }
# In two steps, the fushi_lints plugin after the analyzer
# (tool/test_flow/analyze_two_step.dart: half the memory). This script is
# develop's copy and the checkout is any commit: one from before
# tool/analyze.dart runs the analyzer as typed.
two_step=()
if [ -f "$root/fushi/tool/analyze.dart" ]; then
  two_step=("$dart_bin" "$root/fushi/tool/analyze.dart" --)
fi
if [ "$tool" = flutter ]; then
  wp_spawn --merge-stderr ${two_step[@]+"${two_step[@]}"} flutter analyze --no-pub "$@" ${paths[@]+"${paths[@]}"} < /dev/null
else
  wp_spawn --merge-stderr ${two_step[@]+"${two_step[@]}"} "$dart_bin" analyze "$@" ${paths[@]+"${paths[@]}"} < /dev/null
fi
pid=$wp_child
wp_holder "$state" analyze "$pid"
wp_wait "$pid"
rc=$?
wp_reap "$pid"
wp_work_end "$state" "$rc"
wp_exit "$rc"
