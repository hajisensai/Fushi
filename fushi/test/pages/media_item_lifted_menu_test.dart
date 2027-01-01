import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/shortcut_scope.dart';

/// 右键卡片时卡片抬起，菜单在旁边、不盖住它、整张可见；长按走窄屏抽屉 / 宽屏面板。
void main() {
  const Key card = ValueKey<String>('card');

  Future<void> pump(
    WidgetTester tester,
    Alignment at, {
    Size screen = const Size(1000, 800),
    List<DialogListAction> more = const <DialogListAction>[],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = screen;
    addTearDown(tester.view.reset);
    void open(BuildContext context) => showMediaItemActions<void>(
      context: context,
      builder: (BuildContext _) => MediaItemDialogFrame(
        title: 'Book',
        showLaunchAction: false,
        listActions: <DialogListAction>[
          DialogListAction(
            label: 'Rename',
            icon: FushiIcons.edit,
            slot: ItemMenuSlot.organize,
            onPressed: () {},
          ),
          ...more,
        ],
      ),
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: false,
            ),
            builder: (BuildContext _, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(
              body: Align(
                alignment: at,
                child: Builder(
                  builder: (BuildContext context) => ContextMenuTrigger(
                    onInvoke: contextMenuInvoker(() => open(context)),
                    child: GestureDetector(
                      onLongPress: () => open(context),
                      child: const SizedBox(
                        key: card,
                        width: 120,
                        height: 180,
                        child: ColoredBox(color: Colors.teal),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  for (final Alignment at in <Alignment>[
    Alignment.topLeft,
    Alignment.center,
    Alignment.bottomRight,
  ]) {
    testWidgets('$at：右键把卡片抬起，菜单不盖住卡片', (WidgetTester tester) async {
      await pump(tester, at);
      final Rect rect = tester.getRect(find.byKey(card));
      await tester.tap(find.byKey(card), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsOneWidget, reason: '抬起的卡片');
      final Rect menu = tester.getRect(find.byType(MediaItemDialogFrame));
      expect(menu.overlaps(rect), isFalse, reason: '$menu vs $rect');
      expect(
        (Offset.zero & const Size(1000, 800)).contains(menu.center),
        isTrue,
      );
      await tester.tapAt(const Offset(500, 4));
      await tester.pumpAndSettle();
      expect(find.byType(MediaItemDialogFrame), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('上下都放不下整张菜单、旁边有空：放到侧面整张显示，不滚动', (WidgetTester tester) async {
    const Size screen = Size(1400, 760);
    await pump(
      tester,
      const Alignment(0, 0.9),
      screen: screen,
      more: <DialogListAction>[
        for (int i = 0; i < 12; i++)
          DialogListAction(
            label: 'Item $i',
            icon: FushiIcons.edit,
            // 各占一行，不收进「更多」。
            slot: ItemMenuSlot.workbench,
            onPressed: () {},
          ),
      ],
    );
    final Rect rect = tester.getRect(find.byKey(card));
    await tester.tap(find.byKey(card), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    final Rect menu = tester.getRect(find.byType(MediaItemDialogFrame));
    // 前提：菜单确实比卡片上方（较宽裕的一侧）还高。
    expect(menu.height, greaterThan(rect.top - 16));
    expect(menu.overlaps(rect), isFalse, reason: '$menu vs $rect');
    final ScrollableState scroll = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(MediaItemDialogFrame),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(scroll.position.maxScrollExtent, 0, reason: '整张可见');
    expect(tester.takeException(), isNull);
  });

  for (final (Size screen, MediaItemActionsLayout layout)
      in <(Size, MediaItemActionsLayout)>[
        (const Size(390, 844), MediaItemActionsLayout.sheet),
        (const Size(1000, 800), MediaItemActionsLayout.dialog),
      ]) {
    testWidgets('长按 ${screen.width.toInt()} 宽：${layout.name}，不抬起卡片', (
      WidgetTester tester,
    ) async {
      await pump(tester, Alignment.center, screen: screen);
      await tester.longPress(find.byKey(card));
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsNothing);
      expect(
        MediaItemActionsHost.layoutOf(
          tester.element(find.byType(MediaItemDialogFrame)),
        ),
        layout,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final bool secondary in <bool>[false, true]) {
    testWidgets('手机宽度：${secondary ? '右键' : '长按'}后「更多」在面板内下钻，不压住主菜单与卡片', (
      WidgetTester tester,
    ) async {
      const Size screen = Size(390, 844);
      await pump(
        tester,
        Alignment.topCenter,
        screen: screen,
        more: <DialogListAction>[
          for (final String label in <String>['Export', 'Reset'])
            DialogListAction(
              label: label,
              icon: FushiIcons.edit,
              slot: ItemMenuSlot.more,
              onPressed: () {},
            ),
        ],
      );
      final Rect cardRect = tester.getRect(find.byKey(card));
      if (secondary) {
        await tester.tap(find.byKey(card), buttons: kSecondaryMouseButton);
      } else {
        await tester.longPress(find.byKey(card));
      }
      await tester.pumpAndSettle();
      Rect rowOf(String label) => tester.getRect(
        find
            .ancestor(of: find.text(label), matching: find.byType(InkWell))
            .first,
      );
      expect(rowOf('Rename').height, greaterThanOrEqualTo(48));
      await tester.tap(find.byKey(const ValueKey<String>('item_menu_more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey<String>('item_menu_submenu_${t.item_menu_more}')),
        findsNothing,
      );
      // 主菜单让位给这一页（只占着位置让高度不变，不画、点不到），不是叠在它上面。
      expect(find.text('Rename').hitTestable(), findsNothing);
      expect(rowOf('Export').height, greaterThanOrEqualTo(48));
      final Rect menu = tester.getRect(find.byType(MediaItemDialogFrame));
      expect(
        (Offset.zero & screen).expandToInclude(menu),
        Offset.zero & screen,
      );
      // 抽屉（长按）盖在页面上，只有抬起卡片的右键菜单要让开它。
      if (secondary) expect(menu.overlaps(cardRect), isFalse);
      await tester.tap(find.byKey(const ValueKey<String>('item_menu_back')));
      await tester.pumpAndSettle();
      expect(find.text('Rename'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
