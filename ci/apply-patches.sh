#!/usr/bin/env bash
set -euo pipefail

# Patched pub packages (ci/patches/hosted, ci/patches/git) are NOT written
# into the pub cache. The root pubspec.yaml overrides each of them with a path
# dependency on .dart_tool/fushi_patched/<name>, and fushi/tool/patched_pub.dart
# points that per-checkout link at an immutable, content-addressed copy
# (verified upstream + overlay) in a machine-wide store outside the pub cache.
# It also heals a pub cache an older branch's version of this script polluted.
# Run this BEFORE pub get: the overrides need their links to exist.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCHES_DIR="$SCRIPT_DIR/patches"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Same SDK as the pub get that follows: FLUTTER_ROOT (bootstrap.ps1 / CI's
# flutter-action set it) first, then the dart next to flutter on PATH.
if [[ -n "${FLUTTER_ROOT:-}" && -x "${FLUTTER_ROOT//\\//}/bin/dart" ]]; then
  dart="${FLUTTER_ROOT//\\//}/bin/dart"
elif command -v flutter >/dev/null 2>&1; then
  dart="$(dirname "$(command -v flutter)")/dart"
else
  dart=dart
fi
echo "==> patched pub packages (fushi/tool/patched_pub.dart sync)"
"$dart" "$ROOT_DIR/fushi/tool/patched_pub.dart" sync "--repo=$ROOT_DIR"

# Apply Flutter SDK (framework Dart source) patches.
#
# Layout: patches/flutter-sdk/<frameworkVersion>/*.patch, unified diffs
# relative to the SDK root (-p1). Framework Dart is compiled into the app
# snapshot, so patching packages/flutter here changes the shipped app without
# rebuilding the engine. Unlike pub-cache patches, a version mismatch is a hard
# failure: silently dropping a framework fix would resurrect the crash it fixes
# (BUG-2839: orphan semantics nodes desync the Windows AX bridge).
if [[ -d "$PATCHES_DIR/flutter-sdk" ]]; then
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
    sdk_version="$(sed -n 's/.*"frameworkVersion": *"\([^"]*\)".*/\1/p' "$version_json" | head -n 1)"
  fi
  if [[ -z "$sdk_version" ]] && [[ -f "$sdk_root/version" ]]; then
    sdk_version="$(tr -d '[:space:]' < "$sdk_root/version")"
  fi
  if [[ -z "$sdk_version" ]]; then
    # Not a patch mismatch: the SDK's version cache is gone (the launcher deletes
    # it when it decides the tool snapshot is stale and writes it back while
    # rebuilding; a rebuild cut short, or run from a git hook with GIT_DIR set,
    # leaves it missing -- BUG-5749).
    echo "ERROR: Flutter SDK version cache missing: $version_json. Rebuild it from a normal shell (not a git hook / merge driver): \"$sdk_root/bin/flutter\" --version -- then rerun." >&2
    exit 1
  fi
  echo "Flutter SDK: $sdk_root ($sdk_version)"
  for ver_dir in "$PATCHES_DIR/flutter-sdk"/*/; do
    ver="$(basename "$ver_dir")"
    if [[ "$ver" != "$sdk_version" ]]; then
      echo "ERROR: flutter-sdk/$ver patches do not match SDK $sdk_version; port or drop them when bumping Flutter." >&2
      exit 1
    fi
  done
  # One SDK is shared by every checkout on the machine (all worktrees here,
  # both slots of a dist_test worker), and branches carry different patch
  # sets: a branch that adds a patch on top of 0001 leaves the SDK in a state
  # where 0001 neither reverse- nor forward-applies, and every other branch's
  # bootstrap / worker prepare then fails. So a git SDK is brought to exactly
  # "its HEAD + this checkout's patch set": modified framework files are
  # restored first, then the set is applied in order. The stamp records the
  # patch set and the resulting `git diff`, so an SDK already in that state
  # (the common case) is left untouched -- rewriting files under a test that
  # is compiling in another checkout is what we must not do needlessly.
  ver_dir="$PATCHES_DIR/flutter-sdk/$sdk_version/"
  sdk_git=(git -C "$sdk_root" -c safe.directory='*' -c core.autocrlf=false)
  if [[ -d "$ver_dir" ]] && "${sdk_git[@]}" rev-parse --git-dir >/dev/null 2>&1; then
    mkdir -p "$sdk_root/bin/cache"
    stamp="$sdk_root/bin/cache/fushi-sdk-patches.stamp"
    lock="$sdk_root/bin/cache/fushi-sdk-patches.lock"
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
    trap 'rmdir "$lock" 2>/dev/null || true' EXIT
    sdk_state() {
      local set_sum diff_sum
      set_sum="$(cat "$ver_dir"*.patch 2>/dev/null | cksum)"
      diff_sum="$("${sdk_git[@]}" diff --no-ext-diff -- packages 2>/dev/null | tr -d '\r' | cksum)"
      echo "$sdk_version set=$set_sum diff=$diff_sum"
    }
    if [[ "$(cat "$stamp" 2>/dev/null || true)" == "$(sdk_state)" ]]; then
      echo "Flutter SDK patches up to date ($(ls "$ver_dir"*.patch 2>/dev/null | wc -l | tr -d ' ') patch(es))."
    else
      rm -f "$stamp"
      modified="$("${sdk_git[@]}" diff --name-only -- packages 2>/dev/null || true)"
      if [[ -n "$modified" ]]; then
        echo "Restoring Flutter SDK framework files to $sdk_root HEAD:"
        echo "$modified" | sed 's/^/  /'
        "${sdk_git[@]}" checkout -- packages
      fi
      for patch_file in "$ver_dir"*.patch; do
        [[ -f "$patch_file" ]] || continue
        name="flutter-sdk/$sdk_version/$(basename "$patch_file")"
        sed -n 's|^+++ b/\([^[:space:]]*\).*|\1|p' "$patch_file" | while read -r rel; do
          if [[ -f "$sdk_root/$rel" ]]; then
            tr -d '\r' < "$sdk_root/$rel" > "$sdk_root/$rel.lf"
            mv "$sdk_root/$rel.lf" "$sdk_root/$rel"
          fi
        done
        if ! patch -d "$sdk_root" -p1 -F 0 --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
          echo "ERROR: $name does not apply to $sdk_root HEAD (after the patches before it)." >&2
          exit 1
        fi
        echo "Patching $name ..."
        patch -d "$sdk_root" -p1 -F 0 -s -f < "$patch_file"
      done
      sdk_state > "$stamp"
    fi
    rmdir "$lock" 2>/dev/null || true
    trap - EXIT
    ver_dir=""
  fi
  # Not a git checkout (no HEAD to restore to): patch in place, idempotently.
  for ver_dir in ${ver_dir:+"$ver_dir"}; do
    for patch_file in "$ver_dir"*.patch; do
      [[ -f "$patch_file" ]] || continue
      name="flutter-sdk/$ver/$(basename "$patch_file")"
      # SDK checkouts may be CRLF on Windows; patches are LF. Normalize only the
      # files this patch touches (Dart does not care about line endings).
      # Portable across GNU (Windows/Linux) and BSD (macOS) tools: no sed -i,
      # no GNU-only patch flags. -F 0 demands an exact context match, so GNU
      # patch never writes *.orig mismatch backups into the SDK.
      sed -n 's|^+++ b/\([^[:space:]]*\).*|\1|p' "$patch_file" | while read -r rel; do
        if [[ -f "$sdk_root/$rel" ]]; then
          tr -d '\r' < "$sdk_root/$rel" > "$sdk_root/$rel.lf"
          mv "$sdk_root/$rel.lf" "$sdk_root/$rel"
        fi
      done
      if patch -d "$sdk_root" -p1 -F 0 -R --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
        echo "Already applied: $name"
      elif patch -d "$sdk_root" -p1 -F 0 --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
        echo "Patching $name ..."
        patch -d "$sdk_root" -p1 -F 0 -s -f < "$patch_file"
      else
        echo "ERROR: $name does not apply to $sdk_root." >&2
        exit 1
      fi
    done
  done
fi

echo "All patches applied."
