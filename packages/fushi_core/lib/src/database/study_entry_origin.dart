/// 学习记录从哪来：`study_segments.device_id` / `galgame_sessions.device_id` 的唯一解读。
///
/// 来源写在 `device_id`（产生这条记录的「设备」），不另开一列：段会经互联 / 云同步与旧版
/// 对端来回传，旧端不认识的新列会在它那里丢掉，手动补记随后就会被当成正常记录报上
/// 排行榜；`device_id` 从 v92 起一直在 wire 与备份里原样透传。会话流按
/// `(device_id, media_kind, media_key)` 归并，独立的来源身份也天然不与本机时钟记下的会话
/// 粘成一条。
enum StudyEntryOrigin {
  /// 计时器自己记下的（本机或对端；`galgame_sessions` 上是空串）。
  recorded,

  /// 从别的阅读器的备份文件导入的（`import:<来源>`）。
  imported,

  /// 用户在统计中心手动补记的（`manual:<这次补记的 id>`）。
  manual;

  static StudyEntryOrigin of(String deviceId) {
    if (deviceId.startsWith(kManualStudyDevicePrefix)) return manual;
    if (deviceId.startsWith(kImportedStudyDevicePrefix)) return imported;
    return recorded;
  }
}

/// 文件导入段的 `device_id` 前缀。
const String kImportedStudyDevicePrefix = 'import:';

/// 手动补记的 `device_id` 前缀；后面跟这次补记自己的 id，所以每次补记都是独立的一次会话，
/// 能单独撤销。
const String kManualStudyDevicePrefix = 'manual:';

/// 不在库里的作品（纸质书、影院里看的片子……）的 `media_key` 前缀。后面是首次补记时生成的
/// 随机 id，不是标题；同名再补记时沿用（`FushiDatabase.findManualStudyMediaKey`）。
const String kManualStudyMediaKeyPrefix = 'manual:';
