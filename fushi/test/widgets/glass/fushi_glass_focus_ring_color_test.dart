// tests-for-changes: fushi/lib/**

import 'package:analyzer/dart/ast/ast.dart' show ArgumentList, CompilationUnit;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_theme.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoColors, CupertinoTheme;
import 'package:liquid_glass_widgets/widgets/shared/glass_focus_ring_painter.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';

/// Apple 设计系统下键盘焦点环跟随主题强调色，不是写死的系统蓝。
///
/// 库的所有控件共用 `GlassFocusRegion` 画环，取色那一行由
/// `ci/patches/hosted/liquid_glass_widgets-1.30.0/` 改成主题主色；cupertino_ui 的
/// `CupertinoButton` 要逐处传 `focusColor`（末尾的源码守卫）。
void main() {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFFB3261E),
  );

  Future<BuildContext> pumpHost(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ThemeData theme = buildFushiThemeData(
      scheme: scheme,
      textTheme: Typography.material2021().black,
      glass: FushiGlassMaterial.off,
      glassDesign: true,
    );
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        // 与 main.dart 同一套装配：CupertinoTheme 在 Navigator 外面，
        // 经 LegacyDesignCompatibility 桥给库用的 SDK Cupertino 主题。
        builder: (BuildContext context, Widget? app) => CupertinoTheme(
          data: fushiCupertinoTheme(theme.colorScheme),
          child: LegacyDesignCompatibility(child: FushiGlassScope(child: app!)),
        ),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              host = context;
              return Center(child: child);
            },
          ),
        ),
      ),
    );
    await tester.pump();
    return host;
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tab(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }

  void expectAccentRing(WidgetTester tester, BuildContext context) {
    final Color accent = appleColorsOf(context).accent;
    expect(
      accent,
      isNot(CupertinoColors.activeBlue.resolveFrom(context)),
      reason: '强调色得与系统蓝不同，否则测不出来',
    );
    final List<Color> rings = <Color>[
      for (final CustomPaint paint in tester.widgetList<CustomPaint>(
        find.byType(CustomPaint),
      ))
        if (paint.painter case final GlassFocusRingPainter ring) ring.color,
    ];
    expect(rings, <Color>[accent]);
  }

  testWidgets('按钮', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(
      tester,
      FushiFilledButton(onPressed: () {}, child: const Text('Save')),
    );
    await tab(tester);
    expectAccentRing(tester, context);
  });

  testWidgets('alert 按钮', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester, const SizedBox());
    final Future<bool> result = showFushiConfirmDialog(
      context: context,
      title: 'Delete?',
      message: 'Body',
      confirmLabel: 'OK',
      cancelLabel: 'NO',
    );
    await settle(tester);
    await tab(tester);
    expectAccentRing(tester, context);
    Navigator.of(context, rootNavigator: true).pop(false);
    await settle(tester);
    await result;
  });

  testWidgets('菜单行', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(
      tester,
      FushiPopupMenuButton<int>(
        tooltip: 'more',
        initialValue: 2,
        itemBuilder: (_) => const <PopupMenuEntry<int>>[
          PopupMenuItem<int>(value: 1, child: Text('one')),
          PopupMenuItem<int>(value: 2, child: Text('two')),
        ],
      ),
    );
    // 键盘打开时焦点落进菜单当前项。
    await tab(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expectAccentRing(tester, context);
  });

  test('CupertinoButton 一律传 focusColor（缺省是系统蓝）', () {
    final List<String> missing = <String>[];
    int seen = 0;
    for (final SourceFile file in dartSourcesUnder('lib')) {
      if (!file.maskedCode.contains('CupertinoButton')) continue;
      final CompilationUnit unit = DartSource(file.text).unit;
      for (final ArgumentList call in nodesOf<ArgumentList>(unit)) {
        final String head = call.parent!.toSource();
        if (!head.startsWith('CupertinoButton(') &&
            !head.startsWith('CupertinoButton.') &&
            !head.startsWith('const CupertinoButton')) {
          continue;
        }
        seen++;
        if (call.toSource().contains('focusColor:')) continue;
        missing.add('${file.path}:${unit.lineInfo.getLocation(call.offset)}');
      }
    }
    expect(seen, greaterThan(3), reason: '扫描面空了');
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}
