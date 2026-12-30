#!/usr/bin/env bash
# The setup script of the cloud environment the unit machines run in
# (docs/agent/cloud-units.md). The environment's own setup script is one line
# that runs this file from develop, so it changes with the repository.
#
# Anthropic keeps the resulting disk as the starting point of later sessions
# when this finishes within about five minutes (Claude Code docs, "Environment
# caching"): what is slow and the same for every commit goes here. The commit
# under test is prepared by tool/cloud_units.dart.
set -euo pipefail

repo=${FUSHI_CLOUD_REPO:-https://github.com/hajisensai/fushi}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=env.sh
. "$here/env.sh"
base=$FUSHI_CLOUD_BASE
mkdir -p "$base/bin"
t0=$SECONDS
step() { echo "[setup $((SECONDS - t0))s] $*"; }

if [ ! -d "$base/seed/.git" ]; then
  git clone --quiet --depth 1 "$repo" "$base/seed"
fi
step "checkout $(git -C "$base/seed" rev-parse --short HEAD)"

version=$(sed -nE 's/.*"flutter"[[:space:]]*:[[:space:]]*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' "$base/seed/fushi/.fvmrc")
[ -n "$version" ] || { echo "no Flutter version in fushi/.fvmrc" >&2; exit 1; }
if [ "$FUSHI_CLOUD_FLUTTER" != "$base/flutter" ]; then
  [ -x "$FUSHI_CLOUD_FLUTTER/bin/dart" ] || { echo "missing external Flutter SDK: $FUSHI_CLOUD_FLUTTER" >&2; exit 1; }
elif [ ! -x "$base/flutter/bin/dart" ] || [ "$(cat "$base/flutter.version" 2> /dev/null || true)" != "$version" ]; then
  rm -rf "$base/flutter"
  # Unpacked while it downloads.
  curl -fsS --retry 3 \
    "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${version}-stable.tar.xz" |
    xz -dc -T0 | tar -x -C "$base"
  echo "$version" > "$base/flutter.version"
fi
# The official tarball may preserve the publisher's uid when unpacked as root.
if (( EUID == 0 )); then
  git config --global --add safe.directory "$FUSHI_CLOUD_FLUTTER"
fi
step "Flutter $version"

# Hosted runners resolve the fully qualified `localhost.`, this image does not
# (test/media/novel/lnreader_fetch_bridge_test.dart).
if ! getent hosts localhost. > /dev/null; then
  if [ -w /etc/hosts ]; then
    echo '127.0.0.1 localhost.' >> /etc/hosts
  else
    step "localhost. unresolved, /etc/hosts is read-only"
  fi
fi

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
  if [ "$missing" != 0 ] && (( EUID == 0 )); then
    apt-get update -qq
    apt-get install -y -qq libnss3 libgbm1 libatk-bridge2.0-0t64 libcups2t64 \
      libxcomposite1 libxdamage1 libxkbcommon0 libasound2t64 > /dev/null
  fi
  if "$base/chrome-$chrome/chrome-linux64/chrome" --version; then
    if (( EUID == 0 )); then
      command -v google-chrome > /dev/null ||
        ln -sfn "$base/chrome-$chrome/chrome-linux64/chrome" /usr/bin/google-chrome
    else
      ln -sfn "$base/chrome-$chrome/chrome-linux64/chrome" "$base/bin/google-chrome"
    fi
  else
    step "Chrome unavailable, only headless-capable workers may run browser suites"
  fi
fi

bash "$here/toolchain.sh"
step "C++ toolchain"

# Same verified installer and toolchain as the Linux build image. No sudo,
# shell profile writes or implicit choice of the current stable release.
if ! command -v cargo >/dev/null || ! command -v rustc >/dev/null; then
  pins="$here/../linux/Dockerfile"
  release=$(sed -n 's/^ARG RUSTUP_VERSION=//p' "$pins")
  sha=$(sed -n 's/^ARG RUSTUP_SHA256=//p' "$pins")
  channel=$(sed -nE 's/^channel = "([^"]+)".*/\1/p' "$here/../../rust-toolchain.toml")
  [ "$(uname -m)" = x86_64 ] && [ -n "$channel" ] || exit 1
  curl --proto '=https' --tlsv1.2 -fsSL -o "$base/rustup-init" \
    "https://static.rust-lang.org/rustup/archive/$release/x86_64-unknown-linux-gnu/rustup-init"
  echo "$sha  $base/rustup-init" | sha256sum -c -
  chmod +x "$base/rustup-init"
  "$base/rustup-init" -y --no-modify-path --profile minimal --component rustfmt --default-toolchain "$channel"
  step "$(cargo --version)"
fi

# An image with another Rust still lacks the pinned toolchain: rustup fetches it on first use from here.
step "$(cd "$here/../.." && rustc --version)"

# Fills the pub cache, the patched-package and SDK stores and the vendored
# binary cache; a later commit only fetches what differs.
bash "$here/prepare.sh" deps "$base/seed"
step "dependencies"

# Explicit pre-warm only. No optional downloads in toolchain.sh (run at
# every wake), and no failed optional tool may cost the node its other jobs.
if [[ -n ${FUSHI_CLOUD_GUEST_TOOLS:-} ]]; then
  read -r -a guest_tools <<< "$FUSHI_CLOUD_GUEST_TOOLS"
  if ! bash "$here/guest_tools.sh" install "${guest_tools[@]}"; then
    step "some guest tools unavailable; the worker will advertise only usable ones"
  fi
fi
