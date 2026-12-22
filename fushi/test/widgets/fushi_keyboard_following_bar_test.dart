import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_soft_keyboard.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-6298：Scaffold 的 `bottomNavigationBar` 不避让软键盘，挂在上面的保存 / 取消键
/// 被键盘盖住。共享外壳统一让它跟到键盘上沿。
void main() {
  const Size phone = Size(390, 844);
  const double keyboard = 336;
  const Key barKey = ValueKey<String>('bar');
  const Key bodyKey = ValueKey<String>('body');

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  void setWindow(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  void showKeyboard(WidgetTester tester, double height) =>
      tester.view.viewInsets = FakeViewPadding(bottom: height);

  const Widget bar = SizedBox(key: barKey, height: 60);
  const Widget body = SizedBox.expand(key: bodyKey);

  final Map<String, Widget> shells = <String, Widget>{
    'FushiToolScaffold': const FushiToolScaffold(
      title: 'T',
      bottomNavigationBar: bar,
      body: body,
    ),
    'FushiToolScaffold.customTitle': const FushiToolScaffold.customTitle(
      title: SizedBox(width: 40, height: 20),
      bottomNavigationBar: bar,
      body: body,
    ),
    'FushiPageScaffold': const FushiPageScaffold(
      title: 'T',
      bottomNavigationBar: bar,
      body: body,
    ),
    'FushiMastheadScaffold': const FushiMastheadScaffold(
      title: 'T',
      bottomNavigationBar: bar,
      body: body,
    ),
  };

  for (final TargetPlatform platform in <TargetPlatform>[
    TargetPlatform.iOS,
    TargetPlatform.android,
  ]) {
    shells.forEach((String name, Widget shell) {
      testWidgets('${platform.name} $name：底部动作条跟着键盘，正文只缩一次', (
        WidgetTester tester,
      ) async {
        setWindow(tester, phone);
        await tester.pumpWidget(
          TranslationProvider(
            child: MaterialApp(
              theme: ThemeData(platform: platform),
              home: shell,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(barKey)).bottom, phone.height);

        showKeyboard(tester, keyboard);
        await tester.pumpAndSettle();
        final Rect barRect = tester.getRect(find.byKey(barKey));
        expect(barRect.bottom, phone.height - keyboard);
        expect(barRect.height, 60);
        expect(tester.getRect(find.byKey(bodyKey)).bottom, barRect.top);

        showKeyboard(tester, 0);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(barKey)).bottom, phone.height);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('横屏键盘以上放不下时动作条留在原位，不把正文挤没', (WidgetTester tester) async {
    setWindow(tester, const Size(844, 390));
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(home: shells['FushiToolScaffold']),
      ),
    );
    showKeyboard(tester, 209);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(barKey)).bottom, 390);
    expect(tester.getSize(find.byKey(bodyKey)).height, greaterThan(60));
  });

  testWidgets('没有底栏就不塞占位', (WidgetTester tester) async {
    expect(FushiKeyboardFollowingBar.wrap(null), isNull);
  });

  testWidgets('编辑面板：触屏平台键盘弹着时给出收起键盘', (WidgetTester tester) async {
    setWindow(tester, phone);
    final TextEditingController controller = TextEditingController();
    addTearDown(controller.dispose);
    final List<String> calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (MethodCall call) async {
        calls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      ),
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: FushiToolScaffold(
            title: 'T',
            bottomNavigationBar: bar,
            body: FushiEditorPanel(controller: controller),
          ),
        ),
      ),
    );
    final Finder hide = find.byKey(
      const ValueKey<String>('fushi_hide_keyboard_button'),
    );
    expect(hide, findsNothing);
    showKeyboard(tester, keyboard);
    await tester.pumpAndSettle();
    expect(hide, findsOneWidget);
    await tester.tap(hide);
    await tester.pump();
    expect(calls, contains('TextInput.hide'));
    showKeyboard(tester, 0);
    await tester.pumpAndSettle();
    expect(hide, findsNothing);
  });

  // 新增共享外壳或新出口时，把 bottomNavigationBar 原样交给 Scaffold 会重新压到
  // 键盘下面。
  test('共享外壳转交 bottomNavigationBar 必须经 FushiKeyboardFollowingBar', () {
    int forwarded = 0;
    for (final String name in <String>[
      'fushi_material_components.dart',
      'fushi_masthead_scaffold.dart',
    ]) {
      final DartSource source = DartSource.file(
        'lib/src/utils/components/$name',
      );
      for (final Expression scaffold in callsNamed(source.unit, 'Scaffold')) {
        final Expression? bar = namedArgumentOf(
          scaffold,
          'bottomNavigationBar',
        );
        if (bar == null) continue;
        forwarded++;
        expect(
          bar.toSource(),
          startsWith('FushiKeyboardFollowingBar.wrap('),
          reason: name,
        );
      }
    }
    expect(forwarded, greaterThanOrEqualTo(4));
  });
}
