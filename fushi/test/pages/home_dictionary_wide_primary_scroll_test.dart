import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_m3e_misc_themes.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

class _WideIdleAppModel extends AppModel {
  _WideIdleAppModel({required this.history}) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _WideIdleAppModelTheme
        ? theme
        : (_WideIdleAppModelTheme(theme)..onPreferencesLoaded()),
  );

  final List<DictionarySearchResult> history;

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _WideIdleAppModelDict _unwiredDict = _WideIdleAppModelDict(
    unwiredTestDatabase(),
    this,
  );

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _WideIdleAppModelDict(
          db,
          this,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _WideIdleAppModelPrefs
            ? prefsRepo
            : _WideIdleAppModelPrefs(prefsRepo),
      );
}

/// [_WideIdleAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _WideIdleAppModelDict extends DictionaryRepository {
  _WideIdleAppModelDict(
    super.db,
    this._app, {
    super.onHistoryLoaded,
    super.isLowMemory,
  });

  final _WideIdleAppModel _app;

  @override
  List<DictionarySearchResult> get dictionaryHistory => _app.history;

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// [_WideIdleAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _WideIdleAppModelPrefs extends PreferencesRepository {
  _WideIdleAppModelPrefs(super.base) : super.sharing();

  @override
  bool get autoSearchEnabled => false;

  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_WideIdleAppModel] 覆写的 [ThemeNotifier] 成员。
class _WideIdleAppModelTheme extends ThemeNotifier {
  _WideIdleAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

/// 与首页 tab 承载同一口径（home_page.dart 给每个 tab 包的那层）：全平台继承的
/// [PrimaryScrollController]——桌面上没写 controller 的竖向滚动视图也会挂上它。
Widget _wrap(_WideIdleAppModel appModel, ScrollController tabController) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      platformServicesProvider.overrideWithValue(testPlatformServices()),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        // 与 app 同一份滚动条主题（常驻拇指）：Scrollbar 在帧回调里校验 controller
        // 只挂一个 position，报错路径与真 app 一致。
        theme: ThemeData(
          scrollbarTheme: fushiM3eScrollbarTheme(
            cs: ThemeData().colorScheme,
            eink: false,
          ),
        ),
        navigatorKey: appModel.navigatorKey,
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: Scaffold(
          body: PrimaryScrollController(
            controller: tabController,
            automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
            child: const HomeDictionaryPage(),
          ),
        ),
      ),
    ),
  );
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(installFakeInAppWebViewPlatform);

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    DesktopLookupService.instance.debugReset();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    DesktopLookupService.instance.debugReset();
  });

  // BUG-6051：桌面宽屏、装了词典但还没有查词历史时，左栏空态（下拉同步用的
  // SingleChildScrollView）与右栏 M3 空态卡（_LookupIdleState 的
  // SingleChildScrollView）都没写 controller，同时继承了 tab 的全平台
  // PrimaryScrollController → 一个 controller 挂两个 position，桌面自动 Scrollbar
  // 每帧报「ScrollController is attached to more than one ScrollPosition」。
  testWidgets('桌面宽屏空态：tab 主滚动控制器只挂左栏一个 position，Scrollbar 不报多 position', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final ScrollController tabController = ScrollController();
    addTearDown(tabController.dispose);
    final _WideIdleAppModel appModel = _WideIdleAppModel(
      history: <DictionarySearchResult>[],
    );

    await tester.pumpWidget(_wrap(appModel, tabController));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    // 前提：真的进了宽屏主从、右栏是 M3 空态卡（不是 Apple / 墨水屏的图标空态）。
    expect(
      find.byKey(const ValueKey<String>('home_dictionary_idle_clipboard')),
      findsOneWidget,
    );
    // 桌面滚动行为确实给滚动视图配了 Scrollbar（报错就出在它的帧回调里）。
    expect(find.byType(Scrollbar), findsWidgets);

    // 修前这里拿到的就是那条 FlutterError（Scrollbar 帧回调里抛的）。
    expect(tester.takeException(), isNull);
    expect(
      tabController.positions.length,
      1,
      reason: '右栏空态卡的滚动视图不该抢 tab 主滚动控制器（左栏空态才是页面主体）',
    );
    final ScrollableState leftPane = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(RefreshIndicator),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(tabController.position, same(leftPane.position));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
