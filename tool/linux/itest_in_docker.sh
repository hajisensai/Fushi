#!/usr/bin/env bash
# Run one integration test on Linux desktop in Docker (Xvfb + D-Bus, isolated
# FUSHI_TEST_ROOT), from Git Bash on Windows or any Docker host:
#
#   bash tool/linux/itest_in_docker.sh [options] integration_test/<x>_itest.dart
#
#   --volume NAME     source volume (default fushi-linux-src, the one build_in_docker.sh fills)
#   --no-sync         run what is already in the volume (default: sync this checkout first,
#                     then tool/bootstrap.sh: the sync drops git-ignored outputs such as
#                     strings.g.dart and vendored binaries; Rust libs rebuild incrementally)
#   --no-bootstrap    sync without bootstrap (only when nothing git-ignored is needed)
#   --mount H:C       extra read-only bind mount for test inputs (repeatable)
#   --dart-define K=V passed to flutter test (repeatable)
#   --out DIR         evidence dir (default build/linux-dist/itest/<test name>)
#
# Evidence: <out>/itest.log (flutter test output + `exit=N`), and from FUSHI_TEST_ROOT
# every file under a screenshots/ dir (observeScreenshotDir()) plus *.txt / *.log at
# most one dir deep (e.g. app-documents/<probe>.txt), copied to <out>/root/. Nothing
# else leaves the container (imported media / databases stay in its /tmp, gone with --rm).
# Resource caps as build_in_docker.sh: FUSHI_DOCKER_CPUS, FUSHI_DOCKER_MEMORY (12g).
set -euo pipefail
# `pwd -W` gives C:/... on Git Bash: docker.exe cannot read /c/... paths (MSYS_NO_PATHCONV is on).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && { pwd -W 2>/dev/null || pwd; })"
HERE="$(dirname "${BASH_SOURCE[0]}")"
IMAGE="fushi-linux-build:trixie"
VOL="fushi-linux-src"
SYNC=1; BOOTSTRAP=""; OUT=""; TARGET=""
MOUNTS=(); DEFINES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --volume) VOL="$2"; shift 2 ;;
    --no-sync) SYNC=0; shift ;;
    --no-bootstrap) BOOTSTRAP=0; shift ;;
    --mount) MOUNTS+=(-v "$2:ro"); shift 2 ;;
    --dart-define) DEFINES+=("--dart-define=$2"); shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done
[[ -n "$TARGET" ]] || { echo "usage: $0 [options] integration_test/<x>.dart" >&2; exit 2; }
BOOTSTRAP="${BOOTSTRAP:-$SYNC}"
export MSYS_NO_PATHCONV=1
name="$(basename "$TARGET" .dart)"
OUT="${OUT:-$ROOT/build/linux-dist/itest/$name}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && { pwd -W 2>/dev/null || pwd; })"
rm -rf "$OUT/root" "$OUT/itest.log"

if [[ "$SYNC" == 1 ]]; then
  echo "==> sync $ROOT into volume $VOL"
  bash "$HERE/sync_src_volume.sh" "$ROOT" "$VOL" "$IMAGE"
fi

cores="$(nproc 2>/dev/null || echo 8)"
echo "==> $TARGET (volume $VOL, out $OUT)"
docker run --rm -i \
  --cpus "${FUSHI_DOCKER_CPUS:-$(( cores > 2 ? cores / 2 : 1 ))}" \
  --memory "${FUSHI_DOCKER_MEMORY:-12g}" \
  -e ITEST_TARGET="$TARGET" -e ITEST_BOOTSTRAP="$BOOTSTRAP" \
  -e ITEST_DEFINES="${DEFINES[*]+"${DEFINES[*]}"}" \
  -v "$VOL:/src" -v fushi-linux-pub:/root/.pub-cache \
  -v fushi-linux-cargo-registry:/opt/cargo/registry \
  -v fushi-linux-cargo-git:/opt/cargo/git \
  -v fushi-linux-cache:/root/.cache -v "$OUT:/out" \
  ${MOUNTS[@]+"${MOUNTS[@]}"} \
  "$IMAGE" bash -s <<'IN'
set -u
cd /src
if [ "$ITEST_BOOTSTRAP" = 1 ]; then
  # Native libraries are prepared below on every path (with or without bootstrap), once.
  FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1 bash tool/bootstrap.sh > /out/bootstrap.log 2>&1 || { echo "bootstrap failed, see bootstrap.log"; tail -n 30 /out/bootstrap.log; exit 1; }
fi
# The test loads (and the Linux build bundles) the prebuilt native libraries: build them from the
# volume's source first, also under --no-sync / --no-bootstrap (the volume may hold libraries built
# from older source). The volume is a source copy without .git, so native_libs.sh has no source key
# and builds every one (incremental: the crates' target/ directories live in the volume).
if ! bash tool/native_libs.sh > /out/native-libs.log 2>&1; then
  tail -n 40 /out/native-libs.log
  echo "native libraries could not be built (see native-libs.log); not running the test" > /out/itest.log
  echo "exit=69" >> /out/itest.log
  exit 69
fi
# Containers have no /dev/input: gamepads_linux then throws on its listener thread, and
# with Flutter 3.50's engine exporting its own _Unwind_* symbols the catch in our
# ci/patches copy never runs (std::terminate at startup). An empty dir = no gamepads.
mkdir -p /dev/input
Xvfb :99 -screen 0 1280x800x24 >/dev/null 2>&1 &
XVFB=$!
# Containers have no user namespaces for WPE's bubblewrap sandbox (build.md: container tests only).
export DISPLAY=:99 WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1
export FUSHI_TEST_ROOT=/tmp/fushi-root
mkdir -p "$FUSHI_TEST_ROOT"
cd /src/fushi
# pubspec lists build/shaderbundles/*.shaderbundle (untracked build-hook output) as
# assets; the desktop integration-test build checks assets before any hook ran.
"$(dirname "$(command -v flutter)")/dart" tool/gen_shader_bundles.dart > /out/shaders.log 2>&1   || { echo "gen_shader_bundles failed, see shaders.log"; exit 1; }
# Compiler shims (clang -> gcc-14) come with the image. ITEST_DEFINES is a
# space-joined list of --dart-define=K=V words (values without spaces).
# shellcheck disable=SC2086
dbus-run-session -- flutter test "$ITEST_TARGET" -d linux --no-pub $ITEST_DEFINES \
  > /out/itest.log 2>&1
echo "exit=$?" >> /out/itest.log
kill "$XVFB" 2>/dev/null || true
# Only screenshot dirs and logs at most one dir deep: deeper trees are app data
# (imported media, databases) and stay in the container.
cd "$FUSHI_TEST_ROOT" && {
  find . -type f -path '*/screenshots/*' -print0
  find . -maxdepth 2 -type f \( -name '*.txt' -o -name '*.log' \) -print0
} | tar --null -T - -cf - | tar -xf - -C /out --one-top-level=root 2>/dev/null || true
IN
grep -E 'All tests passed|Some tests failed|exit=' "$OUT/itest.log" | tail -5
