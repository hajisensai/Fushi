import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiLinearProgressIndicator;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart'
    show FushiGlassScope;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// M3E 共享浮层（对话框路由 / 标准模板 / 底部弹层自适应）的行为测试。
void main() {
  Future<BuildContext> pumpHost(
    WidgetTester tester, {
    Size size = const Size(420, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              hostContext = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    return hostContext;
  }

  group('FushiSpringCurve', () {
    test('端点钉死、欠阻尼中途回弹越过 1', () {
      const FushiSpringCurve curve = FushiSpringCurve(
        stiffness: 380,
        dampingRatio: 0.72,
        duration: Duration(milliseconds: 450),
      );
      expect(curve.transform(0), 0);
      expect(curve.transform(1), 1);
      double peak = 0;
      for (int i = 1; i < 100; i++) {
        peak = peak < curve.transform(i / 100)
            ? curve.transform(i / 100)
            : peak;
      }
      expect(peak, greaterThan(1.0));
      expect(peak, lessThan(1.1));
    });

    test('临界阻尼单调不过冲', () {
      const FushiSpringCurve curve = FushiSpringCurve(
        stiffness: 380,
        dampingRatio: 1,
        duration: Duration(milliseconds: 420),
      );
      double last = 0;
      for (int i = 1; i < 100; i++) {
        final double v = curve.transform(i / 100);
        expect(v, greaterThanOrEqualTo(last));
        expect(v, lessThanOrEqualTo(1.0));
        last = v;
      }
    });
  });

  testWidgets('showAppDialog 推 FushiDialogRoute，遮罩为 scrim@32%', (
    WidgetTester tester,
  ) async {
    final BuildContext context = await pumpHost(tester);
    showAppDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(title: Text('hello')),
    );
    await tester.pumpAndSettle();
    expect(find.text('hello'), findsOneWidget);
    final ModalRoute<Object?> route = ModalRoute.of(
      tester.element(find.text('hello')),
    )!;
    expect(route, isA<FushiDialogRoute<void>>());
    final ColorScheme cs = Theme.of(context).colorScheme;
    expect(
      (route as FushiDialogRoute<void>).barrierColor,
      cs.scrim.withValues(alpha: 0.32),
    );
  });

  testWidgets('确认模板：取消 → false，确认 → true，Enter 直接确认', (
    WidgetTester tester,
  ) async {
    final BuildContext context = await pumpHost(tester);
    Future<bool> result = showFushiConfirmDialog(
      context: context,
      title: '删除？',
      message: '不可撤销',
      confirmLabel: 'DEL',
      cancelLabel: 'NO',
      icon: Icons.delete_outline,
      destructive: true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(FushiDialogHeroIcon), findsOneWidget);
    await tester.tap(find.text('NO'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);

    result = showFushiConfirmDialog(
      context: context,
      title: '删除？',
      confirmLabel: 'DEL',
      cancelLabel: 'NO',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('DEL'));
    await tester.pumpAndSettle();
    expect(await result, isTrue);

    result = showFushiConfirmDialog(
      context: context,
      title: '删除？',
      confirmLabel: 'DEL',
      cancelLabel: 'NO',
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await result, isTrue);
  });

  testWidgets('确认模板：Esc 关闭返回 false', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final Future<bool> result = showFushiConfirmDialog(
      context: context,
      title: 'Esc',
      confirmLabel: 'OK',
      cancelLabel: 'NO',
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await result, isFalse);
  });

  testWidgets('文本输入模板：空值禁止提交、Enter 提交 trim 后文本', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final Future<String?> result = showFushiTextInputDialog(
      context: context,
      title: '命名',
      confirmLabel: 'OK',
      cancelLabel: 'NO',
    );
    await tester.pumpAndSettle();
    final Finder ok = find.widgetWithText(FilledButton, 'OK');
    expect(tester.widget<FilledButton>(ok).onPressed, isNull);
    await tester.enterText(find.byType(TextField), '  abc  ');
    await tester.pump();
    expect(tester.widget<FilledButton>(ok).onPressed, isNotNull);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(await result, 'abc');
  });

  testWidgets('单选模板：点一项返回其值；当前项带对勾', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final Future<int?> result = showFushiChoiceDialog<int>(
      context: context,
      title: '选择',
      selected: 2,
      options: const <FushiChoiceOption<int>>[
        FushiChoiceOption<int>(value: 1, label: 'one'),
        FushiChoiceOption<int>(value: 2, label: 'two'),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(FushiIcons.check), findsOneWidget);
    await tester.tap(find.text('one'));
    await tester.pumpAndSettle();
    expect(await result, 1);
  });

  testWidgets('多选模板：切换后确认返回集合', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final Future<Set<String>?> result = showFushiMultiChoiceDialog<String>(
      context: context,
      title: '多选',
      initial: const <String>{'a'},
      confirmLabel: 'OK',
      cancelLabel: 'NO',
      options: const <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(value: 'a', label: 'A'),
        FushiChoiceOption<String>(value: 'b', label: 'B'),
      ],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('A'));
    await tester.tap(find.text('B'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(await result, <String>{'b'});
  });

  testWidgets('多选模板 maxSelected：选满后其余项点不动，取消一项后恢复', (
    WidgetTester tester,
  ) async {
    final BuildContext context = await pumpHost(tester);
    final Future<Set<String>?> result = showFushiMultiChoiceDialog<String>(
      context: context,
      title: '多选',
      initial: const <String>{'a', 'b'},
      maxSelected: 2,
      confirmLabel: 'OK',
      cancelLabel: 'NO',
      options: const <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(value: 'a', label: 'A'),
        FushiChoiceOption<String>(value: 'b', label: 'B'),
        FushiChoiceOption<String>(value: 'c', label: 'C'),
      ],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('C'));
    await tester.pump();
    await tester.tap(find.text('A'));
    await tester.pump();
    await tester.tap(find.text('C'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(await result, <String>{'b', 'c'});
  });

  testWidgets('进度模板：handle.close 关闭对话框并完成 done', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final FushiProgressDialogHandle handle = showFushiProgressDialog(
      context: context,
      title: '导入中',
      initialProgress: 0.25,
    );
    // MD3 下确定态进度条是 M3E 波浪条（FushiWavyLinearProgress），波形按设计
    // 持续向前流动，对话框开着时永远不会 settle：按进场动效时长泵帧。
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(FushiLinearProgressIndicator), findsOneWidget);
    expect(find.text('导入中'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    handle.progress.value = 0.5;
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);
    handle.close();
    await tester.pumpAndSettle();
    expect(find.text('导入中'), findsNothing);
    await handle.done;
  });

  testWidgets('底部弹层：窄屏是带拖动条的 BottomSheet，宽屏是居中浮动面板', (
    WidgetTester tester,
  ) async {
    BuildContext context = await pumpHost(tester);
    adaptiveModalSheet<void>(
      context: context,
      builder: (_) => const Text('sheet body'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(FushiM3eSheetBody), findsOneWidget);
    Navigator.of(tester.element(find.text('sheet body'))).pop();
    await tester.pumpAndSettle();

    context = await pumpHost(tester, size: const Size(1600, 900));
    adaptiveModalSheet<void>(
      context: context,
      builder: (_) => const Text('sheet body'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(FushiM3eFloatingSheet), findsOneWidget);
  });

  testWidgets('宽屏浮动面板：矮窗口（横屏手机）竖向留白收到 8，常规窗口 24', (WidgetTester tester) async {
    Future<EdgeInsets> marginFor(Size size) async {
      final BuildContext context = await pumpHost(tester, size: size);
      adaptiveModalSheet<void>(
        context: context,
        builder: (_) => const Text('sheet body'),
      );
      await tester.pumpAndSettle();
      final AnimatedPadding padding = tester.widget<AnimatedPadding>(
        find
            .descendant(
              of: find.byType(FushiM3eFloatingSheet),
              matching: find.byType(AnimatedPadding),
            )
            .first,
      );
      final EdgeInsets resolved = padding.padding.resolve(TextDirection.ltr);
      Navigator.of(tester.element(find.text('sheet body'))).pop();
      await tester.pumpAndSettle();
      return resolved;
    }

    final EdgeInsets short = await marginFor(
      const Size(800, kFushiSheetShortWindowHeight - 140),
    );
    expect(short.top, 8);
    expect(short.bottom, 8);
    expect(short.left, 24);
    final EdgeInsets tall = await marginFor(const Size(1600, 900));
    expect(tall.top, 24);
    expect(tall.bottom, 24);
  });

  testWidgets('底部弹层两档：点拖动条在半屏与 92% 之间切换', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    adaptiveModalSheet<void>(
      context: context,
      expandable: true,
      builder: (_) => ListView(
        children: <Widget>[
          for (int i = 0; i < 80; i++) SizedBox(height: 40, child: Text('$i')),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final double collapsed = tester.getSize(find.byType(BottomSheet)).height;
    expect(collapsed, closeTo(900 * kFushiSheetHalfFraction, 1));
    await tester.tapAt(
      tester.getTopLeft(find.byType(BottomSheet)) + const Offset(210, 24),
    );
    await tester.pumpAndSettle();
    final double expanded = tester.getSize(find.byType(BottomSheet)).height;
    expect(expanded, closeTo(900 * kFushiSheetFullFraction, 1));
  });
  // BUG-3211：AlertDialog 的 icon 槽在 stretch Column 里（宽约束是紧的），hero 底板
  // 曾被撑成满宽横条（「选择句子上下文」顶部的黄色波浪 + 小小的「99」引号）。
  for (final bool scrollable in <bool>[false, true]) {
    testWidgets('对话框 hero 图标底板保持见方（scrollable: $scrollable）', (
      WidgetTester tester,
    ) async {
      final BuildContext context = await pumpHost(tester);
      unawaited(
        showAppDialog<void>(
          context: context,
          builder: (BuildContext _) => FushiAlertDialog(
            scrollable: scrollable,
            icon: const FushiDialogHeroIcon(
              icon: FushiIcons.quote,
              tone: FushiHeroTone.primary,
              size: 48,
            ),
            title: const Text('选择句子上下文'),
            content: const SizedBox(width: 460, height: 40),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder plate = find.descendant(
        of: find.byType(FushiDialogHeroIcon),
        matching: find.byWidgetPredicate(
          (Widget w) => w is DecoratedBox && w.decoration is ShapeDecoration,
        ),
      );
      expect(plate, findsOneWidget);
      expect(tester.getSize(plate), const Size(48, 48));
      // 居中：底板中心与对话框标题区同一条竖直中线。
      final double dialogCenter = tester.getCenter(find.byType(AlertDialog)).dx;
      expect(tester.getCenter(plate).dx, closeTo(dialogCenter, 0.5));
    });
  }

  // BUG-6874：整页头图借用了对话框图标，对话框改用 Cupertino 外壳后，Fushi 外观的
  // 引导页头图只剩一枚 28px 小图标，旁边的点缀孤零零飘着。
  for (final (String name, bool glass, bool eink, bool plated)
      in <(String, bool, bool, bool)>[
        ('Fushi', false, false, true),
        ('墨水屏', false, true, true),
        ('Apple', true, false, false),
      ]) {
    testWidgets('整页头图的装饰底：$name', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
            textTheme: const TextTheme(),
            eink: eink,
            glassDesign: glass,
          ),
          home: const Scaffold(
            body: Center(
              child: FushiPageHeroIcon(icon: FushiIcons.home, size: 104),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder plate = find.descendant(
        of: find.byType(FushiPageHeroIcon),
        matching: find.byWidgetPredicate(
          (Widget w) => w is DecoratedBox && w.decoration is ShapeDecoration,
        ),
      );
      if (plated) {
        expect(tester.getSize(plate), const Size(104, 104));
        expect(
          tester.getCenter(find.byIcon(FushiIcons.home)),
          within<Offset>(distance: 0.5, from: tester.getCenter(plate)),
        );
      } else {
        expect(plate, findsNothing);
      }
    });
  }

  // 借来的 Cupertino 对话框外壳由库按明暗取字色：要跟应用主题，不跟系统（BUG-6876）。
  for (final bool glass in <bool>[false, true]) {
    for (final Brightness app in Brightness.values) {
      testWidgets('确认框正文跟应用明暗、不跟系统：${glass ? 'Apple' : 'Fushi'} $app', (
        WidgetTester tester,
      ) async {
        tester.platformDispatcher.platformBrightnessTestValue =
            app == Brightness.dark ? Brightness.light : Brightness.dark;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        late BuildContext host;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(
                seedColor: Colors.blue,
                brightness: app,
              ),
              textTheme: const TextTheme(),
              glassDesign: glass,
            ),
            builder: (BuildContext _, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Builder(
              builder: (BuildContext context) {
                host = context;
                return const Scaffold();
              },
            ),
          ),
        );
        unawaited(
          showFushiConfirmDialog(
            context: host,
            title: 'title',
            message: 'message',
            icon: FushiIcons.flag,
          ),
        );
        await tester.pumpAndSettle();
        final RichText message = tester.widget<RichText>(
          find.descendant(
            of: find.text('message'),
            matching: find.byType(RichText),
          ),
        );
        final double luminance = message.text.style!.color!
            .withValues(alpha: 1)
            .computeLuminance();
        expect(
          luminance,
          app == Brightness.dark ? greaterThan(0.5) : lessThan(0.5),
        );
      });
    }
  }

  test('对话框图标不收整页尺寸（整页头图用 FushiPageHeroIcon）', () {
    expect(
      () => FushiDialogHeroIcon(icon: FushiIcons.home, size: 65),
      throwsAssertionError,
    );
  });
}
