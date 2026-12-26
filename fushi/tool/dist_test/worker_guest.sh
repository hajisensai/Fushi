#!/usr/bin/env bash
# dist_test worker: one registered command in a checkout of another repository
# (tool/test_flow/heavy_commands.dart kHeavyGuestRepos), whose snapshot the
# scheduler has pushed into this slot's object store.
#   worker_guest.sh <repo> <commit> <dir|.> <prepare.mjs[,...]|-> <verb> [args]
# The slot's own checkout is not touched. The other repository's lives in
# ~/.fushi-dist/guest/<repo>/w<n>, and stays there with its target/ and what
# its prepare scripts fetched, so the next run with the same Cargo.lock only
# compiles what changed. One run at a time uses one of them.
# stdout and the exit code belong to the tool (worker_proc.sh wp_exit).
# Exit 78: something it needs is missing here, the command did not run (the
# scheduler tries another machine; it is no red).
set -uo pipefail
WD=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "${DIST_CHECKOUT:-$WD/../../..}" || { echo "error: no checkout ${DIST_CHECKOUT:-}" >&2; exit 2; }
DIST_CHECKOUT=$(pwd)
export DIST_CHECKOUT
# shellcheck source=worker_proc.sh
. "$WD/worker_proc.sh"
git_dir=$(git rev-parse --absolute-git-dir)
state="$git_dir/fushi-dist"
mkdir -p "$state"

refuse() { echo "error: $*" >&2; exit 2; }

[ $# -ge 5 ] || refuse "usage: worker_guest.sh <repo> <commit> <dir|.> <prepare|-> <verb> [args]"
repo=$1 commit=$2 dir=$3 prepare=$4 verb=$5
shift 5
inside() { # a path in the snapshot
  grep -Eq '^[A-Za-z0-9_.][A-Za-z0-9_./-]*$' <<< "$1" && ! grep -Eq '(^|/)\.\.(/|$)' <<< "$1"
}
grep -Eq '^[a-z0-9-]+$' <<< "$repo" || refuse "bad repository '$repo'"
grep -Eq '^[0-9a-f]{40,64}$' <<< "$commit" || refuse "bad commit '$commit'"
inside "$dir" || refuse "bad directory '$dir'"
case "$verb" in
  test | clippy | check | build) tool=cargo ;;
  dart-test | dart-analyze)
    tool=dart
    [ "$prepare" = - ] || refuse "unexpected preparation"
    for arg in "$@"; do
      case "$verb:$arg" in
        dart-test:--chain-stack-traces | dart-test:--no-chain-stack-traces | dart-test:--fail-fast | dart-test:--run-skipped | dart-test:--no-color) ;;
        dart-analyze:--fatal-infos | dart-analyze:--fatal-warnings | dart-analyze:--no-fatal-warnings) ;;
        *) inside "$arg" || { [ "$verb" = dart-test ] && [[ "$arg" =~ ^(-j|--concurrency=)[1-9][0-9]*$ ]]; } || refuse "bad Dart argument" ;;
      esac
    done ;;
  npm-verify)
    tool=npm
    [ "$dir" = . ] && [ "$prepare" = - ] && [ $# = 0 ] || refuse "unexpected npm arguments" ;;
  *) refuse "bad verb '$verb'" ;;
esac
scripts=()
[ "$prepare" = - ] || IFS=, read -r -a scripts <<< "$prepare"
for s in ${scripts[@]+"${scripts[@]}"}; do inside "$s" || refuse "bad script '$s'"; done

command -v "$tool" > /dev/null 2>&1 || { echo "toolchain: $tool" >&2; exit 78; }
if [ "$prepare" != - ] || [ "$tool" = npm ]; then
  command -v node > /dev/null 2>&1 || { echo "toolchain: node" >&2; exit 78; }
fi

export FUSHI_HEAVY=off
root="$HOME/.fushi-dist/guest/$repo"
work=
pid=
drop() { [ -z "$work" ] || rm -rf "$work.lock"; }
trap '[ -n "$pid" ] && wp_kill "$pid"; drop; wp_work_end "$state"; wp_exit 143' TERM INT HUP
wp_work_begin "$state" guest

# Nothing ran: no exit line, so 78 is what the scheduler sees.
lack() {
  echo "toolchain: $*" >&2
  drop
  wp_work_end "$state"
  exit 78
}

step() { # runs "$@" as the work's child
  wp_spawn "$@" < /dev/null
  pid=$wp_child
  wp_holder "$state" guest "$pid"
  wp_wait "$pid"
  local rc=$?
  wp_reap "$pid"
  pid=
  return $rc
}

# The first directory no live run has. A lock is a directory with its owner's
# pid and start; one that a dead run left is taken over.
mkdir -p "$root" || lack "no room at $root"
for n in 1 2 3 4 5 6 7 8; do
  lock="$root/w$n.lock"
  if [ -d "$lock" ] && read -r hp hs 2> /dev/null < "$lock/owner" && ! wp_alive_as "$hp" "$hs"; then
    rm -rf "$lock"
  fi
  if mkdir "$lock" 2> /dev/null; then
    echo "$$ $(wp_start $$)" > "$lock/owner"
    work="$root/w$n"
    break
  fi
done
[ -n "$work" ] || lack "every directory under $root is in use"

# Its tree, by an index of its own. What is ignored stays: target/, the
# fetched files.
mkdir -p "$work"
rm -f "$work.index.lock"
(
  cd "$work" || exit 1
  export GIT_DIR="$git_dir" GIT_WORK_TREE="$work" GIT_INDEX_FILE="$work.index"
  { git read-tree --reset -u "$commit" ||
      { rm -f "$work.index" && git read-tree --reset -u "$commit"; }; } &&
    git checkout-index --all --force --quiet &&
    if [ "$tool" = cargo ]; then git clean -ffdq; else git clean -ffdxq; fi
) || lack "cannot check out $commit of $repo in $work"

# A directory in the snapshot can be a symlink. Never use one that
# resolves outside this operation's checkout.
base=$(cd "$work" && pwd -P) || lack "missing checkout"
cwd=$(cd "$work/$dir" && pwd -P) || lack "missing package"
case "$cwd/" in "$base/"*) ;; *) lack "package outside the checkout" ;; esac
run_in() { step bash -c 'cd "$1" && shift && exec "$@"' _ "$@"; }

case "$tool" in
  cargo)
    key="$(rustc -vV 2> /dev/null | cksum) $(cksum < "$work/Cargo.lock" 2> /dev/null)"
    if [ "$(cat "$work.key" 2> /dev/null)" != "$key" ]; then
      rm -rf "$work/target"
      echo "$key" > "$work.key"
    fi
    for s in ${scripts[@]+"${scripts[@]}"}; do
      echo "== node $s" >&2
      run_in "$work" node "$s" >&2 || lack "node $s failed"
    done
    set -- cargo "$verb" "$@" ;;
  dart)
    run_in "$work" dart pub get >&2 || lack "dart pub get failed"
    if [ "$verb" = dart-test ]; then
      set -- dart test --reporter=expanded "$@"
    else
      set -- dart analyze "$@"
    fi ;;
  npm)
    run_in "$work" npm ci --ignore-scripts --no-audit --no-fund >&2 || lack "npm ci failed"
    set -- npm run verify ;;
esac
echo "== $* ($repo $commit, $(uname -s))"
run_in "$cwd" "$@" 2>&1
rc=$?
drop
wp_work_end "$state" "$rc"
wp_exit "$rc"
