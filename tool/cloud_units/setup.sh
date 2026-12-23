#!/usr/bin/env bash
# The setup script of the Claude cloud environment the unit machines run in
# (docs/agent/cloud-units.md). The environment's own setup script is one line
# that runs this file from develop, so it changes with the repository.
#
# Anthropic keeps the resulting disk as the starting point of later sessions
# when this finishes within about five minutes (Claude Code docs, "Environment
# caching"): what is slow and the same for every commit goes here. The commit
# under test is prepared by tool/cloud_units.dart.
set -euo pipefail

repo=${FUSHI_CLOUD_REPO:-https://github.com/hajisensai/fushi}
base=/opt/fushi-cloud
mkdir -p "$base"
t0=$SECONDS
step() { echo "[setup $((SECONDS - t0))s] $*"; }

if [ ! -d "$base/seed/.git" ]; then
  git clone --quiet --depth 1 "$repo" "$base/seed"
fi
step "checkout $(git -C "$base/seed" rev-parse --short HEAD)"

version=$(sed -nE 's/.*"flutter"[[:space:]]*:[[:space:]]*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' "$base/seed/fushi/.fvmrc")
[ -n "$version" ] || { echo "no Flutter version in fushi/.fvmrc" >&2; exit 1; }
if [ "$(cat "$base/flutter.version" 2> /dev/null || true)" != "$version" ]; then
  rm -rf "$base/flutter"
  # Unpacked while it downloads.
  curl -fsS --retry 3 \
    "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${version}-stable.tar.xz" |
    xz -dc -T0 | tar -x -C "$base"
  echo "$version" > "$base/flutter.version"
fi
git config --global --add safe.directory '*'
step "Flutter $version"

# Hosted runners resolve the fully qualified `localhost.`, this image does not
# (test/media/novel/lnreader_fetch_bridge_test.dart).
getent hosts localhost. > /dev/null || echo '127.0.0.1 localhost.' >> /etc/hosts

# Some suites drive a real Chrome and fail without one, on purpose. The image
# has none, and the default network does not reach Google's download host:
# without it the run goes on and cloud_units.dart says so in its verdict.
if ! command -v google-chrome > /dev/null; then
  deb=$(mktemp --suffix=.deb)
  if curl -fsS --retry 3 -o "$deb" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb; then
    apt-get update -qq
    apt-get install -y -qq "$deb" > /dev/null
    step "Chrome"
  else
    step "no Chrome: allow dl.google.com in the environment (docs/agent/cloud-units.md)"
  fi
  rm -f "$deb"
fi

# Fills the pub cache, the patched-package and SDK stores and the vendored
# binary cache; a later commit only fetches what differs.
bash "$base/seed/tool/cloud_units/prepare.sh" deps "$base/seed"
step "dependencies"
