import 'package:flutter_test/flutter_test.dart';

import 'real_until.dart';

/// 在 `tester.runAsync` 闭包里边 pump 边等 [done] 成立（点击之后的开读 / 入队 / 弹窗这类
/// 走真异步的结果）。
///
/// 等的是随后断言读的那份状态，不按轮数或短墙钟预算等：满载的节点上定长的「delayed + pump」
/// 还没走完，被测行为并没错（BUG-6055）。默认带真实墙钟总时限 [kDefaultRealWaitTimeout]
/// （避免挂死在 `testWidgets` 的 10 分钟超时里），只在 `runAsync` 里用；`runAsync` 外用
/// `pumpRealUntilAsync`（`pump_real_until.dart`）。
///
/// [step]：每轮 pump 推进的 fake 时钟；默认 `Duration.zero` 时由 [untilRealAsync] 在每轮
/// 真实时间让出后自动以 20ms 推进假时钟，传非零步长时则严格按调用方步长推进、不重复叠加。
Future<void> pumpUntilState(
  WidgetTester tester,
  Future<bool> Function() done, {
  required String what,
  Duration? timeout = kDefaultRealWaitTimeout,
  Duration step = Duration.zero,
}) => untilRealAsync(
  () async {
    await tester.pump(step);
    return done();
  },
  what: what,
  timeout: timeout,
  interval: const Duration(milliseconds: 20),
);

/// [pumpUntilState] 等 [finder] 有结果出现。
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration? timeout = kDefaultRealWaitTimeout,
  Duration step = Duration.zero,
}) => pumpUntilState(
  tester,
  () async => finder.evaluate().isNotEmpty,
  what: 'finder 出现：$finder',
  timeout: timeout,
  step: step,
);

/// [pumpUntilState] 等 [finder] 没有结果。
Future<void> pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  Duration? timeout = kDefaultRealWaitTimeout,
  Duration step = Duration.zero,
}) => pumpUntilState(
  tester,
  () async => finder.evaluate().isEmpty,
  what: 'finder 消失：$finder',
  timeout: timeout,
  step: step,
);
