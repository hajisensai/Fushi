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
if [[ "$repo" =~ ^project-(cargo|dart|flutter|npm|node|python|go|dotnet|cmake|gradle)-[0-9a-f]{32}$ ]]; then
  project=${BASH_REMATCH[1]}
  [[ "$dir" = . || "$dir" =~ ^[[:alnum:]_][[:alnum:]_.-]*(/[[:alnum:]_][[:alnum:]_.-]*)*$ ]] || refuse "bad package path"
  [ "$prepare" = - ] || refuse "unexpected preparation"
  case "$project:$verb" in
    cargo:test | cargo:check | cargo:clippy | dart:dart-test | dart:dart-analyze | \
    flutter:flutter-test | flutter:flutter-analyze | \
    go:go-test | go:go-vet | go:go-build | dotnet:dotnet-test | dotnet:dotnet-build | \
    cmake:cmake-test | cmake:cmake-build | gradle:gradle-test | gradle:gradle-check | \
    gradle:gradle-build | gradle:gradlew-test | gradle:gradlew-check | gradle:gradlew-build) ;;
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

# New project requests carry one of these portable, normalized argument lists.
# Empty or malformed option values and unrecognized flags are never forwarded.
go_args() {
  local arg seen_package= component='[A-Za-z0-9_][A-Za-z0-9_.-]*' selector='[A-Za-z0-9_./^$-]+'
  local packages="^(\.|\./\.\.\.|\./$component(/$component)*(/\.\.\.)?)$"
  for arg in "$@"; do
    if [[ "$arg" =~ $packages ]]; then seen_package=1; continue; fi
    [ -z "$seen_package" ] && [ "$verb" = go-test ] || return 1
    case "$arg" in
      -v | -short | -failfast) ;;
      -count=*) [[ "$arg" =~ ^-count=[1-9][0-9]*$ ]] || return 1; go_count=1 ;;
      -parallel=*) [[ "$arg" =~ ^-parallel=[1-9][0-9]*$ ]] || return 1 ;;
      -timeout=*) [[ "$arg" =~ ^-timeout=[1-9][0-9]*(ms|s|m|h)$ ]] || return 1 ;;
      -run=*) [[ "$arg" =~ ^-run=$selector$ && "$arg" != *..* ]] || return 1 ;;
      *) return 1 ;;
    esac
  done
}
dotnet_args() {
  local arg name='[A-Za-z0-9_][A-Za-z0-9_.-]*' filter='[A-Za-z0-9_.=~!-]+'
  local target="^($name/)*$name\.(csproj|vbproj|fsproj|sln|slnx)$"
  if [[ $# -gt 0 && "$1" =~ $target ]]; then dotnet_file=$1; shift; fi
  for arg in "$@"; do
    case "$arg" in
      --nologo | --configuration=Debug | --configuration=Release | \
      --verbosity=quiet | --verbosity=minimal | --verbosity=normal | \
      --verbosity=detailed | --verbosity=diagnostic) ;;
      --framework=*) [[ "$arg" =~ ^--framework=net[0-9]+\.[0-9]+$ ]] || return 1 ;;
      --filter=*) [[ "$verb" = dotnet-test && "$arg" =~ ^--filter=$filter$ ]] || return 1 ;;
      *) return 1 ;;
    esac
  done
}
gradle_args() {
  local arg task='[A-Za-z0-9_][A-Za-z0-9_.-]*' filter='[A-Za-z0-9_.*$]+'
  [[ "$#" -gt 0 && "$1" =~ ^:?($task:)*${verb#*-}$ && "$1" != *..* ]] || return 1
  shift
  for arg in "$@"; do
    case "$arg" in
      --stacktrace | --info | --warning-mode=all | --warning-mode=fail | \
      --warning-mode=summary | --warning-mode=none) ;;
      --tests=*) [[ "$verb" = *-test && "$arg" =~ ^--tests=$filter$ ]] || return 1 ;;
      *) return 1 ;;
    esac
  done
}
cmake_args() {
  local arg value lower selector='[A-Za-z0-9_./^$-]+'
  for arg in "$@"; do
    value=${arg#*=}
    case "$arg" in
      --config=Debug | --config=Release | --config=RelWithDebInfo | --config=MinSizeRel)
        configure_flags+=("-DCMAKE_BUILD_TYPE=$value")
        build_flags+=(--config "$value")
        test_flags+=(-C "$value") ;;
      --parallel=*)
        [[ "$value" =~ ^[1-9][0-9]*$ ]] || return 1
        build_flags+=(--parallel "$value")
        test_flags+=(--parallel "$value") ;;
      --target=*)
        [[ "$verb" = cmake-build && "$value" =~ ^[A-Za-z0-9_][A-Za-z0-9_.+-]*$ ]] || return 1
        lower=$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')
        case "$lower" in
          *..* | *install* | *package* | *deploy* | *publish* | *upload* | *release* | \
          *sign* | *push* | *clean* | test | run_tests) return 1 ;;
        esac
        build_flags+=(--target "$value") ;;
      *)
        [ "$verb" = cmake-test ] || return 1
        case "$arg" in
          --output-on-failure | --verbose | --no-tests=error) test_flags+=("$arg") ;;
          --tests-regex=*)
            [[ "$value" =~ ^$selector$ && "$value" != *..* ]] || return 1
            test_flags+=(--tests-regex "$value") ;;
          --timeout=*)
            [[ "$value" =~ ^[1-9][0-9]*$ ]] || return 1
            test_flags+=(--timeout "$value") ;;
          *) return 1 ;;
        esac ;;
    esac
  done
}

isolated=
case "$verb" in
  go-*)
    tool=go isolated=1 go_count=
    go_args "$@" || refuse "bad Go arguments" ;;
  dotnet-*)
    tool=dotnet isolated=1 dotnet_file=
    dotnet_args "$@" || refuse "bad .NET arguments" ;;
  gradle-* | gradlew-*)
    tool=gradle isolated=1
    [[ "$verb" != gradlew-* ]] || tool=java
    gradle_args "$@" || refuse "bad Gradle arguments" ;;
  cmake-*)
    tool=cmake isolated=1
    configure_flags=() build_flags=() test_flags=()
    cmake_args "$@" || refuse "bad CMake arguments" ;;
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
if [ -n "$isolated" ]; then
  seen=' '
  for arg in "$@"; do
    [[ "$arg" = -* && "$arg" != --tests=* ]] || continue
    key=${arg%%=*}
    [[ "$seen" != *" $key "* ]] || refuse "duplicate option"
    seen="$seen$key "
  done
fi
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
work_lock=
scratch=
pid=
drop() {
  [ -z "$scratch" ] || rm -rf -- "$scratch"
  [ -z "$work_lock" ] || rm -rf -- "$work_lock"
}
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
    work_lock=$lock
    break
  fi
done
[ -n "$work" ] || lack "every directory under $root is in use"

# Only established runners cache per-project state. New build profiles
# start with an empty tree, HOME and temporary directory, all removed together.
if [ -n "$isolated" ]; then
  scratch=$(mktemp -d "$work.run.XXXXXXXX") || lack "no private build directory"
  work="$scratch/src"
  # An anonymous snapshot contains ordinary files only. Check the actual
  # commit before any checkout or build tool follows a link.
  tree=$(git ls-tree -r "$commit") || lack "cannot list $commit"
  while read -r mode _; do
    case "$mode" in 100644 | 100755 | '') ;; *) lack "unsupported project tree" ;; esac
  done <<< "$tree"
fi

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
# Keep the worker's PATH entries, user configuration and mailbox out of
# anonymous builds. Only the directories of the selected tools and standard
# system binaries are needed. The test report reader is not on the job PATH.
# New directories are appended after earlier tool_dir entries (and ahead of
# the system fallback), so a secondary tool such as cc never shadows the
# primary tool's directory (e.g. MSYS2/MinGW64 cc beside another cmake).
tool_dir() {
  local bin dir
  bin=$(type -P "$1") || lack "$1"
  [[ "$bin" = /* ]] || lack "no absolute executable for $1"
  dir=${bin%/*}
  case ":$tool_extra:" in
    *":$dir:"*) ;;
    *) tool_extra="${tool_extra:+$tool_extra:}$dir" ;;
  esac
  tool_path="${tool_extra:+$tool_extra:}$tool_sys"
}

# Treat the wrapper JAR as part of the authorized project. Never execute the
# project's launcher script or pass caller-chosen JVM arguments. Accept a
# single official HTTPS distribution and no substitutions or path overrides.
wrapper_config() {
  local file=$1 key value line seen=' ' url=
  local official='^https\\?://(services|downloads)\.gradle\.org/distributions/gradle-[0-9]+(\.[0-9]+){1,2}-(all|bin)\.zip$'
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in '' | '#'* | '!'*) continue ;; esac
    [[ "$line" = *=* ]] || return 1
    key=${line%%=*}
    value=${line#*=}
    [[ "$seen" != *" $key "* ]] || return 1
    seen="$seen$key "
    case "$key" in
      distributionUrl) [[ "$value" =~ $official ]] || return 1; url=1 ;;
      distributionSha256Sum) [[ "$value" =~ ^[a-fA-F0-9]{64}$ ]] || return 1 ;;
      distributionBase | zipStoreBase) [ "$value" = GRADLE_USER_HOME ] || return 1 ;;
      distributionPath | zipStorePath) [ "$value" = wrapper/dists ] || return 1 ;;
      networkTimeout) [[ "$value" =~ ^[1-9][0-9]*$ ]] || return 1 ;;
      validateDistributionUrl) [ "$value" = true ] || return 1 ;;
      *) return 1 ;;
    esac
  done < "$file"
  [ -n "$url" ]
}

execution=()
if [ -n "$isolated" ]; then
  mkdir -p "$scratch/home" "$scratch/tmp" "$scratch/results" || lack "no project home"
  tool_sys=/usr/local/bin:/usr/bin:/bin
  tool_extra=
  tool_path=$tool_sys
  tool_dir "$tool"
  case "$project" in
    go)
      module=$cwd
      while [ "$module" != "$base" ] && [ ! -f "$module/go.mod" ]; do
        module=${module%/*}
      done
      [ -f "$module/go.mod" ] || lack "missing go.mod"
      ;;
    dotnet)
      if [ -n "$dotnet_file" ]; then
        [ -f "$cwd/$dotnet_file" ] || lack "missing .NET project"
      else
        match=
        for f in "$cwd"/*.{csproj,vbproj,fsproj,sln,slnx}; do
          if [ -f "$f" ]; then match=1; break; fi
        done
        [ -n "$match" ] || lack "missing .NET project"
      fi ;;
    cmake)
      [ -f "$cwd/CMakeLists.txt" ] || lack "missing CMakeLists.txt"
      tool_dir make
      for compiler in cc c++; do
        if type -P "$compiler" >/dev/null; then tool_dir "$compiler"; fi
      done
      [ "$verb" != cmake-test ] || tool_dir ctest
      ;;
    gradle)
      [ -f "$cwd/build.gradle" ] || [ -f "$cwd/build.gradle.kts" ] ||
        [ -f "$cwd/settings.gradle" ] || [ -f "$cwd/settings.gradle.kts" ] ||
        lack "missing Gradle project"
      tool_dir java
      tool_dir javac
      if [ "$tool" = java ]; then
        wrapper="$cwd/gradle/wrapper/gradle-wrapper"
        { [ -f "$cwd/gradlew" ] || [ -f "$cwd/gradlew.bat" ]; } &&
          [ -s "$wrapper.jar" ] && [ -f "$wrapper.properties" ] &&
          wrapper_config "$wrapper.properties" || lack "unsupported Gradle wrapper"
      fi
      if [ "$verb" = gradle-test ] || [ "$verb" = gradlew-test ]; then
        # Do not accept a report checked into the snapshot as fresh evidence.
        old=$(find "$work" -path '*/build/test-results/test/TEST-*.xml' -print -quit) ||
          lack "cannot check Gradle reports"
        [ -z "$old" ] || lack "pre-existing Gradle test report"
      fi ;;
  esac
  if [[ "$verb" = *-test ]]; then
    py_cmd=$(wp_python) || lack "Python 3 for test results"
    read -r -a py <<< "$py_cmd"
    reader=$("${py[@]}" -I -S -c 'import sys; print(sys.executable)' | tr -d '\r') ||
      lack "Python 3 for test results"
    [ -n "$reader" ] || lack "Python 3 for test results"
    if wp_windows && command -v cygpath > /dev/null 2>&1; then
      reader=$(cygpath -u "$reader" 2>/dev/null || printf '%s' "$reader")
    fi
  fi
  wp_win_env_args "$scratch/tmp"
  execution=(env -i ${wp_win_env[@]+"${wp_win_env[@]}"} "PATH=$tool_path"
    "HOME=$scratch/home" "TMPDIR=$scratch/tmp"
    FUSHI_HEAVY=off LANG=C.UTF-8 GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null)
  case "$project" in
    go) execution+=(GOTOOLCHAIN=local GOENV=off GOWORK=off) ;;
    dotnet) execution+=(DOTNET_CLI_UI_LANGUAGE=en-US DOTNET_CLI_TELEMETRY_OPTOUT=1
      DOTNET_CLI_USE_MSBUILD_SERVER=0 MSBUILDDISABLENODEREUSE=1) ;;
    gradle) execution+=("GRADLE_USER_HOME=$scratch/home/.gradle") ;;
  esac
elif [ -n "$project" ]; then
  mkdir -p "$work.home" "$work.tmp" || lack "no project home"
  wp_win_env_args "$work.tmp"
  execution=(env -i ${wp_win_env[@]+"${wp_win_env[@]}"} "PATH=$PATH"
    "HOME=$work.home" "TMPDIR=$work.tmp" FUSHI_HEAVY=off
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
run_in() { step ${execution[@]+"${execution[@]}"} bash -c 'cd "$1" && shift && unset OLDPWD && exec "$@"' _ "$@"; }

# Output of an authorized project is still ordinary data. Only the worker
# writes the test-count line, including when a project prints one itself.
isolated_step() {
  local code
  run_in "$cwd" "$@" > "$scratch/step.log" 2>&1
  code=$?
  [ -f "$scratch/step.log" ] && [ ! -L "$scratch/step.log" ] || return 1
  tr '\r' '\n' < "$scratch/step.log" | sed 's/^/| /' || return 1
  return "$code"
}

# The reporter is a literal owned by this worker, run with no project,
# environment or user imports. Incomplete evidence means local rechecking.
report_tests() {
  local parser count
  parser=$(cat <<'PY'
import json
import sys
from pathlib import Path
from xml.etree import ElementTree as xml

def go_tests():
    running, done, cached = set(), set(), set()
    passed = {}
    with open("step.log", encoding="utf-8", errors="replace") as log:
        for line in log:
            if not line.startswith("{"):
                continue
            event = json.loads(line)
            pkg, test = event.get("Package"), event.get("Test")
            action = event.get("Action")
            if action == "fail":
                return 0
            if not pkg:
                continue
            if not test:
                if action == "pass":
                    done.add(pkg)
                if action == "output" and "(cached)" in event.get("Output", ""):
                    cached.add(pkg)
                continue
            key = (pkg, test)
            if action == "run":
                running.add(key)
            if action in ("pass", "skip") and key in running:
                running.remove(key)
                if action == "pass":
                    passed[pkg] = passed.get(pkg, 0) + 1
    return sum(passed.get(pkg, 0) for pkg in done - cached) if not running else 0

def tag(node):
    return node.tag.rsplit("}", 1)[-1]

def cases(verb):
    if verb == "dotnet-test":
        paths = Path("results").rglob("*.trx")
    elif verb == "cmake-test":
        paths = [Path("results/ctest.xml")]
    else:
        paths = Path("src").glob("**/build/test-results/test/TEST-*.xml")
    passed = 0
    for path in paths:
        if path.is_symlink() or any(p.is_symlink() for p in path.parents) or not path.is_file():
            return 0
        root = xml.parse(path).getroot()
        if verb == "dotnet-test":
            if tag(root) != "TestRun":
                return 0
            for test in root.iter():
                if tag(test) != "UnitTestResult":
                    continue
                if test.get("outcome") not in ("Passed", "NotExecuted", "Skipped"):
                    return 0
                if test.get("outcome") == "Passed" and test.get("testName") and not any(
                        tag(c) == "InnerResults" for c in test):
                    passed += 1
        else:
            if tag(root) not in ("testsuite", "testsuites"):
                return 0
            for case in root.iter():
                if tag(case) != "testcase":
                    continue
                flags = {tag(child) for child in case}
                if flags & {"failure", "error"}:
                    return 0
                if case.get("name") and "skipped" not in flags and case.get(
                        "status", "run").lower() in ("run", "passed", "pass"):
                    passed += 1
    return passed

verb = sys.argv[1]
print(go_tests() if verb == "go-test" else cases(verb), end="")
PY
)
  if ! run_in "$scratch" env MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' \
      "$reader" -I -S -c "$parser" "$verb" > "$scratch/count" ||
      ! count=$(<"$scratch/count") || [[ ! "$count" =~ ^[0-9]+$ ]]; then
    echo 'guest: test report unreadable, requesting local verification' >&2
    count=0
  fi
  printf '::fushi-guest tests:: %s %s\n' "$verb" "$count"
}

isolated_run() {
  case "$project" in
    go)
      case "$verb" in
        go-test)
          [ -n "$go_count" ] || set -- -count=1 "$@"
          isolated_step go test -json "$@" ;;
        # An output directory would build only main packages. Go's null
        # destination compiles libraries as well, without keeping binaries.
        go-build) isolated_step go build -o /dev/null "$@" ;;
        go-vet) isolated_step go vet "$@" ;;
      esac ;;
    dotnet)
      if [ "$verb" = dotnet-test ]; then
        set -- "$@" --logger trx --results-directory "$scratch/results"
      fi
      isolated_step dotnet "${verb#*-}" "$@" ;;
    cmake)
      isolated_step cmake -S . -B "$scratch/build" -G "Unix Makefiles" \
        ${configure_flags[@]+"${configure_flags[@]}"} || return $?
      isolated_step cmake --build "$scratch/build" ${build_flags[@]+"${build_flags[@]}"} || return $?
      [ "$verb" = cmake-test ] || return 0
      isolated_step ctest --test-dir "$scratch/build" --output-junit "$scratch/results/ctest.xml" \
        ${test_flags[@]+"${test_flags[@]}"} ;;
    gradle)
      set -- --no-daemon --no-build-cache --rerun-tasks "$@"
      if [ "$tool" = java ]; then
        isolated_step java -classpath "$wrapper.jar" org.gradle.wrapper.GradleWrapperMain "$@"
      else
        isolated_step gradle "$@"
      fi ;;
  esac
}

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
      run_in "$work" env MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' node -e '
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
if [ -n "$isolated" ]; then
  isolated_run "$@"
  rc=$?
  if [[ "$verb" = *-test && "$rc" = 0 ]]; then report_tests; fi
else
  step --merge-stderr ${execution[@]+"${execution[@]}"} \
    bash -c 'cd "$1" && shift && unset OLDPWD && exec "$@"' _ "$cwd" "$@"
  rc=$?
fi
drop
wp_work_end "$state" "$rc"
wp_exit "$rc"
