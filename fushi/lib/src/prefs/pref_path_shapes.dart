/// 路径类偏好键的值形态（第 3 批 D2，设计 `docs/specs/2026-12-01-batch3-single-migration.md`
/// §3.1「清单」：路径类偏好键的值形态写在 `PrefKey.pathShape` 上）。
///
/// 这些键的值在库里存逻辑路径文本（`StoredPath`）：v183 `d2/preferences` /
/// `d2/profile_settings` 按形态改写存量，`FushiDatabase` 的偏好读写边界按形态换算。登记处
/// 在 [kAppPrefKeyDefs]（`app_pref_keys.dart`）、`backupContentPrefKeyDefs`（字体目录 / 旧字体
/// 列表 / 本地发音库清单 / 音频来源配置，`backup_service.dart`）与 `SyncRepository.prefKeyDefs`
/// （下载根两键）；
/// 守卫 `test/prefs/pref_path_shape_coverage_test.dart` 要求旧 `path_rebase_coverage.dart`
/// 里每个 documentsRooted / supportRooted 偏好都在 `PrefKey` 上带形态。
library;

import 'package:fushi_core/fushi_core.dart';

/// 字体 catalog：`{version, fonts: [{id, name, path}]}`（无 `PrefCodec` 标签）。
const PathValueShape kFontCatalogPathShape = JsonPathShape(
  JsonField('fonts', JsonListOf(JsonField('path', JsonPathString()))),
);

/// 字体列表（旧影子列表与各用途字体）：`[{name, path, enabled}]`。
const PathValueShape kFontListPathShape = JsonPathShape(
  JsonListOf(JsonField('path', JsonPathString())),
);

/// 本地发音库列表 `local_audio_dbs`：`[{path, displayName, enabled}]`。
const PathValueShape kLocalAudioDbsPathShape = JsonPathShape(
  JsonListOf(JsonField('path', JsonPathString())),
);

/// 类型化音频来源配置 `audio_source_configs`：只有 `kind = localAudio` 的条目带 `path`。
const PathValueShape kAudioSourceConfigsPathShape = JsonPathShape(
  JsonListOf(
    JsonField(
      'path',
      JsonPathString(),
      whereKey: 'kind',
      whereValue: 'localAudio',
    ),
  ),
);

/// 旧单库路径 `local_audio_db_path`：裸路径（空串 = 未设置）。
const PathValueShape kLocalAudioDbPathShape = BarePathShape();

/// v55 legacy 游戏库 `galgame_library`：`[{id, name, exePath, workdir, coverPath}]`，
/// 三个字段都是文件引用（exe / 工作目录是外部路径，落 `fushi-ext:` 原样保留）。
const PathValueShape kLegacyGalgameLibraryPathShape = JsonPathShape(
  JsonListOf(
    JsonAllOf(<JsonPathNode>[
      JsonField('exePath', JsonPathString()),
      JsonField('workdir', JsonPathString()),
      JsonField('coverPath', JsonPathString()),
    ]),
  ),
);

/// 远端视频手选字幕来源 `video_remote_subtitle`：`{条目键: 字幕来源四态编码}`。
const PathValueShape kVideoRemoteSubtitlePathShape = JsonPathShape(
  JsonMapValues(JsonSubtitleSource()),
);

/// 远端视频按集记下的本机字幕档 `video_remote_subtitle_files`：`{集键: [路径, ...]}`。
const PathValueShape kVideoRemoteSubtitleFilesPathShape = JsonPathShape(
  JsonMapValues(JsonListOf(JsonPathString())),
);

/// 下载保存根 `download_save_root`：根的定义（裸路径；空串 = 用默认根）。
const PathValueShape kDownloadSaveRootPathShape = RootDefinitionShape(
  BarePathShape(),
);

/// 下载根历史 `download_save_root_history`：根定义的 JSON 字符串数组。
const PathValueShape kDownloadSaveRootHistoryPathShape = RootDefinitionShape(
  JsonPathShape(JsonListOf(JsonPathString())),
);
