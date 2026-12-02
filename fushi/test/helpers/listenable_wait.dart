import 'dart:async';

import 'package:flutter/foundation.dart';

export 'package:flutter/foundation.dart' show Listenable;

/// 等到 [done] 成立：每次 [signal] 通知时重判一次，不按墙钟轮询。
///
/// 替掉「`for (i < 200 && !done()) await Future.delayed(5ms)`；`expect(done(), isTrue)`」
/// 这类**定时预算**等待：那种写法把「后台工作 1 秒内做完」当成了断言的一部分，
/// 整机满载（全量跑、远端 worker 并发）时后台工作慢一点就判红，而被测行为并没有错。
/// 这里只认被测对象自己发出的变化信号：条件成立就返回，永不成立就挂到测试自身的
/// 超时，由测试框架报出（不会静默变绿）。
///
/// [signal] 必须覆盖 [done] 读到的全部状态的变化来源；多个来源用 `Listenable.merge`。
Future<void> untilListenable(Listenable signal, bool Function() done) async {
  if (done()) return;
  final Completer<void> reached = Completer<void>();
  void check() {
    if (!reached.isCompleted && done()) reached.complete();
  }

  signal.addListener(check);
  try {
    await reached.future;
  } finally {
    signal.removeListener(check);
  }
}
