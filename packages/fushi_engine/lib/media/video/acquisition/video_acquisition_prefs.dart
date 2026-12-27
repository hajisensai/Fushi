/// 「AI 下视频」会话默认值的读侧。
///
/// app 的 `PreferencesRepository` 与无头服务端的 `ServerPrefs` 都是 [PrefStore]，读
/// 同一张 `preferences` 表的同一组键（`video_download_preferences.dart`）：会话开场的
/// 默认画质 / 片源 / 码率 / 字幕语言与「跳过特典」只在这里拼一次。
library;

import 'package:fushi_core/fushi_core.dart' show MediaSourceRow, rawPrefAccess;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart';
import 'package:fushi_engine/media/video/video_download_preferences.dart';

@rawPrefAccess
String _string(PrefStore prefs, String key) => prefs.prefOf<String>(key, '');

/// 开一场会话时的默认值。[defaultSourceId] 为 0 / null = 没选默认目标来源；
/// [locale] 是**说话那个人**的界面语言。
VideoAcquisitionDefaults readVideoAcquisitionDefaults(
  PrefStore prefs, {
  required List<MediaSourceRow> sources,
  required int? defaultSourceId,
  required String locale,
}) => VideoAcquisitionDefaults(
  qualityPref: _string(prefs, kAiVideoDownloadQualityPref),
  sourcePref: VideoAcquisitionSourcePref.parse(
    _string(prefs, kAiVideoDownloadSourcePref),
  ),
  bitratePref: VideoAcquisitionBitratePref.parse(
    _string(prefs, kAiVideoDownloadBitratePref),
  ),
  subtitleLanguagePref: _string(prefs, kAiVideoDownloadSubtitleLanguagePref),
  sources: <VideoAcquisitionSource>[
    for (final MediaSourceRow source in sources)
      VideoAcquisitionSource(id: source.id, label: source.label),
  ],
  defaultSourceId: (defaultSourceId ?? 0) == 0 ? null : defaultSourceId,
  locale: locale,
  skipExtras: readVideoDownloadSkipExtras(prefs),
);

/// 「以后默认」勾选写回的偏好键。
String videoAcquisitionPreferenceKey(VideoAcquisitionPreference preference) =>
    switch (preference) {
      VideoAcquisitionPreference.quality => kAiVideoDownloadQualityPref,
      VideoAcquisitionPreference.subtitleLanguage =>
        kAiVideoDownloadSubtitleLanguagePref,
    };
