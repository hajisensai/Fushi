import 'dart:async';

import 'package:flutter/foundation.dart';

import 'pending_wait.dart';

export 'package:flutter/foundation.dart' show Listenable;

/// 等到 [done] 成立：每次 [signal] 通知时重判一次，不按墙钟轮询。
///
/// 替掉「`for (i < 200 && !done()) await Future.delayed(5ms)`；`expect(done(), isTrue)`」
/// 这类**定时预算**等待：那种写法把「后台工作 1 秒内做完」当成了断言的一部分，
/// 整机满载（全量跑、远端 worker 并发）时后台工作慢一点就判红，而被测行为并没有错。
/// 这里只认被测对象自己发出的变化信号：条件成立就返回。
///
/// [signal] 必须覆盖 [done] 读到的全部状态的变化来源；多个来源用 `Listenable.merge`。
/// 漏并了某个来源时条件永远等不到重判，等到测试超时，收尾阶段按 [what] 报出哪个条件
/// 没满足（见 `pending_wait.dart`）——不只留一句不知所云的 `TimeoutException`。默认没有
/// 自己的时限（自设的时限就是与机器速度挂钩的预算）；[timeout] 只给确实要限时的调用方
/// 显式传，到点同样按 [what] 加「信号源可能没覆盖」的提示报失败。
Future<void> untilListenable(
  Listenable signal,
  bool Function() done, {
  required String what,
  Duration? timeout,
}) async {
  if (done()) return;
  final PendingWait wait = PendingWait(what, timeout: timeout);
  final Completer<void> reached = Completer<void>();
  void check() {
    if (!reached.isCompleted && done()) reached.complete();
  }

  signal.addListener(check);
  try {
    final Duration? limit = timeout;
    if (limit == null) {
      await Future.any(<Future<void>>[reached.future, wait.whenAbandoned]);
    } else {
      await reached.future.timeout(
        limit,
        onTimeout: () => wait.timedOut(
          '。若被测对象其实已经做完，多半是 signal 没覆盖 done 读到的某个状态来源'
          '（少并了一个 Listenable，或那条状态变化路径没有 notifyListeners）。',
        ),
      );
    }
  } finally {
    signal.removeListener(check);
  }
  if (wait.abandoned) await wait.hang();
  wait.settle();
}
