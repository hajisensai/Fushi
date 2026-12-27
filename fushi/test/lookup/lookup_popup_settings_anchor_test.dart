// 「每个挂弹窗的宿主都把弹窗里的键交给同一个落地」扫整棵 lib。
// tests-for-changes: fushi/lib/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_anchor.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

LookupPopupPanelFrame _frame(
  Size screen,
  Rect popup, {
  EdgeInsets inset = EdgeInsets.zero,
}) => lookupPopupPanelFrame(screen: screen, inset: inset, popup: popup);

void main() {
  group('面板摆在哪', () {
    test('桌面：右边放得下开右边，放不下开左边，两边都不行才叠上去', () {
      const Size desktop = Size(1280, 800);
      final LookupPopupPanelFrame right = _frame(
        desktop,
        const Rect.fromLTWH(200, 120, 480, 420),
      );
      expect(right.placement, LookupPopupPanelPlacement.right);
      expect(right.left, 694);
      expect(right.topFor(500), 120);

      final LookupPopupPanelFrame left = _frame(
        desktop,
        const Rect.fromLTWH(600, 120, 480, 420),
      );
      expect(left.placement, LookupPopupPanelPlacement.left);
      expect(left.left + left.width, 586);

      final LookupPopupPanelFrame over = _frame(
        desktop,
        const Rect.fromLTWH(200, 120, 900, 420),
      );
      expect(over.placement, LookupPopupPanelPlacement.over);
      expect(over.placement.coversPopup, isTrue);
    });

    test('面板太高时往上挪，不越出屏幕', () {
      final LookupPopupPanelFrame frame = _frame(
        const Size(1280, 800),
        const Rect.fromLTWH(200, 500, 480, 280),
      );
      expect(frame.topFor(560), 800 - 12 - 560);
    });

    test('手机：叠在弹窗上，留出安全区与软键盘', () {
      final LookupPopupPanelFrame frame = _frame(
        const Size(390, 844),
        const Rect.fromLTWH(6, 400, 378, 380),
        inset: const EdgeInsets.only(top: 47, bottom: 300),
      );
      expect(frame.placement, LookupPopupPanelPlacement.over);
      expect(frame.width, 344);
      expect(frame.left, 23);
      expect(frame.topFor(frame.maxHeight), greaterThanOrEqualTo(47 + 12));
      expect(
        frame.topFor(frame.maxHeight) + frame.maxHeight,
        lessThanOrEqualTo(844 - 300 - 12),
      );
    });

    test('窗口就是弹窗：整页打开', () {
      final LookupPopupPanelFrame frame = _frame(
        const Size(380, 460),
        const Rect.fromLTWH(0, 0, 380, 460),
      );
      expect(frame.placement, LookupPopupPanelPlacement.full);
      expect(frame.width, 380);
      expect(frame.maxHeight, 460);
    });
  });

  group('开关面板', () {
    Widget app({
      required bool visible,
      required VoidCallback onPopupTap,
      FushiShortcutRegistry? registry,
    }) => MaterialApp(
      builder: (_, Widget? child) =>
          withShortcutScope(child!, registry: registry),
      home: Stack(
        children: <Widget>[
          Positioned(
            left: 40,
            top: 40,
            width: 300,
            height: 300,
            child: LookupPopupSettingsAnchor(
              visible: visible,
              panelBuilder:
                  (
                    BuildContext context,
                    LookupPopupPanelFrame frame,
                    VoidCallback close,
                  ) => SizedBox(
                    height: 200,
                    child: Text('panel ${frame.placement.name}'),
                  ),
              builder: (BuildContext context, VoidCallback? open) => Column(
                children: <Widget>[
                  TextButton(onPressed: open, child: const Text('open')),
                  TextButton(
                    onPressed: onPopupTap,
                    child: const Text('in popup'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    testWidgets('弹窗里照样能点；点外面和返回只关面板；弹窗没了面板跟着关', (WidgetTester tester) async {
      int popupTaps = 0;
      await tester.pumpWidget(
        app(visible: true, onPopupTap: () => popupTaps++),
      );
      Future<void> open() async {
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.text('panel right'), findsOneWidget);
      }

      await open();
      expect(tester.getTopLeft(find.text('panel right')).dx, 354);
      await tester.tap(find.text('in popup'));
      await tester.pumpAndSettle();
      expect(popupTaps, 1);
      expect(find.text('panel right'), findsOneWidget);

      await tester.tapAt(const Offset(100, 500));
      await tester.pumpAndSettle();
      expect(find.text('panel right'), findsNothing);
      expect(find.text('in popup'), findsOneWidget);

      await open();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('panel right'), findsNothing);
      expect(find.text('in popup'), findsOneWidget);

      await open();
      await tester.pumpWidget(
        app(visible: false, onPopupTap: () => popupTaps++),
      );
      await tester.pumpAndSettle();
      expect(find.text('panel right'), findsNothing);
    });

    // 面板外的非主键走快捷键绑定表，不硬绑右键：右键给了别的动作就让位，不会一按两用。
    Future<void> pumpOpen(
      WidgetTester tester,
      FushiShortcutRegistry registry,
    ) async {
      await tester.pumpWidget(
        app(visible: true, onPopupTap: () {}, registry: registry),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('panel right'), findsOneWidget);
    }

    Future<void> pressOutside(WidgetTester tester, int buttons) async {
      await tester.tapAt(
        const Offset(100, 500),
        buttons: buttons,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('面板外按右键：默认关面板', (WidgetTester tester) async {
      await pumpOpen(tester, defaultShortcutRegistry(TargetPlatform.windows));
      await pressOutside(tester, kSecondaryMouseButton);
      expect(find.text('panel right'), findsNothing);
      expect(find.text('in popup'), findsOneWidget);
    });

    testWidgets('面板外按右键：右键改绑给别的动作后不再关面板，左键照旧', (WidgetTester tester) async {
      final FushiShortcutRegistry registry =
          defaultShortcutRegistry(TargetPlatform.windows)..updateBinding(
            ShortcutAction.homeFocusSearch,
            const ShortcutBindingSet(
              mouseBindings: <MouseBinding>[MouseBinding(2)],
            ),
          );
      await pumpOpen(tester, registry);
      await pressOutside(tester, kSecondaryMouseButton);
      expect(find.text('panel right'), findsOneWidget);
      await pressOutside(tester, kPrimaryMouseButton);
      expect(find.text('panel right'), findsNothing);
    });
  });

  group('面板开着、焦点还在弹窗里时按 Esc', () {
    // 弹窗收到的键折成 token 交给宿主，与真弹窗层（DictionaryPopupLayer）同一条路。
    Widget host({
      required bool ownNavigator,
      required FocusNode popupFocus,
      required void Function(String token) onHost,
    }) {
      final Widget popup = Stack(
        children: <Widget>[
          Positioned(
            left: 40,
            top: 40,
            width: 300,
            height: 300,
            child: LookupPopupSettingsAnchor(
              visible: true,
              panelBuilder: (_, __, ___) =>
                  const SizedBox(height: 200, child: Text('panel')),
              builder: (_, VoidCallback? open) => Focus(
                focusNode: popupFocus,
                onKeyEvent: (FocusNode _, KeyEvent event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  routeDictionaryPopupInputToken(
                    registry: FushiShortcutRegistry(),
                    token: InputBinding(key: event.logicalKey).serialize(),
                    hostSurface: ShortcutSurface.reader,
                    onHostToken: (String token) {
                      onHost(token);
                      return true;
                    },
                  );
                  return KeyEventResult.handled;
                },
                child: TextButton(onPressed: open, child: const Text('open')),
              ),
            ),
          ),
        ],
      );
      return MaterialApp(
        builder: (_, Widget? child) => withShortcutScope(child!),
        home: ownNavigator ? LookupOverlayNavigator(child: popup) : popup,
      );
    }

    for (final (String name, bool ownNavigator) in <(String, bool)>[
      ('页面里的弹窗栈（阅读器、漫画）', false),
      ('挂根 Overlay 的浮层（视频、首页、texthooker）', true),
    ]) {
      testWidgets('$name：先关面板，再按才轮到弹窗', (WidgetTester tester) async {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        final List<String> toHost = <String>[];
        await tester.pumpWidget(
          host(
            ownNavigator: ownNavigator,
            popupFocus: focus,
            onHost: toHost.add,
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.text('panel'), findsOneWidget);
        expect(LookupOverlayNavigator.hasActivePanel, isTrue);

        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('panel'), findsNothing);
        expect(toHost, isEmpty, reason: '弹窗不能跟着关');
        expect(LookupOverlayNavigator.hasActivePanel, isFalse);

        focus.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(toHost, <String>['Escape']);
      });

      testWidgets('$name：手柄 / 鼠标返回键的根兜底也先关面板', (WidgetTester tester) async {
        final FocusNode focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          host(ownNavigator: ownNavigator, popupFocus: focus, onHost: (_) {}),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(LookupOverlayNavigator.popActiveMenu(), isTrue);
        await tester.pumpAndSettle();
        expect(find.text('panel'), findsNothing);
        expect(find.text('open'), findsOneWidget);
        expect(LookupOverlayNavigator.popActiveMenu(), isFalse);
      });
    }

    test('每个挂弹窗的宿主都把弹窗里的键交给同一个落地', () {
      final Map<String, List<Expression>> sinks = <String, List<Expression>>{
        for (final SourceFile f in dartSourcesUnder('lib'))
          if (f.masked.contains('onHostInputToken:'))
            f.path.split('/').last: namedArgumentNodes(
              f.unit,
              'onHostInputToken',
            ),
      };
      expect(
        sinks.keys,
        containsAll(<String>[
          'base_source_page.dart',
          'dictionary_page_mixin.dart',
          'popup_dictionary_page.dart',
        ]),
      );
      sinks.forEach((String file, List<Expression> targets) {
        for (final Expression target in targets) {
          expect(
            sameCode(target.toSource(), 'routeDictionaryPopupHostInputToken') ||
                sameCode(target.toSource(), 'onHostInputToken!') ||
                callsNamed(target, 'routeDictionaryPopupInputToken').isNotEmpty,
            isTrue,
            reason: '$file 的弹窗按键绕过了统一落地：$target',
          );
        }
      });
    });
  });
}
