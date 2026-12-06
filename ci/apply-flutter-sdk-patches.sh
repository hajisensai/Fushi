#!/usr/bin/env bash
set -euo pipefail

# Applies the Flutter SDK patches (ci/patches/flutter-sdk/<frameworkVersion>/)
# to the SDK in use: FLUTTER_ROOT, else the SDK of the `flutter` on PATH.
#
#   bash ci/apply-flutter-sdk-patches.sh   (ci/apply-patches.sh runs it; so do
#                                           bootstrap, setup_worktree.ps1, dist
#                                           prepare and every CI job)
#
# Layout: patches/flutter-sdk/<frameworkVersion>/*.patch, unified diffs
# relative to the SDK root (-p1), applied in name order. Two kinds:
#   * framework Dart (packages/flutter/...): compiled into the app snapshot, so
#     patching it here changes the shipped app without rebuilding the engine;
#   * the SDK launchers (bin/flutter.bat, bin/internal/shared.{bat,sh}): how
#     every `flutter` / `dart` on the machine manages this SDK (BUG-5789).
# Unlike pub-cache patches, a version mismatch is a hard failure: silently
# dropping a patch would resurrect what it fixes (BUG-2839: orphan semantics
# nodes desync the Windows AX bridge; BUG-5789: a git hook's GIT_DIR rewrites
# the SDK's version cache with another repository's commit).
#
# Patches only modify files the SDK tracks (no new or deleted files): the SDK
# is brought back to "its HEAD + this patch set" from git alone -- an empty set
# included (the last patch dropped, or the version directory emptied when
# bumping Flutter): a git SDK then goes back to its HEAD.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCHES_DIR="$SCRIPT_DIR/patches/flutter-sdk"

# Every git command below is about the SDK. Run from a git hook, a merge
# driver, `rebase --exec` or a `!` alias in a linked worktree, this script
# inherits git's repository-local variables (absolute GIT_DIR, GIT_WORK_TREE,
# GIT_INDEX_FILE, ...), and `git -C "$sdk_root"` does not override them: the
# rev-parse / cat-file / diff / checkout below would read -- and restore files
# in -- the caller's repository (BUG-5789, the class the SDK launchers' 0004
# patch and tool/git_hooks/git_env.sh close). So they are dropped first, by
# git's own list; without the list we stop rather than go on with them.
if ! git_local_vars="$(git rev-parse --local-env-vars)" || [[ -z "$git_local_vars" ]]; then
  echo "ERROR: 'git rev-parse --local-env-vars' failed; not touching the Flutter SDK with the caller's git variables." >&2
  exit 1
fi
# shellcheck disable=SC2086 # one variable name per word
unset $git_local_vars
unset git_local_vars

if [[ -n "${FLUTTER_ROOT:-}" ]]; then
  sdk_root="$FLUTTER_ROOT"
else
  flutter_bin="$(command -v flutter || true)"
  if [[ -z "$flutter_bin" ]]; then
    echo "ERROR: flutter-sdk patches present but flutter is not on PATH (set FLUTTER_ROOT)." >&2
    exit 1
  fi
  sdk_root="$(cd "$(dirname "$flutter_bin")/.." && pwd)"
fi
if command -v cygpath >/dev/null 2>&1; then
  sdk_root="$(cygpath -u "$sdk_root")"
fi
sdk_version=""
version_json="$sdk_root/bin/cache/flutter.version.json"
if [[ -f "$version_json" ]]; then
  sdk_version="$(sed -n 's/.*"frameworkVersion": *"\([^"]*\)".*/\1/p' "$version_json" | sed -n 1p)"
fi
if [[ -z "$sdk_version" ]] && [[ -f "$sdk_root/version" ]]; then
  sdk_version="$(tr -d '[:space:]' < "$sdk_root/version")"
fi
if [[ -z "$sdk_version" ]]; then
  # Not a patch mismatch: the SDK's version cache is gone (the launcher deletes
  # it when it decides the tool snapshot is stale and writes it back while
  # rebuilding; a rebuild cut short, or -- without the launcher patch below --
  # run from a git hook with GIT_DIR set, leaves it missing: BUG-5749).
  echo "ERROR: Flutter SDK version cache missing: $version_json. Rebuild it from a normal shell (not a git hook / merge driver): \"$sdk_root/bin/flutter\" --version -- then rerun." >&2
  exit 1
fi
echo "Flutter SDK: $sdk_root ($sdk_version)"
for ver_dir in "$PATCHES_DIR"/*/; do
  [[ -d "$ver_dir" ]] || continue # no version directory at all: an empty set
  ver="$(basename "$ver_dir")"
  if [[ "$ver" != "$sdk_version" ]]; then
    echo "ERROR: flutter-sdk/$ver patches do not match SDK $sdk_version; port or drop them when bumping Flutter." >&2
    exit 1
  fi
done
# The patch set, in name order; it may be empty (see the top). Arrays that
# may be empty are expanded as ${a[@]+"${a[@]}"}: bash before 4.4 (macOS
# /bin/bash) treats an empty "${a[@]}" as unbound under `set -u`.
ver_dir="$PATCHES_DIR/$sdk_version/"
patches=()
for patch_file in "$ver_dir"*.patch; do
  [[ -f "$patch_file" ]] && patches+=("$patch_file")
done

# The SDK files the patch set touches, each once, in first-seen order.
touched=()
if [[ ${#patches[@]} -gt 0 ]]; then
  while IFS= read -r rel; do
    touched+=("$rel")
  done < <(sed -n 's|^+++ b/\([^[:space:]]*\).*|\1|p' "${patches[@]}" | awk '!seen[$0]++')
  if grep -l '^--- /dev/null' "${patches[@]}" >/dev/null 2>&1 || grep -l '^+++ /dev/null' "${patches[@]}" >/dev/null 2>&1; then
    echo "ERROR: a flutter-sdk patch adds or deletes a file ($(grep -l -e '^--- /dev/null' -e '^+++ /dev/null' "${patches[@]}" | xargs -n1 basename | tr '\n' ' ')); patches may only modify files the SDK tracks." >&2
    exit 1
  fi
fi

# Writes LF text <src> to <dest> with the line endings <like> has now: CR LF
# when <like> has any CR (a Windows checkout), else LF. Dart does not care
# either way. Batch files (*.bat, *.cmd) are always written CR LF, whatever
# <like> has: cmd.exe misparses labels in an LF batch file, and <like> is the
# file being replaced, so an LF launcher would otherwise stay LF on every rerun.
# That happened on a dist worker (2026-12-03): shared.bat went LF, `CALL
# :do_ensure_engine_version` failed with "cannot find the batch label", and
# its `|| GOTO acquire_lock` retried forever -- every `flutter --version` hung
# and spun a core. The file is composed next to <dest> and renamed over it, so
# a process that opens it afterwards sees the old or the new file, never half
# of one. Not so a batch file already being executed: cmd.exe reopens it by
# path and reads on from its saved offset, so a `flutter.bat` / `shared.bat`
# running in another checkout at that moment continues at that offset of the
# new file (what upstream flutter.bat's "Chaining the call to 'dart' and
# 'exit' with an ampersand" note is about). Nothing here makes that safe; it
# is only kept rare: a file whose content is already the target is never
# rewritten, and the stamp below skips the whole step when the SDK is already
# in the target state.
# Returns 0 when <dest> changed, 1 when it already had that content.
is_batch() {
  case "$1" in *.bat|*.BAT|*.cmd|*.CMD) return 0 ;; *) return 1 ;; esac
}
put_like() {
  local src="$1" dest="$2" like="$3" tmp="$2.fushi-tmp.$$"
  # tr, not grep: Git for Windows' grep reads files in text mode and never
  # sees the CR.
  if is_batch "$dest" ||
     { [[ -f "$like" ]] && [[ "$(tr -dc '\r' < "$like" | wc -c)" -gt 0 ]]; }; then
    awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' "$src" > "$tmp"
  else
    cp "$src" "$tmp"
  fi
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
    rm -f "$tmp"
    return 1
  fi
  if [[ -f "$dest" ]]; then
    chmod --reference="$dest" "$tmp" 2>/dev/null || { [[ -x "$dest" ]] && chmod +x "$tmp"; } || true
  fi
  mv -f "$tmp" "$dest"
  return 0
}

# One SDK is shared by every checkout on the machine (all worktrees here,
# both slots of a dist_test worker), and branches carry different patch sets:
# a branch that adds a patch on top of 0001 leaves the SDK in a state where
# 0001 neither reverse- nor forward-applies. So a git SDK is brought to
# exactly "its HEAD + this checkout's patch set": every touched file is
# rebuilt from its HEAD blob plus the set in a scratch directory and put in
# place only when it differs; other files changed under packages/ or bin/ go
# back to HEAD. The stamp records the patch set and the resulting `git diff`,
# so an SDK already in that state (the common case) is left untouched --
# rewriting files under a test that is compiling in another checkout, or a
# launcher another `flutter` is executing, is what we must not do needlessly.
sdk_git=(git -C "$sdk_root" -c safe.directory='*' -c core.autocrlf=false)
if "${sdk_git[@]}" rev-parse --git-dir >/dev/null 2>&1; then
  mkdir -p "$sdk_root/bin/cache"
  stamp="$sdk_root/bin/cache/fushi-sdk-patches.stamp"
  lock="$sdk_root/bin/cache/fushi-sdk-patches.lock"
  scratch=""
  # Serialize checkouts patching the same SDK. A lock older than 10 minutes
  # belongs to a killed run (patching takes seconds).
  waited=0
  until mkdir "$lock" 2>/dev/null; do
    if [[ -n "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ]]; then
      rmdir "$lock" 2>/dev/null || true
      continue
    fi
    if [[ "$waited" -ge 600 ]]; then
      echo "ERROR: $lock held for 10 minutes; another checkout is patching this SDK." >&2
      exit 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
  trap 'rmdir "$lock" 2>/dev/null || true; [[ -z "$scratch" ]] || rm -rf "$scratch"' EXIT
  sdk_state() {
    local set_sum=none diff_sum
    if [[ ${#patches[@]} -gt 0 ]]; then
      set_sum="$(cat "${patches[@]}" | cksum)"
    fi
    diff_sum="$("${sdk_git[@]}" diff --no-ext-diff -- packages bin 2>/dev/null | tr -d '\r' | cksum)"
    # The diff above drops CRs, so it cannot see a touched batch file that went
    # LF (put_like); name such files, so that state is never "up to date" and
    # the rewrite below restores CR LF. A healthy SDK adds nothing here: its
    # state, and so every existing stamp, stays what it was.
    local lf_bat="" rel f lf cr
    for rel in ${touched[@]+"${touched[@]}"}; do
      f="$sdk_root/$rel"
      is_batch "$f" && [[ -f "$f" ]] || continue
      lf="$(tr -dc '\n' < "$f" | wc -c)"
      cr="$(tr -dc '\r' < "$f" | wc -c)"
      [[ "$lf" -le "$cr" ]] || lf_bat+=" $rel"
    done
    echo "$sdk_version set=$set_sum diff=$diff_sum${lf_bat:+ lf-batch:$lf_bat}"
  }
  if [[ "$(cat "$stamp" 2>/dev/null || true)" == "$(sdk_state)" ]]; then
    echo "Flutter SDK patches up to date (${#patches[@]} patch(es))."
  else
    rm -f "$stamp"
    scratch="$(mktemp -d)"
    for rel in ${touched[@]+"${touched[@]}"}; do
      if ! "${sdk_git[@]}" cat-file -e "HEAD:$rel" 2>/dev/null; then
        echo "ERROR: the flutter-sdk patches touch $rel, which $sdk_root HEAD does not track." >&2
        exit 1
      fi
      mkdir -p "$scratch/$(dirname "$rel")"
      "${sdk_git[@]}" show "HEAD:$rel" | tr -d '\r' > "$scratch/$rel"
    done
    for patch_file in ${patches[@]+"${patches[@]}"}; do
      name="flutter-sdk/$sdk_version/$(basename "$patch_file")"
      # -F 0 demands an exact context match (no fuzz, so GNU patch never writes
      # *.orig mismatch backups); patches are LF, so is the scratch copy.
      if ! patch -d "$scratch" -p1 -F 0 --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
        echo "ERROR: $name does not apply to $sdk_root HEAD (after the patches before it)." >&2
        exit 1
      fi
      echo "Patching $name ..."
      patch -d "$scratch" -p1 -F 0 -s -f < "$patch_file"
    done
    restore=()
    while IFS= read -r rel; do
      [[ -n "$rel" ]] || continue
      keep=""
      for t in ${touched[@]+"${touched[@]}"}; do [[ "$t" == "$rel" ]] && keep=1; done
      [[ -n "$keep" ]] || restore+=("$rel")
    done < <("${sdk_git[@]}" diff --name-only -- packages bin 2>/dev/null || true)
    if [[ ${#restore[@]} -gt 0 ]]; then
      echo "Restoring Flutter SDK files no patch touches to $sdk_root HEAD:"
      printf '  %s\n' "${restore[@]}"
      "${sdk_git[@]}" checkout -- "${restore[@]}"
    fi
    for rel in ${touched[@]+"${touched[@]}"}; do
      if put_like "$scratch/$rel" "$sdk_root/$rel" "$sdk_root/$rel"; then
        echo "  wrote $rel"
      fi
    done
    sdk_state > "$stamp"
  fi
  exit 0
fi

# Not a git checkout (no HEAD to rebuild from): patch in place, idempotently.
# The touched files are patched as LF copies and written back with their own
# line endings (put_like). Without a HEAD a dropped patch cannot be taken back
# out: such an SDK (an archive install) is reinstalled to drop one.
if [[ ${#patches[@]} -eq 0 ]]; then
  echo "No flutter-sdk patches for $sdk_version."
  exit 0
fi
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
for patch_file in "${patches[@]}"; do
  name="flutter-sdk/$sdk_version/$(basename "$patch_file")"
  files=()
  while IFS= read -r rel; do
    files+=("$rel")
  done < <(sed -n 's|^+++ b/\([^[:space:]]*\).*|\1|p' "$patch_file" | awk '!seen[$0]++')
  rm -rf "$scratch/tree"
  for rel in "${files[@]}"; do
    if [[ ! -f "$sdk_root/$rel" ]]; then
      echo "ERROR: $name touches $rel, which $sdk_root does not have." >&2
      exit 1
    fi
    mkdir -p "$scratch/tree/$(dirname "$rel")"
    tr -d '\r' < "$sdk_root/$rel" > "$scratch/tree/$rel"
  done
  if patch -d "$scratch/tree" -p1 -F 0 -R --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
    echo "Already applied: $name"
  elif patch -d "$scratch/tree" -p1 -F 0 --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
    echo "Patching $name ..."
    patch -d "$scratch/tree" -p1 -F 0 -s -f < "$patch_file"
    for rel in "${files[@]}"; do
      put_like "$scratch/tree/$rel" "$sdk_root/$rel" "$sdk_root/$rel" || true
    done
  else
    echo "ERROR: $name does not apply to $sdk_root." >&2
    exit 1
  fi
done
