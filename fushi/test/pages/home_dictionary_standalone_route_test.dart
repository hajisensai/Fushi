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
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// 「功能模块 → 查词」关掉后 [HomeTab.dictionaries] 从底栏消失，`_selectTab` 会拒绝
/// 切到它。查词是全局能力（桌面查词热键 / 悬浮字幕点词 / 剪贴板 mainTab 分区 / 浏览器
/// 扩展回流都指向它），所以 HomePage 的 `_revealDictionary` 在这种情况下改推一个独立
/// 路由来承载**同一个** [HomeDictionaryPage]（`_StandaloneDictionaryRoute`）。
///
/// 本测试钉那条承载面的两个契约：
/// - 推成路由时页头出现返回箭头，且按下真的把这层路由 pop 掉（tab 承载时没有路由栈，
///   不得画返回箭头）；
/// - 路由挂载同样消费挂载前已排入的 [DesktopLookupService.pendingText] —— 这正是
///   「按热键 → 窗口弹到前台 → 什么也不显示、pending 永远挂着」那条坏路径的判据。
class _StandaloneRouteAppModel extends AppModel {
  _StandaloneRouteAppModel() : super(testPlatformServices()) {
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _StandaloneRouteAppModelTheme
        ? theme
        : (_StandaloneRouteAppModelTheme(theme)..onPreferencesLoaded()),
  );

  final List<String> searchedTerms = <String>[];

  @override
  int get maximumTerms => 10;

  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    searchedTerms.add(query.rawTerm);
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _StandaloneRouteAppModelDict _unwiredDict =
      _StandaloneRouteAppModelDict(unwiredTestDatabase());

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _StandaloneRouteAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

/// [_StandaloneRouteAppModel] 覆写的 [ThemeNotifier] 成员。
class _StandaloneRouteAppModelTheme extends ThemeNotifier {
  _StandaloneRouteAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

/// [_StandaloneRouteAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _StandaloneRouteAppModelDict extends DictionaryRepository {
  _StandaloneRouteAppModelDict(
    super.db, {
    super.onHistoryLoaded,
    super.isLowMemory,
  });

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// 首屏是一个「别的页面」，用它来验证 pop 之后真的退回来了（等价于用户在阅读器 /
/// 视频页按查词热键后再返回）。
Widget _wrap(_StandaloneRouteAppModel appModel) {
  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: appModel.navigatorKey,
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: const Scaffold(body: Center(child: Text('origin-page'))),
      ),
    ),
  );
}

/// 与 `_HomePageState._revealDictionary` 的隐藏分支同构：推一层 Scaffold 包住
/// 带返回箭头的 [HomeDictionaryPage]。
Future<void> _pushStandaloneLookup(
  WidgetTester tester,
  _StandaloneRouteAppModel appModel,
) async {
  appModel.navigatorKey.currentState!.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => const Scaffold(
        body: SafeArea(child: HomeDictionaryPage(showBackButton: true)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    DesktopLookupService.instance.debugReset();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    DesktopLookupService.instance.debugReset();
  });

  void mockWindowManager(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (MethodCall call) {
        if (call.method == 'isFocused') return Future<bool>.value(true);
        return Future<void>.value();
      },
    );
  }

  testWidgets('查词 tab 隐藏时推成独立路由：仍消费挂载前排入的 pending 并发起查询', (
    WidgetTester tester,
  ) async {
    final _StandaloneRouteAppModel appModel = _StandaloneRouteAppModel();
    mockWindowManager(tester);

    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    // 热键 / 悬浮字幕点词先把待查词排进 pending，再请求打开查词面。
    DesktopLookupService.instance.triggerLookup(' hotkeyword ');
    expect(DesktopLookupService.instance.pendingText, 'hotkeyword');

    await _pushStandaloneLookup(tester, appModel);
    await tester.pump();

    expect(
      DesktopLookupService.instance.pendingText,
      isNull,
      reason:
          '独立路由承载的查词页必须与 tab 承载一样消费已排入的 pending；'
          '否则用户按热键只会看到窗口弹到前台却什么都不显示。',
    );
    expect(appModel.searchedTerms, <String>[
      'hotkeyword',
    ], reason: '查词 tab 被「功能模块」隐藏，隐藏的是导航项而不是查词能力。');
  });

  testWidgets('独立路由承载时页头有返回箭头，按下退回来源页', (WidgetTester tester) async {
    final _StandaloneRouteAppModel appModel = _StandaloneRouteAppModel();
    mockWindowManager(tester);

    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();
    expect(find.text('origin-page'), findsOneWidget);

    await _pushStandaloneLookup(tester, appModel);

    final Finder back = find.byKey(
      const ValueKey<String>('home-dictionary-route-back'),
    );
    expect(back, findsOneWidget, reason: '推成路由的查词页必须给得出返回路径。');

    await tester.tap(back);
    // pop 走 PopScope 的异步判据 + 反向过渡动画，需要跑完微任务再推完整个动画。
    await tester.pumpAndSettle();

    expect(
      find.byType(HomeDictionaryPage),
      findsNothing,
      reason: '返回箭头必须真的 pop 掉这层路由。',
    );
    expect(find.text('origin-page'), findsOneWidget);
  });

  testWidgets('tab 承载（showBackButton 默认 false）不画返回箭头', (
    WidgetTester tester,
  ) async {
    final _StandaloneRouteAppModel appModel = _StandaloneRouteAppModel();
    mockWindowManager(tester);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: appModel.navigatorKey,
            builder: (BuildContext context, Widget? child) =>
                child ?? const SizedBox.shrink(),
            home: const Scaffold(body: HomeDictionaryPage()),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('home-dictionary-route-back')),
      findsNothing,
      reason: '切 tab 不产生路由栈，画返回箭头没有可返回的目标。',
    );
  });

  Future<void> pumpTabHosted(
    WidgetTester tester,
    _StandaloneRouteAppModel appModel,
    Size size,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: appModel.navigatorKey,
            home: const Scaffold(body: HomeDictionaryPage()),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  const ValueKey<String> searchRowClear = ValueKey<String>(
    'home_dictionary_search_row_clear',
  );

  testWidgets('MD3 窄屏 tab 承载不画「查词」页头，清空历史并进搜索栏一行', (WidgetTester tester) async {
    final _StandaloneRouteAppModel appModel = _StandaloneRouteAppModel();
    mockWindowManager(tester);

    await pumpTabHosted(tester, appModel, const Size(400, 800));

    expect(
      find.text(t.nav_lookup),
      findsNothing,
      reason: '底栏已标明查词，窄屏再顶一行同名大标题只是占地方。',
    );
    expect(
      find.byKey(searchRowClear),
      findsOneWidget,
      reason: '页头收掉后清空历史不能跟着丢。',
    );
  });

  testWidgets('MD3 非窄屏 tab 承载保留页头', (WidgetTester tester) async {
    final _StandaloneRouteAppModel appModel = _StandaloneRouteAppModel();
    mockWindowManager(tester);

    await pumpTabHosted(tester, appModel, const Size(800, 900));

    expect(find.text(t.nav_lookup), findsOneWidget);
    expect(find.byKey(searchRowClear), findsNothing);
  });

  testWidgets('窄屏独立路由仍保留页头与返回箭头', (WidgetTester tester) async {
    final _StandaloneRouteAppModel appModel = _StandaloneRouteAppModel();
    mockWindowManager(tester);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();
    await _pushStandaloneLookup(tester, appModel);

    expect(
      find.byKey(const ValueKey<String>('home-dictionary-route-back')),
      findsOneWidget,
      reason: '独立路由的返回键在页头里，是唯一出口，窄屏也不能藏。',
    );
  });
}
