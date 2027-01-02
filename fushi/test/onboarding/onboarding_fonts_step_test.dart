// 引导页的字体步骤：下载不随引导页结束，重开引导要接着看到同一个下载、能取消它
// （PR #6456 审查）。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show fushiBooksProvider;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/onboarding/font_starter_pack.dart';
import 'package:fushi/src/pages/implementations/onboarding_wizard_page.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:fushi/src/models/dictionary_repository.dart';

import '../helpers/memory_prefs.dart' show unwiredTestDatabase;
import '../helpers/test_platform_services.dart';
import '../helpers/no_background_update_checks.dart';
import '../helpers/book_stream_overrides.dart';

class _HostAppModel extends AppModel {
  _HostAppModel(this._dir) : super(testPlatformServices());

  final Directory _dir;

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'app.hibiki.reader',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  Directory get appDirectory => _dir;

  @override
  Directory get temporaryDirectory => _dir;

  @override
  Directory get dictionaryResourceDirectory => _dir;

  @override
  Locale get appLocale => const Locale('en');

  @override
  AppUpdatesHost get appUpdates => _appUpdates;
  late final AppUpdatesHost _appUpdates = NoBackgroundUpdateChecks(
    super.appUpdates,
  );

  @override
  bool get isDatabaseOpen => true;

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _HostAppModelDict _unwiredDict = _HostAppModelDict(
    unwiredTestDatabase(),
  );

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _HostAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

/// [_HostAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _HostAppModelDict extends DictionaryRepository {
  _HostAppModelDict(super.db, {super.onHistoryLoaded, super.isLowMemory});

  // 查词教程挑练习句子时读已装词典：本用例没有词典仓库。
  @override
  List<Dictionary> get dictionaries => const <Dictionary>[];
}

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<_HostAppModel> _pumpWizard(
  WidgetTester tester, {
  bool tutorialOnly = false,
}) async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final PreferencesRepository prefs = PreferencesRepository(db);
  await tester.runAsync(() async {
    await prefs.loadFromDb();
    await prefs.settleSrsMiningTargetInstallDefault();
  });
  final Directory tmp = Directory.systemTemp.createTempSync(
    'fushi_onboarding_skip_',
  );
  addTearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });
  final _HostAppModel app = _HostAppModel(tmp)
    // 欢迎页的明暗选择器读 themeNotifier。
    ..themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tmp)
    ..wireDatabaseForTesting(db);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('window_manager'),
    (MethodCall call) async => call.method == 'isFocused' ? true : null,
  );
  tester.view.physicalSize = const Size(1280, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((ref) => app),
        platformServicesProvider.overrideWithValue(testPlatformServices()),
        // 欢迎页的库页布局选择卡（#3515）用书架封面作预览，订阅 fushiBooksProvider；
        // 真库的 drift 流查询在 fake async 里既取不回来、拆树时又留下零延迟
        // 定时器。全新安装书架本就是空的。
        // 宿主没接 SRS 存储：按「复习库不可用」给 null。
        srsStoreProvider.overrideWith((Ref ref) async => null),
        completedEpubBookKeysOneShotOverride(),
        fushiBooksProvider.overrideWith(
          (ref, language) async => const <MediaItem>[],
        ),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: app.navigatorKey,
          // 宿主页：向导从它上面 push（与 HomePage 首启同形），pop 后回到这里。
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey<String>('open-wizard'),
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      fullscreenDialog: true,
                      builder: (_) =>
                          OnboardingWizardPage(tutorialOnly: tutorialOnly),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  // 模拟全新安装首帧：「弹过」与「走完」都是 false。
  await tester.runAsync(() async {
    await prefs.setOnboardingCompleted(value: false);
    await prefs.setOnboardingFinished(value: false);
  });
  await tester.tap(find.byKey(const ValueKey<String>('open-wizard')));
  await _settle(tester);
  expect(find.byType(OnboardingWizardPage), findsOneWidget);
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<FontStarterPackInstaller> openFontsStep(WidgetTester tester) async {
    for (
      int i = 0;
      i < 20 && find.byType(OnboardingFontPackPicker).evaluate().isEmpty;
      i++
    ) {
      await tester.tap(find.byKey(const ValueKey<String>('onboarding_next')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await _settle(tester);
    }
    return tester
        .widget<OnboardingFontPackPicker>(find.byType(OnboardingFontPackPicker))
        .installer;
  }

  testWidgets('重开引导拿到同一个下载安装器', (WidgetTester tester) async {
    final _HostAppModel app = await _pumpWizard(tester);
    final FontStarterPackInstaller first = await openFontsStep(tester);

    app.navigatorKey.currentState!.pop();
    await _settle(tester);
    expect(find.byType(OnboardingWizardPage), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('open-wizard')));
    await _settle(tester);
    expect(await openFontsStep(tester), same(first));
  });
}
