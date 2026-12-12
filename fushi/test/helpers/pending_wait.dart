import 'dart:async';

import 'package:flutter_test/flutter_test.dart' show addTearDown, fail;

/// 一次「等异步状态」的生命周期：`real_until.dart` / `pump_real_until.dart` /
/// `listenable_wait.dart` 共用。
///
/// 等待**自己不设预算**：唯一的时限是测试自己的超时（`test` 默认 30 秒，`testWidgets`
/// 由框架定）。以前这几个 helper 默认 20 秒到点就判失败——比测试超时短，等于又给慢节点
/// （self-linux）设了一道与机器速度挂钩的门（BUG：test-wallclock-poll-budget）。
///
/// 等不到时不静默：测试超时后收尾阶段按 [what] 报出哪个条件一直没成立；被放弃的等待
/// 停止轮询、永不返回，用例体不会在测试结束后接着跑出与原因无关的二次错误。
///
/// [timeout] 只给调用方显式要的场景（helper 自检、确实要限时的用例），不给默认值。
class PendingWait {
  PendingWait(
    this.what, {
    this.timeout,
    void Function(FutureOr<void> Function() callback)? onTestEnd,
  }) {
    _watch.start();
    (onTestEnd ?? addTearDown)(() {
      if (_settled) return;
      _settled = true;
      abandoned = true;
      _abandon.complete();
      fail('$what：直到测试结束都没等到条件成立');
    });
  }

  /// 等的是什么（失败信息里报出）。
  final String what;

  /// 调用方显式给的时限；null = 只受测试自己的超时约束。
  final Duration? timeout;

  final Stopwatch _watch = Stopwatch();
  bool _settled = false;

  /// 测试已经结束、这次等待被放弃。
  bool abandoned = false;

  final Completer<void> _abandon = Completer<void>();

  /// 被放弃时完成（事件驱动的等待用它代替轮询 [abandoned]）。
  Future<void> get whenAbandoned => _abandon.future;

  /// 条件成立：之后收尾不再报错。
  void settle() => _settled = true;

  /// 调用方给了 [timeout] 且已超时：按失败报出。
  void checkTimeout() {
    final Duration? limit = timeout;
    if (limit != null && _watch.elapsed > limit) timedOut();
  }

  /// 调用方给的 [timeout] 到点：按失败报出（[hint] 接在原因后面）。
  Never timedOut([String hint = '']) {
    _settled = true;
    fail('$what：$timeout 内没等到条件成立（最后一次判定仍为 false）$hint');
  }

  /// 被放弃之后挂起，不再返回。
  Future<Never> hang() async {
    await Completer<void>().future;
    throw StateError('unreachable');
  }
}
