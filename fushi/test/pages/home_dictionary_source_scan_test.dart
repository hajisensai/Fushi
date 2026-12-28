import 'package:analyzer/dart/ast/ast.dart' show Expression, MethodDeclaration;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/shaped_lookup_text_test_helpers.dart';

/// 源文本条点字 = Yomitan 式**扫描**：整句留在条上、留在搜索框里，变的只有下方那份
/// 查词结果和条上的高亮跨度。
///
/// 之前这里是「往后扫描 + 在此基础上嵌套查词」：点一个字压一张浮在字上的查词卡
/// （`_pushNestedPopup`），同一次查词裂成两个可见面——条上的高亮挪了，卡片盖在条下面
/// 另起一套结果，而页面本体那份结果还停在上一个词上；再点一个字又是一张卡。本组
/// 测试钉住改回同一份结果之后的不变量：**引擎吃后缀、条与框吃整句、栈不长高**。
class _ScanAppModel extends AppModel {
  _ScanAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _ScanAppModelTheme
        ? theme
        : (_ScanAppModelTheme(theme)..onPreferencesLoaded()),
  );

  final List<String> searchedTerms = <String>[];
  final List<int?> searchedLimits = <int?>[];

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  // 扫描查词会走朗读（与它取代的浮层路径同行为），朗读要读音频源配置，而那条读的是
  // 未初始化的 prefsRepo → 空断言炸。配一份空音频源让朗读原地无声返回，测的仍是
  // 查词状态机本身。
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
    searchedTerms.add(query.rawTerm);
    searchedLimits.add(query.maxTerms);
    return DictionarySearchResult(
      searchTerm: query.rawTerm,
      entries: List<DictionaryEntry>.generate(
        10,
        (int i) => DictionaryEntry(word: '${query.rawTerm}$i'),
      ),
      headwordCount: 10,
      truncated: true,
    );
  }

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _ScanAppModelDict _unwiredDict = _ScanAppModelDict(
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
        _ScanAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _ScanAppModelPrefs
            ? prefsRepo
            : _ScanAppModelPrefs(prefsRepo),
      );
}

/// [_ScanAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _ScanAppModelDict extends DictionaryRepository {
  _ScanAppModelDict(super.db, {super.onHistoryLoaded, super.isLowMemory});

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// [_ScanAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _ScanAppModelPrefs extends PreferencesRepository {
  _ScanAppModelPrefs(super.base) : super.sharing();

  @override
  bool get autoSearchEnabled => false;

  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_ScanAppModel] 覆写的 [ThemeNotifier] 成员。
class _ScanAppModelTheme extends ThemeNotifier {
  _ScanAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

Widget _wrap(_ScanAppModel appModel) {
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

SourceLookupTextPanel _panel(WidgetTester tester) =>
    tester.widget(find.byType(SourceLookupTextPanel));

String _searchBoxText(WidgetTester tester) {
  final FushiSearchField field = tester.widget(find.byType(FushiSearchField));
  return field.controller.text;
}

/// 派发一次查词并把 microtask 排空（假 AppModel 立即返回，无需真实时钟）。
Future<void> _settle(WidgetTester tester, [Future<void>? dispatched]) async {
  await tester.runAsync(() async {
    if (dispatched != null) await dispatched;
  });
  await tester.pump();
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

  tearDown(() {
    DesktopLookupService.instance.debugReset();
  });

  testWidgets(
    'long in-app source scrolls in its own bounded viewport; definitions keep '
    'a fixed size',
    (tester) async {
      final _ScanAppModel appModel = _ScanAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final String text = List<String>.generate(
        1600,
        (int i) => String.fromCharCode(0x4e00 + i),
      ).join();
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      await _settle(tester, _debug(tester).debugSearch(text));
      final Finder content = find.byKey(
        const ValueKey<String>('home_dictionary_content'),
      );
      final Finder sourceViewport = find.byKey(
        const ValueKey<String>('home_dictionary_source_scroll'),
      );
      final Finder scrollable = find
          .descendant(of: sourceViewport, matching: find.byType(Scrollable))
          .first;
      final ScrollableState state = tester.state<ScrollableState>(scrollable);
      final Finder webView = find.descendant(
        of: content,
        matching: find.byType(DictionaryPopupWebView),
      );
      expect(webView, findsOneWidget);
      // 结果区 = WebView 所在的 Stack（Expanded 撑满的那块固定区域）。
      final Finder definitions = find
          .ancestor(of: webView, matching: find.byType(Stack))
          .first;
      // 原文限高：视口不超过卡身的一半，长原文只能在视口里滚。
      final double viewportHeight = tester.getSize(sourceViewport).height;
      expect(viewportHeight, greaterThan(0));
      expect(
        viewportHeight,
        lessThanOrEqualTo(
          tester.getSize(content).height * kInAppSourceViewportFraction + 0.5,
        ),
      );
      expect(state.position.maxScrollExtent, greaterThan(0));
      final Rect definitionsBefore = tester.getRect(definitions);
      expect(definitionsBefore.height, greaterThan(0));
      expect(
        definitionsBefore.top,
        greaterThanOrEqualTo(tester.getRect(sourceViewport).bottom),
      );

      final int queries = appModel.searchedTerms.length;
      await scrollShapedGraphemeIntoViewport(
        tester,
        viewport: sourceViewport,
        grapheme: text[1599],
      );
      await tester.pumpAndSettle();
      expect(state.position.pixels, greaterThan(0));
      expect(
        appModel.searchedTerms.length,
        queries,
        reason: 'scrolling must not query a glyph',
      );
      // 原文在自己的视口里滚，结果区不跟着改尺寸（TODO-1152）、始终在原文视口下方。
      // （位置可随宿主收起底栏等整页布局平移，那不是本区域在逐帧 resize。）
      void expectDefinitionsStable() {
        expect(tester.getSize(definitions), definitionsBefore.size);
        expect(
          tester.getRect(definitions).top,
          greaterThanOrEqualTo(tester.getRect(sourceViewport).bottom),
        );
      }

      expectDefinitionsStable();

      await tester.tapAt(
        shapedGraphemeCenter(tester, text[1599], within: sourceViewport),
      );
      await _settle(tester);
      expect(appModel.searchedTerms.last, text.substring(1599));
      expect(_panel(tester).text, text);
      expect(_panel(tester).highlight?.start, 1599);
      expectDefinitionsStable();

      // 真实拖动手势能把原文滚回开头（原文视口一直露在结果区上方）。
      final double scrolled = state.position.pixels;
      await tester.drag(sourceViewport, const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(state.position.pixels, lessThan(scrolled));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('点源文本条的字：引擎吃「从该字起的后缀」，条上与搜索框里的整句都不动', (
    WidgetTester tester,
  ) async {
    final _ScanAppModel appModel = _ScanAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    await _settle(tester, _debug(tester).debugSearch('と言いつつ'));

    expect(_panel(tester).text, 'と言いつつ');
    expect(_searchBoxText(tester), 'と言いつつ');
    expect(_panel(tester).highlight?.start, 0, reason: '主查词的命中段锚在条首。');
    expect(appModel.searchedTerms, <String>['と言いつつ']);

    // 点第 2 个字「言」（字素簇下标 1）。
    await tester.tapAt(
      shapedGraphemeCenter(
        tester,
        '言',
        within: find.byType(SourceLookupTextPanel),
      ),
    );
    await _settle(tester);
    await _settle(tester);

    expect(appModel.searchedTerms.last, '言いつつ', reason: '扫描查词交给引擎的是从被点字起的后缀。');
    expect(
      _panel(tester).text,
      'と言いつつ',
      reason:
          '条上必须留着整句：换成后缀就把被点字左边的上下文丢了，'
          '再想点回「と」已经没得点。',
    );
    expect(_searchBoxText(tester), 'と言いつつ', reason: '搜索框是用户输入的整句，扫描查词不接管它。');
    expect(
      _panel(tester).highlight?.start,
      1,
      reason: '高亮锚在被点的那个字素簇上（Yomitan 的扫描高亮）。',
    );
    expect(
      _debug(tester).debugPopupStackShape.depth,
      0,
      reason: '扫描换的是下方那份结果，不再压一张浮在字上的查词卡。',
    );
  });

  testWidgets('扫描查词后「加载更多」加载的是眼下这份结果的查询串，不是搜索框里的整句', (
    WidgetTester tester,
  ) async {
    final _ScanAppModel appModel = _ScanAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    await _settle(tester, _debug(tester).debugSearch('と言いつつ'));
    await tester.tapAt(
      shapedGraphemeCenter(
        tester,
        '言',
        within: find.byType(SourceLookupTextPanel),
      ),
    );
    await _settle(tester);
    await _settle(tester);
    expect(appModel.searchedTerms.last, '言いつつ');

    await _settle(tester, _debug(tester).debugLoadMore());

    expect(
      appModel.searchedTerms.last,
      '言いつつ',
      reason:
          '滚到底只该要更多同一个词的词头；拿搜索框里的整句去加载更多，'
          '用户会看见结果被悄悄掉包成另一个词的。',
    );
    expect(
      appModel.searchedLimits.last,
      greaterThan(10),
      reason: '加载更多必须把词头上限调大。',
    );
    expect(
      _panel(tester).highlight?.start,
      1,
      reason: '加载更多不换源文本，也就不该把高亮弹回句首。',
    );
  });

  testWidgets('点回条首那个字：整句与搜索框仍不动，高亮回到 0', (WidgetTester tester) async {
    final _ScanAppModel appModel = _ScanAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();

    await _settle(tester, _debug(tester).debugSearch('と言いつつ'));
    await tester.tapAt(
      shapedGraphemeCenter(
        tester,
        '言',
        within: find.byType(SourceLookupTextPanel),
      ),
    );
    await _settle(tester);
    await _settle(tester);
    expect(_panel(tester).highlight?.start, 1);

    await tester.tapAt(
      shapedGraphemeCenter(
        tester,
        'と',
        within: find.byType(SourceLookupTextPanel),
      ),
    );
    await _settle(tester);
    await _settle(tester);

    expect(appModel.searchedTerms.last, 'と言いつつ');
    expect(_panel(tester).text, 'と言いつつ');
    expect(_searchBoxText(tester), 'と言いつつ');
    expect(_panel(tester).highlight?.start, 0);
    expect(_debug(tester).debugPopupStackShape.depth, 0);
  });

  test('源码守卫：源文本条的 onLookup 走主查词管线，不再压嵌套浮层', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    );
    final Expression panel = callsNamed(
      page.body('_buildSearchResultBody'),
      'SourceLookupTextPanel',
    ).single;
    final Expression lookup = namedArgumentOf(panel, 'onLookup')!;
    expect(
      countExpressions(lookup, '_lookupFromSourceStrip(query, charIndex)'),
      1,
      reason: '点字必须把查询后缀和点击下标交给主查词管线，把下方那份结果整份换掉。',
    );
    expect(
      callsNamed(panel, '_pushNestedPopup'),
      isEmpty,
      reason:
          '点字压浮层会让同一次查词裂成两个可见面：条上高亮挪了、卡片另起一套'
          '结果，而页面本体那份结果还停在上一个词上。',
    );
    // 结果卡内部选词 / 点链是另一条入口，仍然走弹窗栈——别把它一起摘了。
    final MethodDeclaration nested =
        page.declaration('_pushNestedPopup') as MethodDeclaration;
    expect(
      nested.returnType?.toSource(),
      'Future<int>',
      reason: '结果 WebView 内部取词仍需嵌套浮层。',
    );
  });
}
