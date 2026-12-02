/// 「复习库此刻不可用」——复习域里宿主（app / 服务端）与引擎之间唯一的一种表达。
library;

/// 复习的**预期**失败：这里没有复习库（模块关着 / 存储此刻不可用 / 无头服务端没提供这份 profile），或要的
/// 牌组 / 笔记 / 类型 / 模板 / 卡片已经不在（例如刚被同步删掉）。
///
/// 是运行期数据状态，不是编程错误，所以是 [Exception]：页面的 `on Exception` 错误边界接住它进错误态 /
/// 失败 toast；编程错误（[Error]）照常上抛。宿主注入引擎的「取复习库 / 存媒体」闭包（例如
/// `SrsAnkiConnectHandler` 的 `store` / `mediaSink`）在库不可用时一律抛它，引擎按这个类型认「库不可用」
/// （端点停用时静默返回、请求回包里给 [message]），app 与无头服务端两个宿主因此行为一致；app 经
/// `srs_providers.dart` 再导出这一份。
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
