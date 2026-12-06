/// 第 3 批搬出偏好表的键族（F5 第二步，设计 §3.5、§10.1 第 3 条）。
///
/// 每个搬键族的 PR（H1 / I1 / I2 / E3 / F5b）在**这里**声明一条 [RetiredPrefFamily] 并收进
/// [kV183RetiredPrefFamilies]，删掉该族在 app 登记表里原来的声明（同模式重复登记会让
/// `PrefKeyRegistry` 构造期就抛）。v183 段读删退役键只经 [RetiredPrefSlice]（见
/// [RetiredPrefFamily]）。退役判定**只认本列表**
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

/// 一个已退役的偏好键族：v183 段把它的值搬进专用表，此后不读不写。
///
/// 构造函数是私有的，实例只在本文件声明并全部收进 [kV183RetiredPrefFamilies]，所以拿到
/// 一个 [RetiredPrefFamily] 就等于拿到一条已登记的退役族（[declaration] 由 app / 服务端
/// 登记表经 [kV183RetiredPrefKeyFamilies] 展开）。v183 段读删退役键只经库的类型化入口
/// `FushiDatabase.getRetiredPrefRows` / `deleteRetiredPrefRows`，实参是本族上切出的
/// [RetiredPrefSlice]（整族 [all]、一个成员 [key]、一片 [under]），不再手拼键名交给
/// 按字符串收键的偏好原语——那样的键名守卫解析不出（`preference_keys_guard_test`）。
final class RetiredPrefFamily {
  RetiredPrefFamily._({required this.prefix, required String movedTo})
    : declaration = PrefKeyFamily.retired(prefix: prefix, movedTo: movedTo);

  /// 键前缀（退役族都是前缀族）。
  final String prefix;

  /// 登记表里的声明（[PrefKeyFamily.retired]）。
  final PrefKeyFamily<Object?> declaration;

  /// 值搬去的地方。
  String get movedTo => declaration.retiredMovedTo!;

  /// 整族。
  RetiredPrefSlice get all => RetiredPrefSlice._(this, '', exact: false);

  /// 成员 `<prefix><segment>` 这一个键。
  RetiredPrefSlice key(String segment) =>
      RetiredPrefSlice._(this, segment, exact: true);

  /// 以 `<prefix><head>` 开头的全部键（一个成员派生的一组键，如扫描日志 `<快照键>~…`）。
  RetiredPrefSlice under(String head) =>
      RetiredPrefSlice._(this, head, exact: false);

  @override
  String toString() => 'RetiredPrefFamily($prefix -> $movedTo)';
}

/// 退役族 [family] 上切出的一片键：[exact] 时恰是 `<prefix><head>` 这一个键，否则是以它
/// 开头的全部键。只能经 [RetiredPrefFamily] 的 `all` / `key` / `under` 得到，所以片里的
/// 键一定落在一条已登记的退役族里。
final class RetiredPrefSlice {
  const RetiredPrefSlice._(this.family, this.head, {required this.exact});

  /// 所在的退役族。
  final RetiredPrefFamily family;

  /// 族前缀之后写死的那一段。
  final String head;

  /// 是不是只有一个键。
  final bool exact;

  /// 片的键（[exact]）或键前缀。
  String get keyOrPrefix => '${family.prefix}$head';

  /// [key] 在不在这片里。
  bool matches(String key) =>
      exact ? key == keyOrPrefix : key.startsWith(keyOrPrefix);

  /// 片里的键 [key] 去掉 [keyOrPrefix] 之后的部分（[exact] 时为空串）。
  String restOf(String key) {
    if (!matches(key)) {
      throw ArgumentError.value(key, 'key', 'not in $this');
    }
    return key.substring(keyOrPrefix.length);
  }

  @override
  String toString() =>
      'RetiredPrefSlice(${exact ? keyOrPrefix : '$keyOrPrefix*'})';
}

/// 退役族里的一种键形：`<族前缀><infix><身份>`（有声书状态键的戳孪生
/// `audiobook_pos_at_<k>` 是 `audiobook_pos_` 族里 infix 为 `at_` 的那一种）。
final class RetiredPrefKeyShape {
  const RetiredPrefKeyShape(this.family, [this.infix = '']);

  /// 所在的退役族。
  final RetiredPrefFamily family;

  /// 族前缀与身份之间写死的一段。
  final String infix;

  /// 身份 [id] 的那一个键。
  RetiredPrefSlice of(String id) => family.key('$infix$id');
}

/// I1：`srt_book_audio_missing_dismissed_<uid>`。
final RetiredPrefFamily kRetiredSrtBookAudioMissingDismissed =
    RetiredPrefFamily._(
      prefix: kSrtBookAudioMissingDismissedPrefix,
      movedTo: 'srt_books.audio_missing_dismissed_paths_json',
    );

/// I1：`srt_book_detached_audio_paths_<uid>`。
final RetiredPrefFamily kRetiredSrtBookDetachedAudioPaths = RetiredPrefFamily._(
  prefix: kSrtBookDetachedAudioPathsPrefix,
  movedTo: 'srt_books.detached_audio_paths_json',
);

/// H1：视频断点（含 `_at_` 戳键与 `#ep<n>` 按集键）。
final RetiredPrefFamily kRetiredVideoPosition = RetiredPrefFamily._(
  prefix: kV182VideoPositionPrefix,
  movedTo: kV183VideoProgressTable,
);

/// H1：视频看完标记（含 `_at_` 戳键）。
final RetiredPrefFamily kRetiredVideoCompleted = RetiredPrefFamily._(
  prefix: kV182VideoCompletedPrefix,
  movedTo: kV183VideoProgressTable,
);

/// H1：视频片长。
final RetiredPrefFamily kRetiredVideoDuration = RetiredPrefFamily._(
  prefix: kV182VideoDurationPrefix,
  movedTo: kV183VideoProgressTable,
);

/// I2：有声书位置（含戳键 `audiobook_pos_at_`）。
final RetiredPrefFamily kRetiredAudiobookPosition = RetiredPrefFamily._(
  prefix: 'audiobook_pos_',
  movedTo: 'audiobook_progress',
);

/// I2：有声书调轴（含戳键 `audiobook_delay_at_`）。
final RetiredPrefFamily kRetiredAudiobookDelay = RetiredPrefFamily._(
  prefix: 'audiobook_delay_',
  movedTo: 'audiobook_playback_settings',
);

/// I2：有声书倍速。
final RetiredPrefFamily kRetiredAudiobookSpeed = RetiredPrefFamily._(
  prefix: 'audiobook_speed_',
  movedTo: 'audiobook_playback_settings',
);

/// I2：有声书音量。
final RetiredPrefFamily kRetiredAudiobookVolume = RetiredPrefFamily._(
  prefix: 'audiobook_volume_',
  movedTo: 'audiobook_playback_settings',
);

/// I2：有声书跟随。
final RetiredPrefFamily kRetiredAudiobookFollow = RetiredPrefFamily._(
  prefix: 'audiobook_follow_',
  movedTo: 'audiobook_playback_settings',
);

/// I2：有声书插图暂停。
final RetiredPrefFamily kRetiredAudiobookImagePause = RetiredPrefFamily._(
  prefix: 'audiobook_image_pause_',
  movedTo: 'audiobook_playback_settings',
);

/// I2：有声书健康度覆盖。
final RetiredPrefFamily kRetiredAudiobookHealthOverlay = RetiredPrefFamily._(
  prefix: 'audiobook_health_overlay_',
  movedTo: 'audiobooks',
);

/// v182 有声书播放状态偏好键的 9 种键形：`<族前缀><infix><progressKey>`（键名冻结）。
///
/// 单一登记源，`i1/identity`（把配对行 uid 命名空间的键换到正文 bookKey）与
/// `i2/state`（按 progressKey 搬进 `audiobook_progress` / `audiobook_playback_settings`
/// / `audiobooks` 健康度列）都从这里取，两段认的键形不会一边多一边少（拍板台
/// `design-b3-i1-i2-order`：i1 换过来的某类键 i2 不搬，就会留在退役键上）。
///
/// **声明序即匹配序**：戳孪生（infix `at_`）排在同族的值键之前——`audiobook_pos_at_<k>`
/// 也以 `audiobook_pos_` 开头，先判值键会把它当成 progressKey 以 `at_` 开头的位置键
/// （v182 `PositionPrefKeys.idFromPositionKey` 同口径）。[ofKey] 依赖这一点。
enum V182AudiobookStateKey {
  positionAt,
  position,
  delayAt,
  delay,
  speed,
  volume,
  follow,
  imagePause,
  healthOverlay;

  /// 这种键在退役族里的键形。
  RetiredPrefKeyShape get shape => switch (this) {
    positionAt => RetiredPrefKeyShape(kRetiredAudiobookPosition, 'at_'),
    position => RetiredPrefKeyShape(kRetiredAudiobookPosition),
    delayAt => RetiredPrefKeyShape(kRetiredAudiobookDelay, 'at_'),
    delay => RetiredPrefKeyShape(kRetiredAudiobookDelay),
    speed => RetiredPrefKeyShape(kRetiredAudiobookSpeed),
    volume => RetiredPrefKeyShape(kRetiredAudiobookVolume),
    follow => RetiredPrefKeyShape(kRetiredAudiobookFollow),
    imagePause => RetiredPrefKeyShape(kRetiredAudiobookImagePause),
    healthOverlay => RetiredPrefKeyShape(kRetiredAudiobookHealthOverlay),
  };

  /// 键名里 progressKey 之前的整段（族前缀 + infix）。
  String get keyPrefix => '${shape.family.prefix}${shape.infix}';

  /// 偏好键 [key] 属于哪种键形（按声明序取第一个前缀匹配的）；不是这 9 种时 null。
  static V182AudiobookStateKey? ofKey(String key) {
    for (final V182AudiobookStateKey kind in values) {
      if (key.startsWith(kind.keyPrefix)) return kind;
    }
    return null;
  }
}

/// E3：来源扫描索引（快照 `<prefix><来源 id>` + 逐条日志 `<快照键>~<rel>`）。
final RetiredPrefFamily kRetiredSourceScanIndex = RetiredPrefFamily._(
  prefix: kV182SourceScanIndexPrefix,
  movedTo: 'source_entries',
);

/// F5b：[kF5bStateFamilies] 每一族的退役族（搬了就退役）。
final Map<F5bStateFamily, RetiredPrefFamily> kRetiredF5bStateFamilies =
    Map<F5bStateFamily, RetiredPrefFamily>.unmodifiable(
      <F5bStateFamily, RetiredPrefFamily>{
        for (final F5bStateFamily family in kF5bStateFamilies)
          family: RetiredPrefFamily._(
            prefix: family.prefix,
            movedTo: family.table,
          ),
      },
    );

/// D2-app：沙盒重定位台账的 documents 根键。
final RetiredPrefFamily kRetiredSandboxLedgerDocumentsRoot =
    RetiredPrefFamily._(
      prefix: kV182SandboxLedgerDocumentsRootPrefKey,
      movedTo: _kSandboxLedgerDropped,
    );

/// D2-app：沙盒重定位台账的 support 根键。
final RetiredPrefFamily kRetiredSandboxLedgerSupportRoot = RetiredPrefFamily._(
  prefix: kV182SandboxLedgerSupportRootPrefKey,
  movedTo: _kSandboxLedgerDropped,
);

const String _kSandboxLedgerDropped = '(dropped: d2/legacy_root_ledger)';

/// 全部退役族（唯一来源，见库文档）。各项 PR 追加：在上面声明一条 [RetiredPrefFamily]，
/// 收进这里，并删掉该族在 app 登记表里原来的声明。
final List<RetiredPrefFamily> kV183RetiredPrefFamilies =
    List<RetiredPrefFamily>.unmodifiable(<RetiredPrefFamily>[
      // I1：srt_book_* 两族进 srt_books 两列（设计 §3.7）。
      kRetiredSrtBookAudioMissingDismissed,
      kRetiredSrtBookDetachedAudioPaths,
      // H1（§3.6）：视频断点 / 看完标记 / 片长 → `video_progress`。
      kRetiredVideoPosition,
      kRetiredVideoCompleted,
      kRetiredVideoDuration,
      // I2（设计 §3.8，段 `i2/state`）：有声书位置进 `audiobook_progress`，逐本播放设置
      // 进 `audiobook_playback_settings`，健康度覆盖并回 `audiobooks` 的 health 列。
      kRetiredAudiobookPosition,
      kRetiredAudiobookDelay,
      kRetiredAudiobookSpeed,
      kRetiredAudiobookVolume,
      kRetiredAudiobookFollow,
      kRetiredAudiobookImagePause,
      kRetiredAudiobookHealthOverlay,
      // E3：来源扫描索引 → `source_entries`。
      kRetiredSourceScanIndex,
      ...kRetiredF5bStateFamilies.values,
      // D2-app：沙盒重定位台账。库里存逻辑路径后根漂移只需重新登记根，台账不再有消费者；
      // v183 认完旧根就删（`d2/legacy_root_ledger`），不搬去任何地方。
      kRetiredSandboxLedgerDocumentsRoot,
      kRetiredSandboxLedgerSupportRoot,
    ]);

/// 已退役的偏好键族的登记表声明（[kV183RetiredPrefFamilies] 逐条的
/// [RetiredPrefFamily.declaration]，app 与服务端登记表都展开它）。
final List<PrefKeyFamily<Object?>> kV183RetiredPrefKeyFamilies =
    List<PrefKeyFamily<Object?>>.unmodifiable(<PrefKeyFamily<Object?>>[
      for (final RetiredPrefFamily family in kV183RetiredPrefFamilies)
        family.declaration,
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
