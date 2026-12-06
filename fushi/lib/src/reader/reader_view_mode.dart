/// 小说阅读器的三种 view mode。
///
/// [storedName] 同时是两样东西的唯一出处：
/// - 偏好 `view_mode` 的取值（冻结的持久化名，见 docs/agent/naming.md，值不能改；
///   键、默认值与编解码只在 [readPreference] / [writePreference] 写一次）；
/// - 阅读器 JS 引擎里 mode 模块的名字（`assets/reader_engine/manifest.json` 的
///   `modes` 键、`window.__fushiShells.<name>`、引擎 config 的 `viewMode`）。
enum ReaderViewMode {
  paginated('paginated'),
  continuous('continuous'),
  vn('vn');

  const ReaderViewMode(this.storedName);

  final String storedName;

  /// 偏好里存的字符串 → 枚举；未知值（含 null）按默认的分页处理，与改动前
  /// `viewMode == 'continuous'` / `== 'vn'` 两个判断之外一律当分页的口径相同。
  static ReaderViewMode fromStored(String? raw) {
    for (final ReaderViewMode mode in values) {
      if (mode.storedName == raw) return mode;
    }
    return ReaderViewMode.paginated;
  }

  /// 偏好键（冻结名）。
  static const String preferenceKey = 'view_mode';

  /// 从偏好读 view mode：[read] 是调用方的偏好读函数（键、缺省值）。阅读器设置与
  /// 阅读器 source 的回退读法都经这里，映射只写一次。
  static ReaderViewMode readPreference(
    String Function(String key, String defaultValue) read,
  ) => fromStored(read(preferenceKey, paginated.storedName));

  /// 把 [mode] 写进偏好：[write] 是调用方的偏好写函数（键、值）。
  static Future<void> writePreference(
    ReaderViewMode mode,
    Future<void> Function(String key, String value) write,
  ) => write(preferenceKey, mode.storedName);
}
