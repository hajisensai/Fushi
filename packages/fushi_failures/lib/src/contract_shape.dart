import 'programming_errors.dart';

/// 本进程**契约**数据的形状边界：全仓唯一的「取值失败 → [InvariantError]」实现，与
/// `parseUntrusted`（取值失败 → `FormatException`）对称。
///
/// 契约数据 = 同一进程里、按协议直接交给本次调用的结构化应答：原生内核的 FFI 回包（例如
/// fushi_fsrs 的 `ffsrs_store_sync2` 应答）。它的形状由同一仓库里的两侧代码约定，形状不符说明
/// 两侧代码不一致——**编程错误**，不是运行期状态：解码回调 [parse] 里对 [document] 的 `as` /
/// 下标 / 定位访问失败（`TypeError` / `NoSuchMethodError` / `RangeError`）一律定型成带 [context]
/// 的 [InvariantError]（保留原调用栈），照常穿过 `on Exception` 错误边界进未处理异常报告，
/// 不被当成「这条数据坏了」收进错误态。
///
/// 只用于契约数据。磁盘上的序列化（含本进程自己写的：可能来自旧版本）、网络、别的设备、
/// 平台通道 / WebView 回包都是不可信数据，一律走 `parseUntrusted`。
///
/// [parse] 拿到的 `reply` 就是 [document]，静态类型 [D] 跟着 [document] 走：回调对它取值，
/// 不绕回外层变量（守卫 `fushi/test/build/shape_boundary_reads_document_guard_test.dart`）。
T parseContract<D, T>(String context, D document, T Function(D reply) parse) {
  try {
    return parse(document);
    // 这里接的正是「契约应答形状不符」这一类：[parse] 里只有对 [document] 的取值。
    // ignore: avoid_catching_errors
  } on TypeError catch (e, st) {
    Error.throwWithStackTrace(
      InvariantError('$context: reply breaks the contract ($e)'),
      st,
    );
    // ignore: avoid_catching_errors
  } on NoSuchMethodError catch (e, st) {
    Error.throwWithStackTrace(
      InvariantError('$context: reply breaks the contract ($e)'),
      st,
    );
    // ignore: avoid_catching_errors
  } on RangeError catch (e, st) {
    Error.throwWithStackTrace(
      InvariantError('$context: reply breaks the contract ($e)'),
      st,
    );
  }
}
