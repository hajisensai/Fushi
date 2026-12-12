import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/collections_page.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/shortcut_scope.dart';

/// TODO-1245 → 反馈 FE1HAf43Nb（右键菜单统一）：桌面右键在**指针处**弹统一右键菜单
/// （showFushiActionMenu → showFushiContextMenu），动作与长按弹出的详情对话框
/// （CollectionItemDialogFrame）底部那排按钮一一对应，外加「详情」打开对话框本身；
/// 长按仍直接进详情对话框。守卫见 context_menu_unified_guard_test.dart。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_collection_rclick',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      pathProviderDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  late FushiDatabase db;
  late AppModel appModel;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs);
  });

  tearDown(() async {
    await db.close();
  });

  const String sentenceText = 'これはテスト用の収集された文章です。';

  // 无 bookKey 的收藏句，避免触发音频/视频解析路径，只驱动列表渲染 + 条目菜单。
  Future<void> seedFavorite() async {
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(db);
    await repo.add(
      FavoriteSentence(
        id: 'fav_rclick_test',
        text: sentenceText,
        bookTitle: 'テストブック',
        source: kFavoriteSentenceSourceBook,
        createdAt: DateTime(2026, 6, 30, 14, 5),
      ),
    );
  }

  Widget buildPage() => ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: withShortcutScope(const MaterialApp(home: CollectionsPage())),
    ),
  );

  testWidgets('right-click opens a pointer menu, not the centred dialog', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);

    await seedFavorite();
    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();

    final Offset at = tester.getCenter(find.text(sentenceText));
    await tester.tapAt(at, buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.byType(CollectionItemDialogFrame), findsNothing);
    final Finder details = find.byKey(
      const ValueKey<String>('collection-item-menu-details'),
    );
    expect(details, findsOneWidget);
    // 菜单贴着指针弹出：菜单项的左上角离按下点不远（不是屏幕正中）。
    final Offset itemTopLeft = tester.getTopLeft(details);
    expect((itemTopLeft.dx - at.dx).abs(), lessThan(80));
    expect((itemTopLeft.dy - at.dy).abs(), lessThan(120));

    // 「详情」进与长按同一个对话框。
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.byType(CollectionItemDialogFrame), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(CollectionItemDialogFrame),
        matching: find.text(sentenceText),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'right-click menu offers the same actions as the long-press dialog',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);

      await seedFavorite();
      await tester.pumpWidget(buildPage());
      await tester.pumpAndSettle();

      // 长按：详情对话框底部的动作按钮。
      await tester.longPress(find.text(sentenceText));
      await tester.pumpAndSettle();
      expect(find.byType(CollectionItemDialogFrame), findsOneWidget);
      final Set<String> dialogActions = tester
          .widgetList<TextButton>(
            glassUnwrapAll<TextButton>(
              find.descendant(
                of: find.byType(CollectionItemDialogFrame),
                matching: find.byType(TextButton),
              ),
            ),
          )
          .map((TextButton b) => _labelOf(tester, b))
          .whereType<String>()
          .toSet();
      expect(dialogActions, isNotEmpty);
      Navigator.of(
        tester.element(find.byType(CollectionItemDialogFrame)),
      ).pop();
      await tester.pumpAndSettle();

      // 右键：指针处菜单的每一项都在，外加「详情」。
      await tester.tap(find.text(sentenceText), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.byType(CollectionItemDialogFrame), findsNothing);
      for (final String label in dialogActions) {
        expect(find.text(label), findsWidgets, reason: '右键菜单缺「$label」');
      }
      expect(find.text(t.collection_item_details), findsOneWidget);
    },
  );
}

/// 取 TextButton 里第一个 Text 的字面文本，用于比较两条入口的菜单项集合。
String? _labelOf(WidgetTester tester, TextButton button) {
  final Finder textFinder = find.descendant(
    of: find.byWidget(button),
    matching: find.byType(Text),
  );
  if (textFinder.evaluate().isEmpty) {
    return null;
  }
  final Text text = tester.widget<Text>(textFinder.first);
  return text.data;
}
