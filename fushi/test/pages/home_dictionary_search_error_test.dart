import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// TODO-555 回归守卫：首页词典查词抛异常时不得永久转圈、不得永久阻塞「加载更多」。
///
/// 根因（commit 9427a386c 拆 `_search` / `_searchWithGeneration` 时丢了 try/finally）：
/// `_searchWithGeneration` 里 `await appModel.searchDictionary(...)` 之后才有唯一一处
/// `_isSearching = false`。一旦 searchDictionary 抛异常（远程网络查询 + fushidicts
/// C++ FFI 都可能抛），复位行不可达 → `_isSearching` 永久 true →
/// `_buildQueryBody` 永久显示转圈、`_loadMore` 第一句 `if (_isSearching) return`
/// 永久阻塞。
///
/// 修复在 `await` 外恢复 try/finally：finally 仅对仍是当前 generation 的请求复位
/// `_isSearching`（保留过期守卫，不污染新请求）。撤掉 finally → 本组测试转红
/// （[debugIsSearching] 恒为 true / loadMore 不再发起新查询）。
class _ErrorSearchAppModel extends AppModel {
  _ErrorSearchAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _ErrorSearchAppModelTheme
        ? theme
        : (_ErrorSearchAppModelTheme(theme)..onPreferencesLoaded()),
  );

  /// 临时把下一次 searchDictionary 置为抛异常（模拟某次网络 / FFI 失败）。
  bool failNextCall = false;

  int searchCount = 0;
  final List<String> searchedTerms = <String>[];

  /// 默认成功返回满 10 条 → _allLoaded=false，loadMore 可用。
  DictionarySearchResult _buildResult(String term) => DictionarySearchResult(
    searchTerm: term,
    entries: List<DictionaryEntry>.generate(
      10,
      (int i) => DictionaryEntry(word: '$term$i'),
    ),
    // BUG-1478：本用例要验「查词失败后 _loadMore 不被永久阻塞」，前提是结果
    // **确实还有下一页**。截断从「靠长度反推」改成显式事实后，假件必须自己说。
    headwordCount: 10,
    truncated: true,
  );

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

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
    searchCount++;
    searchedTerms.add(query.rawTerm);
    if (failNextCall) {
      failNextCall = false;
      // 模拟真实失败路径：远程网络 / FFI 抛异常。
      throw StateError('boom: dictionary lookup failed');
    }
    return _buildResult(query.rawTerm);
  }

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _ErrorSearchAppModelDict _unwiredDict = _ErrorSearchAppModelDict(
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
        _ErrorSearchAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _ErrorSearchAppModelPrefs
            ? prefsRepo
            : _ErrorSearchAppModelPrefs(prefsRepo),
      );
}

/// [_ErrorSearchAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _ErrorSearchAppModelDict extends DictionaryRepository {
  _ErrorSearchAppModelDict(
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

/// [_ErrorSearchAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _ErrorSearchAppModelPrefs extends PreferencesRepository {
  _ErrorSearchAppModelPrefs(super.base) : super.sharing();

  // 关掉自动查词：避免 onChanged 路径额外发查询，searchCount 计数确定。
  @override
  bool get autoSearchEnabled => false;

  // 结果列表 DictionaryPopupWebView 渲染依赖的字号/缩放/音频源 getter。
  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_ErrorSearchAppModel] 覆写的 [ThemeNotifier] 成员。
class _ErrorSearchAppModelTheme extends ThemeNotifier {
  _ErrorSearchAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

Widget _wrap(_ErrorSearchAppModel appModel) {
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

HomeDictionarySearchDebug _debug(WidgetTester tester) =>
    tester.state(find.byType(HomeDictionaryPage)) as HomeDictionarySearchDebug;

/// await 派发的 future 并捕获其异常（finally 在异常传播前已执行，故 await 返回 /
/// 抛出时 _isSearching 已复位）。返回捕获到的异常（无异常则 null）。
Future<Object?> _runAndCatch(
  WidgetTester tester,
  Future<void> dispatched,
) async {
  Object? caught;
  await tester.runAsync(() async {
    try {
      await dispatched;
    } catch (e) {
      caught = e;
    }
  });
  await tester.pump();
  return caught;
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
    DesktopLookupService.instance.debugReset();
  });

  testWidgets('searchDictionary throws → spinner clears, _isSearching resets, '
      'placeholder shown (no permanent spin)', (WidgetTester tester) async {
    final _ErrorSearchAppModel appModel = _ErrorSearchAppModel();

    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    appModel.failNextCall = true;
    final Future<void> dispatched = _debug(tester).debugSearch('foo');
    // 派发瞬间（尚未 drain microtask）_isSearching=true：查词进行中显示转圈。
    expect(
      _debug(tester).debugIsSearching,
      isTrue,
      reason: '派发后查询完成前应处于查词中（显示转圈）。',
    );

    final Object? caught = await _runAndCatch(tester, dispatched);

    // 异常确实从派发的 future 逃逸（未被吞掉）——根因修复只复位状态，不掩盖异常。
    expect(caught, isA<StateError>());

    // 核心断言：撤掉 finally 这里恒为 true → 红。
    expect(
      _debug(tester).debugIsSearching,
      isFalse,
      reason: 'searchDictionary 抛异常后 _isSearching 必须复位，否则永久转圈/阻塞。',
    );

    // 转圈消失、回到「无结果」占位（query body 走 placeholder 分支）。
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text(t.no_search_results), findsOneWidget);

    expect(appModel.searchCount, 1);
  });

  testWidgets('loadMore is not permanently blocked after a failed lookup', (
    WidgetTester tester,
  ) async {
    final _ErrorSearchAppModel appModel = _ErrorSearchAppModel();

    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    // 第一次成功查词：满 10 条 → _allLoaded=false，loadMore 可用。
    final Object? firstErr = await _runAndCatch(
      tester,
      _debug(tester).debugSearch('foo'),
    );
    expect(firstErr, isNull);
    expect(appModel.searchCount, 1);
    expect(_debug(tester).debugIsSearching, isFalse);

    // 让下一次（loadMore 那次）查词抛异常。
    appModel.failNextCall = true;
    final Object? loadMoreErr = await _runAndCatch(
      tester,
      _debug(tester).debugLoadMore(),
    );
    expect(loadMoreErr, isA<StateError>());
    expect(appModel.searchCount, 2, reason: 'loadMore 应已发起第二次查询。');

    // 关键：失败后 _isSearching 必须复位，否则下一次 loadMore 被 `if(_isSearching)
    // return` 永久挡死。撤掉 finally → 这里恒 true → 红。
    expect(
      _debug(tester).debugIsSearching,
      isFalse,
      reason: 'loadMore 查询失败后 _isSearching 必须复位。',
    );

    // 再次 loadMore：若未被永久阻塞，会发起第三次查询。
    final Object? thirdErr = await _runAndCatch(
      tester,
      _debug(tester).debugLoadMore(),
    );
    expect(thirdErr, isNull);
    expect(appModel.searchCount, 3, reason: '失败后 loadMore 不得被永久阻塞，应能再次发起查询。');
    expect(_debug(tester).debugIsSearching, isFalse);
  });
}
