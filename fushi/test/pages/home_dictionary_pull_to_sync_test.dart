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

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

/// 词典页「下拉 = 手动同步」的手势可达性测试。
///
/// 词典页原本**完全没有**下拉刷新：主体要么是查词结果 WebView，要么是 `Center` 包的
/// 空态，要么是历史 `ListView`。后两者加 [RefreshIndicator] 时有个容易翻车的点 ——
/// RefreshIndicator 只对**真实可滚动的**后代生效：裸 `Center` 没有 Scrollable，历史只
/// 有一两条时默认 physics 也不可滚，两种情况下手势会被静默吞掉（widget 树里有
/// RefreshIndicator，下拉却毫无反应）。所以这里不只断言「有 RefreshIndicator」，还断言
/// 它下面挂着能响应下拉的 Scrollable。
class _PullSyncAppModel extends AppModel {
  _PullSyncAppModel({required this.history}) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _PullSyncAppModelTheme
        ? theme
        : (_PullSyncAppModelTheme(theme)..onPreferencesLoaded()),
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

  late final _PullSyncAppModelDict _unwiredDict = _PullSyncAppModelDict(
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
        _PullSyncAppModelDict(
          db,
          this,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _PullSyncAppModelPrefs
            ? prefsRepo
            : _PullSyncAppModelPrefs(prefsRepo),
      );
}

/// [_PullSyncAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _PullSyncAppModelDict extends DictionaryRepository {
  _PullSyncAppModelDict(
    super.db,
    this._app, {
    super.onHistoryLoaded,
    super.isLowMemory,
  });

  final _PullSyncAppModel _app;

  @override
  List<DictionarySearchResult> get dictionaryHistory => _app.history;

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// [_PullSyncAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _PullSyncAppModelPrefs extends PreferencesRepository {
  _PullSyncAppModelPrefs(super.base) : super.sharing();

  @override
  bool get autoSearchEnabled => false;

  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_PullSyncAppModel] 覆写的 [ThemeNotifier] 成员。
class _PullSyncAppModelTheme extends ThemeNotifier {
  _PullSyncAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

Widget _wrap(_PullSyncAppModel appModel) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      platformServicesProvider.overrideWithValue(testPlatformServices()),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: appModel.navigatorKey,
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: const Scaffold(body: HomeDictionaryPage()),
      ),
    ),
  );
}

DictionarySearchResult _result(String term) => DictionarySearchResult(
  searchTerm: term,
  entries: <DictionaryEntry>[
    DictionaryEntry(
      dictionaryName: 'Test',
      word: term,
      reading: term,
      meaning: '["x"]',
    ),
  ],
);

/// RefreshIndicator 下面挂着的、真正会响应下拉的 Scrollable 的 physics。
ScrollPhysics? _refreshablePhysics(WidgetTester tester) {
  final Finder scrollable = find.descendant(
    of: find.byType(RefreshIndicator),
    matching: find.byType(Scrollable),
  );
  if (scrollable.evaluate().isEmpty) return null;
  return tester.widget<Scrollable>(scrollable.first).physics;
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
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

  testWidgets('空历史（空态）也能下拉同步：Center 被撑成可滚动视口', (WidgetTester tester) async {
    final _PullSyncAppModel appModel = _PullSyncAppModel(
      history: <DictionarySearchResult>[],
    );
    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    expect(find.byType(RefreshIndicator), findsOneWidget);
    final ScrollPhysics? physics = _refreshablePhysics(tester);
    expect(
      physics,
      isNotNull,
      reason: '空态若还是裸 Center，RefreshIndicator 找不到 Scrollable，下拉手势被静默吞掉',
    );
    expect(
      physics,
      isA<AlwaysScrollableScrollPhysics>(),
      reason: '内容不满一屏时必须仍能下拉，否则空态永远同步不了',
    );
  });

  testWidgets('历史列表能下拉同步，且只有一条时也可滚', (WidgetTester tester) async {
    final _PullSyncAppModel appModel = _PullSyncAppModel(
      history: <DictionarySearchResult>[_result('猫')],
    );
    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(
      _refreshablePhysics(tester),
      isA<AlwaysScrollableScrollPhysics>(),
      reason: '历史只有一条时 ListView 默认不可滚，下拉同步会吃不到手势',
    );
  });

  testWidgets('下拉真的能拉出刷新指示器（手势没被吞）', (WidgetTester tester) async {
    final _PullSyncAppModel appModel = _PullSyncAppModel(
      history: <DictionarySearchResult>[_result('猫')],
    );
    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    // 从列表区域往下拖，RefreshIndicator 应当露出进度圈。用 fling 之外的持续拖拽，
    // 避免依赖 fling 速度阈值。
    final TestGesture gesture = await tester.startGesture(
      // 重设计外壳下历史是色块网格（CustomScrollView），不再是 ListView：
      // 从 RefreshIndicator 下真正响应下拉的那个 Scrollable 起手。
      tester.getCenter(
        find
            .descendant(
              of: find.byType(RefreshIndicator),
              matching: find.byType(Scrollable),
            )
            .first,
      ),
    );
    await gesture.moveBy(const Offset(0, 250));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.byType(RefreshProgressIndicator),
      findsOneWidget,
      reason: '下拉没能拉出指示器 —— 手势被吞了',
    );

    // 松手后让指示器回弹收尾，避免 pending timer 泄漏到下一个用例。
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
