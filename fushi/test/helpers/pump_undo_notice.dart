import 'package:flutter_test/flutter_test.dart';

/// 做完一个会弹出「撤销」提示（`FushiUndoSnackBar`）的动作之后，等页面和提示的进场动画走完，
/// 提示还留着、撤销还能点。
///
/// 不能用 `pumpAndSettle`：提示的倒计时圆环每帧都在重绘，它会一口气把 5 秒走完，等到提示
/// 自己收起才返回，后面就没有可点的撤销了。
Future<void> pumpUndoNotice(WidgetTester tester) async {
  for (int i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}
