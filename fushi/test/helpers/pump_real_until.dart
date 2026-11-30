import 'package:flutter_test/flutter_test.dart';

/// 在 testWidgets 里等真异步的结果（另一个 isolate、引擎图像解码、原生线程、真实 IO）：
/// 每轮在 [WidgetTester.runAsync] 里让出一次宿主事件循环，再 pump 冲刷 fake zone 里排进来
/// 的回调，直到 [done] 成立。
///
/// 判据是 [done] 这个状态，不是「等了多久 / 转了几轮」：按固定真实时长或固定轮数等，是在
/// 猜对方该好了，机器一忙就猜错（2026-11-30 全量批次里 animated_avif_image_test 的伪红）。
/// [timeout] 只是挂死时的兜底（墙钟），过了按失败报 [what]。
Future<void> pumpRealUntil(
  WidgetTester tester,
  bool Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > timeout) fail('$what: not reached within $timeout');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump();
  }
}
