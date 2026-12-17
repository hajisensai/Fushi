import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';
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

/// 反馈 3D-JH966Kr / cczhbM7ZOI（设计第 9 项）：查词页两个开关 + 收起键盘按钮。
///
/// - 「结果顶部下拉清空查询」关掉后，结果 WebView 上报的顶部下拉不再清空查询；
/// - 「进入查词页自动聚焦搜索框」关掉后，导航点进查词（clearQuery 请求）只清空、
///   不把焦点送进搜索框（移动端就不弹键盘）；
/// - 移动端软键盘弹着时，搜索栏尾部有一枚「收起键盘」，点了只收键盘。
///
/// 两个开关默认开 = 原行为，默认分支各有一条断言钉住。
class _TogglesAppModel extends AppModel {
  _TogglesAppModel({required this.pullToClear, required this.autoShowKeyboard})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _TogglesAppModelTheme
        ? theme
        : (_TogglesAppModelTheme(theme)..onPreferencesLoaded()),
  );

  final bool pullToClear;
  final bool autoShowKeyboard;

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  // 查到结果会自动朗读（autoReadOnLookup 默认开）：替身没有偏好仓库，给空音源。
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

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
    return DictionarySearchResult(
      searchTerm: query.rawTerm,
      entries: <DictionaryEntry>[
        DictionaryEntry(
          dictionaryName: 'Test',
          word: query.rawTerm,
          reading: query.rawTerm,
          meaning: '["m"]',
        ),
      ],
    );
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TogglesAppModelPrefs
            ? prefsRepo
            : _TogglesAppModelPrefs(prefsRepo, this),
      );

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _TogglesAppModelDict _unwiredDict = _TogglesAppModelDict(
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
        _TogglesAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

/// [_TogglesAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _TogglesAppModelPrefs extends PreferencesRepository {
  _TogglesAppModelPrefs(super.base, this._app) : super.sharing();

  final _TogglesAppModel _app;

  @override
  bool get lookupPagePullToClear => _app.pullToClear;

  @override
  bool get lookupPageAutoShowKeyboard => _app.autoShowKeyboard;

  @override
  bool get autoSearchEnabled => false;

  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_TogglesAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _TogglesAppModelDict extends DictionaryRepository {
  _TogglesAppModelDict(super.db, {super.onHistoryLoaded, super.isLowMemory});

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// [_TogglesAppModel] 覆写的 [ThemeNotifier] 成员。
class _TogglesAppModelTheme extends ThemeNotifier {
  _TogglesAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

Widget _wrap(
  _TogglesAppModel appModel, {
  ValueNotifier<DictionaryFocusRequest?>? focusSignal,
}) {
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
        home: Scaffold(body: HomeDictionaryPage(focusSignal: focusSignal)),
      ),
    ),
  );
}

final Finder _searchField = find.byKey(
  const ValueKey<String>('home_dictionary_search_field'),
);
final Finder _resultEvidence = find.byKey(
  const ValueKey<String>('home_dictionary_result_evidence'),
);
final Finder _hideKeyboardButton = find.byKey(
  const ValueKey<String>('home_dictionary_hide_keyboard_button'),
);

bool _searchFieldFocused(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(of: _searchField, matching: find.byType(EditableText)),
    )
    .focusNode
    .hasFocus;

String _searchFieldText(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(of: _searchField, matching: find.byType(EditableText)),
    )
    .controller
    .text;

Future<void> _searchFor(WidgetTester tester, String term) async {
  await tester.tap(_searchField);
  await tester.enterText(_searchField, term);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await tester.pump();
}

/// 结果 WebView 里的 JS 识别到顶部下拉后经 `topPullReleased` 桥回调的就是这个
/// 回调——直接调它等价于真实手势落地（JS 本身由别的守卫钉住）。
void _releaseTopPull(WidgetTester tester) {
  final DictionaryPopupWebView webView = tester.widget<DictionaryPopupWebView>(
    find.byType(DictionaryPopupWebView).first,
  );
  webView.host.layout!.onTopPullReleased!.call();
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(installFakeInAppWebViewPlatform);

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    DesktopLookupService.instance.debugReset();
  });

  tearDown(DesktopLookupService.instance.debugReset);

  group('结果顶部下拉清空查询', () {
    testWidgets('默认开：顶部下拉清空查询（原行为）', (WidgetTester tester) async {
      final _TogglesAppModel appModel = _TogglesAppModel(
        pullToClear: true,
        autoShowKeyboard: true,
      );
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      await _searchFor(tester, 'word');
      expect(_resultEvidence, findsOneWidget);

      _releaseTopPull(tester);
      await tester.pump();

      expect(_resultEvidence, findsNothing);
      expect(_searchFieldText(tester), isEmpty);
    });

    testWidgets('关掉后：顶部下拉不清空，结果原样留着', (WidgetTester tester) async {
      final _TogglesAppModel appModel = _TogglesAppModel(
        pullToClear: false,
        autoShowKeyboard: true,
      );
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      await _searchFor(tester, 'word');
      expect(_resultEvidence, findsOneWidget);

      _releaseTopPull(tester);
      await tester.pump();

      expect(_resultEvidence, findsOneWidget);
      expect(_searchFieldText(tester), 'word');
    });
  });

  group('进入查词页自动聚焦搜索框', () {
    Future<void> enterFromNav(
      WidgetTester tester,
      _TogglesAppModel appModel,
    ) async {
      final ValueNotifier<DictionaryFocusRequest?> signal =
          ValueNotifier<DictionaryFocusRequest?>(null);
      addTearDown(signal.dispose);
      await tester.pumpWidget(_wrap(appModel, focusSignal: signal));
      await tester.pump();
      await _searchFor(tester, 'word');
      // 用户已经离开搜索框（例如点过结果、或系统收了键盘并交出焦点）。
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      expect(_searchFieldFocused(tester), isFalse);

      // 底栏 / rail 再点「查词」= HomePage._selectTabFromNav 发的 clearQuery 请求。
      signal.value = const DictionaryFocusRequest(
        DictionaryFocusIntent.clearQuery,
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('默认开：点进查词清空查询并聚焦搜索框（BUG-2687 原行为）', (
      WidgetTester tester,
    ) async {
      await enterFromNav(
        tester,
        _TogglesAppModel(pullToClear: true, autoShowKeyboard: true),
      );
      expect(_searchFieldText(tester), isEmpty);
      expect(_searchFieldFocused(tester), isTrue);
    });

    testWidgets('关掉后：点进查词只清空，不把焦点送进搜索框（不弹键盘）', (WidgetTester tester) async {
      await enterFromNav(
        tester,
        _TogglesAppModel(pullToClear: true, autoShowKeyboard: false),
      );
      expect(_searchFieldText(tester), isEmpty);
      expect(_searchFieldFocused(tester), isFalse);
    });

    testWidgets('关掉后：显式「聚焦搜索框」热键（keepQuery）照常聚焦', (WidgetTester tester) async {
      final ValueNotifier<DictionaryFocusRequest?> signal =
          ValueNotifier<DictionaryFocusRequest?>(null);
      addTearDown(signal.dispose);
      await tester.pumpWidget(
        _wrap(
          _TogglesAppModel(pullToClear: true, autoShowKeyboard: false),
          focusSignal: signal,
        ),
      );
      await tester.pump();
      expect(_searchFieldFocused(tester), isFalse);

      signal.value = const DictionaryFocusRequest(
        DictionaryFocusIntent.keepQuery,
      );
      await tester.pump();
      await tester.pump();
      expect(_searchFieldFocused(tester), isTrue);
    });
  });

  group('收起键盘按钮', () {
    testWidgets('移动端键盘弹着时出现，点了只收键盘、焦点留在框里', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          _wrap(_TogglesAppModel(pullToClear: true, autoShowKeyboard: true)),
        );
        await tester.pump();
        expect(_hideKeyboardButton, findsNothing);

        await tester.tap(_searchField);
        await tester.pump();
        // 焦点在、键盘没弹（viewInsets 为 0）：不出按钮。
        expect(_hideKeyboardButton, findsNothing);

        // 软键盘弹起 = 窗口底部 viewInsets > 0（didChangeMetrics）。
        tester.view.viewInsets = const FakeViewPadding(bottom: 600);
        await tester.pump();
        expect(_hideKeyboardButton, findsOneWidget);

        tester.testTextInput.log.clear();
        await tester.tap(_hideKeyboardButton);
        await tester.pump();
        expect(
          tester.testTextInput.log.map((MethodCall call) => call.method),
          contains('TextInput.hide'),
        );
        expect(_searchFieldFocused(tester), isTrue);

        // 键盘收下去（viewInsets 回 0）按钮随之消失。
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump();
        expect(_hideKeyboardButton, findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // BUG-4930（反馈 r3wf1i68Qn）：有查询时 canPop=false，本页登记了系统返回；
    // 键盘弹着时导航栏的收键盘 ﹀ 被当成返回分发进来，此前直接清空查询。
    testWidgets('键盘弹着时系统返回只收键盘，查询与结果保留', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          _wrap(_TogglesAppModel(pullToClear: true, autoShowKeyboard: true)),
        );
        await tester.pump();
        await _searchFor(tester, 'word');
        expect(_resultEvidence, findsOneWidget);
        await tester.tap(_searchField);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: 600);
        await tester.pump();

        tester.testTextInput.log.clear();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump();

        expect(
          tester.testTextInput.log.map((MethodCall call) => call.method),
          contains('TextInput.hide'),
        );
        expect(_searchFieldText(tester), 'word');
        expect(_resultEvidence, findsOneWidget);
        expect(_searchFieldFocused(tester), isTrue);

        // 键盘收下去后再按返回：恢复原行为，清空查询。
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump();
        expect(_searchFieldText(tester), isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('桌面没有软键盘：不出按钮', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          _wrap(_TogglesAppModel(pullToClear: true, autoShowKeyboard: true)),
        );
        await tester.pump();
        await tester.tap(_searchField);
        tester.view.viewInsets = const FakeViewPadding(bottom: 600);
        await tester.pump();
        expect(_hideKeyboardButton, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
