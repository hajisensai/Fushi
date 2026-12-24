// BUG-5967：「进行中」的提示（FushiToast.showOngoing）带转圈、不会到时自己消失，做完时由调用方
// 收起；M3E 与 Apple 两套都画转圈；收起函数与普通 toast 到时收起是同一条路径；被新 toast
// 顶替后旧收起函数不误收新的那条；没装 navigator 的入口拿到的收起函数什么也不做。
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoActivityIndicator;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart';

const String _msg = 'Preparing the selected file…';

Future<GlobalKey<NavigatorState>> _pumpHost(
  WidgetTester tester, {
  bool glass = false,
}) async {
  final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
  FushiToast.navigatorKey = key;
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: key,
      theme: ThemeData(
        extensions: <ThemeExtension<dynamic>>[
          if (glass)
            const FushiGlassTheme(
              FushiGlassMaterial.standard,
              glassDesign: true,
            ),
        ],
      ),
      home: const Scaffold(body: SizedBox.expand()),
    ),
  );
  return key;
}

void main() {
  tearDown(FushiToast.debugReset);

  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Apple' : 'M3E';
    // Apple 浮条画系统的菊花，M3E 画波浪环。
    final Type spinner = glass
        ? CupertinoActivityIndicator
        : FushiCircularProgressIndicator;
    testWidgets('$design：带转圈、不会自己消失，close 后收起', (WidgetTester tester) async {
      await _pumpHost(tester, glass: glass);

      final VoidCallback close = FushiToast.showOngoing(msg: _msg);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(_msg), findsOneWidget);
      expect(find.byType(spinner), findsOneWidget);

      // 远超普通 toast 的停留时长也还在。
      await tester.pump(const Duration(seconds: 30));
      expect(find.text(_msg), findsOneWidget);

      // 收起 = 播完退场再摘 overlay（摘在退场动画的 future 完成之后，下一帧才不见）；
      // 摘不掉的话转圈一直在动，pumpAndSettle 会超时而红。
      close();
      await tester.pumpAndSettle();
      expect(find.text(_msg), findsNothing);
      expect(find.byType(spinner), findsNothing);

      // 重复 close 无害。
      close();
      await tester.pump();
    });
  }

  testWidgets('被新 toast 顶替后，旧句柄的 close 不收新的那条', (WidgetTester tester) async {
    await _pumpHost(tester);

    final VoidCallback close = FushiToast.showOngoing(msg: _msg);
    await tester.pump(const Duration(milliseconds: 300));
    FushiToast.show(msg: 'Imported 3 cards');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(_msg), findsNothing);

    close();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Imported 3 cards'), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  test('没有 overlay 的入口：句柄什么也不做', () {
    FushiToast.navigatorKey = GlobalKey<NavigatorState>();
    final VoidCallback close = FushiToast.showOngoing(msg: _msg);
    expect(close, returnsNormally);
  });
}
