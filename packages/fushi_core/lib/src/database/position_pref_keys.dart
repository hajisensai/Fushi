/// 播放断点偏好键「三件套」（视频 `video_remote_position_*` / 有声书 `audiobook_pos_*`）。
///
/// 从 fushi_engine `fushi_library_host_service.dart` 搬来（engine 照旧导出）：host 把
/// progress-only 记录搬进位置偏好（[FushiDatabase.adoptProgressOnlyAudiobooks] /
/// [FushiDatabase.adoptProgressOnlyVideos]）发生在本包的入库单点里，必须与 host 读写断点
/// 用同一份键公式。键字符串逐字节不变（`position_pref_keys_guard_test.dart`）。
library;

/// 播放断点 prefs 键「三件套」生成器：位置键、时间戳键、位置键→id 逆解析。
///
/// 视频（`video_remote_position_*`）与有声书（`audiobook_pos_*`）的断点键结构
/// 完全同构——`<prefix><id>` 位置键（毫秒）、`<prefix>at_<id>` 时间戳键（epoch
/// 毫秒）、以及从位置键反解 id（**必须排除更长前缀的时间戳键**，否则会把
/// `<prefix>at_<id>` 误当成以 `at_` 开头的 id）。历史上两组三件套逐字复制（连
/// 上述坑注释都是复制的），命名统一轮收口成本类；**键字符串逐字节不变**，由
/// `position_pref_keys_guard_test.dart` 守卫锁死。
class PositionPrefKeys {
  const PositionPrefKeys(this.positionPrefix);

  /// 位置键前缀（`video_remote_position_` / `audiobook_pos_`）。
  final String positionPrefix;

  /// 时间戳键前缀：`<positionPrefix>at_`。
  String get atPrefix => '${positionPrefix}at_';

  /// [id] 的位置键（值 = 断点毫秒）。
  String positionKey(String id) => '$positionPrefix$id';

  /// [id] 的「最后更新时间」键（值 = epoch 毫秒；LWW 冲突解决用，见
  /// `resolvePositionLww`）。
  String atKey(String id) => '$atPrefix$id';

  /// [positionKey] 的逆：从位置键反解 id；时间戳键（更长前缀 [atPrefix]）、
  /// 非本键空间、空 id 一律返回 null。
  String? idFromPositionKey(String key) {
    if (key.startsWith(atPrefix)) return null;
    if (!key.startsWith(positionPrefix)) return null;
    final String id = key.substring(positionPrefix.length);
    return id.isEmpty ? null : id;
  }
}

/// 视频远端断点三件套（TODO-559/653）。前缀冻结：`video_remote_position_`。
const PositionPrefKeys videoRemotePositionPrefKeys = PositionPrefKeys(
  'video_remote_position_',
);

/// 有声书断点三件套（BUG-471）。前缀冻结：`audiobook_pos_`（与
/// `AudiobookRepository._kPositionMsKeyPrefix` 同公式）。
const PositionPrefKeys audiobookPositionPrefKeys = PositionPrefKeys(
  'audiobook_pos_',
);
