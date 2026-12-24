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

# native/fushidicts is C++23 (std::ranges::to): gcc 14, this image has 13. Its
# build script takes gcc-14 by itself where there is one, as on hosted runners.
if ! command -v gcc-14 > /dev/null || ! command -v g++-14 > /dev/null; then
  # One unreachable extra source must not cost the packages of the others.
  apt-get update -qq || true
  apt-get install -y -qq --no-install-recommends \
    gcc-14 g++-14 libstdc++-14-dev > /dev/null
fi
step "$(g++-14 --version | sed -n 1p)"

# Some suites drive a real Chrome, and skip or fail without one: hosted runners
# have it, this image does not. Google's package host is not on the default
# network, its "Chrome for Testing" bucket (the same builds, one fixed version)
# is.
chrome=158.0.8127.88
if [ ! -x "$base/chrome-$chrome/chrome-linux64/chrome" ]; then
  rm -rf "$base/chrome.tmp"
  mkdir -p "$base/chrome.tmp"
  if curl -fsS --retry 3 -o "$base/chrome.zip" \
    "https://storage.googleapis.com/chrome-for-testing-public/$chrome/linux64/chrome-linux64.zip" &&
    python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' \
      "$base/chrome.zip" "$base/chrome.tmp"; then
    chmod -R a+rx "$base/chrome.tmp/chrome-linux64"
    rm -rf "$base/chrome-$chrome"
    mv "$base/chrome.tmp" "$base/chrome-$chrome"
  else
    step "no Chrome: the suites that need one are left to GitHub"
  fi
  rm -rf "$base/chrome.zip" "$base/chrome.tmp"
fi
if [ -x "$base/chrome-$chrome/chrome-linux64/chrome" ]; then
  missing=$(ldd "$base/chrome-$chrome/chrome-linux64/chrome" | grep -c 'not found' || true)
  if [ "$missing" != 0 ]; then
    apt-get update -qq
    apt-get install -y -qq libnss3 libgbm1 libatk-bridge2.0-0t64 libcups2t64 \
      libxcomposite1 libxdamage1 libxkbcommon0 libasound2t64 > /dev/null
  fi
  command -v google-chrome > /dev/null ||
    ln -sfn "$base/chrome-$chrome/chrome-linux64/chrome" /usr/bin/google-chrome
  step "$(google-chrome --version)"
fi

# Fills the pub cache, the patched-package and SDK stores and the vendored
# binary cache; a later commit only fetches what differs.
bash "$base/seed/tool/cloud_units/prepare.sh" deps "$base/seed"
step "dependencies"
