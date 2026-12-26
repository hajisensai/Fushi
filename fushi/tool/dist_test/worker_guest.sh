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
inside() { # one relative path, including no newline or parent component
  [[ "$1" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*$ && ! "$1" =~ (^|/)\.\.(/|$) ]]
}
[[ "$commit" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || refuse "bad commit"
inside "$dir" || refuse "bad directory"
project=
if [[ "$repo" =~ ^project-(cargo|dart|flutter|npm|node|python)-[0-9a-f]{32}$ ]]; then
  project=${BASH_REMATCH[1]}
  [[ "$dir" = . || "$dir" =~ ^[[:alnum:]_][[:alnum:]_.-]*(/[[:alnum:]_][[:alnum:]_.-]*)*$ ]] || refuse "bad package path"
  [ "$prepare" = - ] || refuse "unexpected preparation"
  case "$project:$verb" in
    cargo:test | cargo:check | cargo:clippy | dart:dart-test | dart:dart-analyze | \
    flutter:flutter-test | flutter:flutter-analyze) ;;
    node:node-test | npm:npm-test | npm:npm-verify | python:python-unittest)
      [ "$dir" = . ] || refuse "root package required" ;;
    *) refuse "bad project operation" ;;
  esac
else
  case "$repo:$verb" in
    fushi-layout:test | fushi-layout:clippy | fushi-layout:check | fushi-layout:build | \
    fushi-subtitles:dart-test | fushi-subtitles:dart-analyze | fushi-moe:npm-verify) ;;
    *) refuse "unknown guest operation" ;;
  esac
fi

# Only the normalized selectors and harness options accepted by the Dart
# scheduler. Never pass through compiler arguments, target paths or a shell.
cargo_args() {
  local arg selector='[[:alnum:]_][[:alnum:]_-]*(::[[:alnum:]_-]+)*'
  local name='[[:alnum:]_][[:alnum:]_-]*' feature
  feature="$name(/$name)?"
  local platform='(^|=|/|,|_|-)(windows|win32|msvc|macos|ios|android)($|/|,|_|-)'
  for arg in "$@"; do
    shift
    [[ ! "$arg" =~ $platform ]] || return 1
    case "$arg" in
      --all | --all-targets | --bins | --examples | --keep-going | --lib | --locked | \
      --no-default-features | --quiet | --release | --tests | --verbose | --workspace | \
      -q | -r | -v | -vv) continue ;;
      --doc | --no-fail-fast) [ "$verb" = test ] || return 1; continue ;;
      --no-deps) [ "$verb" = clippy ] || return 1; continue ;;
      --)
        if [ "$verb" = clippy ]; then
          { [ $# = 2 ] && [ "$1" = -D ] && [ "$2" = warnings ]; } ||
            { [ $# = 1 ] && [ "$1" = -Dwarnings ]; }
          return $?
        fi
        [ "$verb" = test ] && [ $# -gt 0 ] || return 1
        for arg in "$@"; do
          case "$arg" in
            --nocapture | --no-capture | --exact | --show-output | --ignored | --include-ignored) ;;
            *) [[ "$arg" =~ ^($selector|--test-threads=[1-9][0-9]*|--skip=[[:alnum:]_:-]+)$ && ! "$arg" =~ $platform ]] || return 1 ;;
          esac
        done
        return 0 ;;
    esac
    if [ "$verb" = test ] && [[ "$arg" =~ ^$selector$ ]]; then continue; fi
    [[ "$arg" =~ ^--((test|package|exclude|bin|example)=$name|profile=(quick|dev|release|test)|features=$feature(,$feature)*|color=(auto|always|never))$ ]] || return 1
  done
}
unittest_args() {
  local arg discover=
  if [ "${1-}" = discover ]; then
    discover=1
    shift
    if [ "${1-}" = -s ]; then inside "${2-}" || return 1; shift 2; fi
  fi
  for arg in "$@"; do
    case "$arg" in
      -v | --verbose | -q | --quiet | -f | --failfast | -b | --buffer) ;;
      *) [ -z "$discover" ] && inside "$arg" &&
        [[ "$arg" =~ ^[A-Za-z_][A-Za-z_0-9]*(\.[A-Za-z_][A-Za-z_0-9]*)*$ || "$arg" = *.py ]] || return 1 ;;
    esac
  done
}

case "$verb" in
  test | clippy | check | build)
    tool=cargo
    [ -z "$project" ] || cargo_args "$@" || refuse "bad Cargo argument" ;;
  dart-test | dart-analyze | flutter-test | flutter-analyze)
    tool=${verb%-*}
    [ "$prepare" = - ] || refuse "unexpected preparation"
    for arg in "$@"; do
      case "$verb:$arg" in
        dart-test:--chain-stack-traces | dart-test:--no-chain-stack-traces | *-test:--fail-fast | dart-test:--run-skipped | dart-test:--no-color) ;;
        *-analyze:--fatal-infos | *-analyze:--fatal-warnings | *-analyze:--no-fatal-warnings) ;;
        flutter-*:--no-pub) ;;
        *)
          if [[ "$verb" = *-test && "$arg" =~ ^(-j|--concurrency=)[1-9][0-9]*$ ]]; then continue; fi
          inside "$arg" || refuse "bad package argument"
          if [ -n "$project" ] && [[ "$verb" = *-test ]]; then
            [[ "$arg" =~ ^(\./)?test(/|$) ]] || refuse "only unit tests"
          fi ;;
      esac
    done ;;
  npm-verify | npm-test)
    tool=npm
    [ "$dir" = . ] && [ "$prepare" = - ] && [ $# = 0 ] || refuse "unexpected npm arguments" ;;
  node-test)
    tool=node
    for arg in "$@"; do
      inside "$arg" && [[ "$arg" =~ \.[cm]?js$ ]] || refuse "bad Node test path"
    done ;;
  python-unittest)
    tool=python3
    unittest_args "$@" || refuse "bad unittest arguments" ;;
  *) refuse "bad verb" ;;
esac
scripts=()
[ "$prepare" = - ] || IFS=, read -r -a scripts <<< "$prepare"
for s in ${scripts[@]+"${scripts[@]}"}; do inside "$s" || refuse "bad script '$s'"; done

command -v "$tool" > /dev/null 2>&1 || { echo "toolchain: $tool" >&2; exit 78; }
if [ "$verb" = clippy ]; then
  command -v cargo-clippy > /dev/null 2>&1 || { echo "toolchain: cargo-clippy" >&2; exit 78; }
fi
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
    if [ "$project" = cargo ]; then
      git clean -ffdxq -e target/
    elif [ "$tool" = cargo ]; then
      git clean -ffdq
    else
      git clean -ffdxq
    fi
) || lack "cannot check out $commit of $repo in $work"

# A directory in the snapshot can be a symlink. Never use one that
# resolves outside this operation's checkout.
base=$(cd "$work" && pwd -P) || lack "missing checkout"
cwd=$(cd "$work/$dir" && pwd -P) || lack "missing package"
case "$cwd/" in "$base/"*) ;; *) lack "package outside the checkout" ;; esac
# A generic project gets no runner tokens, pub/npm configuration or HOME
# state of other projects. Tools themselves are provided by the worker.
execution=()
if [ -n "$project" ]; then
  mkdir -p "$work.home" "$work.tmp" || lack "no project home"
  execution=(env -i "PATH=$PATH" "HOME=$work.home" "TMPDIR=$work.tmp" FUSHI_HEAVY=off
    "RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup}" "LANG=${LANG:-C.UTF-8}")
  case "$tool" in
    cargo) marker=Cargo.toml ;;
    dart | flutter) marker=pubspec.yaml ;;
    npm | node) marker=package.json ;;
    python3) marker=pyproject.toml ;;
  esac
  for file in "$work/$marker" "$cwd/$marker"; do
    [ -f "$file" ] && [ ! -L "$file" ] || lack "missing project marker"
  done
fi
run_in() { step ${execution[@]+"${execution[@]}"} bash -c 'cd "$1" && shift && exec "$@"' _ "$@"; }

case "$tool" in
  cargo)
    lock_key=
    if [ -f "$work/Cargo.lock" ]; then lock_key=$(cksum < "$work/Cargo.lock"); fi
    key="$(rustc -vV 2> /dev/null | cksum) $lock_key"
    if [ "$(cat "$work.key" 2> /dev/null)" != "$key" ]; then
      rm -rf "$work/target"
      echo "$key" > "$work.key"
    fi
    for s in ${scripts[@]+"${scripts[@]}"}; do
      echo "== node $s" >&2
      run_in "$work" node "$s" >&2 || lack "node $s failed"
    done
    set -- cargo "$verb" "$@" ;;
  dart | flutter)
    pub_args=()
    if [ -n "$project" ] && [ -f "$work/pubspec.lock" ]; then pub_args+=(--enforce-lockfile); fi
    if [ "$tool" = flutter ]; then
      if [[ " $* " = *" --no-pub "* ]]; then
        [ -f "$work/pubspec.lock" ] || lack "missing pubspec.lock"
      else
        set -- --no-pub "$@"
      fi
    fi
    run_in "$work" "$tool" pub get ${pub_args[@]+"${pub_args[@]}"} >&2 || lack "$tool pub get failed"
    if [[ "$verb" = *-test ]]; then
      set -- "$tool" test --reporter=expanded "$@"
    else
      set -- "$tool" analyze "$@"
    fi ;;
  npm)
    task=${verb#npm-}
    if [ -n "$project" ]; then
      [ -f "$work/package-lock.json" ] && [ ! -L "$work/package-lock.json" ] || lack "missing package-lock.json"
      # Inspect the actual snapshot before npm can invoke a lifecycle script.
      # No shell syntax, secondary commands, pre/post hooks or custom flags.
      run_in "$work" node -e '
        const task = process.argv[1];
        const read = file => JSON.parse(require("fs").readFileSync(file, "utf8"));
        const pkg = read("package.json"), lock = read("package-lock.json");
        if (pkg.workspaces || pkg.os || pkg.cpu || ![2, 3].includes(lock.lockfileVersion) ||
            !lock.packages?.[""] || Object.entries(lock.packages).some(([key, dep]) =>
              key && (!dep.integrity || !dep.resolved?.startsWith("https://registry.npmjs.org/")))) process.exit(1);
        const scripts = pkg.scripts || {};
        const [node, test, ...paths] = String(scripts[task]).split(" ");
        if (node !== "node" || test !== "--test" || ("pre" + task) in scripts ||
            ("post" + task) in scripts || paths.some(p =>
              !/^[\w.][\w./-]*\.[cm]?js$/.test(p) || p.split("/").includes(".."))) process.exit(1);
      ' "$task" >&2 || lack "unsupported npm script"
    fi
    run_in "$work" npm ci --ignore-scripts --no-audit --no-fund >&2 || lack "npm ci failed"
    if [ -n "$project" ]; then set -- npm run --ignore-scripts "$task"; else set -- npm run verify; fi ;;
  node)
    set -- node --test --test-reporter=tap "$@" ;;
  python3)
    set -- python3 -E -S -m unittest "$@" ;;
esac
if [ -n "$project" ]; then
  echo "== $verb ($repo $commit, $(uname -s))"
else
  echo "== $* ($repo $commit, $(uname -s))"
fi
run_in "$cwd" "$@" 2>&1
rc=$?
drop
wp_work_end "$state" "$rc"
wp_exit "$rc"
