/// 第 3 批搬出偏好表的键族（F5 第二步，设计 §3.5、§10.1 第 3 条）。
///
/// 每个搬键族的 PR（H1 / I1 / I2 / E3 / F5b）在**这里**加一条
/// `PrefKeyFamily.retired(prefix: …, movedTo: '<表>')`，并删掉该族在 app 登记表里原来的
/// 声明（同模式重复登记会让 `PrefKeyRegistry` 构造期就抛）。退役判定**只认本列表**
/// （[v183RetiredPrefFamilyOf]），不经任何宿主的登记表，所以测试库的空登记表也不会让它
/// 变空。消费者：
/// - 库的偏好写入口（`FushiDatabase` 的 `_recordPrefWrite`，每个写入口都经它）：写退役键
///   （值非 null）抛 [StateError]，整个事务回滚；删除照常放行（段要清旧行）；
/// - 入站：Profile 设置项准入 `isAcceptedProfileSettingEntry`（Profile JSON 导入、互联
///   Profile 传送、服务端寄存共用）丢弃；设置同步与备份合并的可移植设置判定走 app 登记表的
///   `PrefPolicy.local`（app / 服务端登记表都展开本列表），同样不收；备份合并的源库先迁到
///   当前 schema 再 ATTACH，旧版备份里的退役键已被 v183 段搬走；
/// - v183 的 `z99/verify` 断言它们在 `preferences` 与 `profile_settings` 里零行。
library;

import '../../../prefs/pref_key.dart';
import 'e3_backfill.dart' show kV182SourceScanIndexPrefix;
import 'f5b_state.dart' show F5bStateFamily, kF5bStateFamilies;

/// I1（`i1/identity`）搬走的键族前缀：「对这组路径不再提示音频缺失」→
/// `srt_books.audio_missing_dismissed_paths_json`。
const String kSrtBookAudioMissingDismissedPrefix =
    'srt_book_audio_missing_dismissed_';

/// I1（`i1/identity`）搬走的键族前缀：转成纯字幕书时暂存的原音频路径 →
/// `srt_books.detached_audio_paths_json`。
const String kSrtBookDetachedAudioPathsPrefix =
    'srt_book_detached_audio_paths_';

/// H1：视频断点键族前缀（含 `_at_` 戳键与 `#ep<n>` 按集键）。
const String kV182VideoPositionPrefix = 'video_remote_position_';

/// H1：视频看完标记键族前缀（含 `_at_` 戳键）。
const String kV182VideoCompletedPrefix = 'video_remote_completed_';

/// H1：视频片长键族前缀。
const String kV182VideoDurationPrefix = 'video_duration_ms_';

/// H1 搬去的表（[kV183RetiredPrefKeyFamilies] 里这几族的 `movedTo`）。
const String kV183VideoProgressTable = 'video_progress';

/// v182 的沙盒重定位台账：上次启动时的 documents 根（app 的
/// `LegacyRootHints.readsSandboxLedger` 的宿主按它认旧根，见 `d2/legacy_root_ledger` 段）。
const String kV182SandboxLedgerDocumentsRootPrefKey =
    'sandbox_last_documents_root';

/// v182 的沙盒重定位台账：上次启动时的 support 根（同上）。
const String kV182SandboxLedgerSupportRootPrefKey = 'sandbox_last_support_root';

/// 沙盒重定位台账的两个键。v183 的 `d2/*` 段用完即由 `d2/legacy_root_ledger` 删掉。
const List<String> kV182SandboxLedgerPrefKeys = <String>[
  kV182SandboxLedgerDocumentsRootPrefKey,
  kV182SandboxLedgerSupportRootPrefKey,
];

/// 已退役的偏好键族（见库文档）。P0 落地时为空，各项 PR 追加。
///
/// F5b 的族从 `f5b/state` 段的登记 [kF5bStateFamilies] 派生（搬了就退役）。
final List<PrefKeyFamily<Object?>> kV183RetiredPrefKeyFamilies =
    List<PrefKeyFamily<Object?>>.unmodifiable(<PrefKeyFamily<Object?>>[
      // I1：srt_book_* 两族进 srt_books 两列（设计 §3.7）。
      PrefKeyFamily.retired(
        prefix: kSrtBookAudioMissingDismissedPrefix,
        movedTo: 'srt_books.audio_missing_dismissed_paths_json',
      ),
      PrefKeyFamily.retired(
        prefix: kSrtBookDetachedAudioPathsPrefix,
        movedTo: 'srt_books.detached_audio_paths_json',
      ),
      // H1（§3.6）：视频断点 / 看完标记 / 片长 → `video_progress`。前缀含各自的
      // `_at_` 戳键（`video_remote_position_at_` / `video_remote_completed_at_`）与
      // 按集键（`#ep<n>`）。
      PrefKeyFamily.retired(
        prefix: kV182VideoPositionPrefix,
        movedTo: kV183VideoProgressTable,
      ),
      PrefKeyFamily.retired(
        prefix: kV182VideoCompletedPrefix,
        movedTo: kV183VideoProgressTable,
      ),
      PrefKeyFamily.retired(
        prefix: kV182VideoDurationPrefix,
        movedTo: kV183VideoProgressTable,
      ),
      // I2（设计 §3.8，段 `i2/state`）：有声书位置进 `audiobook_progress`，逐本播放设置
      // 进 `audiobook_playback_settings`，健康度覆盖并回 `audiobooks` 的 health 列。
      // `audiobook_pos_` 也覆盖它的戳键 `audiobook_pos_at_`（同理 `audiobook_delay_`）。
      PrefKeyFamily.retired(
        prefix: 'audiobook_pos_',
        movedTo: 'audiobook_progress',
      ),
      PrefKeyFamily.retired(
        prefix: 'audiobook_delay_',
        movedTo: 'audiobook_playback_settings',
      ),
      PrefKeyFamily.retired(
        prefix: 'audiobook_speed_',
        movedTo: 'audiobook_playback_settings',
      ),
      PrefKeyFamily.retired(
        prefix: 'audiobook_volume_',
        movedTo: 'audiobook_playback_settings',
      ),
      PrefKeyFamily.retired(
        prefix: 'audiobook_follow_',
        movedTo: 'audiobook_playback_settings',
      ),
      PrefKeyFamily.retired(
        prefix: 'audiobook_image_pause_',
        movedTo: 'audiobook_playback_settings',
      ),
      PrefKeyFamily.retired(
        prefix: 'audiobook_health_overlay_',
        movedTo: 'audiobooks',
      ),
      // E3：来源扫描索引（快照 + 逐条日志 `<快照键>~<rel>`）→ `source_entries`。
      PrefKeyFamily.retired(
        prefix: kV182SourceScanIndexPrefix,
        movedTo: 'source_entries',
      ),
      for (final F5bStateFamily family in kF5bStateFamilies)
        PrefKeyFamily.retired(prefix: family.prefix, movedTo: family.table),
      // D2-app：沙盒重定位台账。库里存逻辑路径后根漂移只需重新登记根，台账不再有消费者；
      // v183 认完旧根就删（`d2/legacy_root_ledger`），不搬去任何地方。
      for (final String key in kV182SandboxLedgerPrefKeys)
        PrefKeyFamily.retired(
          prefix: key,
          movedTo: '(dropped: d2/legacy_root_ledger)',
        ),
    ]);

/// [key] 属于哪个退役键族；不属于任何一族时 null。[families] 只给测试注入，默认
/// [kV183RetiredPrefKeyFamilies]（唯一来源）。
PrefKeyFamily<Object?>? v183RetiredPrefFamilyOf(
  String key, {
  List<PrefKeyFamily<Object?>>? families,
}) {
  for (final PrefKeyFamily<Object?> family
      in families ?? kV183RetiredPrefKeyFamilies) {
    if (family.matches(key)) return family;
  }
  return null;
}

/// [key] 是否属于退役键族（见 [v183RetiredPrefFamilyOf]）。
bool isV183RetiredPrefKey(
  String key, {
  List<PrefKeyFamily<Object?>>? families,
}) => v183RetiredPrefFamilyOf(key, families: families) != null;

/// 写退役键时的错误（库的偏好写入口用；单列出来便于测试直接核对口径）。
StateError retiredPrefWriteError(String key, PrefKeyFamily<Object?> family) =>
    StateError(
      'preference key "$key" is retired (v183 moved it to '
      '${family.retiredMovedTo}); write that table instead',
    );
