#!/usr/bin/env bash
# BUG-6483 regression: DASH inputs opened concurrently in one process must not
# tear libxml2 down under each other.
#
# Builds a minimal FFmpeg (dash / mov only, minutes instead of the hours of the
# full kit) for the HOST from a prepared source tree, authors a tiny MPD with
# it, and opens that MPD from many threads (dash_concurrent_open_smoke.c).
# Runs on Linux and in an MSYS2 MINGW64 shell; needs gcc, make, pkg-config and
# the libxml2 development files (GNU ld --wrap, so not on macOS).
#
# Usage: dash_concurrent_open_smoke.sh <ffmpeg-src> <new-work-dir> [jobs]
#   <ffmpeg-src>  tree from prepare_ffmpeg_src.sh; it is not modified
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "${1:?usage: dash_concurrent_open_smoke.sh <ffmpeg-src> <new-work-dir> [jobs]}" && pwd)"
WORK="${2:?usage: dash_concurrent_open_smoke.sh <ffmpeg-src> <new-work-dir> [jobs]}"
JOBS="${3:-4}"

if [ -e "${WORK}" ]; then
  echo "dash_concurrent_open_smoke: use a new work dir (${WORK} exists)" >&2
  exit 2
fi
mkdir -p "${WORK}/dash"
WORK="$(cd "${WORK}" && pwd)"

cd "${WORK}"
"${SRC}/configure" \
  --disable-everything --disable-autodetect --disable-doc --disable-debug \
  --disable-asm --disable-network --disable-ffplay --disable-ffprobe \
  --enable-static --disable-shared --enable-libxml2 \
  --enable-demuxer=dash,mov --enable-muxer=dash,mp4 --enable-protocol=file \
  --enable-encoder=aac --enable-decoder=aac,pcm_f32le,pcm_s16le \
  --enable-parser=aac --enable-indev=lavfi \
  --enable-filter=sine,anull,aformat,aresample > configure.log ||
  { tail -n 40 configure.log ffbuild/config.log >&2; exit 2; }
make -j"${JOBS}" > make.log 2>&1 || { tail -n 60 make.log >&2; exit 2; }

(cd dash && ../ffmpeg -hide_banner -loglevel error -y -f lavfi -i sine=duration=2 \
  -c:a aac -f dash -seg_duration 1 manifest.mpd)
[ -s dash/manifest.mpd ] || { echo "dash_concurrent_open_smoke: no MPD authored" >&2; exit 2; }

extralibs="$(sed -n 's/^EXTRALIBS[-a-z]*=//p' ffbuild/config.mak | tr '\n' ' ')"
# shellcheck disable=SC2086
gcc -std=c11 -O1 -I"${SRC}" -I"${WORK}" "${HERE}/dash_concurrent_open_smoke.c" \
  -Wl,--wrap=xmlCleanupParser -Llibavformat -Llibavcodec -Llibswresample -Llibavutil \
  -lavformat -lavcodec -lswresample -lavutil ${extralibs} -lpthread -o dash_concurrent_open_smoke

status=0
# From inside dash/: the demuxer doubles the directory of a relative MPD path.
(cd dash && ../dash_concurrent_open_smoke manifest.mpd 8 200) || status=$?
if [ "${status}" != 0 ]; then
  echo "dash_concurrent_open_smoke: FAILED (exit ${status}): concurrent DASH opens are not safe (BUG-6483)" >&2
  exit 1
fi
echo "dash_concurrent_open_smoke: OK"
