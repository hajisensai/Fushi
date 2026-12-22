import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:material_ui/material_ui.dart';

/// 步进行的读数可直接输入小数（Fsd_Daba52），M3E 与 Apple 两套都走真实弹窗。
class _Host extends StatefulWidget {
  const _Host({required this.initial, required this.onValue});

  final double initial;
  final ValueChanged<double> onValue;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late double value = widget.initial;

  @override
  Widget build(BuildContext context) => AdaptiveSettingsStepperRow(
    title: 'Seek',
    value: value,
    step: 1,
    min: 0.001,
    max: 30,
    inputDecimals: 3,
    format: (double v) => '${v}s',
    onChanged: (double v) {
      setState(() => value = v);
      widget.onValue(v);
    },
  );
}

void main() {
  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Apple' : 'M3E';

    Future<List<double>> pump(WidgetTester tester, double initial) async {
      final List<double> changes = <double>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
            glassDesign: glass,
          ),
          themeAnimationDuration: Duration.zero,
          home: FushiGlassScope(
            child: Scaffold(
              body: FushiFocusRoot(
                child: SizedBox(
                  width: 500,
                  child: _Host(initial: initial, onValue: changes.add),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return changes;
    }

    Future<void> openByEnter(WidgetTester tester) async {
      FushiFocusRoot.controllerOf(
        tester.element(find.text('Seek')),
      ).ensureFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsOneWidget);
    }

    testWidgets('$design: Enter 打开输入框，逗号小数写入 0.125', (
      WidgetTester tester,
    ) async {
      final List<double> changes = await pump(tester, 3);
      await openByEnter(tester);
      await tester.enterText(find.byType(EditableText), '0,125');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(changes, <double>[0.125]);
      expect(find.text('0.125s'), findsOneWidget);
    });

    testWidgets('$design: 超范围 / 非数字不能提交', (WidgetTester tester) async {
      final List<double> changes = await pump(tester, 3);
      await openByEnter(tester);
      for (final String bad in <String>['0', '31', 'abc', '1,2.3']) {
        await tester.enterText(find.byType(EditableText), bad);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.byType(EditableText), findsOneWidget, reason: bad);
      }
      expect(changes, isEmpty);
    });

    testWidgets('$design: 左右键仍按 1 秒调，减不下一档就不动', (WidgetTester tester) async {
      final List<double> changes = await pump(tester, 1.125);
      FushiFocusRoot.controllerOf(
        tester.element(find.text('Seek')),
      ).ensureFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(changes, <double>[0.125, 1.125]);
    });
  }
}
