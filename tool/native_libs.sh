#!/usr/bin/env bash
# Linux / macOS counterpart of tool/native_libs.ps1: prepares the native libraries the app and
# `flutter test` / `dart test` load on this host (the list is the registry's, native/crates.json via
# tool/native_crates.py `host-local-libs <platform>`; this script names no crate).
#
#   bash tool/native_libs.sh            prepare: for each crate
#                                         1) the stamps beside its libraries name the current source
#                                            (`key <crate> --features`) -> skip;
#                                         2) this machine's store ($FUSHI_NATIVE_CACHE, ~/.cache/fushi-native-cache)
#                                            or a sibling worktree (or the main checkout) has libraries of
#                                            that key -> copy them (temp name + mv);
#                                         3) otherwise build with the registry's build.<platform> script
#                                            (with `build-env`: test features, id_audit variant), stamp, and
#                                            store. What has to be built is built at the same time, through
#                                            this machine's scheduler (tool/heavy_enter.sh), each with compiler
#                                            threads of its own (tool/compile_slot.py); a key is built by
#                                            one worktree at a time, the others wait for it and copy.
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
#                                         $FUSHI_RELEASE_NATIVE_REUSED names crates whose release library is in
#                                         place already (tool/native_release_store.py restore): not built again.
#
# The stamp rule (where, what, when it holds) is implemented once, in tool/native_crates.py
# (stamp-check / stamp-write / place / host-stale); tool/native_libs.ps1 calls the same commands.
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

# shellcheck source=tool/heavy_enter.sh
. "$SCRIPT_DIR/heavy_enter.sh"

mode="${1:-prepare}"
case "$mode" in
  prepare | --check | --release) ;;
  --compile) [ $# -eq 2 ] || { echo "usage: native_libs.sh --compile <crate>" >&2; exit 2; } ;;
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
  # Asked for last, holding this key's lock: whoever has threads compiles and waits for nobody.
  local -a slot=()
  if [ -n "${FUSHI_COMPILE_SCHED:-}" ]; then
    local how=fixed cargos=1
    [ "$(nc get "$crate" language)" != rust ] || how=jobserver
    # Its script builds the audited library beside the plain one, with a cargo of its own.
    case "$build_env" in *_ID_AUDIT_VARIANT=1*) cargos=2 ;; esac
    slot=("$py" "$SCRIPT_DIR/compile_slot.py" --label "native/$crate" --how "$how" --cargos "$cargos" --)
  fi
  # shellcheck disable=SC2086
  env $build_env ${slot[@]+"${slot[@]}"} "$(heavy_native_path "$BASH")" "native/$crate/$script"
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
    case " ${FUSHI_RELEASE_NATIVE_REUSED:-} " in
      *" $crate "*) echo "OK native/$crate reused from the develop build of this source; not built" ;;
      *) build_crate "$crate" ;;
    esac
    libs="$(crate_libs "$crate")"
    for rel in $libs; do
      nc stamp-write "$rel"
    done
  done
  exit 0
fi

# `place`: 0 placed, 1 nothing placed because the source no longer is <tree>'s library (exit 3); anything else
# (no room, no permission) is an error and ends this.
placed() {
  local rc=0
  nc place "$@" || rc=$?
  case "$rc" in 0) return 0 ;; 3) return 1 ;; esac
  echo "error: tool/native_crates.py place $* failed (exit $rc)" >&2
  exit "$rc"
}

# Copies <rel>, with its stamp, from the first sibling worktree whose stamp holds for <tree>; $copied_from is that
# worktree then. Not printed: called in $(...), an error would end the subshell only and pass for "no sibling has it".
copied_from=""
copy_from_sibling() {
  local rel="$1" tree="$2" line wt src
  local -a candidates=()
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        wt="$(cd "${line#worktree }" 2>/dev/null && pwd -P)" || continue
        if [ "$wt" = "$ROOT_DIR" ] || [ "$wt" -ef "$ROOT_DIR" ]; then continue; fi
        [ -f "$wt/$rel" ] && candidates+=("$wt/$rel")
        ;;
    esac
  done < <(git -C "$ROOT_DIR" worktree list --porcelain)
  [ "${#candidates[@]}" -gt 0 ] || return 1
  while IFS= read -r src; do
    [ -n "$src" ] || continue
    # Not placed: the sibling started rebuilding it meanwhile.
    if placed "$tree" "$src" "$rel"; then
      copied_from="${src%/"$rel"}"
      return 0
    fi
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

# The machine's store of compiled libraries, by source key: <store>/<directory of the library>/<key>/<name>, the
# layout of tool/native_libs.ps1. Only libraries built from a clean source go in.
store="${FUSHI_NATIVE_CACHE:-$HOME/.cache/fushi-native-cache}"
keep_trees=16
stored() { echo "$store/$(dirname "$1")/$2/$(basename "$1")"; }
store_put() {
  local rel="$1" tree="$2" dst old
  dst="$(stored "$rel" "$tree")"
  [ ! -s "$dst" ] || return 0
  # Someone else put the library of another source there meanwhile: the store knows a library by its path alone.
  placed "$tree" "$rel" "$dst" --to-store || return 0
  ls -t "$store/$(dirname "$rel")" | sed "1,${keep_trees}d" | while IFS= read -r old; do
    rm -rf "${store:?}/$(dirname "$rel")/$old"
  done
}
store_take() {
  local rel="$1" tree="$2" src
  src="$(stored "$rel" "$tree")"
  [ -s "$src" ] || return 1
  placed "$tree" "$src" "$rel" --from-store || return 1
  # Used now: the store keeps the latest.
  touch "$(dirname "$src")"
}

# The source key of <crate>, empty with uncommitted changes. `key --require-clean` exits 3 (and only then) for those;
# any other failure (git, the registry) is an error, not a reason to build an unstamped library.
crate_key() {
  local rc=0 tree
  tree="$(nc key "$1" --require-clean --features)" || rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then
    echo "error: tool/native_crates.py key $1 failed (exit $rc)" >&2
    return "$rc"
  fi
  [ "$rc" -eq 3 ] || echo "$tree"
}

# Everything short of compiling: 0 when the libraries of <crate> are in place, 1 when it has to be compiled.
restore_crate() {
  local crate="$1" tree="$2" libs="$3" rel missing="" from=""
  [ -n "$tree" ] || return 1
  for rel in $libs; do
    nc stamp-check "$tree" "$rel" >/dev/null || missing="$missing $rel"
  done
  if [ -z "$missing" ]; then
    for rel in $libs; do store_put "$rel" "$tree"; done
    echo "OK native/$crate is built from this source; skipped"
    return 0
  fi
  for rel in $missing; do
    if store_take "$rel" "$tree"; then
      from="this machine's store"
    elif copy_from_sibling "$rel" "$tree"; then
      from="$copied_from"
      store_put "$rel" "$tree"
    else
      return 1
    fi
  done
  echo "OK native/$crate copied from $from (same source ${tree:0:10}); not built"
}

if [ "$mode" = --compile ]; then
  # One crate, holding its key's lock: whoever held it before may have left the libraries in the store.
  crate="$2"
  libs="$(crate_libs "$crate")"
  tree="$(crate_key "$crate")"
  if restore_crate "$crate" "$tree" "$libs"; then exit 0; fi
  [ -n "$tree" ] || echo "native/$crate has uncommitted changes: building it from the work tree (not stamped)"
  build_crate "$crate"
  # The source moved on during the minutes it took: this is not <tree>'s library, for nobody.
  if [ -n "$tree" ] && [ "$(crate_key "$crate")" != "$tree" ]; then
    echo "native/$crate changed while it was being built: not stamped, not stored, built again next time"
    tree=""
  fi
  for rel in $libs; do
    [ -f "$rel" ] || { echo "error: native/$crate built without $rel" >&2; exit 1; }
    if [ -n "$tree" ]; then
      nc stamp-write "$rel" "$tree"
      store_put "$rel" "$tree"
    else
      nc stamp-write "$rel"
    fi
  done
  echo "OK native/$crate built"
  exit 0
fi

todo=()
crates="$(nc list --host-local "$platform")"
for crate in $crates; do
  tree="$(crate_key "$crate")"
  restore_crate "$crate" "$tree" "$(crate_libs "$crate")" || todo+=("$crate")
done
[ "${#todo[@]}" -gt 0 ] || exit 0

# Compiling goes through this machine's scheduler, once, for all of them.
heavy_enter "$SCRIPT_DIR/native_libs.sh"

# rustup installs a missing pinned toolchain on first use, and several builds doing that at once corrupt it
# ("detected conflict: 'bin/cargo'"). Resolve each crate's pin once, one after another, before they start.
if command -v rustc > /dev/null 2>&1; then
  for crate in "${todo[@]}"; do (cd "native/$crate" && rustc --version > /dev/null); done
fi

# Independent of each other, a target directory each: at the same time, as far as this machine's compiler threads go
# (compile_slot.py), which all of them and every other checkout's share. One process per source key on this machine
# compiles; another worktree that wants the same key waits for it and copies (`lock`).
logs="$(mktemp -d)"
pids=()
building=()
trap 'for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2> /dev/null || true; done; rm -rf "$logs"' EXIT
# Their output comes at the end. Until then, once a minute, that they say something: a caller takes long silence for
# a hang (sched_proc.dart kDistLocalNativeStall), and one that waits for threads says so in its own log.
(
  said=0
  # Its own output: a sleep that outlives this must not keep the caller's pipe open.
  while sleep 60 > /dev/null 2>&1 && [ -d "$logs" ]; do
    now="$(cat "$logs"/* 2> /dev/null | wc -c)"
    [ "$now" = "$said" ] || echo "still at it: $(tail -qn 1 "$logs"/* 2> /dev/null | tail -n 1 | cut -c1-160)"
    said="$now"
  done
) &
pids+=("$!")
[ "${#todo[@]}" -eq 1 ] || echo "==> building ${#todo[@]} at the same time: ${todo[*]}"
for crate in "${todo[@]}"; do
  tree="$(crate_key "$crate")"
  mkdir -p "$store/building"
  # This very bash: python on Windows starts a bare `bash` from System32 before PATH, which is WSL's.
  "$py" tool/native_crates.py lock "$store/building/$platform-$crate-${tree:-$$}.lock" \
    "$(heavy_native_path "$BASH")" "$SCRIPT_DIR/native_libs.sh" --compile "$crate" > "$logs/$crate" 2>&1 &
  building+=("$!")
  pids+=("$!")
done
failed=()
for i in "${!todo[@]}"; do
  rc=0
  wait "${building[$i]}" || rc=$?
  echo "---- native/${todo[$i]}: exit $rc"
  cat "$logs/${todo[$i]}"
  [ "$rc" -eq 0 ] || failed+=("native/${todo[$i]}")
done
[ "${#failed[@]}" -eq 0 ] || { echo "error: failed: ${failed[*]}" >&2; exit 1; }
