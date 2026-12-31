#!/usr/bin/env bash
# dist_test worker: compile check of this checkout, for tool/heavy.dart
# --check-only (tool/dist_test.dart --build).
#   bash fushi/tool/dist_test/worker_build.sh flutter <apk|appbundle|windows|macos> [options]
#   bash fushi/tool/dist_test/worker_build.sh gradle <task...> [-Ptarget-platform=...]
# Targets, options and tasks are checked against the same fixed lists as
# test_flow/dist_plan.dart (distBuildOf); anything else is refused (exit 2).
# Nothing built here leaves this machine: stdout is the build's log, the exit
# code the build's (once the build has started, its last stdout line is
# `::fushi-dist exit:: <nonce> <code>[ <fields>]`, worker_proc.sh wp_exit). Exit 78: part of the toolchain is missing, nothing was
# built (the coordinator tries another machine; it is not a red build).
#
# An Android build that stopped only because a dependency's download broke off
# goes on here, in the same checkout, up to MAX_RESUMES times (build_cut_off):
# what it had built stays, while a red sends the whole build to the
# coordinator's own machine from nothing (BUG-6987). Any other failure is red at
# once.
#
# An Android release build needs a signing key and the app's Rust libraries
# for every target ABI (app/build.gradle refuses to build without them). The
# libraries are built here (cached per crate source and ABI); the key is a
# throwaway one made here, so a compile check never needs the real one.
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
# shellcheck source=worker_proc.sh
. "$WD/worker_proc.sh"
wp_use_sdk_entry "$DIST_CHECKOUT" || exit 2
root=$(pwd)
# .git/fushi-dist in a worker checkout; also right in a git worktree.
state="$(git rev-parse --absolute-git-dir)/fushi-dist"
mkdir -p "$state"
EX_TOOLCHAIN=78
MAX_RESUMES=2

refuse() { echo "error: $*" >&2; exit 2; }
lack() { echo "toolchain: $*" >&2; exit "$EX_TOOLCHAIN"; }

windows=
case "$(uname -s)" in MINGW*|MSYS*) windows=1 ;; esac

tool=${1:-}
[ $# -gt 0 ] && shift
platforms=
release=
case "$tool" in
  flutter)
    target=${1:-}
    [ $# -gt 0 ] && shift
    case "$target" in
      apk|appbundle) need=android ;;
      windows) need=windows ;;
      macos) need=macos ;;
      *) refuse "bad build target '$target'" ;;
    esac
    mode=--release
    for a in "$@"; do
      case "$a" in
        --debug|--profile|--release) mode=$a ;;
        --tree-shake-icons|--no-tree-shake-icons) ;;
        --split-per-abi) [ "$target" = apk ] || refuse "rejected build option '$a'" ;;
        --target-platform=*)
          [ "$need" = android ] || refuse "rejected build option '$a'"
          platforms=${a#--target-platform=} ;;
        *) refuse "rejected build option '$a'" ;;
      esac
    done
    [ "$target" != macos ] || [ "$mode" = --debug ] ||
      refuse "macos builds are checked in --debug only"
    [ "$mode" = --release ] && release=1
    ;;
  gradle)
    need=android
    [ $# -gt 0 ] || refuse "usage: worker_build.sh gradle <task...>"
    for a in "$@"; do
      case "$a" in
        -Ptarget-platform=*) platforms=${a#-Ptarget-platform=} ;;
        *)
          grep -Eq '^(:app:)?(assemble|bundle)(Debug|Profile|Release)$' <<< "$a" ||
            refuse "rejected gradle task '$a'"
          case "$a" in *Release) release=1 ;; esac ;;
      esac
    done
    ;;
  *) refuse "usage: worker_build.sh flutter|gradle ..." ;;
esac
if [ -n "$platforms" ]; then
  grep -Eq '^android-(arm|arm64|x64)(,android-(arm|arm64|x64))*$' <<< "$platforms" ||
    refuse "rejected target platforms '$platforms'"
fi

# ---- toolchain ----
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

# A JDK's bin directory with keytool: JAVA_HOME, PATH, or Android Studio's.
jdk_bin() {
  local d
  for d in "${JAVA_HOME:+$JAVA_HOME/bin}" \
           "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin" \
           "/c/Program Files/Android/Android Studio/jbr/bin" \
           "$HOME/android-studio/jbr/bin"; do
    if [ -n "$d" ] && { [ -x "$d/keytool" ] || [ -x "$d/keytool.exe" ]; }; then
      echo "$d"
      return 0
    fi
  done
  command -v keytool > /dev/null 2>&1 && dirname "$(command -v keytool)"
}

case "$need" in
  windows)
    [ -n "$windows" ] || lack "a Windows build needs a Windows machine"
    vswhere="/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe"
    [ -x "$vswhere" ] &&
      [ -n "$("$vswhere" -latest -products '*' \
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 \
        -property installationPath 2>/dev/null)" ] ||
      lack "Visual Studio with the C++ desktop workload"
    # CMake reaches each plugin through a link in ephemeral/.plugin_symlinks
    # (junctions, see plugin_junctions.dart). On wight-win (2026-10-30) no
    # native program in the worker's ssh session could go through a symlink
    # or a junction; Git Bash could, since it resolves links itself. Every
    # build then died in CMake with 18 "not an existing directory" errors.
    # Make a junction here and go through it with cmd, as CMake would: a
    # machine that cannot is missing a capability, not building red.
    probe="$state/junction-probe"
    cmd.exe //c rmdir "$(cygpath -w "$probe")" > /dev/null 2>&1
    mkdir -p "$state/junction-probe-target" &&
      : > "$state/junction-probe-target/ok"
    cmd.exe //c mklink //J "$(cygpath -w "$probe")" \
      "$(cygpath -w "$state/junction-probe-target")" > /dev/null 2>&1 ||
      lack "this account cannot make junctions, which Windows builds with plugins need"
    # Relative to $state, from inside it: cmd takes no quotes from Git Bash
    # inside its command string, and the absolute path may hold spaces.
    followed=
    (cd "$state" &&
      cmd.exe //c "if exist junction-probe\\ok (exit 0) else (exit 1)") \
      > /dev/null 2>&1 && followed=1
    cmd.exe //c rmdir "$(cygpath -w "$probe")" > /dev/null 2>&1
    [ -n "$followed" ] ||
      lack "programs on this account cannot go through junctions, which Windows builds with plugins need"
    ;;
  macos)
    [ "$(uname -s)" = Darwin ] || lack "a macOS build needs a Mac"
    xcodebuild -version > /dev/null 2>&1 || lack "Xcode"
    command -v pod > /dev/null 2>&1 || lack "CocoaPods"
    ;;
  android)
    sdk=$(android_sdk) || lack "the Android SDK (ANDROID_HOME)"
    export ANDROID_HOME="$sdk"
    ndk_version=$(sed -n "s/^[[:space:]]*ndkVersion[[:space:]]*['\"]\([^'\"]*\)['\"].*/\1/p" \
      fushi/android/app/build.gradle | sed -n 1p)
    ndk="$sdk/ndk/$ndk_version"
    [ -n "$ndk_version" ] && [ -d "$ndk" ] || lack "Android NDK $ndk_version"
    cargo ndk --version > /dev/null 2>&1 || lack "cargo-ndk (cargo install cargo-ndk)"
    jdk=$(jdk_bin) || lack "a JDK (JAVA_HOME or Android Studio's)"
    [ -z "${JAVA_HOME:-}" ] && export JAVA_HOME="$(dirname "$jdk")"
    PATH="$jdk:$PATH"
    ;;
esac

# The holder record and the heartbeat of the checkout lock, as in
# worker_run.sh (worker_proc.sh).
pid=
trap '[ -n "$pid" ] && wp_kill "$pid"; wp_work_end "$state"; wp_exit 143' TERM INT HUP
wp_work_begin "$state" build

# Everything goes to a file, printed at the end: Gradle and the Flutter tool
# leave daemons behind that would inherit stdout and hold the ssh channel
# open forever.
log="$state/build.log"
: > "$log"
run_child() {
  local status
  wp_spawn "$@" >> "$log" 2>&1 < /dev/null
  pid=$wp_child
  wp_holder "$state" build "$pid"
  wp_wait "$pid"
  status=$?
  wp_reap "$pid" 2>> "$log"
  # Ended past its memory ceiling: no later step runs, the exit line says so.
  wp_over && finish "$status"
  return "$status"
}
finish() {
  if [ "$need" = android ]; then
    # The Gradle daemon would sit on the owner's memory for hours. From
    # $root: finish also runs from inside a step (run_child, ended past its
    # ceiling) whose cwd is fushi/ or fushi/android.
    if [ -n "$windows" ]; then
      (cd "$root/fushi/android" && cmd.exe //c gradlew.bat --stop) > /dev/null 2>&1
    else
      (cd "$root/fushi/android" && bash ./gradlew --stop) > /dev/null 2>&1
    fi
  fi
  wp_work_end "$state" "$1"
  cat "$log"
  wp_exit "$1"
}

# Whether the build whose output starts after line $1 of the log failed for
# nothing but downloads that broke off: every failure Gradle reports ("* What
# went wrong:" up to its "* Try:") is a resource it could not get, and none is
# an answer the repository gave -- a file that is not there ("Could not
# find"), a refusal (4xx, less 408 / 429). One failure of any other kind (a
# compile error next to it, --continue) and it is no such build.
build_cut_off() {
  tail -n "+$(($1 + 1))" "$log" | tr -d '\r' | awk '
    function close_one() {
      if (!open) return
      open = 0
      seen++
      if (cut && !said_no) cuts++
    }
    /^\* What went wrong:/ { close_one(); open = 1; cut = 0; said_no = 0; next }
    /^\* Try:/ { close_one(); next }
    !open { next }
    /> Could not get resource / || /> Could not (GET|HEAD) / { cut = 1 }
    /> Could not find / { said_no = 1 }
    /Received status code 4[0-9][0-9]/ && !/Received status code (408|429)/ { said_no = 1 }
    END { close_one(); exit !(seen > 0 && cuts == seen) }
  '
}

if [ "$need" = android ]; then
  # The Rust libraries app/build.gradle requires for each target ABI.
  abis=
  for p in $(printf '%s\n' "${platforms:-android-arm,android-arm64,android-x64}" | tr ',' ' '); do
    case "$p" in
      android-arm) abis="$abis armeabi-v7a" ;;
      android-arm64) abis="$abis arm64-v8a" ;;
      android-x64) abis="$abis x86_64" ;;
    esac
  done
  # The registry's non-optional Android Rust crates (native/crates.json, same list
  # as tool/native_libs.ps1 -Android); the source key folds in the registry's
  # external_sources (BUG-4988), same function as worker_prepare.sh.
  py_cmd=$(wp_python) || { echo "error: no Python 3 on this worker (tried python3, python, py -3)" >> "$log"; finish 3; }
  read -r -a py <<< "$py_cmd"
  android_crates="$("${py[@]}" tool/native_crates.py list --android-local | tr '\n' ' ')" || finish 3
  for crate in $android_crates; do
    key="$("${py[@]}" tool/native_crates.py key "$crate")$abis" || finish 3
    stamp="$state/android-$crate.key"
    have=1
    for abi in $abis; do
      [ -n "$(ls "native/$crate/prebuilt/android/$abi" 2>/dev/null)" ] || have=
    done
    if [ "$(cat "$stamp" 2>/dev/null || true)" = "$key" ] && [ -n "$have" ]; then
      echo "==> native/$crate (android:$abis) unchanged" >> "$log"
      continue
    fi
    echo "==> build native/$crate (android:$abis)" >> "$log"
    # shellcheck disable=SC2086 # the ABI list is split on purpose
    run_child bash "native/$crate/build_android_so.sh" "$ndk" $abis
    status=$?
    [ "$status" -eq 0 ] || finish "$status"
    echo "$key" > "$stamp"
  done
  if [ -n "$release" ]; then
    # A throwaway signing key; one already here that is not ours is left
    # alone.
    props=fushi/android/key.properties
    jks=fushi/android/dist-check.jks
    marker='# fushi dist_test throwaway key'
    if [ ! -f "$props" ] || grep -qF "$marker" "$props"; then
      if [ ! -f "$props" ] || [ ! -f "$jks" ]; then
        rm -f "$jks"
        pass=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')
        keytool -genkeypair -keystore "$jks" -storetype PKCS12 \
          -storepass "$pass" -keypass "$pass" -alias dist -keyalg RSA \
          -keysize 2048 -validity 10000 \
          -dname "CN=fushi dist_test throwaway key" >> "$log" 2>&1 ||
          lack "keytool could not make a throwaway key"
        printf '%s: a compile check only, never a release\nstoreFile=dist-check.jks\nstorePassword=%s\nkeyAlias=dist\nkeyPassword=%s\n' \
          "$marker" "$pass" "$pass" > "$props"
      fi
    fi
  fi
fi

links=fushi/windows/flutter/ephemeral/.plugin_symlinks
if [ "$need" = windows ]; then
  echo "==> plugin junctions" >> "$log"
  dart fushi/tool/dist_test/plugin_junctions.dart fushi >> "$log" 2>&1 ||
    finish 1
fi

case "$tool" in
  flutter)
    cd fushi || finish 1
    build=(flutter build "$target" --no-pub "$@") ;;
  gradle)
    # Gradle reads flutter.sdk (and the generated plugin settings) from what
    # the Flutter tool writes. Not --no-pub: the tool rewrites the plugin
    # registration (release mode: no dev_dependencies) only on a run that
    # does its pub step; worker_prepare.sh's pub get left the debug one,
    # which a release compile cannot build (integration_test missing).
    (cd fushi && flutter build apk --config-only) >> "$log" 2>&1 ||
      finish 1
    cd fushi/android || finish 1
    if [ -n "$windows" ]; then
      build=(cmd.exe //c gradlew.bat "$@")
    else
      build=(bash ./gradlew "$@")
    fi ;;
esac
resumes=0
while :; do
  from=$(wc -l < "$log")
  run_child "${build[@]}"
  status=$?
  [ "$status" -ne 0 ] && [ "$need" = android ] && build_cut_off "$from" || break
  if [ "$resumes" -ge "$MAX_RESUMES" ]; then
    echo "==> a download broke off again after $resumes resumes: given up" \
      "here; no compile error was seen" >> "$log"
    break
  fi
  resumes=$((resumes + 1))
  echo "==> the build stopped at a download that broke off, not at the code:" \
    "resuming it here ($resumes of $MAX_RESUMES)" >> "$log"
done
cd "$root" || true
if [ "$status" -ne 0 ] && [ "$need" = windows ]; then
  # The plugin links as Windows sees them (Git Bash resolves links itself, so
  # only cmd shows whether native programs like CMake can go through them).
  {
    echo "==> plugin links after the build"
    cmd.exe //c "chcp 65001 > nul & dir /AL $(cygpath -w "$links")" 2>&1 |
      grep '<' | sed -n '1,3p'
    for l in "$links"/*; do
      cmd.exe //c "if exist $(cygpath -w "$l")\\windows (exit 0) else (exit 1)" \
        > /dev/null 2>&1 &&
        echo "cmd can go through $(basename "$l")" ||
        echo "cmd cannot go through $(basename "$l")"
      break
    done
  } >> "$log" 2>&1
fi
finish "$status"
