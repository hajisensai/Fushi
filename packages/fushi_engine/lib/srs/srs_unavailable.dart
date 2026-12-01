/// 复习的**预期**失败：这里没有复习库（模块关着 / 存储此刻不可用 / 无头服务端没提供这份 profile），或要的
/// 牌组 / 笔记 / 类型 / 模板 / 卡片已经不在（例如刚被同步删掉）。是运行期数据状态，不是编程错误，所以是
/// [Exception]：页面的 `on Exception` 错误边界接住它进错误态 / 失败 toast，AnkiConnect 兼容层按类型认「没有复习库」；
/// 编程错误（[Error]）照常上抛。app 与无头服务端共用这一份（app 经 `srs_providers.dart` 再导出）。
final class SrsUnavailableException implements Exception {
  const SrsUnavailableException(this.message);

  /// 没有复习库：模块关着，或存储此刻不可用。
  const SrsUnavailableException.noStore() : message = 'srs store unavailable';

  /// [what] 已经不在复习库里。
  SrsUnavailableException.missing(String what) : message = '$what not found';

  final String message;

  @override
  String toString() => 'SrsUnavailableException: $message';
}
