import 'package:fushi/src/utils/misc/error_log_service.dart';

/// TODO-1392：查词弹窗 JS 报错桥（`reportJsError` handler）收到的原始 args → 一条错误日志。
///
/// app 内弹窗（`DictionaryPopupWebView`）与桌面浮窗（`GlobalLookupController`）两类宿主
/// 共用这一个落点，弹窗 JS 报错不论在哪个宿主里都进同一份错误日志。
/// 抽成顶层纯函数，便于单测「JS 抛异常 → error_log 有记录」而无需真 WebView。
///
/// [rawArgs] 是 flutter_inappwebview 传给 handler callback 的 `List`（首元素为 JS 对象
/// `{source, message, stack}`）。source 前缀成 `PopupJs.<source>` 写进 [ErrorLogService]，
/// stack 非空时经 [StackTrace.fromString] 还原成栈（[ErrorLogService.log] 会序列化落盘，
/// 复用 TODO-1383 的串行落盘链），空则不带栈。绝不吞——目的就是让 JS 报错在错误日志页可见。
void logPopupJsError(ErrorLogService errorLogService, List<dynamic> rawArgs) {
  final Object? raw = rawArgs.isNotEmpty ? rawArgs.first : null;
  final Map<Object?, Object?> payload = raw is Map
      ? raw
      : const <Object?, Object?>{};
  final String source = (payload['source'] ?? 'unknown').toString();
  final String message = (payload['message'] ?? '').toString();
  final String stack = (payload['stack'] ?? '').toString();
  errorLogService.log(
    'PopupJs.$source',
    message.isEmpty ? '(no message)' : message,
    stack.isEmpty ? null : StackTrace.fromString(stack),
  );
}
