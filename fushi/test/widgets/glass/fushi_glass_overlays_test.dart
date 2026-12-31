import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show dispatchGamepadButtonIntent;
import 'package:fushi/src/shortcuts/input_binding.dart' show GamepadButton;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_apple_toast_hud.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_bar_cluster.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart'
    show FushiAppleMenuSectionHeader, kFushiGlassSubmenuHoverDelay;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

// 浮层 / 顶栏玻璃包装的契约：
// ① MD3 设计系统下就是原 Material 控件（像素零变化的前提）；
// ② 玻璃设计系统下渲染玻璃组件，且不再出现原 Material 外观控件；
// ③ 交互骨架不变：对话框 Esc 关闭 / 初始焦点 + Enter 激活；菜单打开后焦点
//    落在初始项、方向键移动、Enter 选中触发 onSelected；TabBar 与
//    TabController 双向同步；SnackBar 显示且动作可用。
void main() {
  ThemeData theme({required bool glass}) => buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: glass,
  );

  Widget app({required bool glass, required Widget home}) => MaterialApp(
    theme: theme(glass: glass),
    builder: (BuildContext context, Widget? child) =>
        FushiGlassScope(child: child!),
    home: home,
  );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// 键盘焦点正落在 [label] 那一行上。
  void expectFocusOn(String label) {
    final FocusNode? focus = FocusManager.instance.primaryFocus;
    expect(focus, isNot(isA<FocusScopeNode>()));
    expect(
      find.descendant(
        of: find.byElementPredicate((Element e) => e == focus!.context),
        matching: find.text(label),
      ),
      findsOneWidget,
      reason: '焦点应在 $label，实际 $focus',
    );
  }

  Future<void> pumpOpener(
    WidgetTester tester, {
    required bool glass,
    required void Function(BuildContext context) onOpen,
  }) async {
    await tester.pumpWidget(
      app(
        glass: glass,
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: ElevatedButton(
                onPressed: () => onOpen(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  group('FushiAlertDialog', () {
    Widget dialog({VoidCallback? onOk, String cancel = 'Cancel'}) =>
        FushiAlertDialog(
          title: const Text('Title'),
          content: const Text('Body'),
          actions: <Widget>[
            FushiTextButton(onPressed: () {}, child: Text(cancel)),
            FushiFilledButton(
              autofocus: true,
              onPressed: onOk,
              child: const Text('OK'),
            ),
          ],
        );

    // iOS 27 UIAlertController 的 preferredAction：与其余按钮同一枚中性洗色
    // 平填充胶囊，只把字加粗（label 色），不着强调色、无玻璃高光边
    // （079ce4b49fd，用户 2026-11-24 选定）。面板与按钮是库的 GlassDialog。
    testWidgets('glass alert: primary is a flat wash capsule with bold label', (
      WidgetTester tester,
    ) async {
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => showDialog<void>(
          context: c,
          builder: (_) => dialog(onOk: () {}),
        ),
      );
      final Finder alert = find.byType(GlassDialog);
      final BuildContext ctx = tester.element(alert);
      final GlassDialogAction primary = tester
          .widget<GlassDialog>(alert)
          .actions
          .singleWhere((GlassDialogAction a) => a.isPrimary);
      expect(primary.label, 'OK');
      expect(primary.tintColor, fushiAppleActionWash(ctx));
      final TextStyle ok = tester.widget<Text>(find.text('OK')).style!;
      expect(ok.color, appleColorsOf(ctx).label);
      expect(ok.fontWeight, FontWeight.w600);
      expect(find.byType(GlassButton), findsNothing);
    });

    // Fushi 外观借用同一个外壳，颜色跟主题走：面是主题的浮层面，主操作铺主题色；
    // 取消不着色。Apple 的系统灰与中性洗色不许漏过来。
    for (final Brightness brightness in Brightness.values) {
      testWidgets('Fushi 外观的确认框跟主题色（$brightness）', (WidgetTester tester) async {
        final ColorScheme scheme = ColorScheme.fromSeed(
          seedColor: Colors.indigo,
          brightness: brightness,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildFushiThemeData(
              scheme: scheme,
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: false,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(body: dialog(onOk: () {})),
          ),
        );
        await tester.pumpAndSettle();
        final Finder alert = find.byType(GlassDialog);
        final GlassDialog widget = tester.widget<GlassDialog>(alert);
        final ColorScheme cs = Theme.of(tester.element(alert)).colorScheme;
        expect(widget.settings?.glassColor, fushiOverlaySurface(cs));
        final GlassDialogAction ok = widget.actions.singleWhere(
          (GlassDialogAction a) => a.isPrimary,
        );
        expect(ok.tintColor, cs.primary);
        expect(ok.foregroundColor, cs.onPrimary);
        expect(tester.widget<Text>(find.text('OK')).style?.color, cs.onPrimary);
        expect(
          widget.actions
              .singleWhere((GlassDialogAction a) => !a.isPrimary)
              .tintColor,
          isNull,
        );
      });
    }

    testWidgets('alert 按钮保留调用方的 key（包装层的 key 兜底）', (WidgetTester tester) async {
      int saved = 0;
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => showDialog<void>(
          context: c,
          builder: (_) => FushiAlertDialog(
            title: const Text('T'),
            actions: <Widget>[
              KeyedSubtree(
                key: const ValueKey<String>('wrapped-cancel'),
                child: FushiDialogAction(label: 'No', onPressed: () {}),
              ),
              FushiDialogAction(
                key: const ValueKey<String>('save'),
                label: 'Yes',
                kind: FushiDialogActionKind.primary,
                onPressed: () => saved++,
              ),
            ],
          ),
        ),
      );
      expect(find.byType(GlassDialog), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('wrapped-cancel')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('save')));
      expect(saved, 1);
    });

    test('glass button rest settings drop the highlight rim', () {
      final LiquidGlassSettings rest = fushiGlassButtonRestSettings(
        LiquidGlassSettings.ios27Dark.copyWith(
          lightIntensity: 0.4,
          ambientRim: 0.2,
          fresnelStrength: 0.5,
        ),
      );
      expect(rest.rimLight, 0);
      expect(rest.rimShade, 0);
      expect(rest.lightIntensity, 0);
      expect(rest.ambientRim, 0);
      expect(rest.fresnelStrength, 0);
      // 填充 / 折射不动。
      expect(rest.glassColor, LiquidGlassSettings.ios27Dark.glassColor);
      expect(rest.thickness, LiquidGlassSettings.ios27Dark.thickness);
      final LiquidGlassSettings half = fushiGlassButtonRestSettings(
        LiquidGlassSettings.ios27Dark,
        rim: 0.5,
      );
      expect(half.rimLight, LiquidGlassSettings.ios27Dark.rimLight * 0.5);
    });

    testWidgets('Fushi 与 Apple 同一种 iOS alert，面板不透明', (
      WidgetTester tester,
    ) async {
      await pumpOpener(
        tester,
        glass: false,
        onOpen: (BuildContext c) =>
            showDialog<void>(context: c, builder: (_) => dialog()),
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(GlassDialog), findsOneWidget);
    });

    testWidgets('glass renders a glass card, no Material dialog surface', (
      WidgetTester tester,
    ) async {
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => showDialog<void>(
          context: c,
          builder: (_) => dialog(cancel: 'No'),
        ),
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      // 纯文字 alert 是库的 GlassDialog，不是 Material Dialog 表面。
      expect(
        find.ancestor(
          of: find.text('Body'),
          matching: find.byType(GlassDialog),
        ),
        findsOneWidget,
      );
      expect(find.text('Title'), findsOneWidget);
      // iOS 26 alert：两个动作并排、等宽、48 高胶囊；是 UIAlertController
      // 的平填充胶囊，不是玻璃按钮。
      Rect capsule(String label) => tester.getRect(
        find
            .ancestor(
              of: find.text(label),
              matching: find.byType(GestureDetector),
            )
            .first,
      );
      final Rect cancel = capsule('No');
      final Rect ok = capsule('OK');
      expect(cancel.top, ok.top);
      expect(cancel.width, moreOrLessEquals(ok.width, epsilon: 0.5));
      expect(ok.height, 48);
      expect(find.byType(GlassButton), findsNothing);
      // 纯文字 alert 宽度收在 iOS 的 270–320。
      final double width = tester
          .getSize(
            find
                .ancestor(
                  of: find.text('Body'),
                  matching: find.byType(GlassContainer),
                )
                .first,
          )
          .width;
      expect(width, inInclusiveRange(270, 320));
    });

    testWidgets('glass: initial focus + Enter activates, Esc dismisses', (
      WidgetTester tester,
    ) async {
      int ok = 0;
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => showDialog<void>(
          context: c,
          builder: (_) => dialog(onOk: () => ok++),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(ok, 1);
      expect(find.text('Body'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text('Body'), findsNothing);
    });
  });

  group('FushiSimpleDialog / FushiDialog', () {
    for (final bool glass in <bool>[true, false]) {
      testWidgets('${glass ? 'glass' : 'Fushi'} SimpleDialog option is an iOS '
          'row and fires', (WidgetTester tester) async {
        int picked = 0;
        await pumpOpener(
          tester,
          glass: glass,
          onOpen: (BuildContext c) => showDialog<void>(
            context: c,
            builder: (_) => FushiSimpleDialog(
              title: const Text('Pick'),
              children: <Widget>[
                FushiSimpleDialogOption(
                  onPressed: () => picked++,
                  child: const Text('A'),
                ),
              ],
            ),
          ),
        );
        expect(find.byType(SimpleDialog), findsNothing);
        expect(find.byType(SimpleDialogOption), findsNothing);
        expect(find.byType(GlassButton), findsNothing);
        await tester.tap(find.text('A'));
        await tester.pump();
        expect(picked, 1);
      });
    }

    testWidgets('glass Dialog has no Material Dialog and reopens after Esc', (
      WidgetTester tester,
    ) async {
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => showDialog<void>(
          context: c,
          builder: (_) => const FushiDialog(child: Text('plain')),
        ),
      );
      expect(find.text('plain'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      await tester.tap(find.text('open'));
      await settle(tester);
    });

    testWidgets('glass Dialog.fullscreen is glass', (
      WidgetTester tester,
    ) async {
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => showDialog<void>(
          context: c,
          builder: (_) => const FushiDialog.fullscreen(child: Text('full')),
        ),
      );
      expect(find.byType(Dialog), findsNothing);
      final Finder panel = find.ancestor(
        of: find.text('full'),
        matching: find.byType(FushiAppleDialogPanel),
      );
      expect(panel, findsOneWidget);
      expect(tester.widget<FushiAppleDialogPanel>(panel).radius, 0);
    });
  });

  group('FushiPopupMenuButton / showFushiMenu', () {
    Widget menuButton({
      required ValueChanged<int> onSelected,
      GlobalKey<PopupMenuButtonState<int>>? key,
    }) => FushiPopupMenuButton<int>(
      key: key,
      tooltip: 'more',
      initialValue: 2,
      onSelected: onSelected,
      itemBuilder: (_) => const <PopupMenuEntry<int>>[
        PopupMenuItem<int>(value: 1, child: Text('one')),
        PopupMenuItem<int>(value: 2, child: Text('two')),
        PopupMenuItem<int>(value: 3, child: Text('three')),
      ],
    );

    testWidgets('MD3 keeps the Material IconButton + popup', (
      WidgetTester tester,
    ) async {
      int? selected;
      await tester.pumpWidget(
        app(
          glass: false,
          home: Scaffold(
            body: Center(
              child: menuButton(onSelected: (int v) => selected = v),
            ),
          ),
        ),
      );
      expect(find.byType(IconButton), findsOneWidget);
      await tester.tap(find.byType(IconButton));
      await settle(tester);
      expect(find.byType(GlassContainer), findsNothing);
      await tester.tap(find.text('three'));
      await settle(tester);
      expect(selected, 3);
    });

    testWidgets('glass: plain ellipsis trigger + glass menu surface', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            body: Center(child: menuButton(onSelected: (_) {})),
          ),
        ),
      );
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(GlassButton), findsNothing);
      expect(find.byIcon(CupertinoIcons.ellipsis), findsOneWidget);
      await tester.tap(find.byIcon(CupertinoIcons.ellipsis));
      await settle(tester);
      // 玻璃面板由菜单路由单独画在内容背后（随展开变形缩放），不是菜单行的
      // 祖先：断言唯一一块玻璃面板盖住全部菜单行。
      final Finder glassPanel = find.byType(GlassContainer);
      expect(glassPanel, findsOneWidget);
      final Rect panelRect = tester.getRect(glassPanel);
      for (final String label in <String>['one', 'two', 'three']) {
        expect(panelRect.contains(tester.getCenter(find.text(label))), isTrue);
      }
      // 菜单行高 44（iOS），initialValue 对应项行尾打勾。
      expect(find.byIcon(CupertinoIcons.checkmark), findsOneWidget);
      expect(
        tester.getCenter(find.byIcon(CupertinoIcons.checkmark)).dy,
        moreOrLessEquals(tester.getCenter(find.text('two')).dy, epsilon: 1),
      );
      // Material 自己的菜单面（_PopupMenu）不出现。
      expect(
        find.byWidgetPredicate(
          (Widget w) => w.runtimeType.toString().startsWith('_PopupMenu<'),
        ),
        findsNothing,
      );
    });

    testWidgets(
      'glass: focus lands on initialValue, arrows move, Enter picks',
      (WidgetTester tester) async {
        int? selected;
        await tester.pumpWidget(
          app(
            glass: true,
            home: Scaffold(
              body: Center(
                child: menuButton(onSelected: (int v) => selected = v),
              ),
            ),
          ),
        );
        // 焦点只在「键盘 / 手柄打开」时落进菜单项（鼠标 / 触摸打开不预先
        // 高亮某项，与 macOS / iOS 原生菜单一致）：Tab 到触发器再 Enter 打开。
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(tester);
        expectFocusOn('two');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expectFocusOn('one');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expectFocusOn('three');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(tester);
        expect(selected, 3);
        expect(find.text('three'), findsNothing);
      },
    );

    testWidgets('glass: keyboard open, Esc returns focus to the trigger', (
      WidgetTester tester,
    ) async {
      int? selected;
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            body: Center(
              child: menuButton(onSelected: (int v) => selected = v),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final FocusNode trigger = FocusManager.instance.primaryFocus!;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expectFocusOn('two');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text('two'), findsNothing);
      expect(selected, isNull);
      expect(FocusManager.instance.primaryFocus, same(trigger));
    });

    testWidgets('glass: Esc closes without selecting', (
      WidgetTester tester,
    ) async {
      int? selected;
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            body: Center(
              child: menuButton(onSelected: (int v) => selected = v),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(CupertinoIcons.ellipsis));
      await settle(tester);
      expect(find.text('one'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text('one'), findsNothing);
      expect(selected, isNull);
    });

    testWidgets('GlobalKey<PopupMenuButtonState>.showButtonMenu still works', (
      WidgetTester tester,
    ) async {
      final GlobalKey<PopupMenuButtonState<int>> key =
          GlobalKey<PopupMenuButtonState<int>>();
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            body: Center(
              child: menuButton(key: key, onSelected: (_) {}),
            ),
          ),
        ),
      );
      key.currentState!.showButtonMenu();
      await settle(tester);
      expect(find.text('one'), findsOneWidget);
    });

    testWidgets('showFushiMenu: glass route returns the picked value', (
      WidgetTester tester,
    ) async {
      Future<int?>? result;
      await pumpOpener(
        tester,
        glass: true,
        onOpen: (BuildContext c) => result = showFushiMenu<int>(
          context: c,
          positionBuilder: fushiMenuPointerPosition(const Offset(10, 10)),
          items: const <PopupMenuEntry<int>>[
            PopupMenuItem<int>(value: 7, child: Text('seven')),
            PopupMenuDivider(),
            PopupMenuItem<int>(value: 8, child: Text('eight')),
          ],
        ),
      );
      expect(find.byType(GlassContainer), findsWidgets);
      await tester.tap(find.text('eight'));
      await settle(tester);
      expect(await result, 8);
    });

    // BUG-3055：菜单压在 WebView（Android Hybrid Composition）/ 原生视图上时，
    // 着色器采到空纹理；玻璃面板必须带实色兜底，否则按透明黑合成成灰块白斑。
    for (final Brightness brightness in Brightness.values) {
      testWidgets(
        'showFushiMenu: glass panel carries a platform-view fallback fill '
        '($brightness)',
        (WidgetTester tester) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildFushiThemeData(
                scheme: ColorScheme.fromSeed(
                  seedColor: Colors.teal,
                  brightness: brightness,
                ),
                textTheme: Typography.material2021().black,
                glass: FushiGlassMaterial.premium,
                glassDesign: true,
              ),
              builder: (BuildContext context, Widget? child) =>
                  FushiGlassScope(child: child!),
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) => Center(
                    child: ElevatedButton(
                      onPressed: () => showFushiMenu<int>(
                        context: context,
                        positionBuilder: fushiMenuPointerPosition(
                          const Offset(10, 10),
                        ),
                        items: const <PopupMenuEntry<int>>[
                          PopupMenuItem<int>(value: 1, child: Text('one')),
                        ],
                      ),
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await settle(tester);
          final Iterable<GlassContainer> panels = tester
              .widgetList<GlassContainer>(find.byType(GlassContainer));
          expect(panels, isNotEmpty);
          final Color expected = brightness == Brightness.dark
              ? const Color(0xFF1C1C1E)
              : const Color(0xFFF9F9F9);
          for (final GlassContainer panel in panels) {
            expect(panel.settings?.platformViewFallbackColor, expected);
          }
        },
      );
    }
  });

  group('FushiMenuAnchor', () {
    Widget anchor({required VoidCallback onPick}) => FushiMenuAnchor(
      menuChildren: <Widget>[
        MenuItemButton(onPressed: onPick, child: const Text('item')),
      ],
      builder: (BuildContext c, MenuController m, Widget? _) =>
          ElevatedButton(onPressed: m.open, child: const Text('anchor')),
    );

    testWidgets('glass puts the items on a glass panel', (
      WidgetTester tester,
    ) async {
      int picks = 0;
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            body: Center(child: anchor(onPick: () => picks++)),
          ),
        ),
      );
      await tester.tap(find.text('anchor'));
      await settle(tester);
      expect(
        find.ancestor(
          of: find.text('item'),
          matching: find.byType(GlassContainer),
        ),
        findsWidgets,
      );
      await tester.tap(find.text('item'));
      await settle(tester);
      expect(picks, 1);
    });

    // 合着的锚点菜单也一直挂着：它的焦点作用域不能当 Tab 停靠点，否则焦点进去就
    // 出不来，菜单后面的控件和主导航都走不到（app_smoke 主导航走不回第一个标签）。
    for (final bool glass in <bool>[true, false]) {
      testWidgets('closed menu does not trap Tab '
          '(${glass ? 'glass' : 'Fushi'})', (WidgetTester tester) async {
        final MenuController menu = MenuController();
        final FocusNode before = FocusNode(debugLabel: 'before');
        final FocusNode after = FocusNode(debugLabel: 'after');
        addTearDown(before.dispose);
        addTearDown(after.dispose);
        await tester.pumpWidget(
          app(
            glass: glass,
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  Focus(
                    focusNode: before,
                    child: const SizedBox(width: 80, height: 40),
                  ),
                  FushiMenuAnchor(
                    controller: menu,
                    menuChildren: <Widget>[
                      MenuItemButton(
                        onPressed: () {},
                        child: const Text('item'),
                      ),
                    ],
                    child: FushiPlainButton(
                      onPressed: menu.open,
                      borderRadius: BorderRadius.circular(8),
                      child: const Text('trigger'),
                    ),
                  ),
                  Focus(
                    focusNode: after,
                    child: const SizedBox(width: 80, height: 40),
                  ),
                ],
              ),
            ),
          ),
        );
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await settle(tester);
        }

        /// 从 [before] 按 Tab 走一圈，每一站都是具体控件，且经过 [after]。
        Future<void> expectFullCycle() async {
          before.requestFocus();
          await settle(tester);
          final List<FocusNode> stops = <FocusNode>[before];
          for (int i = 0; i < 6; i++) {
            await press(LogicalKeyboardKey.tab);
            final FocusNode focus = FocusManager.instance.primaryFocus!;
            expect(focus, isNot(isA<FocusScopeNode>()));
            if (focus == before) break;
            stops.add(focus);
          }
          expect(before.hasPrimaryFocus, isTrue, reason: '应绕回起点：$stops');
          expect(stops, contains(after));
          expect(stops, hasLength(3));
        }

        await expectFullCycle();

        // 键盘开、关一次之后同样不留停靠点，焦点回到触发按钮。
        before.requestFocus();
        await press(LogicalKeyboardKey.tab);
        final FocusNode trigger = FocusManager.instance.primaryFocus!;
        await press(LogicalKeyboardKey.enter);
        expectFocusOn('item');
        await press(LogicalKeyboardKey.escape);
        expect(menu.isOpen, isFalse);
        expect(FocusManager.instance.primaryFocus, same(trigger));
        await expectFullCycle();
      });
    }

    testWidgets('glass keyboard: first item, submenu in / out, Esc back', (
      WidgetTester tester,
    ) async {
      final List<String> picked = <String>[];
      final MenuController menu = MenuController();
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            body: Center(
              child: FushiMenuAnchor(
                controller: menu,
                menuChildren: <Widget>[
                  MenuItemButton(
                    onPressed: () => picked.add('alpha'),
                    child: const Text('alpha'),
                  ),
                  SubmenuButton(
                    menuChildren: <Widget>[
                      for (final String s in <String>['sub 0', 'sub 1'])
                        MenuItemButton(
                          onPressed: () => picked.add(s),
                          child: Text(s),
                        ),
                    ],
                    child: const Text('more'),
                  ),
                ],
                child: FushiPlainButton(
                  onPressed: menu.open,
                  borderRadius: BorderRadius.circular(8),
                  child: const Text('trigger'),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await settle(tester);
      }

      await press(LogicalKeyboardKey.tab);
      final FocusNode trigger = FocusManager.instance.primaryFocus!;
      await press(LogicalKeyboardKey.enter);
      expectFocusOn('alpha');
      await press(LogicalKeyboardKey.arrowDown);
      expectFocusOn('more');
      // 进子菜单落到它自己的首项（跳过库加的标题行）。
      await press(LogicalKeyboardKey.enter);
      expectFocusOn('sub 0');
      // 第一下 Esc 只退子菜单，焦点回到父项。
      await press(LogicalKeyboardKey.escape);
      expect(find.text('sub 0'), findsNothing);
      expect(menu.isOpen, isTrue);
      expectFocusOn('more');
      // 第二下关掉整个菜单，焦点回到触发按钮。
      await press(LogicalKeyboardKey.escape);
      expect(menu.isOpen, isFalse);
      expect(find.text('alpha'), findsNothing);
      expect(picked, isEmpty);
      expect(FocusManager.instance.primaryFocus, same(trigger));

      await press(LogicalKeyboardKey.enter);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.enter);
      await press(LogicalKeyboardKey.arrowDown);
      expectFocusOn('sub 1');
      await press(LogicalKeyboardKey.enter);
      expect(picked, <String>['sub 1']);
      expect(menu.isOpen, isFalse);
    });

    // 菜单活得比按钮久：按钮外壳销毁后菜单照常展开、收回，不再去碰它。
    for (final bool route in <bool>[false, true]) {
      for (final bool beforeMorph in <bool>[false, true]) {
        testWidgets('glass: trigger replaced '
            '${beforeMorph ? 'right after' : 'while'} opening, then unmounted '
            '(${route ? 'route' : 'anchor'})', (WidgetTester tester) async {
          final MenuController menu = MenuController();
          int generation = 0;
          late StateSetter rebuild;
          Widget page() => app(
            glass: true,
            home: Scaffold(
              body: Center(
                child: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) {
                    rebuild = setState;
                    Widget trigger(VoidCallback? onPressed) => FushiPlainButton(
                      key: ValueKey<int>(generation),
                      onPressed: onPressed,
                      borderRadius: BorderRadius.circular(8),
                      child: const Text('trigger'),
                    );
                    if (route) {
                      return Builder(
                        builder: (BuildContext anchor) => trigger(() {
                          final RenderBox box =
                              anchor.findRenderObject()! as RenderBox;
                          showFushiMenu<int>(
                            context: anchor,
                            positionBuilder: fushiMenuBoxPosition(box),
                            items: const <PopupMenuEntry<int>>[
                              PopupMenuItem<int>(
                                value: 1,
                                child: Text('alpha'),
                              ),
                            ],
                          );
                        }),
                      );
                    }
                    return FushiMenuAnchor(
                      controller: menu,
                      menuChildren: <Widget>[
                        MenuItemButton(
                          onPressed: () {},
                          child: const Text('alpha'),
                        ),
                      ],
                      builder:
                          (
                            BuildContext context,
                            MenuController controller,
                            Widget? _,
                          ) => trigger(controller.open),
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpWidget(page());
          await tester.tap(find.text('trigger'));
          if (beforeMorph) {
            // 菜单已经认下按钮、形变还没开始的那一帧。
            rebuild(() => generation++);
            await settle(tester);
          } else {
            await settle(tester);
            rebuild(() => generation++);
            await tester.pump();
          }
          expect(find.text('alpha'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await settle(tester);
          expect(find.text('alpha'), findsNothing);
          expect(find.text('trigger'), findsOneWidget);

          // 再开一次，开着的时候整页卸载。
          await tester.tap(find.text('trigger'));
          await settle(tester);
          expect(find.text('alpha'), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }
    }

    for (final TextDirection dir in TextDirection.values) {
      testWidgets(
        'glass section header (${dir.name}): start edge, units kept',
        (WidgetTester tester) async {
          final MenuController menu = MenuController();
          await tester.pumpWidget(
            app(
              glass: true,
              home: Directionality(
                textDirection: dir,
                child: Scaffold(
                  body: Center(
                    child: FushiMenuAnchor(
                      controller: menu,
                      menuChildren: <Widget>[
                        const FushiAppleMenuSectionHeader('sync'),
                        const FushiAppleMenuSectionHeader(
                          'Offset 200 ms',
                          verbatim: true,
                        ),
                        MenuItemButton(
                          onPressed: () {},
                          child: const Text('alpha'),
                        ),
                      ],
                      child: FushiPlainButton(
                        onPressed: menu.open,
                        borderRadius: BorderRadius.circular(8),
                        child: const Text('trigger'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('trigger'));
          await settle(tester);
          expect(find.text('Offset 200 ms'), findsOneWidget);
          final Rect header = tester.getRect(find.text('SYNC'));
          final Rect menuRow = tester.getRect(find.byType(GlassMenuItem));
          expect(
            header.center.dx < menuRow.center.dx,
            dir == TextDirection.ltr,
          );
        },
      );

      testWidgets('glass submenu (${dir.name}): hover, tap, arrows, gamepad', (
        WidgetTester tester,
      ) async {
        final MenuController menu = MenuController();
        await tester.pumpWidget(
          app(
            glass: true,
            home: Directionality(
              textDirection: dir,
              child: Scaffold(
                body: Center(
                  child: FushiMenuAnchor(
                    controller: menu,
                    menuChildren: <Widget>[
                      MenuItemButton(
                        onPressed: () {},
                        child: const Text('alpha'),
                      ),
                      SubmenuButton(
                        menuChildren: <Widget>[
                          for (final String s in <String>['sub 0', 'sub 1'])
                            MenuItemButton(onPressed: () {}, child: Text(s)),
                        ],
                        child: const Text('more'),
                      ),
                    ],
                    child: FushiPlainButton(
                      onPressed: menu.open,
                      borderRadius: BorderRadius.circular(8),
                      child: const Text('trigger'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await settle(tester);
        }

        Future<void> pad(GamepadButton button) async {
          expect(
            dispatchGamepadButtonIntent(
              FocusManager.instance.primaryFocus!.context!,
              button,
            ),
            isTrue,
          );
          await settle(tester);
        }

        final bool ltr = dir == TextDirection.ltr;
        final LogicalKeyboardKey into = ltr
            ? LogicalKeyboardKey.arrowRight
            : LogicalKeyboardKey.arrowLeft;
        final LogicalKeyboardKey back = ltr
            ? LogicalKeyboardKey.arrowLeft
            : LogicalKeyboardKey.arrowRight;

        // 键盘：前进键进子菜单首项，后退键回父项。
        await press(LogicalKeyboardKey.tab);
        await press(LogicalKeyboardKey.enter);
        await press(LogicalKeyboardKey.arrowDown);
        await press(into);
        expectFocusOn('sub 0');
        await press(back);
        expect(find.text('sub 0'), findsNothing);
        expect(menu.isOpen, isTrue);
        expectFocusOn('more');

        // 手柄：十字键同义；B 先退子菜单，再按才关菜单。
        await pad(ltr ? GamepadButton.dpadRight : GamepadButton.dpadLeft);
        expectFocusOn('sub 0');
        await pad(GamepadButton.b);
        expect(find.text('sub 0'), findsNothing);
        expect(menu.isOpen, isTrue);
        expectFocusOn('more');
        await pad(GamepadButton.b);
        expect(menu.isOpen, isFalse);
        expect(find.text('alpha'), findsNothing);

        // 触屏点按展开；点开的卡片不因悬停规则收起。
        await tester.tap(find.text('trigger'));
        await settle(tester);
        await tester.tap(find.text('more'));
        await settle(tester);
        expect(find.text('sub 0'), findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        await press(LogicalKeyboardKey.escape);
        expect(menu.isOpen, isFalse);

        // 鼠标：停住才展开，移出卡片退回；普通行不展开。
        await tester.tap(find.text('trigger'));
        await settle(tester);
        final TestGesture mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        // 划过不展开：停留不满就移开。
        await mouse.moveTo(tester.getCenter(find.text('more')));
        await tester.pump(
          kFushiGlassSubmenuHoverDelay - const Duration(milliseconds: 50),
        );
        await mouse.moveTo(tester.getCenter(find.text('alpha')));
        await settle(tester);
        expect(find.text('sub 0'), findsNothing);
        await mouse.moveTo(tester.getCenter(find.text('more')));
        await tester.pump();
        expect(find.text('sub 0'), findsNothing);
        await settle(tester);
        expect(find.text('sub 0'), findsOneWidget);
        await mouse.moveTo(tester.getCenter(find.text('sub 1')));
        await settle(tester);
        expect(find.text('sub 1'), findsOneWidget);
        await mouse.moveTo(Offset.zero);
        await settle(tester);
        expect(find.text('sub 1'), findsNothing);
        expect(menu.isOpen, isTrue);
        await mouse.moveTo(tester.getCenter(find.text('more')));
        await settle(tester);
        expect(find.text('sub 0'), findsOneWidget);
      });
    }

    testWidgets('MD3 has no glass panel', (WidgetTester tester) async {
      await tester.pumpWidget(
        app(
          glass: false,
          home: Scaffold(
            body: Center(child: anchor(onPick: () {})),
          ),
        ),
      );
      await tester.tap(find.text('anchor'));
      await settle(tester);
      expect(find.text('item'), findsOneWidget);
      expect(find.byType(GlassContainer), findsNothing);
    });
  });

  group('FushiDropdownButton / FushiDropdownMenu', () {
    Widget dropdown({
      required bool glass,
      required ValueChanged<int?> onChanged,
    }) => app(
      glass: glass,
      home: Scaffold(
        body: Center(
          child: FushiDropdownButton<int>(
            value: 1,
            onChanged: onChanged,
            items: const <DropdownMenuItem<int>>[
              DropdownMenuItem<int>(value: 1, child: Text('first')),
              DropdownMenuItem<int>(value: 2, child: Text('second')),
            ],
          ),
        ),
      ),
    );

    // Fushi 设计与 Apple 共用流体菜单，面是不透明实色（2026-12-22 用户要求）。
    void expectOpaqueFluidMenu(WidgetTester tester) {
      final GlassMenu menu = tester.widget<GlassMenu>(
        find.byType(GlassMenu).last,
      );
      expect(menu.opaqueColor, isNotNull);
      expect(menu.opaqueColor!.a, 1);
      expect(menu.opaqueShadows, isNotEmpty);
    }

    testWidgets('Fushi DropdownButton opens the opaque fluid menu', (
      WidgetTester tester,
    ) async {
      int? changed;
      await tester.pumpWidget(
        dropdown(glass: false, onChanged: (int? v) => changed = v),
      );
      expect(find.byType(DropdownButton<int>), findsNothing);
      await tester.tap(find.text('first'));
      await settle(tester);
      expectOpaqueFluidMenu(tester);
      await tester.tap(find.text('second'));
      await settle(tester);
      expect(changed, 2);
    });

    testWidgets('glass field opens a glass menu and reports the pick', (
      WidgetTester tester,
    ) async {
      int? changed;
      await tester.pumpWidget(
        dropdown(glass: true, onChanged: (int? v) => changed = v),
      );
      expect(find.byType(DropdownButton<int>), findsNothing);
      expect(find.byType(GlassButton), findsNothing);
      expect(
        find.byIcon(CupertinoIcons.chevron_up_chevron_down),
        findsOneWidget,
      );
      await tester.tap(find.text('first'));
      await settle(tester);
      expect(find.text('second'), findsOneWidget);
      await tester.tap(find.text('second'));
      await settle(tester);
      expect(changed, 2);
    });

    Widget dropdownMenu({
      required bool glass,
      required ValueChanged<String?> onSelected,
    }) => app(
      glass: glass,
      home: Scaffold(
        body: Center(
          child: FushiDropdownMenu<String>(
            label: const Text('Label'),
            initialSelection: 'a',
            onSelected: onSelected,
            dropdownMenuEntries: const <DropdownMenuEntry<String>>[
              DropdownMenuEntry<String>(value: 'a', label: 'Alpha'),
              DropdownMenuEntry<String>(value: 'b', label: 'Beta'),
            ],
          ),
        ),
      ),
    );

    testWidgets('Fushi DropdownMenu opens the opaque fluid menu', (
      WidgetTester tester,
    ) async {
      String? picked;
      await tester.pumpWidget(
        dropdownMenu(glass: false, onSelected: (String? v) => picked = v),
      );
      expect(find.byType(DropdownMenu<String>), findsNothing);
      await tester.tap(find.text('Alpha'));
      await settle(tester);
      expectOpaqueFluidMenu(tester);
      await tester.tap(find.text('Beta').last);
      await settle(tester);
      expect(picked, 'b');
    });

    testWidgets('glass DropdownMenu selects through the glass menu', (
      WidgetTester tester,
    ) async {
      String? picked;
      await tester.pumpWidget(
        dropdownMenu(glass: true, onSelected: (String? v) => picked = v),
      );
      expect(find.byType(DropdownMenu<String>), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Alpha'), findsOneWidget);
      await tester.tap(find.text('Alpha'));
      await settle(tester);
      await tester.tap(find.text('Beta').last);
      await settle(tester);
      expect(picked, 'b');
      expect(find.text('Beta'), findsOneWidget);
    });
  });

  group('FushiSnackBar', () {
    Future<void> show(
      WidgetTester tester, {
      required bool glass,
      VoidCallback? onUndo,
    }) async {
      await pumpOpener(
        tester,
        glass: glass,
        onOpen: (BuildContext c) => ScaffoldMessenger.of(c).showSnackBar(
          FushiSnackBar(
            content: const Text('saved'),
            action: SnackBarAction(label: 'undo', onPressed: onUndo ?? () {}),
          ),
        ),
      );
    }

    test('is still a SnackBar', () {
      const SnackBar bar = FushiSnackBar(content: Text('x'));
      expect(bar, isA<SnackBar>());
      expect(bar.persist, isFalse);
    });

    testWidgets('MD3 shows the stock SnackBar action', (
      WidgetTester tester,
    ) async {
      await show(tester, glass: false);
      expect(find.text('saved'), findsOneWidget);
      expect(find.byType(TextButton), findsOneWidget);
      expect(find.byType(GlassContainer), findsNothing);
    });

    testWidgets('glass with an action is the Apple notice, action in accent', (
      WidgetTester tester,
    ) async {
      int undone = 0;
      await show(tester, glass: true, onUndo: () => undone++);
      expect(find.text('saved'), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
      expect(
        find.ancestor(
          of: find.text('saved'),
          matching: find.byType(FushiAppleNotice),
        ),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.text('undo')).style!.color,
        appleColorsOf(tester.element(find.text('undo'))).accent,
      );
      await tester.tap(find.text('undo'));
      await settle(tester);
      expect(undone, 1);
      expect(find.text('saved'), findsNothing);
    });

    // 反馈 9WaqDjw84y：带动作的提示条默认常驻，只能横滑关掉——两套设计都要有
    // 看得见的关闭按钮，点了就收起。
    for (final bool glass in <bool>[false, true]) {
      testWidgets('persistent snackbar has a close button (glass: $glass)', (
        WidgetTester tester,
      ) async {
        await show(tester, glass: glass);
        final Finder close = find.byKey(
          const ValueKey<String>('fushi-snackbar-close'),
        );
        expect(close, findsOneWidget);
        if (glass) {
          expect(tester.widget(close), isA<GlassButton>());
        }
        await tester.tap(close);
        await settle(tester);
        expect(find.text('saved'), findsNothing);
      });
    }

    testWidgets('auto-dismissing snackbar gets no extra close button', (
      WidgetTester tester,
    ) async {
      await pumpOpener(
        tester,
        glass: false,
        onOpen: (BuildContext c) => ScaffoldMessenger.of(c).showSnackBar(
          FushiSnackBar(
            content: const Text('saved'),
            persist: false,
            action: SnackBarAction(label: 'undo', onPressed: () {}),
          ),
        ),
      );
      expect(find.text('saved'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('fushi-snackbar-close')),
        findsNothing,
      );
    });
  });

  group('FushiAppBar', () {
    Future<void> pushSecond(WidgetTester tester, {required bool glass}) async {
      await tester.pumpWidget(
        app(
          glass: glass,
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              appBar: FushiAppBar(title: const Text('Home')),
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        appBar: FushiAppBar(title: const Text('Second')),
                      ),
                    ),
                  ),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await settle(tester);
    }

    testWidgets('MD3 keeps the Material BackButton', (
      WidgetTester tester,
    ) async {
      await pushSecond(tester, glass: false);
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.byType(GlassContainer), findsNothing);
    });

    // iOS 27 / macOS 27 导航栏（9b97d7975ba / 3ea6f9358b4）：Apple 下不是 Material
    // AppBar，而是 [FushiAppleNavBar]（库 GlassAppBar）；隐含返回键是 SF
    // chevron 的 bar button，落在独立的玻璃圆钮里。
    testWidgets('glass: iOS 27 nav bar, chevron back in a glass circle pops', (
      WidgetTester tester,
    ) async {
      await pushSecond(tester, glass: true);
      expect(find.byType(BackButton), findsNothing);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      final Finder back = find.descendant(
        of: find.byType(FushiAppleNavBar).last,
        matching: find.byWidgetPredicate(
          (Widget w) =>
              w is FushiIconButtonControl &&
              w.tooltip ==
                  const DefaultMaterialLocalizations().backButtonTooltip,
        ),
      );
      expect(back, findsOneWidget);
      expect(
        find.ancestor(
          of: back,
          matching: find.byType(FushiAppleGlassBarButton),
        ),
        findsOneWidget,
      );
      await tester.tap(back);
      await settle(tester);
      expect(find.text('Second'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
    });

    testWidgets('glass: actions sit in the nav bar and still fire', (
      WidgetTester tester,
    ) async {
      int a = 0;
      int b = 0;
      await tester.pumpWidget(
        app(
          glass: true,
          home: Scaffold(
            appBar: FushiAppBar(
              title: const Text('Bar'),
              actions: <Widget>[
                FushiIconButton(
                  icon: Icons.search,
                  tooltip: 'Search',
                  onTap: () => a++,
                ),
                FushiIconButton(
                  icon: Icons.more_horiz,
                  tooltip: 'More',
                  onTap: () => b++,
                ),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.byType(AppBar), findsNothing);
      // 宽度够：两枚动作都平铺在导航栏里（放不下才收进「⋯」）。
      expect(
        find.descendant(
          of: find.byType(FushiAppleNavBar),
          matching: find.byType(FushiIconButton),
        ),
        findsNWidgets(2),
      );
      Finder action(String tooltip) => find.byWidgetPredicate(
        (Widget w) => w is FushiIconButton && w.tooltip == tooltip,
      );
      await tester.tap(action('Search'));
      await tester.tap(action('More'));
      await settle(tester);
      expect(a, 1);
      expect(b, 1);
    });

    testWidgets('MD3 actions are not wrapped', (WidgetTester tester) async {
      await tester.pumpWidget(
        app(
          glass: false,
          home: Scaffold(
            appBar: FushiAppBar(
              actions: <Widget>[
                FushiIconButton(
                  icon: Icons.search,
                  tooltip: 'Search',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.byType(IconButton), findsOneWidget);
      expect(find.byType(GlassContainer), findsNothing);
    });

    test('preferredSize matches AppBar', () {
      final FushiTabBar bottom = FushiTabBar(
        tabs: const <Widget>[Tab(text: 'a')],
      );
      expect(
        FushiAppBar(bottom: bottom).preferredSize,
        AppBar(bottom: bottom).preferredSize,
      );
    });
  });

  group('FushiTabBar', () {
    Widget bar({required bool glass, required TabController controller}) => app(
      glass: glass,
      home: Scaffold(
        appBar: FushiAppBar(
          title: const Text('Tabs'),
          bottom: FushiTabBar(
            controller: controller,
            tabs: const <Widget>[
              Tab(text: 'Alpha'),
              Tab(text: 'Beta'),
              Tab(text: 'Gamma'),
            ],
          ),
        ),
      ),
    );

    testWidgets('MD3 is the Material TabBar', (WidgetTester tester) async {
      final TabController controller = TabController(
        length: 3,
        vsync: const TestVSync(),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(bar(glass: false, controller: controller));
      expect(find.byType(TabBar), findsOneWidget);
    });

    testWidgets('glass: segments sync both ways with TabController', (
      WidgetTester tester,
    ) async {
      final TabController controller = TabController(
        length: 3,
        vsync: const TestVSync(),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(bar(glass: true, controller: controller));
      expect(find.byType(TabBar), findsNothing);

      // Apple 文字页签：选中 = 强调色 semibold（+ 滑动下划线），未选中 =
      // secondaryLabel w500；选中态同时挂在语义上。
      FontWeight? weightOf(String label) => tester
          .renderObject<RenderParagraph>(find.text(label))
          .text
          .style
          ?.fontWeight;

      // 点按 → controller。
      await tester.tap(find.text('Gamma'));
      await settle(tester);
      expect(controller.index, 2);
      expect(weightOf('Gamma'), FontWeight.w600);
      expect(weightOf('Alpha'), FontWeight.w500);
      // controller → 选中态。
      controller.animateTo(1);
      await settle(tester);
      expect(weightOf('Beta'), FontWeight.w600);
      expect(weightOf('Gamma'), FontWeight.w500);
      final SemanticsHandle handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.text('Beta')),
        isSemantics(isSelected: true, isButton: true),
      );
      handle.dispose();
    });

    testWidgets('glass: keyboard focus + Enter selects a tab', (
      WidgetTester tester,
    ) async {
      final TabController controller = TabController(
        length: 3,
        vsync: const TestVSync(),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(bar(glass: true, controller: controller));
      // 第三个页签的焦点节点：包住它文字的最近一个 Focus（页签自身的
      // FocusableActionDetector），须是可 Tab 到达的停靠点。
      final FocusNode node = Focus.of(tester.element(find.text('Gamma')));
      expect(node.canRequestFocus, isTrue);
      expect(node.skipTraversal, isFalse);
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(controller.index, 2);
    });

    test('preferredSize equals the Material TabBar', () {
      const List<Widget> tabs = <Widget>[Tab(text: 'a'), Tab(text: 'b')];
      expect(
        const FushiTabBar(tabs: tabs).preferredSize,
        const TabBar(tabs: tabs).preferredSize,
      );
      expect(
        const FushiTabBar.secondary(tabs: tabs).preferredSize,
        const TabBar.secondary(tabs: tabs).preferredSize,
      );
    });

    testWidgets(
      'glass DefaultTabController works without explicit controller',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          app(
            glass: true,
            home: DefaultTabController(
              length: 2,
              child: Builder(
                builder: (BuildContext context) => Scaffold(
                  appBar: FushiAppBar(
                    bottom: const FushiTabBar(
                      isScrollable: true,
                      tabs: <Widget>[
                        Tab(text: 'One'),
                        Tab(text: 'Two'),
                      ],
                    ),
                  ),
                  body: const TabBarView(
                    children: <Widget>[Text('page1'), Text('page2')],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Two'));
        await settle(tester);
        expect(find.text('page2'), findsOneWidget);
        expect(isGlassDesign(tester.element(find.text('Two'))), isTrue);
      },
    );
  });
}
