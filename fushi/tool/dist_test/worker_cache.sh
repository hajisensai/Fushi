#!/usr/bin/env bash
# dist_test worker: what worker_prepare.sh made, kept per content key
# (2026-11-16).
#
# A checkout goes from run to run batch by batch (worker_slot.sh `yield`), so
# two runs whose snapshots differ in a native crate or in the dependencies
# take turns on it. A single "what is here now" stamp made each turn redo the
# other run's work: a release build of every crate whose tree differs, and a
# warm-up test run for the dependencies. Instead every native library set is
# kept under the key it was built for, and the warm-up is remembered per key;
# a turn back to a key seen before copies the library set back (or skips the
# warm-up) instead of building it again.
#
# Run from the checkout root; <state> is its .git/fushi-dist.
#
#   native <state> <crate> <key> <plat> <peer checkout or ''> <build...>
#       Makes native/<crate>/prebuilt/<plat> the library set for <key>: this
#       checkout's copy for the key, else the peer slot's (DIST_NATIVE_PEER),
#       else <build...> builds it; then keeps a copy under the key.
#   native-restore <state> <crate> <key> <plat>
#       The first step alone: exit 0 when prebuilt/<plat> now holds <key>'s
#       set, 1 when this checkout has none (a Windows worker then lets
#       tool/native_libs.ps1 copy or build, and calls native-store).
#   native-store <state> <crate> <key> <plat>
#       prebuilt/<plat> now holds <key>'s libraries: keep a copy under the key
#       (none when native-restore already put this key's copy there).
#   warm <state> <key> <command...>
#       Runs <command> unless it already succeeded for <key> in this checkout.
#   flutter-caches <app dir>
#       Keeps Flutter's own per-configuration caches in <app dir> bounded:
#       .dart_tool/flutter_build/<hash>/ (one per build configuration, ~300
#       MB each) and build/test_cache/build/<hash>.cache.dill.track.dill (the
#       test compiler's incremental kernel, ~300 MB each). Flutter only ever
#       adds them, and a prepare's `git clean` (no -x) keeps ignored files,
#       so on a worker that runs for months they pile up: 2026-12-02 on
#       self-mac's first checkout 69 flutter_build entries (10 GB, the oldest
#       from 2026-10-25) and 11 kernels (3.4 GB). The most recently used
#       DIST_FLUTTER_BUILD_KEEP / DIST_TEST_CACHE_KEEP stay; anything removed
#       is rebuilt by Flutter when needed.
#   bundles <state>
#       Has the next `flutter test` of each package make its asset bundle
#       (build/unit_test_assets) anew when what goes into one may have changed
#       since the last prepare: the files there are, by name, the pubspecs, or
#       the locked packages. flutter_tools (commands/test.dart _needsRebuild)
#       sees an added or a newer file by itself, but neither one that is gone
#       nor another package version, and a prepare's `git clean` keeps build/:
#       a suite then passes against the assets of another snapshot.
#   sweep [<checkout>...]
#       Removes what nothing used for DIST_CACHE_UNUSED_DAYS (2) days: in
#       each checkout (default: this account's worker checkouts) the caches
#       above and the crates' target/, and the copies of itself a killed
#       Chrome leaves on macOS (chrome_clones). The most recently used entry
#       of each cache stays however old, so a worker that was idle for a
#       while does not start from nothing. A checkout something works on is
#       left alone. worker_slot.sh `exes` (the scheduler's probe) starts it:
#       a prepare is too late, a worker short of disk gets none, and so
#       never got its disk back (2026-12-24, self-mac: 19 GB free, 20 needed).
#
# How many are kept follows the disk: 3 native sets and warm-ups, 6 build
# entries, 3 kernels; on a worker with at least DIST_CACHE_ROOMY_GB (100) free
# 8 / 12 / 6, about 3 GB more per checkout. A disk that fills up drops back to
# the small numbers at the next prepare.
#
# State under <state>:
#   native-<crate>.key       the key prebuilt/<plat> holds; removed before the
#                            directory changes, written once it is whole
#   native/<crate>/<key>/    a copy of prebuilt/<plat> as built for <key>
#   native-built/<crate>/<key>
#                            that copy was compiled here, not taken from a peer:
#                            what a cloud machine leaves for the others
#                            (tool/cloud_worker.dart)
#   pub-warm/<key>           the warm-up ran for these dependencies
# Each cache keeps the KEEP most recently used keys (the mtime is the last
# use); older ones are removed.
#
# The steps run outside any `if` / `&&` (where `set -e` is off): a copy that
# fails stops the script instead of leaving the pointer on half a set.
set -euo pipefail

free_gb=$(df -Pk . 2> /dev/null | awk 'NR == 2 { print int($4 / 1048576) }')
if [ "${free_gb:-0}" -ge "${DIST_CACHE_ROOMY_GB:-100}" ]; then
  keep_native=8 keep_builds=12 keep_kernels=6
else
  keep_native=3 keep_builds=6 keep_kernels=3
fi
KEEP=${DIST_CACHE_KEEP:-$keep_native}

die() { echo "error: $*" >&2; exit 2; }

# A content key: a git object id, with `+<features>` for a feature build.
check_key() {
  grep -Eq '^[0-9a-f]{40,64}(\+[A-Za-z0-9_,]+)?$' <<< "$1" ||
    die "bad key '$1'"
}

check_name() {
  grep -Eq '^[A-Za-z0-9_-]+$' <<< "$1" || die "bad name '$1'"
}

nonempty() { [ -d "$1" ] && [ -n "$(ls -A "$1" 2>/dev/null)" ]; }

# Replaces <dest> with a copy of <src> (mtimes kept: tool/native_libs.ps1's
# stamps check them); <dest> only appears once it is whole, a prepare killed
# halfway leaves a .tmp- directory, not half a library set.
copy_into() {
  local src=$1 dest=$2 tmp
  tmp="$(dirname "$dest")/.tmp-$(basename "$dest")"
  mkdir -p "$(dirname "$dest")"
  rm -rf "$tmp"
  cp -Rp "$src" "$tmp"
  rm -rf "$dest"
  mv "$tmp" "$dest"
}

# Keeps the KEEP most recently used entries of <dir> (keys: no spaces); every
# use touches its entry (copy_into keeps the source's mtime).
prune() {
  local dir=$1 n=0 e
  rm -rf "$dir"/.tmp-*
  for e in $(ls -1t "$dir"); do
    n=$((n + 1))
    [ "$n" -le "$KEEP" ] || rm -rf "${dir:?}/$e"
  done
}

# Gives each directory among the entries of <dir> that match <pattern> its last
# use as mtime: its newest member's (a build rewrites files inside an entry
# without adding any, which leaves the directory's own mtime alone).
date_entries() { # <dir> <pattern>
  local dir=$1 e newest
  for e in $(ls -1 "$dir" | grep -E "$2"); do
    if [ -d "$dir/$e" ]; then
      newest=$(ls -1t "$dir/$e" | sed -n 1p)
      [ -z "$newest" ] || touch -r "$dir/$e/$newest" "$dir/$e" 2>/dev/null || true
    fi
  done
}

# Keeps the <keep> most recently used entries of <dir> whose names match
# <pattern> (grep -E); the rest of <dir> is not looked at.
prune_matching() { # <dir> <keep> <pattern>
  local dir=$1 keep=$2 pattern=$3 n=0 e
  [ -d "$dir" ] || return 0
  date_entries "$dir" "$pattern"
  # One that cannot go now (Windows: a leftover flutter_tester / dart still
  # has a file in it open) is left for the next prepare: housekeeping never
  # fails a prepare.
  for e in $(ls -1t "$dir" | grep -E "$pattern"); do
    n=$((n + 1))
    [ "$n" -le "$keep" ] && continue
    rm -rf "${dir:?}/$e" 2>/dev/null ||
      echo "warning: could not remove $dir/$e now (in use?); left for the next prepare" >&2
  done
  return 0
}

# Nothing at or under <path> was written for <minutes>. What cannot be read
# counts as used.
unused() { # <path> <minutes>
  local recent
  recent=$(find "$1" -mmin "-$2" -print 2>/dev/null) || return 1
  [ -z "$recent" ]
}

# Out of the way in one step, then gone: nobody finds half an entry.
drop() { # <path>
  local aside
  aside="$(dirname "$1")/.tmp-sweep-$(basename "$1")"
  rm -rf "$aside" 2>/dev/null || true
  mv "$1" "$aside" 2>/dev/null || return 0
  rm -rf "$aside" 2>/dev/null || true
  echo "==> removed $1 (unused)"
}

# Drops the entries of <dir> that match <pattern> and are unused, but never
# the most recently used one.
drop_unused() { # <dir> <pattern> <minutes>
  local dir=$1 e first=1
  [ -d "$dir" ] || return 0
  rm -rf "$dir"/.tmp-sweep-* 2>/dev/null || true
  date_entries "$dir" "$2"
  for e in $(ls -1t "$dir" | grep -E "$2"); do
    if [ -n "$first" ]; then
      first=
    elif unused "$dir/$e" "$3"; then
      drop "$dir/$e"
    fi
  done
}

# A step works on the checkout <state> belongs to: its holder is alive
# (worker_slot.sh; a pid reused since only puts the sweep off).
working() { # <state>
  local pid
  read -r pid _ 2>/dev/null < "$1/holder" || return 1
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null
}

sweep_checkout() { # <checkout> <minutes>
  local state="$1/.git/fushi-dist" d
  [ -d "$state" ] || return 0
  ! working "$state" || return 0
  for d in "$state"/native/*/; do
    drop_unused "${d%/}" '^[0-9a-f]{40}' "$2"
  done
  drop_unused "$state/pub-warm" '^[0-9a-f]{40}' "$2"
  drop_unused "$1/fushi/.dart_tool/flutter_build" '^[0-9a-f]{32}$' "$2"
  drop_unused "$1/fushi/build/test_cache/build" \
    '^[0-9a-f]{32}\.cache\.dill\.track\.dill$' "$2"
  for d in "$1"/native/*/target; do
    [ -d "$d" ] && [ ! -L "$d" ] && unused "$d" "$2" && drop "$d"
  done
  return 0
}

# On macOS Chrome runs from a copy of itself it makes at each start and
# removes when it ends; one that is killed leaves it (self-mac, 2026-12-24:
# 1654 of them, of 15 versions). The repository's own starts turn that off
# (--disable-features=MacAppCodeSignClone, chrome_clone_guard_test.dart);
# this is for older checkouts' runs. Not while a Chrome runs: it may be the
# owner's, up for days.
chrome_clones() { # <minutes>
  local dir=${DIST_CHROME_CLONES:-} temp
  if [ -z "$dir" ]; then
    [ "$(uname -s)" = Darwin ] || return 0
    temp=$(getconf DARWIN_USER_TEMP_DIR) || return 0
    dir="$(dirname "$temp")/X/com.google.Chrome.code_sign_clone"
    ! pgrep -x 'Google Chrome' > /dev/null || return 0
  fi
  [ -d "$dir" ] || return 0
  find "$dir" -mindepth 1 -maxdepth 1 -type d -name 'code_sign_clone.*' \
    -mmin "+$1" -exec rm -rf {} + 2>/dev/null || true
}

# prebuilt/<plat> already holds <key>'s set.
in_place() {
  [ "$(cat "$pointer" 2>/dev/null || true)" = "$key" ] && nonempty "$out"
}

keep_in_place() {
  # Prepared before this cache existed: keep what is here under its key.
  if nonempty "$entry"; then
    touch "$entry"
  else
    copy_into "$out" "$entry"
    touch "$entry"
    prune "$cache"
  fi
  echo "==> native/$crate unchanged"
}

restore_entry() {
  # Used from now on, not from when the copy is done (sweep).
  touch "$entry"
  copy_into "$entry" "$out"
  echo "$key" > "$pointer"
  echo "==> native/$crate from this checkout's cache (${key:0:10})"
}

# Prints the peer slot's set for <key>: its cache entry, else what it has in
# place; nothing when it has neither.
peer_source() {
  local peer=$1
  [ -n "$peer" ] || return 0
  if nonempty "$peer/.git/fushi-dist/native/$crate/$key"; then
    echo "$peer/.git/fushi-dist/native/$crate/$key"
  elif [ "$(cat "$peer/.git/fushi-dist/native-$crate.key" 2>/dev/null || true)" = "$key" ] &&
       nonempty "$peer/$out"; then
    echo "$peer/$out"
  fi
}

native_store() {
  nonempty "$out" || die "$out is empty after the build"
  if in_place && nonempty "$entry"; then
    touch "$entry"
    return 0
  fi
  copy_into "$out" "$entry"
  touch "$entry"
  echo "$key" > "$pointer"
  prune "$cache"
}

verb=${1:-}
case "$verb" in
  native|native-restore|native-store)
    [ $# -ge 5 ] || die "usage: $verb <state> <crate> <key> <plat>"
    state=$2 crate=$3 key=$4 plat=$5
    check_name "$crate"
    check_key "$key"
    check_name "$plat"
    out="native/$crate/prebuilt/$plat"
    pointer="$state/native-$crate.key"
    cache="$state/native/$crate"
    entry="$cache/$key"
    built="$state/native-built/$crate/$key"
    ;;
  warm)
    [ $# -ge 4 ] || die "usage: warm <state> <key> <command...>"
    state=$2 key=$3
    check_key "$key"
    shift 3
    ;;
  bundles)
    [ $# -eq 2 ] || die "usage: bundles <state>"
    state=$2
    ;;
  flutter-caches)
    [ $# -eq 2 ] || die "usage: flutter-caches <app dir>"
    app=$2
    ;;
  sweep)
    shift
    minutes=$(( ${DIST_CACHE_UNUSED_DAYS:-2} * 1440 ))
    ;;
  *) die "usage: worker_cache.sh native|native-restore|native-store|warm|flutter-caches|bundles|sweep ..." ;;
esac

case "$verb" in
  native|native-restore)
    if in_place; then
      keep_in_place
      exit 0
    fi
    # prebuilt/<plat> is about to change, whichever way.
    rm -f "$pointer"
    if nonempty "$entry"; then
      restore_entry
      exit 0
    fi
    [ "$verb" = native ] || exit 1
    [ $# -ge 7 ] || die "usage: native <state> <crate> <key> <plat> <peer> <build...>"
    src=$(peer_source "$6")
    shift 6
    rm -f "$built"
    if [ -n "$src" ]; then
      copy_into "$src" "$out"
      echo "==> copy native/$crate from $src"
    else
      "$@"
    fi
    native_store
    if [ -z "$src" ]; then
      mkdir -p "$(dirname "$built")"
      : > "$built"
    fi
    ;;
  native-store) native_store ;;
  warm)
    marks="$state/pub-warm"
    if [ -e "$marks/$key" ]; then
      touch "$marks/$key"
      echo "==> native-asset hooks already warm for these dependencies"
      exit 0
    fi
    "$@"
    mkdir -p "$marks"
    : > "$marks/$key"
    prune "$marks"
    ;;
  flutter-caches)
    prune_matching "$app/.dart_tool/flutter_build" \
      "${DIST_FLUTTER_BUILD_KEEP:-$keep_builds}" '^[0-9a-f]{32}$'
    prune_matching "$app/build/test_cache/build" \
      "${DIST_TEST_CACHE_KEEP:-$keep_kernels}" '^[0-9a-f]{32}\.cache\.dill\.track\.dill$'
    ;;
  bundles)
    # No bundle is made of Dart sources, and those come and go all the time.
    key=$({
      git ls-files -- . ':(exclude,glob)**/*.dart' ':(exclude,top)docs'
      git ls-files -s -- ':(glob)**/pubspec.yaml' ':(glob)**/pubspec.lock' ci/patches
    } | git hash-object --stdin)
    if [ "$(cat "$state/bundles.key" 2>/dev/null || true)" != "$key" ]; then
      rm -f fushi/build/unit_test_assets/AssetManifest.bin \
        packages/*/build/unit_test_assets/AssetManifest.bin
      echo "$key" > "$state/bundles.key"
    fi
    ;;
  sweep)
    # One at a time; the lock of one that was killed is taken over.
    lock="$HOME/.fushi-dist-sweep.lock"
    if [ -d "$lock" ] && unused "$lock" 240; then rmdir "$lock" 2>/dev/null || true; fi
    mkdir "$lock" 2>/dev/null || exit 0
    trap 'rmdir "$lock" 2>/dev/null || true' EXIT
    [ $# -gt 0 ] || set -- "$HOME"/fushi-dist/work* "$HOME"/.fushi-worker/work*
    for checkout in "$@"; do
      sweep_checkout "$checkout" "$minutes"
    done
    chrome_clones "$minutes"
    ;;
esac
