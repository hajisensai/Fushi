import 'dart:async';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show Expression, FunctionBody, IfStatement;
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
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/dart_decl_ast.dart'
    show
        DartSource,
        callsNamed,
        hasStatement,
        namedArgumentOf,
        nodesOf,
        sameCode;
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';

class _ClearRaceAppModel extends AppModel {
  _ClearRaceAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _ClearRaceAppModelTheme
        ? theme
        : (_ClearRaceAppModelTheme(theme)..onPreferencesLoaded()),
  );

  final List<String> searchedTerms = <String>[];
  final Map<String, Completer<DictionarySearchResult>> _searches =
      <String, Completer<DictionarySearchResult>>{};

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
  }) {
    searchedTerms.add(query.rawTerm);
    return (_searches[query.rawTerm] ??= Completer<DictionarySearchResult>())
        .future;
  }

  void completeSearch(String searchTerm, DictionarySearchResult result) {
    final Completer<DictionarySearchResult>? completer = _searches[searchTerm];
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _ClearRaceAppModelPrefs
            ? prefsRepo
            : _ClearRaceAppModelPrefs(prefsRepo),
      );

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _ClearRaceAppModelDict _unwiredDict = _ClearRaceAppModelDict(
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
        _ClearRaceAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

/// [_ClearRaceAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _ClearRaceAppModelPrefs extends PreferencesRepository {
  _ClearRaceAppModelPrefs(super.base) : super.sharing();

  @override
  bool get autoSearchEnabled => false;

  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_ClearRaceAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _ClearRaceAppModelDict extends DictionaryRepository {
  _ClearRaceAppModelDict(super.db, {super.onHistoryLoaded, super.isLowMemory});

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// [_ClearRaceAppModel] 覆写的 [ThemeNotifier] 成员。
class _ClearRaceAppModelTheme extends ThemeNotifier {
  _ClearRaceAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

Widget _wrapHomeDictionary(_ClearRaceAppModel appModel) {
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

DictionarySearchResult _resultWithEntry(String searchTerm, String word) {
  return DictionarySearchResult(
    searchTerm: searchTerm,
    entries: <DictionaryEntry>[
      DictionaryEntry(
        dictionaryName: 'Test',
        word: word,
        reading: word,
        meaning: '["stale"]',
      ),
    ],
  );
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

  String read(String path) => File(path).readAsStringSync();

  test('home dictionary submitted lookup keeps the search field focused', () {
    final String src = read(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    );

    expect(
      src,
      isNot(contains('void _submitSearch(String query)')),
      reason:
          'Home dictionary lookup is intentionally an input-mode flow: '
          'mobile should keep the keyboard/search field open and desktop '
          'typing should stay in the search box after lookup.',
    );

    final String searchHeader = DartSource(
      src,
    ).bodyCode('_buildSearchHeader', owner: '_HomeDictionaryPageState');
    expect(searchHeader, contains('onSubmitted: _search'));
  });

  test('back while a dictionary query is active clears the query directly', () {
    final DartSource dictAst = DartSource.library(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    );
    final FunctionBody buildPageFor = dictAst.body(
      '_buildPageFor',
      owner: '_HomeDictionaryPageState',
    );
    final List<Expression> popScopes = callsNamed(
      buildPageFor,
      'SectionPopScope',
    );
    expect(
      popScopes,
      hasLength(1),
      reason: '_buildPageFor 应恰有一处 SectionPopScope',
    );
    final Expression? onPop = namedArgumentOf(popScopes.single, 'onIntercept');
    expect(onPop, isNotNull, reason: 'SectionPopScope 必须提供 onIntercept');
    final String onPopCode = dictAst.code(onPop!);

    expect(
      onPopCode,
      isNot(contains('else if (_searchFocusNode.hasFocus)')),
      reason:
          'Home dictionary result state keeps search input focused; back '
          'from an active query should clear the query instead of only '
          'leaving input mode.',
    );
    final List<IfStatement> clearBranches = <IfStatement>[
      for (final IfStatement stmt in nodesOf<IfStatement>(onPop))
        if (sameCode(stmt.expression.toSource(), '_hasActiveQuery')) stmt,
    ];
    expect(
      clearBranches,
      hasLength(1),
      reason: 'SectionPopScope 回调里应恰有一条 _hasActiveQuery 分支',
    );
    expect(
      hasStatement(clearBranches.single.thenStatement, '_clearSearch();'),
      isTrue,
      reason: '_hasActiveQuery 分支必须直接调用 _clearSearch();',
    );
  });

  test('home dictionary result pull release clears the search query', () {
    final DartSource dictAst = DartSource.library(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    );
    final String webViewSrc = read(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    );

    expect(
      dictAst.declarationCode(
        '_clearSearch',
        owner: '_HomeDictionaryPageState',
      ),
      contains('void _clearSearch()'),
      reason:
          'The page can still clear from explicit second back/navigation '
          'paths.',
    );

    final String resultBody = dictAst.bodyCode(
      '_buildSearchResultBody',
      owner: '_HomeDictionaryPageState',
    );

    expect(
      resultBody,
      contains('onTopPullReleased: _clearSearchFromResultPull'),
    );

    final String clearFromPull = dictAst.bodyCode(
      '_clearSearchFromResultPull',
      owner: '_HomeDictionaryPageState',
    );
    // TODO-931：常驻热槽使 entries 永不空，pull-clear 判据改用 hasVisiblePopup（隐藏热槽不算）。
    // 共用查词宿主（design-shared-lookup-webview）：只看本页自己的会话。
    expect(
      clearFromPull,
      contains('_hasVisiblePopup || (_ownsPopup && _popup.isSearchingUi)'),
    );
    expect(clearFromPull, contains('_clearSearch();'));

    expect(webViewSrc, contains('final VoidCallback? onTopPullReleased;'));
    expect(webViewSrc, contains('PopupBridge.topPullReleased => ('));
    // TODO-854 M1a-2：下滑关闭 JS 收口到 kPopupTopPullReleaseJs（桌面 in-app 弹窗 +
    // Windows 全局查词覆盖窗共用）。WebView 仍注入该脚本（_topPullReleaseJs ＝
    // kPopupTopPullReleaseJs），脚本本身回调 topPullReleased——保护意图不变，只是
    // 真相源搬到了共享常量。
    expect(webViewSrc, contains('_topPullReleaseJs = kPopupTopPullReleaseJs'));
    expect(
      webViewSrc,
      contains('evaluateJavascript(source: _topPullReleaseJs)'),
    );
    final String swipeJsSrc = read(
      'lib/src/reader/popup_swipe_close_script.dart',
    );
    expect(
      swipeJsSrc,
      contains("callHandler('topPullReleased', kind)"),
      reason:
          'The real definition WebView must report a top pull release; '
          'an outer Flutter scroll wrapper would not reliably receive WebView '
          'touch drags.',
    );
    // TODO-931：外点遮罩同样改用 _hasVisiblePopup（隐藏热槽不该挂遮罩）。
    // BUG-1327：判据收口到 shouldShowLookupDismissBarrier，并额外接对话框门控
    // （对话框期间浮层挂在根 Overlay 会把落在对话框上的点击吃掉）。原意图不变：
    // 遮罩只为「可见弹窗 / 搜索中」而挂，不是结果区的通用手势捕手。
    final String popupLayers = dictAst.bodyCode(
      'buildSharedLookupPopupLayers',
      owner: '_HomeDictionaryPageState',
    );
    expect(
      popupLayers,
      contains('shouldShowLookupDismissBarrier('),
      reason:
          'The outside-tap shield should exist only for visible popup state, '
          'not as a general result-body gesture catcher.',
    );
    expect(popupLayers, contains('hasVisiblePopup: _hasVisiblePopup'));
    expect(popupLayers, contains('isSearching: _popup.isSearchingUi'));
    expect(
      popupLayers,
      contains('hiddenByDialog: lookupPopupHiddenByDialog'),
      reason: 'BUG-1327：对话框打开期间必须连遮罩一起撤，否则对话框点不动且一点就关栈。',
    );
  });

  test('home dictionary search field exposes a focused clear affordance', () {
    final DartSource dictAst = DartSource.library(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    );

    final String searchHeader = dictAst.bodyCode(
      '_buildSearchHeader',
      owner: '_HomeDictionaryPageState',
    );

    expect(
      searchHeader,
      contains("'home_dictionary_search_clear_button'"),
      reason:
          'TODO-510 needs a stable X clear button on the home dictionary '
          'search field when text is present.',
    );
    expect(searchHeader, contains('onClear: _clearSearch'));

    final String clearSearch = dictAst.bodyCode(
      '_clearSearch',
      owner: '_HomeDictionaryPageState',
    );
    final String resetQuery = dictAst.bodyCode(
      '_resetQuery',
      owner: '_HomeDictionaryPageState',
    );

    expect(clearSearch, contains('_resetQuery();'));
    expect(resetQuery, contains('_debounceTimer?.cancel();'));
    expect(resetQuery, contains('_controller.clear();'));
    expect(resetQuery, contains('_result = null;'));
    // BUG-2687：聚焦走 _focusSearchField（没焦点就聚焦、有焦点就再要一次键盘），
    // 光 requestFocus 在焦点已在框里时是空操作，键盘收起后就弹不回来。
    expect(clearSearch, contains('_focusSearchField();'));
    expect(
      clearSearch,
      isNot(contains('_searchFocusNode.unfocus()')),
      reason:
          'Clearing text is still input mode; focus should stay in the '
          'search box where possible.',
    );
    expect(
      resetQuery,
      isNot(contains('_searchFocusNode.unfocus()')),
      reason:
          'Clearing text is still input mode; focus should stay in the '
          'search box where possible.',
    );
  });

  testWidgets('clearing invalidates an in-flight search result', (
    WidgetTester tester,
  ) async {
    final _ClearRaceAppModel appModel = _ClearRaceAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final Finder searchField = find.byKey(
      const ValueKey<String>('home_dictionary_search_field'),
    );
    final Finder clearButton = find.byKey(
      const ValueKey<String>('home_dictionary_search_clear_button'),
    );
    final Finder resultEvidence = find.byKey(
      const ValueKey<String>('home_dictionary_result_evidence'),
    );

    await tester.pumpWidget(_wrapHomeDictionary(appModel));
    await tester.pump();

    await tester.tap(searchField);
    await tester.enterText(searchField, 'old');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();

    expect(appModel.searchedTerms, <String>['old']);
    expect(clearButton, findsOneWidget);

    await tester.tap(clearButton);
    await tester.pump();

    expect(clearButton, findsNothing);
    expect(resultEvidence, findsNothing);

    appModel.completeSearch('old', _resultWithEntry('old', 'old-result'));
    await tester.pump();

    expect(
      resultEvidence,
      findsNothing,
      reason: 'A search completed after clear must not write stale _result.',
    );

    await tester.tap(searchField);
    await tester.enterText(searchField, 'new');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();

    expect(appModel.searchedTerms, <String>['old', 'new']);
    expect(
      resultEvidence,
      findsNothing,
      reason:
          'Starting a fresh lookup after clear must not show the old result '
          'while the new Future is still pending.',
    );

    appModel.completeSearch('new', DictionarySearchResult(searchTerm: 'new'));
    await tester.pump();
  });
}
