/// 写操作路由把局部或整体失败显式标成 `'ok': false`（BUG-6248）。
///
/// `fushi_cli` 的 `CliOutcome.result` 统一按顶层 `response['ok'] == false` 决定退出码
/// （`kExitFailure`）；成功时不写 `'ok'` 键，保持既有路由的线形不变，局部失败或未达
/// 预期时补上 `'ok': false`，避免 CLI 在失败后静默返回退出码 0。
Map<String, Object?> ctlWriteOutcome(
  Map<String, Object?> body, {
  required bool failed,
}) => failed ? <String, Object?>{...body, 'ok': false} : body;
