#!/usr/bin/env bash
# Only the throwaway Linux bundle runner may reclaim these preinstalled SDKs.
# Check again after each large phase instead of assuming the image is constant.
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_OS:-}" != Linux ||
      "${FUSHI_RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
  echo "Skipping SDK cleanup outside the hosted Linux runner"
  exit 0
fi

case "${1:-}" in
  image) minimum=64 ;;
  bundle)
    minimum=56
    if [[ "${FUSHI_LINUX_CACHE:-}" == true && "${FUSHI_LINUX_RUST_HIT:-}" == true &&
          "${FUSHI_LINUX_TORRENT_HIT:-}" == true && "${FUSHI_LINUX_ANKI_HIT:-}" == true ]]; then
      minimum=40
    fi
    ;;
  flatpak) minimum=32 ;;
  *) echo "usage: ci_disk_space.sh image|bundle|flatpak" >&2; exit 2 ;;
esac

available="$(LC_ALL=C df -Pk / | awk 'NR == 2 {print $4}')" || available=
echo "Linux disk before $1: ${available:-unknown} KiB available, reserve $minimum GiB"
if [[ "$available" =~ ^[1-9][0-9]*$ ]] && (( available >= minimum * 1024 * 1024 )); then
  exit 0
fi

# Same four locations as the original unconditional workflow cleanup. No
# workspace, cache, Docker data, or variable-supplied paths.
sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache/CodeQL
df -h /
