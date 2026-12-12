#!/usr/bin/env bash
# Copy a checkout into a Docker source volume (used by build_in_docker.sh and
# itest_in_docker.sh):
#
#   bash tool/linux/sync_src_volume.sh <checkout root> <volume> <image>
#
# git ls-files -co --exclude-standard, so build outputs and git-ignored secrets
# stay out; never a bind mount, which would let the container rewrite
# .dart_tool/package_config.json with Linux paths (docs/agent/build.md).
# Tracked / untracked source files are removed first so deletions propagate;
# build outputs (fushi/build, native/*/target, native/*/prebuilt, .dart_tool)
# are kept for incremental builds.
set -euo pipefail
ROOT="$1" VOL="$2" IMAGE="$3"
export MSYS_NO_PATHCONV=1
docker run --rm -v "$VOL:/src" "$IMAGE" bash -c '
  cd /src 2>/dev/null || exit 0
  find . -mindepth 1 -maxdepth 1 ! -name fushi ! -name native ! -name packages -exec rm -rf {} +
  find fushi -mindepth 1 -maxdepth 1 ! -name build ! -name .dart_tool -exec rm -rf {} + 2>/dev/null || true
  for d in native/*/; do find "$d" -mindepth 1 -maxdepth 1 ! -name target ! -name prebuilt ! -name "build-linux-x64" -exec rm -rf {} +; done 2>/dev/null || true
  find packages -mindepth 1 -maxdepth 2 ! -name .dart_tool -path "packages/*/*" -exec rm -rf {} + 2>/dev/null || true
'
(cd "$ROOT" && git ls-files -co --exclude-standard -z | tar --null -T - -cf -) \
  | docker run --rm -i -v "$VOL:/src" "$IMAGE" tar -xf - -C /src
