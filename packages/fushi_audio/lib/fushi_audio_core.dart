/// fushi_audio 的**零 Flutter** 子集：字幕解析、有声书仓储、匹配对齐。
///
/// 无头服务端（`packages/fushi_server`）import 这个 barrel。本包 pubspec 已不
/// 声明 Flutter SDK，全 barrel `fushi_audio.dart` 与本 barrel 等价；原来的重文件
/// （just_audio 播放控制器 / 存储平台装配 / 字符集插件实现）已搬到 app 的
/// `fushi/lib/src/media/audiobook/`，经本包的装配点注入。
///
/// 判定：analyzer 规则 `fushi_pure_dart_package_imports`（`packages/fushi_lints`）。
library fushi_audio_core;

// Parsers
export 'src/parsers/srt_parser.dart';
export 'src/parsers/vtt_parser.dart';
export 'src/parsers/lrc_parser.dart';
export 'src/parsers/ass_parser.dart';
export 'src/parsers/smil_parser.dart';
export 'src/parsers/json_alignment_parser.dart';
export 'src/parsers/text_file_io.dart';
export 'src/parsers/subtitle_markup.dart';

// Audiobook core
export 'src/audiobook/audiobook_model.dart';
export 'src/audiobook/audiobook_identity.dart';
export 'src/audiobook/audiobook_cue_store.dart';
export 'src/audiobook/audiobook_health.dart';
export 'src/audiobook/audiobook_repository.dart';
export 'src/audiobook/audiobook_storage.dart';
export 'src/audiobook/audiobook_local_files.dart';
export 'src/audiobook/audiobook_playback_files.dart';
export 'src/audiobook/legacy_audio_root_repair.dart';
export 'src/audiobook/audiobook_position_rebase.dart';
export 'src/audiobook/audio_file_sort.dart';
export 'src/audiobook/audiobook_track_timeline.dart';
export 'src/audiobook/audiobook_cue_index.dart';
export 'src/audiobook/cue_edge_watch.dart';
export 'src/audiobook/sign_run_cues.dart';
export 'src/audiobook/playback_coordinator.dart';
export 'src/audiobook/text_leads.dart';
export 'src/audiobook/remote_audio_binding.dart';
export 'src/audiobook/srt_book_model.dart';
export 'src/audiobook/srt_book_repository.dart';
export 'src/audiobook/reader_position_model.dart';
export 'src/audiobook/reader_progress_store.dart';
export 'src/audiobook/reading_statistic_model.dart';
export 'src/audiobook/study_clock.dart';
export 'src/audiobook/bookmark_repository.dart';
export 'src/audiobook/favorite_sentence_repository.dart';

// Matching & alignment
export 'src/matching/audio_text_normalizer.dart';
export 'src/matching/epub_srt_matcher.dart';
export 'src/matching/epub_cue_matcher.dart';
export 'src/matching/anchor_gap_filler.dart';
export 'src/matching/collection_audio_matcher.dart';
export 'src/matching/cue_char_timing.dart';
export 'src/matching/cue_file_index_assigner.dart';
export 'src/matching/cue_sentence_resegmenter.dart';
export 'src/matching/subtitle_rematch_codec.dart';
export 'src/matching/cue_chapter_plan.dart';
export 'src/matching/cues_to_epub.dart';
export 'src/matching/epub_builder.dart';
