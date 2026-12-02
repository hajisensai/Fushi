import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' show fail;

export 'package:flutter/foundation.dart' show Listenable;

/// 等到 [done] 成立：每次 [signal] 通知时重判一次，不按墙钟轮询。
///
/// 替掉「`for (i < 200 && !done()) await Future.delayed(5ms)`；`expect(done(), isTrue)`」
/// 这类**定时预算**等待：那种写法把「后台工作 1 秒内做完」当成了断言的一部分，
/// 整机满载（全量跑、远端 worker 并发）时后台工作慢一点就判红，而被测行为并没有错。
/// 这里只认被测对象自己发出的变化信号：条件成立就返回。
///
/// [signal] 必须覆盖 [done] 读到的全部状态的变化来源；多个来源用 `Listenable.merge`。
/// 漏并了某个来源时条件永远等不到重判——[timeout] 是挂死兜底：到点按失败报出 [what]
/// （哪个条件没满足）与「信号源可能没覆盖」的提示，而不是挂到测试框架的默认超时、只
/// 留一句不知所云的 `TimeoutException`。[timeout] 不是预算：正常路径上条件一成立就
/// 返回，满载只会让它晚一点返回，不会因此判红。
Future<void> untilListenable(
  Listenable signal,
  bool Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
}) async {
  if (done()) return;
  final Completer<void> reached = Completer<void>();
  void check() {
    if (!reached.isCompleted && done()) reached.complete();
  }

  signal.addListener(check);
  try {
    await reached.future.timeout(
      timeout,
      onTimeout: () => fail(
        '$what：$timeout 内没等到条件成立（最后一次判定仍为 false）。'
        '若被测对象其实已经做完，多半是 signal 没覆盖 done 读到的某个状态来源'
        '（少并了一个 Listenable，或那条状态变化路径没有 notifyListeners）。',
      ),
    );
  } finally {
    signal.removeListener(check);
  }
}
