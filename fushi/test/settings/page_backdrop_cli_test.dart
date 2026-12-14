import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// BUG-6161：「外观 › 页面背景」的预设选择器（全局 / 11 个模块 / 复习答题页）与
/// 取色候选行在控制通道上的 `cliValue`，读写真写穿 [ThemeNotifier]。
void main() {
  late Directory scratch;
  late FushiDatabase database;
  late ThemeNotifier theme;
  late AppModel model;
  late SettingsContext sc;
  final Future<List<int>> Function(String) originalExtractor =
      ThemeNotifier.pageBackdropSeedExtractor;
  final Future<Directory> Function() originalDirectory =
      ThemeNotifier.pageBackdropImageDirectory;

  const int green = 0xFF2E7D32;
  const int red = 0xFFC62828;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    scratch = Directory.systemTemp.createTempSync('fushi-backdrop-cli-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    ThemeNotifier.pageBackdropImageDirectory = () async =>
        Directory('${scratch.path}/store');
    ThemeNotifier.pageBackdropSeedExtractor = (String _) async => const <int>[
      green,
      red,
    ];
    theme = ThemeNotifier(database, () => const TextTheme())
      ..loadFromPrefsSnapshot(<String, String>{
        'design_system': PrefCodec.encode('material'),
        'app_theme_key': PrefCodec.encode('m3-baseline'),
        'brightness_mode': PrefCodec.encode('light'),
      });
    model = AppModel(testPlatformServices())..wireThemeForTesting(theme);
  });

  tearDown(() async {
    theme.dispose();
    ThemeNotifier.pageBackdropSeedExtractor = originalExtractor;
    ThemeNotifier.pageBackdropImageDirectory = originalDirectory;
    pageBackdropSettings.value = const PageBackdropSettings();
    pageBackdropModuleOverrides.value =
        const <HomeTab, PageBackdropModuleOverride>{};
    pageBackdropPageOverrides.value =
        const <PageBackdropPage, PageBackdropModuleOverride>{};
    await database.close();
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  Future<void> pumpContext(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => model)],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              sc = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }

  SettingsCliValue cliOf(SettingsDestination destination, String id) {
    final SettingsItem item = <SettingsItem>[
      for (final SettingsSection section in destination.sections)
        ...section.items,
    ].singleWhere((SettingsItem i) => i.id == id);
    expect(item, isA<SettingsCustomItem>());
    return item.cliValue!;
  }

  final List<String> presetWires = <String>[
    for (final PageBackdropPreset p in PageBackdropPreset.values) p.wire,
  ];

  test('13 个预设行都声明了 cliValue：全局只列预设，模块 / 页面多一个 follow', () {
    final SettingsCliValue global = cliOf(
      buildPageBackdropDestination(),
      'appearance.page_backdrop.preset',
    );
    expect(global.options, isNotNull);
    for (final HomeTab tab in HomeTab.values) {
      final String wire = pageBackdropModuleWire(tab);
      final SettingsCliValue cli = cliOf(
        buildPageBackdropModuleDestination(tab),
        'appearance.page_backdrop.module.$wire.preset',
      );
      expect(cli.help, contains(kPageBackdropFollowCliValue));
    }
    for (final PageBackdropPage page in PageBackdropPage.values) {
      cliOf(
        buildPageBackdropPageDestination(page),
        'appearance.page_backdrop.page.${page.wire}.preset',
      );
    }
  });

  testWidgets('全局预设：读写同一个偏好；未知值 400、无图选 custom 409', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsCliValue cli = cliOf(
      buildPageBackdropDestination(),
      'appearance.page_backdrop.preset',
    );
    expect(cli.options!(sc), presetWires);
    await tester.runAsync(() => cli.write(sc, 'wave'));
    expect(theme.pageBackdropPreset, PageBackdropPreset.wave);
    expect(cli.read(sc), 'wave');

    await expectLater(
      () => cli.write(sc, kPageBackdropFollowCliValue),
      throwsArgumentError,
    );
    await expectLater(() => cli.write(sc, 'nope'), throwsArgumentError);
    await expectLater(() => cli.write(sc, 'custom'), throwsStateError);
    expect(theme.pageBackdropPreset, PageBackdropPreset.wave);
  });

  testWidgets('模块预设：设形状预设、follow 恢复跟随全局；无图选 custom 409', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsCliValue cli = cliOf(
      buildPageBackdropModuleDestination(HomeTab.books),
      'appearance.page_backdrop.module.books.preset',
    );
    expect(cli.options!(sc), <String>[
      kPageBackdropFollowCliValue,
      ...presetWires,
    ]);
    expect(cli.read(sc), kPageBackdropFollowCliValue);

    await tester.runAsync(() => cli.write(sc, 'mesh'));
    expect(
      pageBackdropModuleOverrides.value[HomeTab.books]?.preset,
      PageBackdropPreset.mesh,
    );
    expect(cli.read(sc), 'mesh');

    await expectLater(() => cli.write(sc, 'custom'), throwsStateError);

    await tester.runAsync(() => cli.write(sc, kPageBackdropFollowCliValue));
    expect(pageBackdropModuleOverrides.value[HomeTab.books], isNull);
    expect(cli.read(sc), kPageBackdropFollowCliValue);
  });

  testWidgets('模块 custom 带图 follow 后图留着，回读式撤销（写回 custom）图与预设都回来', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsCliValue cli = cliOf(
      buildPageBackdropModuleDestination(HomeTab.books),
      'appearance.page_backdrop.module.books.preset',
    );
    final File photo = File('${scratch.path}/photo.jpg')
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    await tester.runAsync(
      () => theme.importPageBackdropModuleImage(
        HomeTab.books,
        photo,
        portrait: false,
      ),
    );
    final String? imagePath =
        pageBackdropModuleOverrides.value[HomeTab.books]?.landscapeImagePath;
    expect(imagePath, isNotNull);
    expect(cli.read(sc), 'custom');

    // settings.set 的撤销 = 执行前回读到的值再写一遍。
    final String before = cli.read(sc);
    await tester.runAsync(() => cli.write(sc, kPageBackdropFollowCliValue));
    expect(pageBackdropModuleOverrides.value[HomeTab.books], isNull);
    expect(File(imagePath!).existsSync(), isTrue);

    await tester.runAsync(() => cli.write(sc, before));
    expect(cli.read(sc), 'custom');
    expect(
      pageBackdropModuleOverrides.value[HomeTab.books]?.landscapeImagePath,
      imagePath,
    );
  });

  testWidgets('复习答题页预设：plain 关掉这一页的背景，follow 回到跟随模块', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsCliValue cli = cliOf(
      buildPageBackdropPageDestination(PageBackdropPage.srsReview),
      'appearance.page_backdrop.page.srs_review.preset',
    );
    await tester.runAsync(() => cli.write(sc, 'plain'));
    expect(
      pageBackdropPageOverrides.value[PageBackdropPage.srsReview]?.preset,
      PageBackdropPreset.plain,
    );
    expect(cli.read(sc), 'plain');
    await tester.runAsync(() => cli.write(sc, kPageBackdropFollowCliValue));
    expect(pageBackdropPageOverrides.value[PageBackdropPage.srsReview], isNull);
  });

  testWidgets('取色候选：options 列出当前候选，按颜色或 1 起序号选中', (WidgetTester tester) async {
    await pumpContext(tester);
    final SettingsCliValue cli = cliOf(
      buildPageBackdropDestination(),
      'appearance.page_backdrop.accent_candidates',
    );
    // 没有候选：读空串，写 409。
    expect(cli.read(sc), '');
    expect(cli.options!(sc), isEmpty);
    await expectLater(() => cli.write(sc, '1'), throwsStateError);

    final File photo = File('${scratch.path}/photo.jpg')
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    await tester.runAsync(
      () => theme.importPageBackdropImage(photo, portrait: false),
    );
    expect(cli.options!(sc), <String>['#2E7D32', '#C62828']);
    expect(cli.read(sc), '#2E7D32');

    await tester.runAsync(() => cli.write(sc, '#c62828'));
    expect(theme.pageBackdropAccentIndex, 1);
    expect(cli.read(sc), '#C62828');

    await tester.runAsync(() => cli.write(sc, '1'));
    expect(theme.pageBackdropAccentIndex, 0);

    await expectLater(() => cli.write(sc, '3'), throwsArgumentError);
    await expectLater(() => cli.write(sc, '#000000'), throwsArgumentError);
  });
}
