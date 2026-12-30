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

/// 组件重设计 2026-12-30：长按 / 右键卡片时卡片抬起，菜单在旁边、不盖住它。
void main() {
  const Key card = ValueKey<String>('card');

  Future<void> pump(WidgetTester tester, Alignment at) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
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
    testWidgets('$at：长按与右键都把卡片抬起，菜单不盖住卡片', (WidgetTester tester) async {
      await pump(tester, at);
      final Rect rect = tester.getRect(find.byKey(card));
      for (final bool secondary in <bool>[false, true]) {
        if (secondary) {
          await tester.tap(find.byKey(card), buttons: kSecondaryMouseButton);
        } else {
          await tester.longPress(find.byKey(card));
        }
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
      }
      expect(tester.takeException(), isNull);
    });
  }
}
