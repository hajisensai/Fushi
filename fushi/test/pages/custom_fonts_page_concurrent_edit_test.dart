// 字体库页开着时，别处（引导页的后台下载、控制通道、扩展、同步）也会改同一份字体目录。
// 以前页面只在打开时读一次，之后每次操作把整份旧快照写回，刚下好的字体行从目录里消失、
// 文件留在磁盘上成了孤儿（PR #6456 审查）。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_library_widgets.dart';
import 'package:fushi/src/pages/implementations/font_preview/system_font_catalog.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/reader/custom_font_library.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/shortcut_scope.dart';
import '../helpers/test_platform_services.dart';

void main() {
  late FushiDatabase db;
  late Directory dir;
  late AppModel app;
  late CustomFontLibrary library;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    dir = Directory.systemTemp.createTempSync('fushi_fonts_page_');
    app = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir)
      ..wireDatabaseForTesting(db)
      ..wireAppDirectoryForTesting(dir);
    ReaderFushiSource.readerSettings = null;
    SystemFontCatalog.debugReset();
    SystemFontCatalog.debugLoaderOverride = () async => const SystemFontList(
      families: <SystemFontFamily>[],
      namesReliable: false,
    );
    library = CustomFontLibrary(
      database: db,
      fontsDir: dir,
      persist:
          (
            ReaderSettings settings,
            FontCatalogState state,
            Map<String, List<Map<String, dynamic>>> legacy,
          ) => settings.saveFontLibraryState(state, legacy),
    );
  });

  tearDown(() async {
    ReaderFushiSource.readerSettings = null;
    SystemFontCatalog.debugReset();
    await db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> openPage(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 1800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          platformServicesProvider.overrideWithValue(testPlatformServices()),
        ],
        child: TranslationProvider(
          child: withShortcutScope(const MaterialApp(home: CustomFontsPage())),
        ),
      ),
    );
    await settle(tester);
  }

  Finder card(String name) => find.byWidgetPredicate(
    (Widget w) => w is FontSpecimenCard && w.entry.name == name,
  );

  testWidgets('开着字体库页时后台加进来的字体：马上显示，页面再改也不抹掉它', (WidgetTester tester) async {
    await tester.runAsync(
      () => library.addSystemFamily(
        'Alpha',
        targets: <FontTarget>{FontTarget.body},
      ),
    );
    await openPage(tester);
    expect(card('Alpha'), findsOneWidget);

    // 后台下载落库。
    await tester.runAsync(
      () => library.addSystemFamily(
        'Beta',
        targets: <FontTarget>{FontTarget.body},
      ),
    );
    await settle(tester);

    // 页面里切一次用途。
    await tester.tap(card('Alpha'));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('font-detail-target-dictionary')),
    );
    await settle(tester);

    final Map<String, CustomFontCatalogRow> rows =
        <String, CustomFontCatalogRow>{
          for (final CustomFontCatalogRow row in (await tester.runAsync(
            library.list,
          ))!)
            row.name: row,
        };
    expect(rows.keys, <String>['Alpha', 'Beta']);
    expect(rows['Alpha']!.targetEnabled[FontTarget.dictionary], isTrue);
    expect(rows['Beta']!.targetEnabled[FontTarget.body], isTrue);
    expect(card('Beta'), findsOneWidget, reason: '目录被别处改了页面要跟着刷新');
  });

  testWidgets('别处删掉的字体：页面跟着去掉，之后的操作不会把它写回来', (WidgetTester tester) async {
    for (final String name in <String>['Alpha', 'Beta']) {
      await tester.runAsync(
        () => library.addSystemFamily(
          name,
          targets: <FontTarget>{FontTarget.body},
        ),
      );
    }
    await openPage(tester);
    final List<CustomFontCatalogRow> before = (await tester.runAsync(
      library.list,
    ))!;
    await tester.runAsync(() => library.remove(before.last.id!));
    await settle(tester);
    expect(card('Beta'), findsNothing);

    await tester.tap(card('Alpha'));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('font-detail-target-dictionary')),
    );
    await settle(tester);
    final List<CustomFontCatalogRow> after = (await tester.runAsync(
      library.list,
    ))!;
    expect(after.map((CustomFontCatalogRow r) => r.name), <String>['Alpha']);
  });
}
