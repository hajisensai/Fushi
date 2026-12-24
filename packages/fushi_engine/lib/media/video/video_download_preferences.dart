/// 视频下载 / 「AI 下视频」的偏好键与「跳过特典」的读侧。
///
/// 只有键名与一个布尔：app 的 `PreferencesRepository`、下载运行时与会话默认值
/// （`acquisition/video_acquisition_prefs.dart`）共用。**键值冻结**（存量持久化名）。
library;

import 'package:fushi_engine/foundation/pref_store.dart';

/// 默认画质：`''` 未设置 / `ask` / 固定档。
const String kAiVideoDownloadQualityPref = 'ai_video_download_quality';

/// 片源偏好：`''` / `best` / `bluray` / `web`。
const String kAiVideoDownloadSourcePref = 'ai_video_download_source';

/// 码率偏好：`''` / `high` / `low`。
const String kAiVideoDownloadBitratePref = 'ai_video_download_bitrate';

/// 字幕语言：`''` / `ask` / `original` / 语言码 / `none`。
const String kAiVideoDownloadSubtitleLanguagePref =
    'ai_video_download_subtitle_language';

/// 下载进受管视频来源时跳过特典。
const String kVideoDownloadSkipExtrasPref = 'video_download_skip_extras';

/// 「下载时跳过特典」（默认关：整颗种子全下）。下载运行时每轮现读、AI 下视频会话
/// 开场读、设置页读写都走这一份解码。
bool readVideoDownloadSkipExtras(PrefStore prefs) =>
    prefs.prefOf<bool>(kVideoDownloadSkipExtrasPref, false);
