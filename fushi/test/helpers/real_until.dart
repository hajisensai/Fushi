import 'dart:async';

import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter_test/flutter_test.dart'
    show AutomatedTestWidgetsFlutterBinding;

import 'pending_wait.dart';

export 'pending_wait.dart' show kDefaultRealWaitTimeout;

const Duration _kMinRealYield = Duration(milliseconds: 1);
const Duration _kMaxAutoPumpStep = Duration(milliseconds: 50);

Future<void>? _pendingAutoPump;

/// 在**真实时钟**上等到 [done] 成立（被测对象在另一条异步链、isolate、真实 IO 上推进，
/// 又没有可订阅的变化信号时用）。
///
/// 替掉「`for (int i = 0; i < 20 && !done(); i++) await Future.delayed(5ms);`
/// `expect(done(), isTrue)`」这类**墙钟预算**等待：那种写法把「后台工作 N×5ms 内做完」
/// 当成了断言的一部分，整机满载（全量跑、远端 worker 并发）时后台慢一点就判红，而被测
/// 行为并没有错（复审 #4777：test/ 下这一写法一度有上百处，`real_async_wait_ratchet_guard_test`
/// 守着不许再加）。
///
/// 判据是 [done] 这个状态：成立就立刻返回。总时限按环境定（见 [untilRealAsync] 的
/// [timeout]）：普通 `test()` 里没有自己的时限、只受用例自己的超时约束，`testWidgets` 里是
/// [kDefaultRealWaitTimeout]。等不到时按 [what] 打印在等什么、已等待时长与轮数
/// （见 `pending_wait.dart`），给了 [state] 就再附上失败那一刻的现场。
///
/// 在 `testWidgets`（`tester.runAsync` 内）使用时，每轮通过 [Zone.root] 让出真实时间，
/// 并在 [done] 自身未推进假时钟时自动调用 `binding.pump(...)` 适当推进 Flutter 假时钟与微任务，
/// 避免被测代码混用假时钟 `Timer` / 动画时条件永远不成立。
///
/// 被测对象有 `Listenable` / `Stream` 之类的变化信号时优先用
/// `listenable_wait.dart` 的 `untilListenable`（事件驱动，不轮询）；在 `testWidgets`
/// 里 `runAsync` 外等真异步用 `pump_real_until.dart` 的 `pumpRealUntil`。
Future<void> untilReal(
  bool Function() done, {
  required String what,
  Duration? timeout,
  Duration interval = const Duration(milliseconds: 5),
  Duration? pumpStep,
  String Function()? state,
}) => untilRealAsync(
  () async => done(),
  what: what,
  timeout: timeout,
  interval: interval,
  pumpStep: pumpStep,
  state: state,
);

/// [untilReal] 的异步判据版：每轮先 `await` [done]（如重新查一次库或 `pump`），成立就返回。
///
/// - [timeout]：真实墙钟总时限（`Stopwatch` + `Zone.root` 定时器）。不传时按环境定：
///   `testWidgets` 里取 [kDefaultRealWaitTimeout]；普通 `test()` 里不设，只受用例自己
///   声明的超时约束（用例写了 3 分钟就等满 3 分钟，不被这里提前截断）。
///   总时限只在普通 `test()` 与 `tester.runAsync` 内有效：`testWidgets` 里 `runAsync`
///   外调用时，续体排在假时钟 zone 的微任务队列里、没人冲刷，到点的报错也送不出来，
///   只能挂到框架超时；那种场合用 `pump_real_until.dart` 的 `pumpRealUntilAsync`。
/// - [interval]：每轮让出真实时间的间隔（至少 [_kMinRealYield]，避免零间隔忙等）。
/// - [pumpStep]：在 `testWidgets` 中每轮自动推进 `binding.pump` 的假时钟步长；默认 `null`
///   表示仅当 [done] 自身未推进假时钟时按本轮让出步长（上限 [_kMaxAutoPumpStep]）推进，
///   若 [done] 已自行 `pump(nonZero)` 则不重复叠加。
Future<void> untilRealAsync(
  Future<bool> Function() done, {
  required String what,
  Duration? timeout,
  Duration interval = const Duration(milliseconds: 5),
  Duration? pumpStep,
  String Function()? state,
}) async {
  final AutomatedTestWidgetsFlutterBinding? binding =
      _activeWidgetTestBinding();
  final PendingWait wait = PendingWait(
    what,
    timeout: timeout ?? (binding == null ? null : debugWidgetRealWaitTimeout),
    state: state,
  );
  try {
    DateTime? clockBefore = binding?.clock.now();
    wait.recordRound();
    if (await _awaitBeforeDeadline(
      done(),
      wait,
      timeoutHint: '（判定回调自身超过总时限仍未返回）',
    )) {
      wait.settle();
      return;
    }
    while (true) {
      if (wait.abandoned) await wait.hang();
      wait.checkTimeout();

      final DateTime? clockAfter = binding?.clock.now();
      final bool callerAdvancedFakeClock =
          clockBefore != null &&
          clockAfter != null &&
          clockAfter.isAfter(clockBefore);

      final Duration baseSleep = interval > Duration.zero
          ? interval
          : _kMinRealYield;
      final Duration? remaining = wait.remaining;
      final Duration sleep = remaining != null && remaining < baseSleep
          ? remaining
          : baseSleep;
      await _awaitBeforeDeadline(_yieldRealTime(sleep), wait);
      if (wait.abandoned) await wait.hang();

      if (binding != null && binding.inTest) {
        final Duration autoStep = baseSleep <= _kMaxAutoPumpStep
            ? baseSleep
            : _kMaxAutoPumpStep;
        final Duration? effectivePumpStep =
            pumpStep ?? (callerAdvancedFakeClock ? null : autoStep);
        if (effectivePumpStep != null) {
          await _awaitBeforeDeadline(
            _autoPump(binding, effectivePumpStep),
            wait,
            timeoutHint: '（pump 推进超过总时限仍未返回）',
          );
        }
      }

      if (wait.abandoned) await wait.hang();
      wait.checkTimeout();

      clockBefore = binding?.clock.now();
      wait.recordRound();
      if (await _awaitBeforeDeadline(
        done(),
        wait,
        timeoutHint: '（判定回调自身超过总时限仍未返回）',
      )) {
        wait.settle();
        return;
      }
    }
  } finally {
    wait.cancel();
  }
}

AutomatedTestWidgetsFlutterBinding? _activeWidgetTestBinding() {
  if (BindingBase.debugBindingType() != AutomatedTestWidgetsFlutterBinding) {
    return null;
  }
  final AutomatedTestWidgetsFlutterBinding binding =
      AutomatedTestWidgetsFlutterBinding.instance;
  return binding.inTest ? binding : null;
}

Future<void> _autoPump(
  AutomatedTestWidgetsFlutterBinding binding,
  Duration step,
) async {
  while (_pendingAutoPump != null) {
    await _pendingAutoPump;
  }
  if (!binding.inTest) return;
  final Future<void> run = binding.pump(step);
  _pendingAutoPump = run;
  try {
    await run;
  } finally {
    if (identical(_pendingAutoPump, run)) {
      _pendingAutoPump = null;
    }
  }
}

Future<void> _yieldRealTime(Duration duration) {
  final Completer<void> completer = Completer<void>();
  Zone.root.createTimer(duration, () {
    if (!completer.isCompleted) completer.complete();
  });
  return completer.future;
}

Future<T> _awaitBeforeDeadline<T>(
  Future<T> work,
  PendingWait wait, {
  String timeoutHint = '',
}) {
  final Future<void>? deadline = wait.whenTimedOut;
  if (deadline == null) return work;
  final Completer<T> out = Completer<T>();
  work.then(
    (T value) {
      if (!out.isCompleted) out.complete(value);
    },
    onError: (Object error, StackTrace stack) {
      if (!out.isCompleted) out.completeError(error, stack);
    },
  );
  deadline.then((_) {
    if (!out.isCompleted) {
      try {
        wait.timedOut(timeoutHint);
      } on Object catch (error, stack) {
        out.completeError(error, stack);
      }
    }
  });
  return out.future;
}
