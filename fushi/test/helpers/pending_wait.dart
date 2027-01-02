import 'dart:async';

import 'package:flutter_test/flutter_test.dart' show addTearDown, fail;

/// `testWidgets` 里的等待（`untilReal` / `untilRealAsync` / `pumpUntilState` /
/// `pumpRealUntil`）没传时限时的真实墙钟总时限。
///
/// `testWidgets` 的框架默认超时是 10 分钟（远长于 `test` 的 30 秒），若等待不设总时限，
/// 条件永不成立时会挂死整整 10 分钟，且落在 `tester.runAsync` 内时收尾 `hang()` 会让
/// `_pendingAsyncTasks` 永不清空，连带毒害同文件后续 `runAsync` 用例。
/// 30 秒既避免挂死 10 分钟，又给满载慢节点留足真实异步余量。
///
/// 普通 `test()` 不套这个值：那里没有上面两个问题，用例自己的超时（默认 30 秒，或显式
/// 声明的几分钟）就是唯一的时限；helper 再叠一个更短的，就把机器速度变成了断言。
const Duration kDefaultRealWaitTimeout = Duration(seconds: 30);

/// [kDefaultRealWaitTimeout] 的生效值；只给契约测试改短，好在毫秒级验证「哪种环境套、
/// 哪种不套」，其它地方不要动。
Duration debugWidgetRealWaitTimeout = kDefaultRealWaitTimeout;

/// 一次「等异步状态」的生命周期：`real_until.dart` / `pump_real_until.dart` /
/// `listenable_wait.dart` 共用。
///
/// [timeout] 为 null 就是没有自己的总时限、只受测试自己的超时约束：普通 `test()` 里的
/// `untilReal` / `untilRealAsync` 与 `untilListenable` 默认如此。`testWidgets` 里的轮询
/// helper 默认传 [kDefaultRealWaitTimeout]，按真实墙钟 [Stopwatch] 计，不随假时钟走。
///
/// 等不到时不静默：超过 [timeout] 或测试结束时按 [what] 报出在等什么、已等待的真实时长与
/// 轮数；被放弃的等待停止轮询、永不返回，用例体不会在测试结束后接着跑出与原因无关的二次错误。
class PendingWait {
  PendingWait(
    this.what, {
    this.timeout,
    this.state,
    void Function(FutureOr<void> Function() callback)? onTestEnd,
  }) {
    _watch.start();
    (onTestEnd ?? addTearDown)(() {
      if (_settled) return;
      _settled = true;
      abandoned = true;
      _cancelDeadlineTimer();
      _abandon.complete();
      fail('等待未完成（$what）：直到测试结束都没等到条件成立（${_progressText()}）');
    });
  }

  /// 等的是什么（失败信息里报出）。
  final String what;

  /// 等不到时附在失败信息后面的现场（失败那一刻才求值），如已收到的事件列表。
  final String Function()? state;

  /// 总时限（真实墙钟）；null = 只受测试自己的超时约束。
  final Duration? timeout;

  final Stopwatch _watch = Stopwatch();
  bool _settled = false;
  int _rounds = 0;
  Timer? _deadlineTimer;
  Completer<void>? _deadlineReached;

  /// 测试已经结束、这次等待被放弃。
  bool abandoned = false;

  final Completer<void> _abandon = Completer<void>();

  /// 已等待的真实墙钟时长（不受 `FakeAsync` 假时钟影响）。
  Duration get elapsed => _watch.elapsed;

  /// 已执行的判定轮数。
  int get rounds => _rounds;

  /// 距离 [timeout] 还剩多少真实墙钟时长；未设 [timeout] 时为 null。
  Duration? get remaining {
    final Duration? limit = timeout;
    if (limit == null) return null;
    final Duration left = limit - _watch.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  /// 真实墙钟到点信号（挂在 [Zone.root] 上，不被假时钟卡死，且仅在访问时懒创建）。
  Future<void>? get whenTimedOut {
    final Duration? limit = timeout;
    if (limit == null) return null;
    final Completer<void>? existing = _deadlineReached;
    if (existing != null) return existing.future;
    final Completer<void> completer = Completer<void>();
    _deadlineReached = completer;
    final Duration left = remaining ?? Duration.zero;
    if (left <= Duration.zero) {
      completer.complete();
    } else {
      _deadlineTimer = Zone.root.createTimer(left, () {
        if (!_settled && !completer.isCompleted) {
          completer.complete();
        }
      });
    }
    return completer.future;
  }

  /// 被放弃时完成（事件驱动的等待用它代替轮询 [abandoned]）。
  Future<void> get whenAbandoned => _abandon.future;

  /// 记录已执行一轮判定。
  void recordRound() => _rounds++;

  /// 条件成立：清理定时，之后收尾不再报错。
  void settle() {
    _settled = true;
    _cancelDeadlineTimer();
  }

  /// 非超时异常提前退出时清理定时并解除收尾二次报错（幂等）。
  void cancel() {
    _settled = true;
    _cancelDeadlineTimer();
  }

  /// 给了 [timeout] 且已超时：按失败报出。
  void checkTimeout([String hint = '']) {
    final Duration? limit = timeout;
    if (limit != null && _watch.elapsed >= limit) timedOut(hint);
  }

  /// [timeout] 到点：按失败报出（[hint] 接在原因后面）。
  Never timedOut([String hint = '']) {
    _settled = true;
    _cancelDeadlineTimer();
    fail(
      '等待超时（$what）：超过 $timeout 未满足条件（${_progressText()}，最后一次判定仍为 false）$hint',
    );
  }

  /// 被放弃之后挂起，不再返回。
  Future<Never> hang() async {
    await Completer<void>().future;
    throw StateError('unreachable');
  }

  void _cancelDeadlineTimer() {
    _deadlineTimer?.cancel();
    _deadlineTimer = null;
  }

  String _progressText() {
    final String elapsedText = '${_watch.elapsedMilliseconds}ms';
    final String progress = _rounds > 0
        ? '已等待 $elapsedText，共 $_rounds 轮'
        : '已等待 $elapsedText';
    final String Function()? describe = state;
    return describe == null ? progress : '$progress；现场：${describe()}';
  }
}
