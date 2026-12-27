#!/usr/bin/env bash
# Behavioral contract for Fushi's unified desktop FFmpeg (tool/ffmpeg-unified):
# the ffmpeg/ffprobe programs shipped next to the player, on the player's own
# FFmpeg libraries.
#
# Tiny representative inputs are generated first; the shipped binary must then
# execute the same argument shapes used by desktop_audio_clipper.dart,
# video_subtitle_source.dart and friends. A successful compile (or a component
# listed in -encoders) alone is not sufficient.
set -euo pipefail

# FFMPEG_MIN is the pre-unification name, still accepted.
FFMPEG_MIN="${FFMPEG:-${FFMPEG_MIN:?set FFMPEG to the ffmpeg binary under test}}"
# BUG-1420: ffprobe ships next to ffmpeg in every desktop bundle and has its own
# consumers (embedded subtitle fonts, audio container tags). Default to the
# sibling of FFMPEG so callers that only set FFMPEG still exercise it.
FFPROBE_MIN="${FFPROBE:-${FFPROBE_MIN:-$(dirname "$FFMPEG_MIN")/$(basename "$FFMPEG_MIN" | sed 's/^ffmpeg/ffprobe/')}}"
# The unified FFmpeg is a full build (lavfi sources, every muxer), so it can
# author its own fixtures; a separate reference ffmpeg is optional.
FIXTURE_FFMPEG="${FIXTURE_FFMPEG:-$FFMPEG_MIN}"
WORK="${WORK:-$(mktemp -d)}"
KEEP_WORK="${KEEP_WORK:-0}"

if [ "$KEEP_WORK" != "1" ]; then
  trap 'rm -rf "$WORK"' EXIT
fi
mkdir -p "$WORK"

run() {
  echo "+ $*"
  "$@"
}

assert_nonempty() {
  local path="$1"
  if [ ! -s "$path" ]; then
    echo "[ffmpeg-min-smoke] missing or empty output: $path" >&2
    exit 1
  fi
}

assert_log_contains() {
  local path="$1"
  local pattern="$2"
  if ! grep -Eiq "$pattern" "$path"; then
    echo "[ffmpeg-min-smoke] expected '$pattern' in $path" >&2
    cat "$path" >&2
    exit 1
  fi
}

cat >"$WORK/sub.srt" <<'EOF'
1
00:00:00,100 --> 00:00:01,400
Fushi minimal FFmpeg smoke test.
EOF

cat >"$WORK/sub.ass" <<'EOF'
[Script Info]
ScriptType: v4.00+
PlayResX: 320
PlayResY: 180

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.10,0:00:01.40,Default,,0,0,0,,Fushi ASS smoke test.
EOF

echo "[ffmpeg-min-smoke] generating representative inputs in $WORK"

MP4_FIXTURE="$WORK/h264-movtext.mp4"
MKV_FIXTURE="$WORK/h264-ass.mkv"

# MP4: H.264 + AAC + mov_text, covering the most common video path.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=duration=2:size=160x90:rate=12" \
  -f lavfi -i "sine=frequency=440:duration=2" \
  -i "$WORK/sub.srt" \
  -map 0:v -map 1:a -map 2:s \
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p \
  -c:a aac -c:s mov_text -shortest "$MP4_FIXTURE"

# MKV: H.264 + Opus + ASS, covering Matroska and native subtitle extraction.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=duration=2:size=160x90:rate=12" \
  -f lavfi -i "sine=frequency=660:duration=2" \
  -i "$WORK/sub.ass" \
  -map 0:v -map 1:a -map 2:s \
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p \
  -c:a libopus -c:s ass -shortest "$MKV_FIXTURE"

# Raw and ASF audio formats explicitly accepted by AudiobookStorage.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=330:duration=2" -c:a ac3 "$WORK/tone.ac3"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=550:duration=2" -c:a eac3 "$WORK/tone.eac3"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=770:duration=2" -c:a wmav2 "$WORK/tone.wma"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=990:duration=2" -c:a pcm_f32le "$WORK/tone.wav"

# M4A files with the common JPEG and PNG attached-cover codecs.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "color=red:size=64x64:duration=1" \
  -frames:v 1 "$WORK/cover.png"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=880:duration=2" \
  -i "$WORK/cover.png" \
  -map 0:a -map 1:v \
  -c:a aac -c:v mjpeg -disposition:v attached_pic \
  -shortest "$WORK/covered.m4a"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=880:duration=2" \
  -f lavfi -i "color=blue:size=64x64:duration=1" \
  -map 0:a -map 1:v \
  -c:a aac -c:v png -frames:v 1 -disposition:v attached_pic \
  "$WORK/covered-png.m4a"

echo "[ffmpeg-min-smoke] probing and extracting embedded subtitles"
if "$FFMPEG_MIN" -hide_banner -i "$MP4_FIXTURE" \
    >"$WORK/probe.log" 2>&1; then
  echo "[ffmpeg-min-smoke] ffmpeg -i unexpectedly returned success" >&2
  exit 1
fi
assert_log_contains "$WORK/probe.log" "Subtitle: mov_text"

run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -i "$MP4_FIXTURE" -map 0:s:0 "$WORK/movtext.srt"
assert_nonempty "$WORK/movtext.srt"

run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -i "$MKV_FIXTURE" -map 0:s:0 "$WORK/embedded.ass"
assert_nonempty "$WORK/embedded.ass"

# Image-subtitle OCR (graphic_subtitle_track_ocr.dart) copies a PGS track out
# with `-c copy -f sup`. No FFmpeg can *encode* PGS, so the fixture is a tiny
# hand-built .sup (one 4x2 bitmap cue, fade-in palette update, clear) that the
# host FFmpeg muxes into Matroska. A build without the sup muxer fails with
# "Requested output format 'sup' is not known".
echo "[ffmpeg-min-smoke] extracting a PGS track to .sup"
printf '%s' 'UEcAAV+QAAAAABYAEweABDgQAACAAAABAAAAAABkAMhQRwABX5AAAAAAFAAHAAAB64CAQFBHAAFfkAAAAAAVABUAAADAAAAOAAQAAgCEAQAAAIQBAABQRwABX5AAAAAAgAAAUEcAAg9YAAAAABYAEweABDgQAAAAAAABAAAAAABkAMhQRwACD1gAAAAAFAAHAAAB64CA/1BHAAIPWAAAAACAAABQRwAEHrAAAAAAFgALB4AEOBAAAAAAAABQRwAEHrAAAAAAgAAA' |
  base64 --decode >"$WORK/pgs.sup"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -i "$WORK/pgs.sup" -map 0 -c copy "$WORK/pgs.mkv"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -i "$WORK/pgs.mkv" -map 0:s:0 -c copy -f sup "$WORK/pgs-out.sup"
assert_nonempty "$WORK/pgs-out.sup"
if [ "$(head -c 2 "$WORK/pgs-out.sup")" != "PG" ]; then
  echo "[ffmpeg-min-smoke] extracted .sup does not start with a PG segment" >&2
  exit 1
fi
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error \
  -i "$WORK/pgs-out.sup" -map 0 -c copy -f null -

# VobSub / DVB image subtitles are copied out as a single-stream MPEG-TS
# (`-f sup` rejects them with "Invalid data"); the Dart side demuxes the PES
# packets itself (bitmap_subtitle/mpegts_subtitle_demuxer.dart). `-muxdelay 0`
# is mandatory: the TS muxer otherwise shifts every PTS by 1.4 s. The host
# FFmpeg re-encodes the PGS fixture bitmap-to-bitmap (dvdsub / dvbsub
# encoders); the minimal build needs no subtitle encoder or decoder for this.
for codec in dvdsub dvbsub; do
  echo "[ffmpeg-min-smoke] extracting a $codec track to mpegts"
  run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
    -i "$WORK/pgs.mkv" -map 0:s:0 -c:s "$codec" "$WORK/$codec.mkv"
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
    -i "$WORK/$codec.mkv" -map 0:s:0 -c copy -muxdelay 0 -muxpreload 0 \
    -f mpegts "$WORK/$codec-out.ts" \
    -map '0:v:0?' -map 0:s:0 -c copy -f null -
  assert_nonempty "$WORK/$codec-out.ts"
  if [ "$(od -An -tx1 -N1 "$WORK/$codec-out.ts" | tr -d ' \n')" != "47" ]; then
    echo "[ffmpeg-min-smoke] $codec extraction is not an MPEG-TS stream" >&2
    exit 1
  fi
done

echo "[ffmpeg-min-smoke] exporting cue GIF and frame"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" -an \
  -filter_complex \
  "fps=12,scale=160:-2:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse" \
  -loop 0 "$WORK/cue.gif"
assert_nonempty "$WORK/cue.gif"

# 制卡封面动图的另外两种格式（默认已是 AVIF）。参数形态与
# desktop_audio_clipper.dart 的 buildFfmpegClipAnimatedArgs 一致：真彩格式不需要
# 调色板，滤镜退化成单趟 fps,scale，编码器各自显式指定。
# 少了 libsvtav1 / libwebp / avif / webp muxer 中任何一项，这两条就会当场失败——
# 「编译过了」不等于「用户选的格式能产出」，Dart 侧的 fail-open 会把这种缺失
# 静默降级成 GIF，只有这里能抓住。
echo "[ffmpeg-min-smoke] exporting cue WebP and AVIF"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" -an \
  -vf "fps=12,scale=160:-2:flags=lanczos" \
  -c:v libwebp_anim -lossless 0 -q:v 75 -pix_fmt yuv420p \
  -loop 0 "$WORK/cue.webp"
assert_nonempty "$WORK/cue.webp"

run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" -an \
  -vf "fps=12,scale=160:-2:flags=lanczos" \
  -c:v libsvtav1 -preset 8 -crf 32 -pix_fmt yuv420p \
  -loop 0 "$WORK/cue.avif"
assert_nonempty "$WORK/cue.avif"

run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -i "$MP4_FIXTURE" -an \
  -frames:v 1 -update 1 "$WORK/frame.jpg"
assert_nonempty "$WORK/frame.jpg"

echo "[ffmpeg-min-smoke] decoding an AV1 source (libdav1d)"
# FFmpeg's native `av1` decoder is only a hwaccel hook: with --disable-everything
# there is no hwaccel, so every AV1 frame fails ("Your platform doesn't support
# hardware accelerated AV1 decoding.") and ffmpeg exits 69 (decode error rate
# above -max_error_rate) with nothing but "Conversion failed!" on the tail. The
# vendored binary shipped that way for a whole release: card still frames / cue
# animations / clip export died on every AV1 video while sentence audio kept
# working. The real software decoder is libdav1d; a compile that merely lists
# `av1` passes `-decoders` but fails the user, so decode a real AV1 file here
# with the literal still-frame argument shape from desktop_audio_clipper.dart.
"$FFMPEG_MIN" -hide_banner -decoders > "$WORK/decoders.txt" 2>&1
if ! grep -Eq '^[[:space:]]*V[^[:space:]]*[[:space:]]+libdav1d([[:space:]]|$)' "$WORK/decoders.txt"; then
  echo "MISSING DECODER (need libdav1d for AV1 video; the native av1 decoder is hwaccel-only):"
  cat "$WORK/decoders.txt"
  exit 1
fi
AV1_FIXTURE="$WORK/av1.mp4"
AV1_FIXTURE_ENCODER=""
for candidate in libsvtav1 libaom-av1; do
  if grep -qw "$candidate" < <("$FIXTURE_FFMPEG" -hide_banner -encoders 2>/dev/null); then
    AV1_FIXTURE_ENCODER="$candidate"
    break
  fi
done
if [ -z "$AV1_FIXTURE_ENCODER" ]; then
  echo "[ffmpeg-min-smoke] fixture ffmpeg has no AV1 encoder (libsvtav1 / libaom-av1); cannot generate the AV1 fixture" >&2
  exit 1
fi
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=duration=2:size=160x90:rate=12" \
  -c:v "$AV1_FIXTURE_ENCODER" -pix_fmt yuv420p "$AV1_FIXTURE"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -i "$AV1_FIXTURE" -an \
  -frames:v 1 -update 1 "$WORK/av1-frame.jpg"
assert_nonempty "$WORK/av1-frame.jpg"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$AV1_FIXTURE" -an \
  -filter_complex \
  "fps=12,scale=160:-2:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse" \
  -loop 0 "$WORK/av1-cue.gif"
assert_nonempty "$WORK/av1-cue.gif"

echo "[ffmpeg-min-smoke] exporting sentence audio"
# Windows Galgame 资源链需要专用 xWMA demuxer；只有 wav demuxer + WMA decoder
# 无法打开 RIFF/XWMA。真实游戏样本不入库，这里至少把随包二进制的能力位钉住。
if [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* ]]; then
  grep -Eq '^[[:space:]]*D[[:space:]]+xwma([[:space:]]|$)' \
    < <("$FFMPEG_MIN" -hide_banner -demuxers 2>&1) || {
      echo "[ffmpeg-min-smoke] missing Windows xwma demuxer" >&2
      exit 1
    }
fi
for input in \
  "$MP4_FIXTURE" \
  "$MKV_FIXTURE" \
  "$WORK/tone.ac3" \
  "$WORK/tone.eac3" \
  "$WORK/tone.wma" \
  "$WORK/tone.wav"; do
  stem="$(basename "$input")"
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
    -ss 0.100 -t 0.800 -i "$input" -vn -c:a aac "$WORK/$stem.aac"
  assert_nonempty "$WORK/$stem.aac"
done

echo "[ffmpeg-min-smoke] ripping audio CD tracks to FLAC"
# BUG-3312: audio CD import transcodes CDDA (Windows raw-read WAV) and the
# macOS cddafs mount (`N Audio Track.aiff`, big-endian PCM) to FLAC with
# exactly these args (audio_cd_ripper.dart). Needs the aiff demuxer, flac
# encoder and flac muxer; the decode-back proves the output is real FLAC.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=440:duration=1:sample_rate=44100" -ac 2 \
  -c:a pcm_s16be "$WORK/track.aiff"
for input in "$WORK/tone.wav" "$WORK/track.aiff"; do
  stem="$(basename "$input")"
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y -i "$input" \
    -map 0:a:0 -c:a flac -metadata title=t -metadata album=a \
    -metadata track=1/1 -f flac "$WORK/$stem.flac"
  assert_nonempty "$WORK/$stem.flac"
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y -i "$WORK/$stem.flac" -f null -
done

echo "[ffmpeg-min-smoke] exporting sentence audio from an HLS playlist"
# BUG-2642: online video sources (Aniyomi extensions) hand mining an `.m3u8`.
# Without the hls demuxer the bundled ffmpeg rejects the playlist with
# AVERROR_INVALIDDATA and the card aborts with `required audio missing`.
mkdir -p "$WORK/hls"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y -i "$MP4_FIXTURE"   -map 0:v:0 -map 0:a:0 -c:v copy -c:a copy -f hls -hls_time 1   -hls_playlist_type vod -hls_segment_filename "$WORK/hls/seg%03d.ts"   "$WORK/hls/index.m3u8"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y   -ss 0.100 -t 0.800 -i "$WORK/hls/index.m3u8" -vn -map_chapters -1   -c:a aac -ac 1 -b:a 64k "$WORK/hls.aac"
assert_nonempty "$WORK/hls.aac"

echo "[ffmpeg-min-smoke] exporting sentence audio from a DASH manifest"
# BUG-3503: some online video sources (e.g. AnimeOnsen) hand mining a
# `manifest.mpd`. Without the dash demuxer (+ libxml2) the bundled ffmpeg rejects
# it with AVERROR_INVALIDDATA and the card aborts with `required audio missing`.
# Segments are fMP4, read through the already-enabled mov demuxer.
mkdir -p "$WORK/dash"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y -i "$MP4_FIXTURE"   -map 0:v:0 -map 0:a:0 -c:v copy -c:a copy -f dash -seg_duration 1   "$WORK/dash/manifest.mpd"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y   -ss 0.100 -t 0.800 -i "$WORK/dash/manifest.mpd" -vn -map_chapters -1   -c:a aac -ac 1 -b:a 64k "$WORK/dash.aac"
assert_nonempty "$WORK/dash.aac"

echo "[ffmpeg-min-smoke] decoding importable containers with non-mainstream codecs (BUG-3504)"
# Each case: fixture-encode a short clip, then run the two mining shapes on it
# (sentence audio, and a still frame when the case has video). Every codec here
# was found missing by running the vendored binary against such a sample.
mkdir -p "$WORK/codecs"
SRC_V=(-f lavfi -i "testsrc=size=320x240:rate=24:duration=2")
SRC_A=(-f lavfi -i "sine=frequency=440:duration=2:sample_rate=44100")
codec_case() {
  local name="$1" out="$2" has_video="$3"; shift 3
  run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y "$@" -t 2 "$WORK/codecs/$name.$out"
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y -ss 0.2 -t 1 \
    -i "$WORK/codecs/$name.$out" -vn -map_chapters -1 -c:a aac -ac 1 -b:a 64k \
    "$WORK/codecs/$name.aac"
  assert_nonempty "$WORK/codecs/$name.aac"
  if [ "$has_video" = 1 ]; then
    run "$FFMPEG_MIN" -hide_banner -loglevel error -y -ss 0.5 \
      -i "$WORK/codecs/$name.$out" -frames:v 1 "$WORK/codecs/$name.jpg"
    assert_nonempty "$WORK/codecs/$name.jpg"
  fi
}
codec_case latm ts 1 "${SRC_V[@]}" "${SRC_A[@]}" -c:v libx264 -g 12 -c:a aac -mpegts_flags latm
codec_case adpcm_ms wav 0 "${SRC_A[@]}" -c:a adpcm_ms
codec_case adpcm_ima_wav wav 0 "${SRC_A[@]}" -c:a adpcm_ima_wav
codec_case adpcm_ima_qt mov 0 "${SRC_A[@]}" -c:a adpcm_ima_qt
codec_case flv_swf flv 1 "${SRC_V[@]}" "${SRC_A[@]}" -c:v flv -c:a adpcm_swf
codec_case flv_nelly flv 0 "${SRC_A[@]}" -c:a nellymoser
codec_case prores mov 1 "${SRC_V[@]}" "${SRC_A[@]}" -c:v prores_ks -c:a pcm_s16le
codec_case qtrle mov 1 "${SRC_V[@]}" "${SRC_A[@]}" -c:v qtrle -c:a aac
codec_case ffv1 mkv 1 "${SRC_V[@]}" "${SRC_A[@]}" -c:v ffv1 -c:a flac
codec_case huffyuv avi 1 "${SRC_V[@]}" "${SRC_A[@]}" -c:v huffyuv -c:a pcm_s16le

echo "[ffmpeg-min-smoke] raw PCM muxer for ASR (s16le, BUG-3504)"
# Same shape as fushi_asr_core's asr_pcm_source.dart: raw PCM muxers take exactly
# one stream, hence the explicit -map (the fixture also carries a mov_text track).
run "$FFMPEG_MIN" -hide_banner -loglevel error -y -i "$MP4_FIXTURE" -map 0:a:0 -vn -sn -dn \
  -ac 1 -ar 16000 -c:a pcm_s16le -f s16le "$WORK/asr.pcm"
assert_nonempty "$WORK/asr.pcm"

echo "[ffmpeg-min-smoke] TLS certificate pinning option (-tls_pin_sha256, BUG-3504)"
# Desktop mining from a paired Fushi host passes the TOFU fingerprint of its
# self-signed cert; an ffmpeg without the pin patch rejects the whole command.
if ! grep -q tls_pin_sha256 < <("$FFMPEG_MIN" -hide_banner -h protocol=tls 2>&1); then
  echo "MISSING OPTION: tls protocol has no tls_pin_sha256 (patch not applied)" >&2
  exit 1
fi
if command -v openssl >/dev/null 2>&1; then
  mkdir -p "$WORK/tls"
  # MSYS rewrites "/CN=..." into a Windows path unless conversion is disabled.
  (cd "$WORK/tls" &&
    MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' \
    openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem \
      -days 1 -subj "/CN=fushi-pin-test" >/dev/null 2>&1)
  # Text payload on purpose: Windows `s_server -WWW` reads files in text mode
  # and truncates binary ones (a .wav came back as 40 bytes).
  printf '1\n00:00:00,000 --> 00:00:01,000\npinned\n\n' >"$WORK/tls/cue.srt"
  PIN="$(openssl x509 -in "$WORK/tls/cert.pem" -noout -fingerprint -sha256 | sed 's/.*=//')"
  PORT=$((20000 + RANDOM % 20000))
  (cd "$WORK/tls" && exec openssl s_server -quiet -accept "$PORT" \
    -cert cert.pem -key key.pem -WWW) >/dev/null 2>&1 &
  TLS_PID=$!
  sleep 2
  pin_status=0
  "$FFMPEG_MIN" -hide_banner -loglevel error -y -tls_pin_sha256 "$PIN" \
    -i "https://127.0.0.1:$PORT/cue.srt" "$WORK/tls/pinned.srt" \
    || pin_status=$?
  wrong_status=0
  "$FFMPEG_MIN" -hide_banner -loglevel error -y \
    -tls_pin_sha256 "00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff" \
    -i "https://127.0.0.1:$PORT/cue.srt" "$WORK/tls/wrong.srt" \
    >/dev/null 2>&1 || wrong_status=$?
  kill "$TLS_PID" >/dev/null 2>&1 || true
  if [ "$pin_status" -ne 0 ] || ! grep -q pinned "$WORK/tls/pinned.srt"; then
    echo "TLS PIN: matching fingerprint was rejected (exit $pin_status)" >&2
    exit 1
  fi
  if [ "$wrong_status" -eq 0 ]; then
    echo "TLS PIN: mismatching fingerprint was accepted" >&2
    exit 1
  fi
else
  echo "  (openssl not on PATH: end-to-end pin check skipped, option presence verified)"
fi

echo "[ffmpeg-min-smoke] exporting sentence audio at playback tempo (atempo)"
# Audiobook mining at playback speed (buildFfmpegClipArgs tempo=...) cuts the
# sentence clip through `-af atempo=R`. A minimal build without the atempo
# filter fails with "No such filter: 'atempo'" and the card silently loses its
# sentence audio; exercise the literal app call so a dropped filter fails here.
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 0.800 -i "$WORK/tone.wav" -vn -map_chapters -1 \
  -af "atempo=1.500" -c:a aac -ac 1 -b:a 64k "$WORK/tone.tempo.aac"
assert_nonempty "$WORK/tone.tempo.aac"

echo "[ffmpeg-min-smoke] extracting attached cover"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -i "$WORK/covered.m4a" -an -map 0:v:disp:attached_pic \
  -frames:v 1 -update 1 "$WORK/cover.jpg"
assert_nonempty "$WORK/cover.jpg"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -i "$WORK/covered-png.m4a" -an -map 0:v:disp:attached_pic \
  -frames:v 1 -update 1 "$WORK/cover-png.jpg"
assert_nonempty "$WORK/cover-png.jpg"

# Validate generated outputs with the full host build.
for output in \
  "$WORK/cue.gif" \
  "$WORK/frame.jpg" \
  "$WORK/av1-frame.jpg" \
  "$WORK/av1-cue.gif" \
  "$MP4_FIXTURE.aac" \
  "$MKV_FIXTURE.aac" \
  "$WORK/tone.ac3.aac" \
  "$WORK/tone.eac3.aac" \
  "$WORK/tone.wma.aac" \
  "$WORK/tone.wav.aac" \
  "$WORK/tone.tempo.aac" \
  "$WORK/cover.jpg" \
  "$WORK/cover-png.jpg"; do
  run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$output" -f null -
done

echo "[ffmpeg-min-smoke] synthesizing audiobook clip video (loop PNG + audio -> mov)"
# TODO-1096: mirror buildFfmpegImageAudioToVideoArgs
# (fushi/lib/src/media/audiobook/audiobook_clip_export.dart). The clip export
# feeds a single text PNG as a looping video stream (`-loop 1 -i clip.png`) and
# muxes mjpeg video + aac audio into a .mov. Reading the named PNG needs the
# image2 demuxer; a missing image2 makes ffmpeg exit -1094995529
# (AVERROR_INVALIDDATA, "Invalid data found when processing input"). Exercise the
# real binary so a dropped image2 demuxer fails the build, not the user.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y  -f lavfi -i "color=green:size=64x64:duration=1"  -frames:v 1 "$WORK/clip-text.png"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y  -loop 1 -i "$WORK/clip-text.png"  -i "$WORK/tone.wav"  -c:v mjpeg -pix_fmt yuvj420p -r 12  -vf "scale=64:64:force_original_aspect_ratio=decrease,pad=64:64:(ow-iw)/2:(oh-ih)/2:color=black"  -c:a aac -shortest "$WORK/clip.mov"
assert_nonempty "$WORK/clip.mov"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/clip.mov" -f null -

echo "[ffmpeg-min-smoke] probing audio RMS energy envelope (aresample/asetnsamples/astats/ametadata)"
# TODO-1096: mirror buildFfmpegPcmEnvelopeArgs
# (fushi/lib/src/media/video/audio_energy_probe.dart). Subtitle auto-align
# (TODO-701) probes per-frame RMS energy through the SAME bundled ffmpeg via
# `-af aresample=R,asetnsamples=n=N:p=0,astats=metadata=1:reset=1,ametadata=print:key=...`
# `-f null -`. A minimal build missing asetnsamples/astats/ametadata parses
# the filterchain unsuccessfully → empty envelope, silently breaking auto-align.
# Exercise the real binary so a dropped filter fails the build, not the user.
# The probe discards output via `-f null -`; a minimal build missing the null
# muxer fails with "Requested output format 'null' is not known" before any
# filter runs. Assert the muxer exists up front so a dropped null (or mov)
# fails loudly here instead of silently breaking runtime auto-align.
"$FFMPEG_MIN" -hide_banner -muxers > "$WORK/muxers.txt" 2>&1
if ! grep -qw null "$WORK/muxers.txt" || ! grep -qw mov "$WORK/muxers.txt"; then
  echo "MISSING MUXER (need null + mov for energy probe / clip synth):"
  cat "$WORK/muxers.txt"
  exit 1
fi
# The null muxer's default audio encoder is pcm_s16le; `-f null -` opens the
# null output with it. A build carrying the null muxer but missing the
# pcm_s16le encoder fails with "Default encoder for format null (codec
# pcm_s16le) ... Encoder not found" (TODO-1096). Assert it exists up front so a
# dropped encoder fails loudly here instead of at runtime auto-align.
"$FFMPEG_MIN" -hide_banner -encoders > "$WORK/encoders.txt" 2>&1
if ! grep -qw pcm_s16le "$WORK/encoders.txt"; then
  echo "MISSING ENCODER (need pcm_s16le for the -f null energy probe):"
  cat "$WORK/encoders.txt"
  exit 1
fi
echo "+ $FFMPEG_MIN -hide_banner -nostats -i $WORK/tone.wav -af aresample=8000,asetnsamples=n=400:p=0,astats=metadata=1:reset=1,ametadata=print:key=lavfi.astats.Overall.RMS_level -f null -"
# Capture stderr so a probe failure shows the real ffmpeg error, not just an
# exit code (this is the app's literal call: -f null - to read astats metadata).
if ! "$FFMPEG_MIN" -hide_banner -nostats -i "$WORK/tone.wav" -af "aresample=8000,asetnsamples=n=400:p=0,astats=metadata=1:reset=1,ametadata=print:key=lavfi.astats.Overall.RMS_level" -f null - >"$WORK/rms.log" 2>&1; then
  echo "[smoke] energy probe FAILED:"
  cat "$WORK/rms.log"
  exit 1
fi
assert_log_contains "$WORK/rms.log" "lavfi.astats.Overall.RMS_level"

echo "[ffmpeg-min-smoke] verifying network protocols (http/https/tls for YouTube mining)"
# TODO-1214: YouTube/remote mining feeds ffmpeg an http(s) googlevideo stream and
# adds -reconnect* input options (buildFfmpegRemoteInputArgs,
# fushi/lib/src/utils/misc/desktop_audio_clipper.dart). A build without
# --enable-network has NO http/https protocol, so opening the URL and the
# -reconnect option both fail (AVERROR_OPTION_NOT_FOUND). Assert the protocols
# exist up front so a dropped --enable-network fails loudly here, not at runtime.
"$FFMPEG_MIN" -hide_banner -protocols > "$WORK/protocols.txt" 2>&1
for proto in http https tls tcp; do
  if ! grep -qw "$proto" "$WORK/protocols.txt"; then
    echo "MISSING PROTOCOL (need $proto for YouTube/remote mining, TODO-1214):"
    cat "$WORK/protocols.txt"
    exit 1
  fi
done

echo "[ffmpeg-min-smoke] verifying libx264 encoder + mp4 clip export (TODO-1257)"
# TODO-1257: clip export writes an H.264 .mp4 (universally openable in any
# player/browser). Needs the libx264 encoder + mp4 muxer. Assert the encoder is
# present, then actually re-encode to a real .mp4 and validate it with the
# fixture build so a dropped libx264/mp4 fails the build, not the user.
"$FFMPEG_MIN" -hide_banner -encoders > "$WORK/encoders2.txt" 2>&1
if ! grep -qw libx264 "$WORK/encoders2.txt"; then
  echo "MISSING ENCODER (need libx264 for h264 mp4 clip export, TODO-1257):"
  cat "$WORK/encoders2.txt"
  exit 1
fi
"$FFMPEG_MIN" -hide_banner -muxers > "$WORK/muxers2.txt" 2>&1
if ! grep -qw mp4 "$WORK/muxers2.txt"; then
  echo "MISSING MUXER (need mp4 for h264 clip export, TODO-1257):"
  cat "$WORK/muxers2.txt"
  exit 1
fi
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" \
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -movflags +faststart \
  "$WORK/clip.mp4"
assert_nonempty "$WORK/clip.mp4"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/clip.mp4" -f null -

echo "[ffmpeg-min-smoke] verifying WebM synchronized mining clips (VP9/AV1 + Opus)"
# 制卡「音画同步片段」默认 WebM：Anki 桌面 Qt WebEngine 没有 H.264/AAC，卡片内
# <video> 只能放 VP9/AV1 + Opus。参数形态与 synchronized_video_exporter.dart 一致。
for want in libvpx-vp9 libopus; do
  if ! grep -qw -- "$want" "$WORK/encoders2.txt"; then
    echo "MISSING ENCODER (need $want for WebM synchronized mining clips):"
    cat "$WORK/encoders2.txt"
    exit 1
  fi
done
if ! grep -qw webm "$WORK/muxers2.txt"; then
  echo "MISSING MUXER (need webm for synchronized mining clips):"
  cat "$WORK/muxers2.txt"
  exit 1
fi
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" \
  -map 0:v:0 -map 1:a:0 -vf "setpts=PTS,scale=w='trunc(min(960,iw)/2)*2':h=-2,fps=24,format=yuv420p" \
  -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -crf 34 -b:v 0 \
  -c:a libopus -b:a 96k -ac 2 -ar 48000 -f webm "$WORK/clip-vp9.webm"
assert_nonempty "$WORK/clip-vp9.webm"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/clip-vp9.webm" -f null -
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" \
  -map 0:v:0 -map 0:a:0 -vf "scale=w='trunc(min(960,iw)/2)*2':h=-2,fps=24,format=yuv420p" \
  -c:v libsvtav1 -preset 8 -crf 36 \
  -c:a libopus -b:a 96k -ac 2 -ar 48000 -f webm "$WORK/clip-av1.webm"
assert_nonempty "$WORK/clip-av1.webm"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/clip-av1.webm" -f null -

echo "[ffmpeg-min-smoke] verifying gal window recording clips (concat demuxer, WebM + MP4)"
# galgame 窗口录像制卡：逐帧 JPEG 按真实时间戳排成 ffconcat 列表，`-f concat -safe 0`
# 读入后编码。`-safe` 是 concat demuxer 的私有选项，缺 concat 时报 "Unrecognized
# option 'safe'"。参数形态与 galgame_window_video.dart buildGalWindowVideoArgs 一致
# （WebM 档 = synchronizedClipVideoArgs/AudioArgs + 960 宽上限；MP4 档逐字相同）。
mkdir -p "$WORK/gal"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y -i "$MP4_FIXTURE" \
  -vf fps=4 -frames:v 4 -q:v 3 "$WORK/gal/frame_%05d.jpg"
for i in 1 2 3 4; do assert_nonempty "$WORK/gal/frame_0000$i.jpg"; done
{
  echo "ffconcat version 1.0"
  for i in 1 2 3 4; do
    echo "file 'frame_0000$i.jpg'"
    echo "duration 0.250"
  done
  echo "file 'frame_00004.jpg'"
} > "$WORK/gal/frames.ffconcat"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -f concat -safe 0 -i "$WORK/gal/frames.ffconcat" -i "$MP4_FIXTURE.aac" \
  -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -crf 34 -b:v 0 -pix_fmt yuv420p \
  -vf "scale=w='trunc(min(960,iw)/2)*2':h=-2" \
  -c:a libopus -b:a 96k -ac 2 -ar 48000 -f webm "$WORK/gal/clip.webm"
assert_nonempty "$WORK/gal/clip.webm"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/gal/clip.webm" -f null -
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -f concat -safe 0 -i "$WORK/gal/frames.ffconcat" -i "$MP4_FIXTURE.aac" \
  -c:v libx264 -preset veryfast -crf 26 -pix_fmt yuv420p \
  -vf "scale=trunc(iw/2)*2:trunc(ih/2)*2" \
  -c:a aac -b:a 128k -movflags +faststart "$WORK/gal/clip.mp4"
assert_nonempty "$WORK/gal/clip.mp4"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/gal/clip.mp4" -f null -

echo "[ffmpeg-min-smoke] verifying mpegts muxer for interconnect HLS transcode segments (BUG-2630)"
# 互联 host 按档转码：一段一个短命 ffmpeg，输入侧 -ss/-to 切段、libx264 + aac 编码、
# 以 MPEG-TS 写到 stdout，-output_ts_offset 把段内时间轴平移到片中绝对位置（这正是
# live_transcode.dart buildTranscodeSegmentArgs 的形状）。TS 的 h264 要 Annex B，靠
# 已编入的 h264_mp4toannexb bsf 自动插入。
if ! grep -qw mpegts "$WORK/muxers2.txt"; then
  echo "MISSING MUXER (need mpegts for interconnect HLS transcode segments, BUG-2630):"
  cat "$WORK/muxers2.txt"
  exit 1
fi
run "$FFMPEG_MIN" -hide_banner -nostdin -loglevel error -y \
  -ss 0.100 -t 0.600 -i "$MP4_FIXTURE" \
  -map 0:v:0 -map '0:a:0?' -sn \
  -c:v libx264 -preset veryfast -b:v 400k -maxrate 400k -bufsize 800k \
  -profile:v high -pix_fmt yuv420p -g 600 -keyint_min 600 -sc_threshold 0 -bf 0 \
  -af aresample=first_pts=0 \
  -c:a aac -b:a 64k -ac 2 -muxdelay 0 -muxpreload 0 -output_ts_offset 6 \
  -f mpegts "$WORK/seg.ts"
assert_nonempty "$WORK/seg.ts"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/seg.ts" -f null -

# 第二段：只换 -ss 与 -output_ts_offset，与 host 逐段起一个 ffmpeg 同形。
run "$FFMPEG_MIN" -hide_banner -nostdin -loglevel error -y \
  -ss 0.700 -t 0.600 -i "$MP4_FIXTURE" \
  -map 0:v:0 -map '0:a:0?' -sn \
  -c:v libx264 -preset veryfast -b:v 400k -maxrate 400k -bufsize 800k \
  -profile:v high -pix_fmt yuv420p -g 600 -keyint_min 600 -sc_threshold 0 -bf 0 \
  -af aresample=first_pts=0 \
  -c:a aac -b:a 64k -ac 2 -muxdelay 0 -muxpreload 0 -output_ts_offset 7 \
  -f mpegts "$WORK/seg2.ts"
assert_nonempty "$WORK/seg2.ts"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/seg2.ts" -f null -

# BUG-2630 第三段：只验单段 start_time 不够——`-output_ts_offset` 平移 PTS 与 DTS
# 两者，有 B 帧时段首关键帧的 DTS 比 PTS 早一个重排延迟，start_time 看上去仍
# 「≈ 偏移」，而 hls demuxer 判 seek 落点比的是 DTS，会把整段丢掉、落到下一段。
# 这里直接验**段首视频关键帧的 DTS** 不早于该段的名义起点（关 B 帧后 DTS == PTS）。
# 两段的取材区间都必须落在夹具内：sub.srt 止于 00:00:01,400 且夹具用 -shortest，
# 整个 MP4 夹具只有约 1.4 s —— 越界的那一段 ffmpeg 会退出 0 却写出 0 字节。
seg_key_dts() {
  "$FFPROBE_MIN" -v error -select_streams v:0 -show_packets \
    -show_entries packet=dts_time,flags -of csv=p=0 -read_intervals '%+#40' "$1" \
    | awk -F, '$2 ~ /K/ && !n++ { print $1 }'
}
for probe in "seg.ts 6" "seg2.ts 7"; do
  set -- $probe
  actual="$(seg_key_dts "$WORK/$1")"
  if [ -z "$actual" ]; then
    echo "NO VIDEO KEYFRAME in $1 (BUG-2630)"
    exit 1
  fi
  # 判据是「不得**早**于名义位置」：seek 点不落在帧边界时首帧会晚一点（无害，hls
  # 照收），早一点点才是 BUG-2630 第三段（整段被丢）。容差 1 ms 吃掉 90 kHz 量化；
  # 上界 0.5 s 兜住「偏移整个写错」。
  if ! awk -v a="$actual" -v n="$2" 'BEGIN { exit !(a >= n - 0.001 && a < n + 0.5) }'; then
    echo "SEGMENT DTS OFF (BUG-2630): $1 first video keyframe dts=$actual, nominal=$2"
    echo "  -> hls.c compares DTS against first_timestamp + sum(EXTINF); an early"
    echo "     keyframe makes the demuxer discard the whole segment on seek."
    exit 1
  fi
done

echo "[ffmpeg-min-smoke] verifying movtext encoder + soft-subtitle clip mux"
# Clip export muxes the subtitle the user is actually watching into the exported
# .mp4 as a soft subtitle stream. The cues live in Dart memory (Fushi renders
# subtitles in a Flutter overlay, not via libmpv), so they are written out as a
# temporary SRT and fed to ffmpeg as a second input -- which needs the srt
# demuxer + subrip decoder on the way in, and the movtext ENCODER on the way out
# (ISO-BMFF only accepts 3GPP Timed Text). The movtext *decoder* has always been
# enabled for reading embedded mp4 subs; the encoder is a separate switch and was
# missing, which made every export silently fall back to a subtitle-less clip.
"$FFMPEG_MIN" -hide_banner -encoders > "$WORK/encoders3.txt" 2>&1
if ! grep -qw mov_text "$WORK/encoders3.txt"; then
  echo "MISSING ENCODER (need movtext to mux soft subtitles into exported mp4 clips):"
  cat "$WORK/encoders3.txt"
  exit 1
fi
cat > "$WORK/clipsub.srt" <<'SRT'
1
00:00:00,100 --> 00:00:00,900
テスト字幕
SRT
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -ss 0.100 -t 1.000 -i "$MP4_FIXTURE" \
  -i "$WORK/clipsub.srt" \
  -map 0:v:0 -map '0:a?' -map 1:s:0 \
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -c:s mov_text \
  -movflags +faststart \
  "$WORK/clip-subbed.mp4"
assert_nonempty "$WORK/clip-subbed.mp4"
# The subtitle stream must survive into the output, not just "ffmpeg exited 0".
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -i "$WORK/clip-subbed.mp4" -map 0:s:0 "$WORK/clip-subbed.srt"
assert_nonempty "$WORK/clip-subbed.srt"

echo "[ffmpeg-min-smoke] verifying audiobook studio loudness + M4B export"
# Audiobook studio (fushi/lib/src/media/audiobook/tts/studio/). Mirrors the app:
#   1. per-sentence encode (buildTtsSegmentEncodeArgs): one sentence ->
#      aresample + mono + fixed per-voice gain + one codec frame of silence on
#      each side (asetpts + aresample async, apad) -> AAC, `-f mp4`. Dart packs
#      the frames of all sentences into the chapter .m4a, without ffmpeg;
#   2. joining files (book export, re-encoded sources): ffconcat list through
#      aresample async;
#   3. book export (buildAudiobookExportArgs): concat the chapter files with
#      `-c copy`, chapters/metadata from an ;FFMETADATA1 side input
#      (`-f ffmetadata`), jpg/png cover as attached_pic, `-f ipod` -> .m4b.
# Plus the measurement / trim / limiter / silence filters the studio may use
# (ebur128, loudnorm print_format=json, volume, alimiter, apad, anullsrc).
"$FFMPEG_MIN" -hide_banner -nostats -i "$WORK/tone.wav" \
  -af "loudnorm=I=-19:TP=-3:LRA=11:print_format=json" -f null - \
  >"$WORK/loudnorm.log" 2>&1 || { cat "$WORK/loudnorm.log" >&2; exit 1; }
assert_log_contains "$WORK/loudnorm.log" '"input_i"'
"$FFMPEG_MIN" -hide_banner -nostats -i "$WORK/tone.wav" \
  -af "ebur128=peak=true" -f null - \
  >"$WORK/ebur128.log" 2>&1 || { cat "$WORK/ebur128.log" >&2; exit 1; }
assert_log_contains "$WORK/ebur128.log" "Integrated loudness"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
  -filter_complex "anullsrc=r=44100:cl=mono:d=0.5[gap];[gap]volume=-1.0dB,alimiter=limit=0.84,apad=pad_dur=0.3[out]" \
  -map "[out]" -c:a aac -f mp4 "$WORK/gap.m4a"
assert_nonempty "$WORK/gap.m4a"
run "$FFMPEG_MIN" -hide_banner -loglevel error -y -i "$WORK/tone.wav" -vn \
  -af "aresample=44100,aformat=channel_layouts=mono,volume=-1.50dB,asetpts=(N+1024)/SR/TB,aresample=async=1:first_pts=0,apad=pad_len=1024" \
  -c:a aac -b:a 96k -map_metadata -1 -f mp4 "$WORK/sentence.m4a"
assert_nonempty "$WORK/sentence.m4a"
mkdir -p "$WORK/book"
# Entries are relative to the list file: on Windows the MSYS2 /tmp path in an
# absolute entry is not a path the native ffmpeg.exe can open.
cp "$WORK/tone.wav" "$WORK/book/tone.wav"
{
  echo "ffconcat version 1.0"
  echo "file 'tone.wav'"
  echo "duration 2.000"
  echo "file 'tone.wav'"
  echo "duration 2.000"
} > "$WORK/book/ch.ffconcat"
for ch in 1 2; do
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
    -f concat -safe 0 -i "$WORK/book/ch.ffconcat" -vn \
    -af "aresample=async=1:min_hard_comp=0.010:first_pts=0,loudnorm=I=-19:TP=-3:LRA=11,aresample=44100" \
    -ac 1 -c:a aac -b:a 96k -f mp4 "$WORK/book/ch$ch.m4a"
  assert_nonempty "$WORK/book/ch$ch.m4a"
done
{
  echo "ffconcat version 1.0"
  echo "file 'ch1.m4a'"
  echo "duration 4.000"
  echo "file 'ch2.m4a'"
  echo "duration 4.000"
} > "$WORK/book/book.ffconcat"
cat >"$WORK/book/book.ffmeta" <<'META'
;FFMETADATA1
title=Fushi Smoke Book
album=Fushi Smoke Book
artist=Fushi Narrator
album_artist=Fushi Narrator

[CHAPTER]
TIMEBASE=1/1000
START=0
END=4000
title=第一章

[CHAPTER]
TIMEBASE=1/1000
START=4000
END=8000
title=第二章
META
for cover in cover.jpg cover.png; do
  run "$FFMPEG_MIN" -hide_banner -loglevel error -y \
    -f concat -safe 0 -i "$WORK/book/book.ffconcat" \
    -f ffmetadata -i "$WORK/book/book.ffmeta" -i "$WORK/$cover" \
    -map 0:a -map 2:v -map_metadata 1 -map_chapters 1 \
    -c copy -disposition:v:0 attached_pic -f ipod "$WORK/book/book-$cover.m4b"
  assert_nonempty "$WORK/book/book-$cover.m4b"
  "$FIXTURE_FFMPEG" -hide_banner -i "$WORK/book/book-$cover.m4b" >"$WORK/book/book-$cover.log" 2>&1 || true
  assert_log_contains "$WORK/book/book-$cover.log" "major_brand *: *M4[AB]"
  assert_log_contains "$WORK/book/book-$cover.log" "Chapter #0:1"
  assert_log_contains "$WORK/book/book-$cover.log" "title *: *Fushi Smoke Book"
  assert_log_contains "$WORK/book/book-$cover.log" "attached pic"
  run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -i "$WORK/book/book-$cover.m4b" -map 0:a -f null -
done

echo "[ffmpeg-min-smoke] verifying bundled ffprobe (BUG-1420)"
# BUG-1420: ffprobe was never built (--disable-ffprobe) even though Dart's
# resolveFfprobeExecutable() has always assumed it ships next to ffmpeg. Both of
# its consumers swallow the resulting ProcessException and degrade silently, so
# nothing ever went red. Exercise the two REAL argument shapes here, so a future
# --disable-ffprobe (or a JSON writer dropped by --disable-everything) fails the
# build instead of silently disabling two features for every user without a
# system ffmpeg on PATH.
if [ ! -x "$FFPROBE_MIN" ]; then
  echo "[ffmpeg-min-smoke] missing ffprobe binary: $FFPROBE_MIN" >&2
  echo "  build-ffmpeg-min.sh must pass --enable-ffprobe (BUG-1420)." >&2
  exit 1
fi

# Shape 1: container tag extraction -- buildFfprobeFormatTagsArgs()
# (fushi/lib/src/utils/misc/desktop_audio_clipper.dart). Feeds an audiobook file
# and reads format.tags.{title,artist,album}; a null result makes the importer
# fall back to the bare filename.
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=440:duration=1" \
  -c:a aac \
  -metadata title="Fushi Probe Title" \
  -metadata artist="Fushi Probe Artist" \
  -metadata album="Fushi Probe Album" \
  "$WORK/tagged.m4a"
"$FFPROBE_MIN" -v quiet -print_format json -show_format \
  "$WORK/tagged.m4a" >"$WORK/tags.json" 2>"$WORK/tags.err" || {
  echo "[ffmpeg-min-smoke] ffprobe -show_format failed:" >&2
  cat "$WORK/tags.err" >&2
  exit 1
}
assert_nonempty "$WORK/tags.json"
assert_log_contains "$WORK/tags.json" "Fushi Probe Title"
assert_log_contains "$WORK/tags.json" "Fushi Probe Artist"

# Shape 2: font attachment enumeration -- _enumerateFontAttachments()
# (fushi/lib/src/media/video/subtitle_embedded_fonts.dart). `-select_streams t`
# lists only attachment streams; the result drives ASS rendering with the video's
# own embedded fonts instead of the system fallback.
printf 'not-a-real-font-but-ffprobe-only-lists-the-stream' >"$WORK/fake.ttf"
run "$FIXTURE_FFMPEG" -hide_banner -loglevel error -y \
  -i "$MKV_FIXTURE" -c copy \
  -attach "$WORK/fake.ttf" \
  -metadata:s:t mimetype=application/x-truetype-font \
  "$WORK/attached.mkv"
"$FFPROBE_MIN" -v quiet -print_format json -show_streams -select_streams t \
  "$WORK/attached.mkv" >"$WORK/attachments.json" 2>"$WORK/attachments.err" || {
  echo "[ffmpeg-min-smoke] ffprobe -select_streams t failed:" >&2
  cat "$WORK/attachments.err" >&2
  exit 1
}
assert_nonempty "$WORK/attachments.json"
assert_log_contains "$WORK/attachments.json" "fake.ttf"

# BUG-1443: 自包含检查。上面所有断言都跑在**刚装完依赖的构建机**上，dylib 就在
# /opt/homebrew 下，所以「能跑」完全不代表用户机上能跑。macOS 的 ffmpeg 曾就这样
# 带着 4 条 Homebrew 动态依赖进了发版流水线，在装配步 `Abort trap: 6` (exit 134)。
# 这里直接看动态依赖表：凡是指向包管理器 / 家目录的共享库，一律当场失败——
# 构建机是唯一能便宜地发现这件事的地方，别再让它漏到发版。
assert_self_contained() {
  local binary="$1"
  local deps=""
  case "$(uname -s)" in
    # BUG-1668：按「依赖行必有缩进」取，别再用 `tail -n +2` 跳过表头。
    # `otool -L` 对**瘦**二进制只有一行表头（`/path/ffmpeg:`），对 **universal**
    # 则是每个架构一段：
    #     /path/ffmpeg (architecture x86_64):
    #     <TAB>/usr/lib/libSystem.B.dylib …
    #     /path/ffmpeg (architecture arm64):
    #     <TAB>/usr/lib/libSystem.B.dylib …
    # `tail -n +2` 只吃掉第一行，第二个架构的表头会被当成一条依赖；它是产物自身的
    # 绝对路径，在 CI 上正好长成 /Users/runner/…，直接命中下面的黑名单 → 产物明明
    # 自包含却报 FATAL（实测：改出 universal 后 CI 第一次就栽在这）。
    # 依赖行一律以制表符/空格开头、表头一律顶格，按缩进筛既修了假阳性，又顺带把
    # **两个架构**的依赖都纳入检查（比原来只看一段更严）。
    Darwin) deps="$(otool -L "$binary" | awk '/^[[:space:]]/ {print $1}')" ;;
    Linux) deps="$(objdump -p "$binary" | awk '/NEEDED|RPATH|RUNPATH/ {print $2}')
$(ldd "$binary" 2>/dev/null | awk '{print $3}')" ;;
    # Windows/MSYS：ffmpeg.exe 依赖同目录改名后的 fbd*.dll（与 libmpv 共用），
    # 闭包由 package_libmpv.py 构造、build_libmpv.ps1 以纯系统 PATH 实跑验证。
    *) echo "[ffmpeg-min-smoke] self-contained check skipped on $(uname -s)"; return 0 ;;
  esac
  local foreign
  foreign="$(printf '%s\n' "$deps" | grep -E '^/(opt/homebrew|opt/local|usr/local|home|Users)/' || true)"
  if [ -n "$foreign" ]; then
    echo "[ffmpeg-min-smoke] FATAL(BUG-1443): $binary 依赖构建机专有的共享库：" >&2
    printf '%s\n' "$foreign" >&2
    echo "[ffmpeg-min-smoke] 这些路径在用户机上不存在，运行时直接 dyld/ld.so 崩溃。" >&2
    echo "[ffmpeg-min-smoke] 统一 FFmpeg 的依赖只能是系统库或 @rpath 下随包的 framework（tool/ffmpeg-unified/mobile/build_macos.sh）。" >&2
    exit 1
  fi
  echo "[ffmpeg-min-smoke] self-contained OK: $binary"
}
assert_self_contained "$FFMPEG_MIN"
assert_self_contained "$FFPROBE_MIN"

echo "[ffmpeg-min-smoke] PASS"
