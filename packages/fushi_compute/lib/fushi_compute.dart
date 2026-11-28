/// native/fushi_compute 的 FFI 绑定。各域（归档 / 哈希 / 字体 / 图像 / 音乐分析 / OCR 后段 / TS 解复用 / 文本匹配 / 信号处理 / 解析 / 加密 / 学习统计派生 / Discord 动态）在 `src/<域>/`，
/// 硬依赖、没有 Dart 回退：库或某域符号缺失时抛 [FushiComputeUnavailableError]。
library;

export 'src/archive/fushi_compute_archive.dart';
export 'src/crypto/fushi_compute_crypto.dart';
export 'src/font/fushi_font.dart';
export 'src/fushi_compute_library.dart';
export 'src/galcal/fushi_compute_galcal.dart';
export 'src/hash/ffc_hash.dart';
export 'src/image/fushi_compute_avif_animation.dart';
export 'src/image/fushi_compute_bitmap_subtitle.dart';
export 'src/image/fushi_compute_image.dart';
export 'src/linked_crates.dart';
export 'src/music_analysis/fushi_compute_music_analysis.dart';
export 'src/native_events/native_event_port.dart';
export 'src/ocr/fushi_compute_ocr.dart';
export 'src/ocr/fushi_compute_ocr_line.dart';
export 'src/pano/fushi_compute_pano.dart';
export 'src/presence/ffc_presence.dart';
export 'src/parse/anidb.dart';
export 'src/parse/anki_media.dart';
export 'src/parse/bencode.dart';
export 'src/parse/danmaku.dart';
export 'src/parse/epub.dart';
export 'src/parse/fold.dart';
export 'src/parse/fribb.dart';
export 'src/parse/media_name.dart';
export 'src/parse/sanitize.dart';
export 'src/parse/study_chars.dart';
export 'src/parse/subtitle.dart';
export 'src/parse/subtitle_timing.dart';
export 'src/parse/tts_split.dart';
export 'src/signal/ffc_signal.dart';
export 'src/stats/fushi_compute_stats.dart';
export 'src/text/cue_match.dart';
export 'src/text/legacy_text.dart';
export 'src/ts/fushi_compute_ts.dart';
export 'src/upscale/fushi_compute_upscale.dart';
