#!/usr/bin/env bash
# Linux / macOS counterpart of tool/native_libs.ps1: prepares the native libraries the app and
# `flutter test` / `dart test` load on this host (the list is the registry's, native/crates.json via
# tool/native_crates.py `host-local-libs <platform>`; this script names no crate).
#
#   bash tool/native_libs.sh            prepare: for each crate
#                                         1) the stamps beside its libraries name the current source
#                                            (`key <crate> --features`) -> skip;
#                                         2) a sibling worktree (or the main checkout) has libraries whose
#                                            stamps do -> copy them (temp name + mv, rechecked after copying);
#                                         3) otherwise build with the registry's build.<platform> script
#                                            (with `build-env`: test features, id_audit variant) and stamp.
#                                         A crate with uncommitted changes is built from the work tree and
#                                         left unstamped (no stamp can name that source). Outside a git work
#                                         tree (a source copy: the Docker volume of tool/linux/*_in_docker.sh)
#                                         there is no source key at all: every crate is built, unstamped.
#   bash tool/native_libs.sh --check    only check (tool/native_crates.py `host-stale`): a `status\t<word>`
#                                         line (fresh / prepare / dirty / external) and one line per library
#                                         that does not match (a `<CRATE>_LIB` the caller set: `override`). What every local entry point that loads
#                                         the libraries runs first (fushi/tool/test_flow/host_native_libs.dart).
#   bash tool/native_libs.sh --release  release build (tool/linux/build_bundle.sh through tool/bootstrap.sh
#                                         with FUSHI_RELEASE_NATIVE=1): builds `list --host-build <platform>`
#                                         with `build-env --release` (no test features) and removes their
#                                         stamps -- those libraries are not what the test stamps name.
#
# The stamp rule (where, what, when it holds) is implemented once, in tool/native_crates.py
# (stamp-check / stamp-write / host-stale); tool/native_libs.ps1 calls the same commands.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
cd "$ROOT_DIR"

py=python3
python3 -c '' >/dev/null 2>&1 || py=python
nc() { "$py" tool/native_crates.py "$@"; }

case "$(uname -s)" in
  Darwin) platform=macos ;;
  *) platform=linux ;;
esac

mode="${1:-prepare}"
case "$mode" in
  prepare | --check | --release) ;;
  *)
    echo "usage: bash tool/native_libs.sh [--check | --release]" >&2
    exit 2
    ;;
esac

if [ "$mode" = --check ]; then
  exec "$py" tool/native_crates.py host-stale "$platform"
fi

# The test-only second library is never needed by a packaged build.
build_crate() {
  local crate="$1"
  if [ "$(nc get "$crate" language)" = rust ] && ! command -v cargo >/dev/null 2>&1; then
    echo "error: cargo not found: native/$crate (Rust) is a hard dependency of the app and of flutter test, and" >&2
    echo "       no stamp-matching library is here or in a sibling worktree. Install Rust (https://rustup.rs) and re-run." >&2
    return 1
  fi
  local script build_env
  script="$(nc get "$crate" "build.$platform")"
  # One NAME=VALUE per line (values carry no whitespace); empty when there is nothing to set.
  if [ "$mode" = --release ]; then
    build_env="$(nc build-env "$crate" --release)"
  else
    build_env="$(nc build-env "$crate" --with-id-audit-variant)"
  fi
  echo "==> building native/$crate ($script${build_env:+ $(echo $build_env)})"
  # shellcheck disable=SC2086
  env $build_env bash "native/$crate/$script"
}

# The libraries of one crate (repo-relative), one per line.
crate_libs() {
  nc host-local-libs "$platform" "$1" | cut -f2
}

if [ "$mode" = --release ]; then
  # Do not hide a registry error in a for-loop expansion. Clear both
  # stamps even though only the plain release library is built.
  packaged="$(nc list --host-build "$platform")"
  [ -n "$packaged" ] || { echo "no packaged libraries for $platform" >&2; exit 1; }
  for crate in $packaged; do
    build_crate "$crate"
    libs="$(crate_libs "$crate")"
    for rel in $libs; do
      nc stamp-write "$rel"
    done
  done
  exit 0
fi

# Copies <rel> from the first sibling worktree whose stamp holds for <tree>; prints that worktree.
copy_from_sibling() {
  local rel="$1" tree="$2" line wt src tmp
  local -a candidates=()
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        wt="$(cd "${line#worktree }" 2>/dev/null && pwd -P)" || continue
        [ "$wt" = "$ROOT_DIR" ] && continue
        [ -f "$wt/$rel" ] && candidates+=("$wt/$rel")
        ;;
    esac
  done < <(git -C "$ROOT_DIR" worktree list --porcelain)
  [ "${#candidates[@]}" -gt 0 ] || return 1
  while IFS= read -r src; do
    [ -n "$src" ] || continue
    mkdir -p "$(dirname "$rel")"
    tmp="$rel.$$.$RANDOM.tmp"
    cp "$src" "$tmp"
    # Rechecked after copying: a sibling that started rebuilding meanwhile changed size / mtime.
    if nc stamp-check "$tree" "$src" >/dev/null; then
      mv -f "$tmp" "$rel"
      echo "${src%/"$rel"}"
      return 0
    fi
    rm -f "$tmp"
  done < <(nc stamp-check "$tree" "${candidates[@]}" || true)
  return 1
}

# No git work tree, no source key (`key` reads `git ls-tree HEAD`): nothing can be skipped, copied or
# stamped. Any stamp left from before no longer names this source either.
if ! git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "not a git work tree: building every native library from this source (unstamped)"
  for crate in $(nc list --host-local "$platform"); do
    build_crate "$crate"
    for rel in $(crate_libs "$crate"); do
      [ -f "$rel" ] || { echo "error: native/$crate built without $rel" >&2; exit 1; }
      nc stamp-write "$rel"
    done
  done
  exit 0
fi

for crate in $(nc list --host-local "$platform"); do
  libs="$(crate_libs "$crate")"
  # `key --require-clean` exits 3 (and only then) for uncommitted changes; any other failure (git, the
  # registry) is an error, not a reason to build an unstamped library.
  if tree="$(nc key "$crate" --require-clean --features)"; then
    :
  else
    rc=$?
    if [ "$rc" -ne 3 ]; then
      echo "error: tool/native_crates.py key $crate failed (exit $rc)" >&2
      exit "$rc"
    fi
    tree=""
  fi
  if [ -z "$tree" ]; then
    echo "native/$crate has uncommitted changes: building it from the work tree (not stamped)"
    build_crate "$crate"
    for rel in $libs; do
      [ -f "$rel" ] || { echo "error: native/$crate built without $rel" >&2; exit 1; }
      nc stamp-write "$rel"
    done
    continue
  fi
  missing=""
  for rel in $libs; do
    nc stamp-check "$tree" "$rel" >/dev/null || missing="$missing $rel"
  done
  if [ -z "$missing" ]; then
    echo "OK native/$crate is built from this source; skipped"
    continue
  fi
  still=""
  from=""
  for rel in $missing; do
    if src_wt="$(copy_from_sibling "$rel" "$tree")"; then
      nc stamp-write "$rel" "$tree"
      from="$src_wt"
    else
      still="$still $rel"
    fi
  done
  if [ -z "$still" ]; then
    echo "OK native/$crate copied from $from (same source ${tree:0:10}); not built"
    continue
  fi
  build_crate "$crate"
  for rel in $libs; do
    [ -f "$rel" ] || { echo "error: native/$crate built without $rel" >&2; exit 1; }
    nc stamp-write "$rel" "$tree"
  done
  echo "OK native/$crate built"
done
