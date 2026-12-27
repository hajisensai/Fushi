#!/usr/bin/env bash
# Materialise the unified FFmpeg source tree: clone the pinned tag, verify the
# commit, and apply every patch under patches/ffmpeg/ as real commits.
#
# The patches are COMMITTED (git am), not left in the working tree, because
# FFmpegKitNext's build scripts `git checkout libavutil libavformat/...` before
# configuring and would silently revert uncommitted edits.
#
# Usage: prepare_ffmpeg_src.sh <dest-dir>
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=recipe.env
source "${HERE}/recipe.env"

DEST="${1:?usage: prepare_ffmpeg_src.sh <dest-dir>}"

if [ -e "${DEST}" ] && [ -n "$(ls -A "${DEST}" 2>/dev/null)" ]; then
  echo "prepare_ffmpeg_src: ${DEST} exists and is not empty" >&2
  exit 2
fi

git clone --quiet --depth 1 --branch "${FFMPEG_TAG}" "${FFMPEG_REPO}" "${DEST}"
actual="$(git -C "${DEST}" rev-parse HEAD)"
if [ "${actual}" != "${FFMPEG_COMMIT}" ]; then
  echo "prepare_ffmpeg_src: ${FFMPEG_TAG} resolved to ${actual}, expected ${FFMPEG_COMMIT}" >&2
  exit 3
fi

git -C "${DEST}" -c user.name=fushi -c user.email=fushi@localhost \
  am --quiet --keep-cr "${HERE}"/patches/ffmpeg/*.patch

# Fail loudly if a patch silently stopped applying its payload.
grep -q 'tls_pin_sha256' "${DEST}/libavformat/tls.h" ||
  { echo "PATCH MISSING: tls_pin_sha256 option" >&2; exit 4; }
grep -q 'openssl_load_android_system_cas' "${DEST}/libavformat/tls_openssl.c" ||
  { echo "PATCH MISSING: Android system CA loader" >&2; exit 4; }
grep -q 'av_log_fushi_set_primary_callback' "${DEST}/libavutil/log.c" ||
  { echo "PATCH MISSING: primary/secondary log callback" >&2; exit 4; }
grep -q 'iOS GLES has no 10-bit' "${DEST}/libavcodec/videotoolbox.c" ||
  { echo "PATCH MISSING: iOS 10-bit VideoToolbox -> BGRA" >&2; exit 4; }
grep -q 'openssl_apple_verify_cb' "${DEST}/libavformat/tls_openssl.c" ||
  { echo "PATCH MISSING: Apple system trust verification (OpenSSL)" >&2; exit 4; }
grep -q 'append openssl_extralibs "-framework CoreFoundation -framework Security"' "${DEST}/configure" ||
  { echo "PATCH MISSING: Security.framework link for OpenSSL on darwin" >&2; exit 4; }
# Patch 0005, checked for the whole tree and not just dashdec.c: no library may
# call libxml2's process-wide teardown (BUG-6483). A new FFmpeg version that
# brings another call (or moves this one) stops here.
if git -C "${DEST}" grep -nE 'xmlCleanup[A-Z]' -- 'libav*' 'libsw*'; then
  echo "PATCH MISSING: FFmpeg tears libxml2 down while other threads may use it" >&2
  exit 4
fi

echo "prepare_ffmpeg_src: ${FFMPEG_TAG} (${FFMPEG_COMMIT}) + $(ls "${HERE}"/patches/ffmpeg/*.patch | wc -l) patches -> ${DEST}"
