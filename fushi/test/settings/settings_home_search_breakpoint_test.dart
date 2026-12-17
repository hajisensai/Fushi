import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_home_page.dart';
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/book_stream_overrides.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';
import '../helpers/memory_prefs.dart';

class _SearchTestAppModel extends AppModel {
  _SearchTestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _SearchTestAppModelPrefs
            ? prefsRepo
            : _SearchTestAppModelPrefs(prefsRepo),
      );
}

/// [_SearchTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _SearchTestAppModelPrefs extends PreferencesRepository {
  _SearchTestAppModelPrefs(super.base) : super.sharing();

  @override
  bool get reverseReaderBottomBar => false;
}

Future<AppModel> _buildAppModel(String designSystem) async {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  addTearDown(db.close);
  final PreferencesRepository prefsRepo = PreferencesRepository(db);
  await prefsRepo.loadFromDb();
  final Directory tempDir = Directory.systemTemp.createTempSync(
    'fushi_settings_search_',
  );
  addTearDown(() => tempDir.deleteSync(recursive: true));
  final ThemeNotifier notifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode(designSystem),
      'brightness_mode': PrefCodec.encode('light'),
    });
  addTearDown(notifier.dispose);
  final AppModel appModel = _SearchTestAppModel()
    ..themeNotifier = notifier
    ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: tempDir)
    ..wireDatabaseForTesting(db)
    // 书库根目录（生产由 initialise 定）：设置页的广告拦截规则目录从它派生。
    ..wireAppDirectoryForTesting(tempDir);
  await appModel.dictRepo.loadFromDb();
  return appModel;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SettingsSearchReveal.pendingItemId = null;
  });
  tearDown(() => SettingsSearchReveal.pendingItemId = null);

  // 双栏门槛钉在设置页自身宽度（不是窗口宽度）的 600dp：11 寸平板竖屏 711dp、
  // 640dp 这类 600~719 宽度必须一级直接双栏（旧门槛 720 在这里是单列）；599 仍单列。
  // 左栏宽：MD3 / 玻璃都定宽 240。
  for (final String designSystem in <String>['material', 'glass']) {
    // 期望写成字面量而不是拿常量反推：门槛被改回 720 时 600/640/711 必须红。
    for (final (double width, bool twoPane) in <(double, bool)>[
      (599, false),
      (600, true),
      (640, true),
      (711, true),
    ]) {
      testWidgets('$designSystem settings home at ${width.toInt()}dp is '
          '${twoPane ? 'two-pane' : 'single-column'}', (
        WidgetTester tester,
      ) async {
        final AppModel model = (await tester.runAsync<AppModel>(
          () => _buildAppModel(designSystem),
        ))!;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(900, 1000);
        addTearDown(() {
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
        });
        final ThemeData baseTheme = model.themeNotifier.theme;
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref ref) => model),
              platformServicesProvider.overrideWithValue(
                model.platformServices,
              ),
            ],
            child: TranslationProvider(
              child: MaterialApp(
                theme: baseTheme.copyWith(
                  splashFactory: NoSplash.splashFactory,
                ),
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width,
                      child: const SettingsHomePage(embedded: true),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final Finder home = find.byType(SettingsHomePage);
        expect(tester.getSize(home).width, width);
        final Finder split = find.byType(MaterialSupportingPaneLayout);
        if (!twoPane) {
          expect(split, findsNothing);
        } else {
          expect(split, findsOneWidget);
          // 双栏真的铺开了（不是外层判宽、内层 minSplitWidth 又退回单列）：
          // 分栏 Row 的第一个孩子就是定宽左栏。
          final Finder supporting = find
              .descendant(of: split, matching: find.byType(SizedBox))
              .first;
          const double expectedSupporting = 240;
          expect(tester.getSize(supporting).width, expectedSupporting);
          expect(
            width - expectedSupporting,
            greaterThanOrEqualTo(designSystem == 'cupertino' ? 320 : 360),
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }, timeout: const Timeout(Duration(seconds: 60)));
    }
  }

  for (final String designSystem in <String>['material', 'glass']) {
    for (final bool submit in <bool>[true, false]) {
      testWidgets(
        '$designSystem ${submit ? 'Enter' : 'click'} opens a result when '
        'the window is wide but settings are narrow',
        (WidgetTester tester) async {
          // Drift 首次打开真实 SQLite 需要事件循环；不能在 widget fakeAsync
          // 中直接 await 宿主 I/O。后续布局、输入与导航仍由 tester 的时钟驱动。
          final AppModel model = (await tester.runAsync<AppModel>(
            () => _buildAppModel(designSystem),
          ))!;
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(900, 1000);
          addTearDown(() {
            tester.view.resetDevicePixelRatio();
            tester.view.resetPhysicalSize();
          });
          await tester.pumpWidget(
            ProviderScope(
              overrides: <Override>[
                appProvider.overrideWith((Ref ref) => model),
                // 搜索命中外观页后，外壳预览会订阅书架。这里只验证导航，按 schema 覆盖测试的方式
                // 提供空书架，避免卸载时 drift 查询流的延迟释放阻塞测试关库（BUG-1495）。
                completedEpubBookKeysOneShotOverride(),
                fushiBooksProvider.overrideWith(
                  (ref, language) async => const <MediaItem>[],
                ),
                // 全局搜索会求值制卡设置的可见性，进而创建 Anki 仓库；与真实
                // 宿主一样装配平台服务，复用 AppModel 已持有的测试服务实例。
                platformServicesProvider.overrideWithValue(
                  model.platformServices,
                ),
              ],
              child: TranslationProvider(
                child: MaterialApp(
                  theme: model.themeNotifier.theme.copyWith(
                    splashFactory: NoSplash.splashFactory,
                  ),
                  home: const Scaffold(
                    body: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: 560,
                        child: SettingsHomePage(embedded: true),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final Finder home = find.byType(SettingsHomePage);
          expect(MediaQuery.sizeOf(tester.element(home)).width, 900);
          expect(tester.getSize(home).width, 560);
          expect(find.byType(MaterialSupportingPaneLayout), findsNothing);

          await tester.enterText(find.byType(EditableText), t.eink_mode);
          await tester.pumpAndSettle();
          final Finder result = find.byKey(
            const ValueKey<String>(
              'settings-search-result.appearance.eink_mode',
            ),
          );
          expect(result, findsOneWidget);
          if (submit) {
            await tester.testTextInput.receiveAction(TextInputAction.search);
          } else {
            await tester.ensureVisible(result);
            await tester.tap(result);
          }
          await tester.pumpAndSettle();

          final SettingsDetailPage detail = tester.widget<SettingsDetailPage>(
            find.byType(SettingsDetailPage),
          );
          expect(detail.destination!.id, SettingsDestinationId.appearance);
          expect(SettingsSearchReveal.pendingItemId, isNull);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
    }
  }
}
