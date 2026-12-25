import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/popup_header_buttons_list.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// 设置 → 制卡 → 查词弹窗按钮：每行三档「常驻 / 更多 / 隐藏」，固定显示的（发音、制卡）不分档，
/// 早先隐藏过的给恢复入口。
void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
  });

  tearDown(() => db.close());

  Finder row(String slot) =>
      find.byKey(ValueKey<String>('popup-header-button-row-$slot'));
  Finder tierControl(String slot) =>
      find.byKey(ValueKey<String>('popup-header-button-tier-$slot'));
  Finder segment(String slot, String label) =>
      find.descendant(of: tierControl(slot), matching: find.text(label));

  Future<void> pumpList(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 3600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PopupHeaderButtonsList(
                prefs: prefs,
                onChanged: () {},
                loadSchemeTarget: () async => null,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('每颗内置按钮一行；三档改动落库', (WidgetTester tester) async {
    await pumpList(tester);
    expect(tester.takeException(), isNull);
    for (final PopupHeaderButton b in PopupHeaderButton.values) {
      expect(row(b.wire), findsOneWidget, reason: b.wire);
    }

    await tester.tap(segment('replay', t.popup_header_button_tier_pinned));
    await tester.pumpAndSettle();
    expect(
      prefs.popupHeaderButtons.tierOf('replay'),
      PopupHeaderButtonTier.pinned,
    );
    await tester.tap(segment('replay', t.popup_header_button_tier_hidden));
    await tester.pumpAndSettle();
    expect(
      prefs.popupHeaderButtons.tierOf('replay'),
      PopupHeaderButtonTier.hidden,
    );
  });

  testWidgets('发音 / 制卡固定显示不分档；原句加减没有「常驻」', (WidgetTester tester) async {
    await pumpList(tester);
    for (final String slot in <String>['audio', 'mine']) {
      expect(tierControl(slot), findsNothing);
      expect(
        find.descendant(
          of: row(slot),
          matching: find.text(t.popup_header_button_fixed),
        ),
        findsOneWidget,
      );
    }
    expect(segment('context', t.popup_header_button_tier_pinned), findsNothing);
    expect(segment('context', t.popup_header_button_tier_more), findsOneWidget);
  });

  testWidgets('早先隐藏过制卡按钮：点这一行放回来', (WidgetTester tester) async {
    await prefs.setPopupHeaderButtons(
      const PopupHeaderButtonsConfig(
        order: <String>[],
        hidden: <String>{'mine'},
      ).normalized(),
    );
    await pumpList(tester);
    await tester.tap(find.text(t.popup_header_button_restore));
    await tester.pumpAndSettle();
    expect(
      prefs.popupHeaderButtons.tierOf('mine'),
      PopupHeaderButtonTier.pinned,
    );
  });
}
