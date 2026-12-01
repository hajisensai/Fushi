/// 小说阅读器的三种 view mode。
///
/// [storedName] 同时是两样东西的唯一出处：
/// - 偏好 `view_mode` 的取值（冻结的持久化名，见 docs/agent/naming.md，只能在
///   `ReaderSettings` 的读写边界与枚举互转，值不能改）；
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
}
