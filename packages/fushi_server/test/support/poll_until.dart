import 'dart:async';

import 'package:test/test.dart';

/// 等异步状态 [condition] 成立：条件成立就返回，**自己不设轮数 / 墙钟预算**，唯一的
/// 时限是测试自己的超时（`test(..., timeout: ...)`，默认 30 秒）。
///
/// 替掉「`for (int i = 0; i < 500 && !done(); i++) await Future.delayed(2ms);`
/// `expect(done(), isTrue)`」这类写法：它把「后台工作 N×2ms 内做完」悄悄当成了断言的
/// 一部分，慢节点（self-linux）、整机满载时后台慢一点就伪红，被测行为并没有错
/// （BUG：test-wallclock-poll-budget）。守卫
/// `fushi/test/build/real_async_wait_ratchet_guard_test.dart` 扫 `packages/*/test`，
/// 不许再写新的预算轮询。
///
/// 被测对象有变化信号（`Stream` / `Completer` / notifier）时**直接等事件**
/// （`stream.firstWhere(...)`、`completer.future`），不用这里；这里只给没有信号可等的
/// 状态（文件出现、子进程写库、另一个 isolate 推进）兜底。
///
/// 等不到时不会静默返回：测试超时后，收尾阶段按 [reason] 报出是哪个条件一直没成立，
/// 被放弃的这次等待停止轮询、永不返回（测试已判失败，后续语句不再执行）。
///
/// [onTestEnd] 只给本 helper 的自检注入用，默认挂在 [addTearDown] 上。
Future<void> pollUntil(
  FutureOr<bool> Function() condition, {
  required String reason,
  Duration interval = const Duration(milliseconds: 2),
  void Function(FutureOr<void> Function() callback)? onTestEnd,
}) async {
  if (await condition()) return;
  bool waiting = true;
  bool abandoned = false;
  (onTestEnd ?? addTearDown)(() {
    if (!waiting) return;
    waiting = false;
    abandoned = true;
    fail('pollUntil：直到测试结束都没等到「$reason」');
  });
  while (waiting) {
    await Future<void>.delayed(interval);
    if (abandoned) break;
    if (await condition()) {
      waiting = false;
      return;
    }
  }
  // 测试已经结束（超时被判失败）：这次等待被放弃，挂起不返回，免得用例体在
  // 测试结束后接着跑、报出与原因无关的二次错误。
  await Completer<void>().future;
}
