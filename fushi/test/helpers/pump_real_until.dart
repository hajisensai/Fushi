import 'package:flutter_test/flutter_test.dart';

/// 在 testWidgets 里等真异步的结果（另一个 isolate、引擎图像解码、原生线程、真实 IO）：
/// 每轮在 [WidgetTester.runAsync] 里让出一次宿主事件循环（[realStep]），再 pump 冲刷
/// fake zone 里排进来的回调（[pumpStep] 同时推进 fake 时钟），直到 [done] 成立。
///
/// 判据是 [done] 这个状态，不是「等了多久 / 转了几轮」：按固定真实时长或固定轮数等，是在
/// 猜对方该好了，机器一忙就猜错（2026-11-30 全量批次里 animated_avif_image_test 的伪红）。
/// [timeout] 只是挂死时的兜底（墙钟），过了按失败报 [what]。
///
/// [minRounds]：成立后也至少转满这么多轮，给被测对象的尾活（成立之后才排上的帧 / 微任务）
/// 留出机会。它只会让返回**更晚**，不设上限，所以不是伪红源——伪红只来自「轮数封顶」。
Future<void> pumpRealUntil(
  WidgetTester tester,
  bool Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
  Duration realStep = const Duration(milliseconds: 1),
  Duration pumpStep = Duration.zero,
  int minRounds = 0,
}) => pumpRealUntilAsync(
  tester,
  () async => done(),
  what: what,
  timeout: timeout,
  realStep: realStep,
  pumpStep: pumpStep,
  minRounds: minRounds,
);

/// [pumpRealUntil] 的异步判据版（判据要 `await`，如取图片缓存键）。
///
/// testWidgets 里不能用 `real_until.dart` 的 `untilRealAsync`：它两轮之间的
/// `Future.delayed` 落在 fake zone 里，没人推进 fake 时钟就永远不触发，判据第一次不成立
/// 就挂到框架的 10 分钟超时（2026-12-05 home_dashboard_page_test 的「合集刮削到 logo」
/// 在三台机器上都这样挂死）。这里每轮的让出走 [WidgetTester.runAsync]、再 pump。
Future<void> pumpRealUntilAsync(
  WidgetTester tester,
  Future<bool> Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
  Duration realStep = const Duration(milliseconds: 1),
  Duration pumpStep = Duration.zero,
  int minRounds = 0,
}) async {
  final Stopwatch watch = Stopwatch()..start();
  for (int round = 0; round < minRounds || !await done(); round++) {
    if (round >= minRounds && watch.elapsed > timeout) {
      fail('$what: not reached within $timeout');
    }
    await tester.runAsync(() => Future<void>.delayed(realStep));
    await tester.pump(pumpStep);
  }
}
