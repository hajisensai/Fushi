import 'dart:async';

import 'package:flutter_test/flutter_test.dart' show fail;

/// 在**真实时钟**上等到 [done] 成立（被测对象在另一条异步链、isolate、真实 IO 上推进，
/// 又没有可订阅的变化信号时用）。
///
/// 替掉「`for (int i = 0; i < 20 && !done(); i++) await Future.delayed(5ms);`
/// `expect(done(), isTrue)`」这类**墙钟预算**等待：那种写法把「后台工作 N×5ms 内做完」
/// 当成了断言的一部分，整机满载（全量跑、远端 worker 并发）时后台慢一点就判红，而被测
/// 行为并没有错（复审 #4777：test/ 下这一写法一度有上百处，`real_async_wait_ratchet_guard_test`
/// 守着不许再加）。
///
/// 判据是 [done] 这个状态：成立就立刻返回，满载只会让它晚一点返回。[timeout] 不是预算，
/// 只是挂死兜底（默认 20 秒，短于测试框架的 30 秒默认超时，保证由这里报出）：到点按失败
/// 报 [what]——哪个条件没满足——而不是挂到框架超时只留一句 `TimeoutException`。
///
/// 被测对象有 `Listenable` / `Stream` 之类的变化信号时优先用
/// `listenable_wait.dart` 的 `untilListenable`（事件驱动，不轮询）；在 `testWidgets`
/// 里等真异步用 `pump_real_until.dart` 的 `pumpRealUntil`（还要冲刷 fake zone）。
Future<void> untilReal(
  bool Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
  Duration interval = const Duration(milliseconds: 5),
}) => untilRealAsync(
  () async => done(),
  what: what,
  timeout: timeout,
  interval: interval,
);

/// [untilReal] 的异步判据版：每轮先 `await` [done]（如重新查一次库），成立就返回。
Future<void> untilRealAsync(
  Future<bool> Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
  Duration interval = const Duration(milliseconds: 5),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > timeout) {
      fail('$what：$timeout 内没等到条件成立（最后一次判定仍为 false）');
    }
    await Future<void>.delayed(interval);
  }
}
