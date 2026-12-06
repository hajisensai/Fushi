/// 不可信数据的**形状边界**：全仓唯一的「取值失败 → [FormatException]」实现。
///
/// 不可信数据（解码出来的 JSON、平台通道 / WebView 回包、本机存的旧版本序列化、源站与别的
/// 设备给的内容）形状不对不是本机的程序错误。解码回调 [parse] 整段跑在这里：它对 [document]
/// 的 `as` / 下标 / 定位访问失败时抛的 `TypeError` / `NoSuchMethodError` / `RangeError`
/// （`IndexError`），一律定型成带 [context] 的 [FormatException]，由调用方的错误边界按「这一条
/// 数据坏了」处理，不以 `Error` 冲出 `on Exception` 边界（BUG-5711）。
///
/// [parse] 里只该有对 [document] 的取值与定型；本进程的不变式检查照常抛 `InvariantError`
/// （`StateError` 不在这里转换，它不是取值失败）。
///
/// 远端同步 JSON 的取值入口 `parseRemoteJson`（`packages/fushi_engine/lib/sync/remote_json.dart`）
/// 委托给本函数，另由 fushi_lints 的 `fushi_remote_json_parse` 钉住「原始 JSON 不出边界」；
/// 两者是同一个形状边界，不是两套。
///
/// [parse] 拿到的 `json` 就是 [document]，静态类型 [D] 跟着 [document] 走：回调对它取值，
/// 不绕回外层变量（守卫 `fushi/test/build/shape_boundary_reads_document_guard_test.dart`）。
T parseUntrusted<D, T>(String context, D document, T Function(D json) parse) {
  try {
    return parse(document);
    // 这里接的正是「不可信数据形状不符」这一类：[parse] 里只有对 [document] 的取值。
    // ignore: avoid_catching_errors
  } on TypeError catch (e) {
    throw FormatException('$context: unexpected shape ($e)');
    // ignore: avoid_catching_errors
  } on NoSuchMethodError catch (e) {
    throw FormatException('$context: unexpected shape ($e)');
    // ignore: avoid_catching_errors
  } on RangeError catch (e) {
    throw FormatException('$context: unexpected shape ($e)');
  }
}
