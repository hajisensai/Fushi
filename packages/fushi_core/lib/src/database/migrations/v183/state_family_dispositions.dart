/// 偏好键登记表里 `PrefKind.state`、v183 之后**仍不退役**的键族各自的去向（F5b 盘点，
/// 设计 §3.5 / §10.1 第 3 条；拍板台 `design-b3-f5b-st-*` 九条）。
///
/// F5b 的口径：状态键族「搬一类删一类」，搬了的进 `kF5bStateFamilies` 并从它派生退役。
/// 没搬的必须在这里写明去向，二者必居其一——app 侧守卫
/// `fushi/test/prefs/state_pref_family_disposition_guard_test.dart` 逐族核对登记表
/// （`kFushiPrefRegistry`）里每个未退役的 `PrefKind.state` 键族都在本表里，本表里「留在
/// 偏好表」的族也都还在登记表里。新增一个状态键族却没写去向，守卫直接红。
///
/// 守卫放在 app 测试里，是因为登记表在 app 包（fushi_core 的测试 import 不到它）。
library;

/// 一个状态键族在 v183 之后的去向。
enum StatePrefFamilyFate {
  /// 由第 3 批的另一项（H1 / I1 / I2 / E3）在同一次 v183 迁移里搬表退役。那一项合入时
  /// 把它从本表删掉（守卫：已退役的族不许还留在本表）。
  movedByOtherStream,

  /// 留在偏好表，不进 v183 迁移。理由写在 [StatePrefFamilyDisposition.reason]。
  keptInPreferences,
}

/// 去向 + 理由。
final class StatePrefFamilyDisposition {
  const StatePrefFamilyDisposition(this.fate, this.reason);

  final StatePrefFamilyFate fate;

  /// 为什么是这个去向（必填，守卫断言非空）。
  final String reason;
}

/// 键族的描述串：有前缀就是前缀；只有后缀写成 `*<后缀>`；只有片段写成 `*<片段>*`。
/// 与 `PrefKeyFamily` 的 prefix / suffix / marker 一一对应（守卫按同一规则从登记表算）。
String statePrefFamilyDescriptor({
  String prefix = '',
  String suffix = '',
  String marker = '',
}) {
  if (prefix.isNotEmpty) return suffix.isEmpty ? prefix : '$prefix*$suffix';
  if (suffix.isNotEmpty) return '*$suffix';
  return '*$marker*';
}

/// 留在偏好表的判据（同一条，逐族套用）：F5b 搬的是**按内容实体逐条增长**的状态
/// （每条视频 / 每本书 / 每个游戏一行，条目越多键越多），这类状态在 KV 表里没有外键、
/// 删不干净、备份和同步只能按键名猜归属。按**本机 / Profile / 提供方 / 来源**这类小集合
/// 计数的标记，条目数有上界、生命周期跟设备走，留在偏好表由登记表的策略（设备本地、凭据）
/// 管就够；它们也都不需要 v183 迁移——不搬就没有「下一次再迁」。
///
/// **这条判据是 F5b 实现方提的，尚未拍板**（拍板台 `design-b3-f5b-st-*` 九条）。§10.1 第 3 条
/// 的口径是「不发版就只有一次迁移」，所以它是 F5b 收口的阻塞项：`integration/batch3` 合入
/// `develop` 之前必须全部拍完——拍成「搬」的族在 `f5b_state.dart` 同一段里补搬表、退役、
/// 守卫，并从本表删掉；拍成「留」的把理由回写设计 §3.5。第 3 批合入后再补就是第二次迁移。
const Map<String, StatePrefFamilyDisposition> kV183StatePrefFamilyDispositions =
    <String, StatePrefFamilyDisposition>{
      // ── 第 3 批其它项搬 ──
      'video_remote_position_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'H1：视频进度进 video_progress（设计 §3.3）。',
      ),
      'video_remote_position_at_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'H1：video_remote_position_ 的 LWW 戳孪生键。',
      ),
      'video_remote_completed_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'H1：看完标记进 video_progress。',
      ),
      'video_remote_completed_at_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'H1：看完标记的 LWW 戳孪生键。',
      ),
      'video_duration_ms_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'H1：每集片长进 video_progress。',
      ),
      'srt_book_audio_missing_dismissed_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'I1：并进 srt_books.audio_missing_dismissed_paths_json。',
      ),
      'srt_book_detached_audio_paths_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'I1：并进 srt_books.detached_audio_paths_json。',
      ),
      'audiobook_pos_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'I2：有声书进度进 audiobook_progress。',
      ),
      'audiobook_pos_at_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'I2：audiobook_pos_ 的 LWW 戳孪生键。',
      ),
      'audiobook_health_overlay_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'I2：对齐健康度浮层隐藏标记进 audiobook_playback_settings.health_overlay_hidden。',
      ),
      'media_source_scan_index_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.movedByOtherStream,
        'E3：书 / 漫画来源扫描索引进 source_entries（设计 §3.4）。',
      ),

      // ── 留在偏好表 ──
      '*/last_picked_file': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '导入页「上次选的文件」：一种导入类型一个键（有上界），值是本机外部路径，'
        '不挂在任何内容实体上。',
      ),
      'mining_tts_fallback_voice::': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '每个 Profile 停放的 TTS 兜底声音（拍板台 olNAZUnEy6 方案 A）：按 Profile 计数，'
        '设备本地，是切 Profile 时换回 live 设置键的停放值，本质是设置不是内容状态。',
      ),
      'music_scan_parser_revision::': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '每个音乐来源的解析修订号：按来源计数、设备本地。丢了只会触发一次整源重新解析，'
        '是可重算的扫描标记，日后若并进来源表也不需要迁移。',
      ),
      'srs_day_rollover_pending::': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '每个 Profile 待补写的复习日界：按 Profile 计数、设备本地的一次性标记。',
      ),
      'srs_day_rollover_seen::': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '每个 Profile 最后采纳的日界修改记录 id：按 Profile 计数、设备本地。',
      ),
      'sync_online_library_peer:': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '互联在线源条目清单信箱（拍板台 mY5VWg1nD-）：按对端设备计数、设备本地。',
      ),
      'media_source_secret_': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '来源凭据：登记为凭据（不进备份 / 快照 / 同步、控制口打码）。凭据该不该挪进系统'
        '密钥库是另一件事，与 F5b 的状态表无关；挪进另一张 SQLite 表不改变它的暴露面。',
      ),
      '*_book_series_merge_declined_v1': StatePrefFamilyDisposition(
        StatePrefFamilyFate.keptInPreferences,
        '追番「不合并」名单：一个追踪站点一个键（有上界），值是本机系列卡 id，设备本地。',
      ),
    };
