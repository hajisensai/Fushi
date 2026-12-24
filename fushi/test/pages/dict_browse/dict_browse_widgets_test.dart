import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_outline.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_dictionary_settings.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_reader.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_group.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_search_bar.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_results.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/memory_prefs.dart';
import 'fake_dict_browse_engine.dart';

/// 阅读区宿主替身：不起 WebView，画一行「呈现 + 记录」文字，链接 / 划词由用例直接调。
class _FakeReaderHost implements DictBrowseReaderHost {
  final List<String> lookedUp = <String>[];
  final List<String> scrolledTo = <String>[];
  int mined = 0;
  void Function(String href, String text, Rect rect)? lastOnEntryLink;
  DictionaryArticlePresentation? lastArticle;
  ValueChanged<int>? lastOnSwipe;
  VoidCallback? lastOnRendered;

  @override
  DictBrowseArticleSurface createArticleSurface() => _FakeArticleSurface(this);
}

class _FakeArticleSurface implements DictBrowseArticleSurface {
  _FakeArticleSurface(this.host);

  final _FakeReaderHost host;

  @override
  Widget build({
    required DictionarySearchResult result,
    required DictionaryArticlePresentation article,
    required void Function(String href, String text, Rect localRect)
    onEntryLink,
    required VoidCallback onRendered,
    ValueChanged<int>? onSwipe,
  }) {
    host.lastOnEntryLink = onEntryLink;
    host.lastOnSwipe = onSwipe;
    host.lastOnRendered = onRendered;
    host.lastArticle = article;
    return Text(
      'article:${article.dictionary}:${article.vertical}:'
      '${result.entries.map((DictionaryEntry e) => e.meaning).join("|")}',
      key: const ValueKey<String>('fake_article'),
    );
  }

  @override
  void lookupLinkText(String text, Rect localRect) => host.lookedUp.add(text);

  @override
  void scrollToAnchor(String anchor) => host.scrolledTo.add(anchor);

  @override
  Future<void> mineFirstVisibleEntry() async => host.mined++;
}

const List<DictBrowseDictionary> _group = <DictBrowseDictionary>[
  DictBrowseDictionary(name: 'DAIJIRIN', displayName: '大辞林', language: 'ja'),
  DictBrowseDictionary(name: 'KOUJIEN', displayName: '広辞苑', language: 'ja'),
];

FakeDictBrowseEngine _engine() => FakeDictBrowseEngine(<String, List<String>>{
  'DAIJIRIN': <String>['きか', 'きく', 'きく【菊】', 'きけ'],
  'KOUJIEN': <String>['きく', 'きこう'],
});

Widget _app(Widget child, {Size size = const Size(1280, 800)}) =>
    TranslationProvider(
      child: MediaQuery(
        data: MediaQueryData(size: size),
        child: MaterialApp(home: Scaffold(body: child)),
      ),
    );

/// 用内存引擎造会话：词典组固定为 [_group]（生产按查词可见词典派生）。
DictBrowseSession _session(
  PreferencesRepository prefs,
  FakeDictBrowseEngine engine,
) {
  final DictBrowseSession s = DictBrowseSession(
    prefs: prefs,
    dictionaries: () => const <Dictionary>[],
    selection: () => DictionarySelection.nothingHidden,
    engine: engine,
  );
  return s;
}

/// 带两本 MDX 词典的会话（词典组真按 [DictBrowseGroups] 派生）。
DictBrowseSession _mdxSession(
  PreferencesRepository prefs,
  FakeDictBrowseEngine engine, {
  Listenable? refreshOn,
}) => DictBrowseSession(
  prefs: prefs,
  dictionaries: () => <Dictionary>[
    Dictionary(name: 'DAIJIRIN', formatKey: 'yomichan', order: 0),
    Dictionary(name: 'KOUJIEN', formatKey: 'yomichan', order: 1),
  ],
  selection: () => DictionarySelection.nothingHidden,
  engine: engine,
  refreshOn: <Listenable>[?refreshOn],
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  testWidgets('检索栏：候选按词典分组，组头带词典名与计数，点行打开阅读', (WidgetTester tester) async {
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await c.refreshGroup();
    String? opened;
    await tester.pumpWidget(
      _app(
        DictBrowseSearchPane(
          controller: c,
          onOpen: (String d, HeadwordRow k) => opened = '$d/${k.key}',
        ),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('dict_browse_search_field')),
      'きく',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_group:DAIJIRIN')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('dict_browse_group:KOUJIEN')),
      findsOneWidget,
    );
    expect(find.text('大辞林'), findsOneWidget);
    expect(find.text('2'), findsOneWidget, reason: '大辞林两条');
    expect(find.text('1'), findsOneWidget, reason: '広辞苑一条');
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_row:DAIJIRIN:きく【菊】')),
    );
    expect(opened, 'DAIJIRIN/きく【菊】');

    // 底部条：匹配方式收在一颗按钮里，点开选。
    expect(find.text(t.dict_browse_match_prefix), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_match_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dict_browse_match_exact));
    await tester.pumpAndSettle();
    expect(c.match, HeadwordMatch.exact);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_row:DAIJIRIN:きく【菊】')),
      findsNothing,
    );
  });

  testWidgets('阅读区：底栏上一条 / 下一条按键表翻条，工具栏标题跟着变', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(
      _app(DictBrowseReader(controller: c, host: host, prefs: prefs)),
    );
    expect(find.text(t.dict_browse_reader_empty), findsOneWidget);
    await tester.runAsync(() => c.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is Text &&
            w.key == const ValueKey<String>('dict_browse_article_title') &&
            w.data == 'きく',
      ),
      findsOneWidget,
    );
    expect(find.text('article:DAIJIRIN:false:<p>きく</p>'), findsOneWidget);
    expect(find.text('きか'), findsOneWidget, reason: '上一条标签');
    expect(find.text('きく【菊】'), findsOneWidget, reason: '下一条标签');

    await tester.tap(find.byKey(const ValueKey<String>('dict_browse_next')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(c.article!.location.key, 'きく【菊】');
    expect(find.text('article:DAIJIRIN:false:<p>きく【菊】</p>'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('dict_browse_prev')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(c.article!.location.key, 'きく');

    // 正文链接解析不到 → 退回用可见文字查词。
    host.lastOnEntryLink!('entry://存在しない', '存在しない', Rect.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(host.lookedUp, <String>['存在しない']);
  });

  testWidgets('窄屏：候选页 → 词条页推入，返回逐层退回', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine();
    final DictBrowseSession s = DictBrowseSession(
      prefs: prefs,
      dictionaries: () => const <Dictionary>[],
      selection: () => DictionarySelection.nothingHidden,
      engine: engine,
    );
    addTearDown(s.dispose);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(
      _app(
        DictBrowseCompactFlow(
          session: s,
          host: host,
          browseRoot: false,
          root: const Text('lookup-root'),
        ),
        size: const Size(400, 800),
      ),
    );
    expect(find.text('lookup-root'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
      findsNothing,
    );

    s.openCompactList(query: 'きく');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
      findsOneWidget,
    );
    expect(s.controller.query, 'きく');

    s.openCompactArticle();
    await tester.runAsync(() => s.controller.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_article_page')),
      findsOneWidget,
    );
    expect(find.text('article:DAIJIRIN:false:<p>きく</p>'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_compact_article_close')),
    );
    await tester.pumpAndSettle();
    expect(s.compactDepth, DictBrowseCompactDepth.list);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_article_page')),
      findsNothing,
    );
    expect(s.popCompact(), isTrue);
    await tester.pumpAndSettle();
    expect(s.compactDepth, DictBrowseCompactDepth.none);
    expect(s.popCompact(), isFalse, reason: '回到查词根页后返回交给页面');
  });

  testWidgets('窄屏词条页：前后条栏让开悬浮导航（padding.bottom）', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseSession s = _session(prefs, _engine());
    addTearDown(s.dispose);
    await tester.runAsync(() => s.controller.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(padding: const EdgeInsets.only(bottom: 90)),
            child: DictBrowseCompactArticlePage(
              session: s,
              host: _FakeReaderHost(),
            ),
          ),
        ),
        size: const Size(400, 800),
      ),
    );
    await tester.pumpAndSettle();
    final double page = tester
        .getRect(find.byType(DictBrowseCompactArticlePage))
        .bottom;
    expect(
      tester.getRect(find.byType(DictBrowseNeighborBar)).bottom,
      page - 90,
    );
  });

  testWidgets('宽屏三栏：左栏切索引 / 检索，展开阅读区收起左两栏', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseSession s = _session(prefs, _engine());
    addTearDown(s.dispose);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(_app(DictBrowseWideView(session: s, host: host)));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_pane_search')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_nav:catalog')),
    );
    await tester.pumpAndSettle();
    expect(s.controller.panel, DictBrowsePanel.catalog);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_pane_index')),
      findsOneWidget,
    );
    expect(s.readerExpanded, isFalse);
    s.toggleReaderExpanded();
    await tester.pumpAndSettle();
    expect(s.readerExpanded, isTrue);
  });

  testWidgets('宽屏翻阅层不认领 tab 主滚动控制器（查词左栏的滚动视图同时挂着，BUG-6415）', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseSession s = _mdxSession(prefs, _engine());
    addTearDown(s.dispose);
    final ScrollController tab = ScrollController();
    addTearDown(tab.dispose);
    await tester.pumpWidget(
      _app(
        PrimaryScrollController(
          controller: tab,
          automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
          child: Stack(
            children: <Widget>[
              const SingleChildScrollView(child: SizedBox(height: 2000)),
              DictBrowseWideView(session: s, host: _FakeReaderHost()),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('dict_browse_search_field')),
      'き',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_results')),
      findsOneWidget,
      reason: '前提：候选列表真的建出来了',
    );
    expect(tab.positions, hasLength(1));
    // 切到索引：过渡期间检索 / 索引两个列表并存，也都不挂上来。
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_nav:catalog')),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(tab.positions, hasLength(1));
    await tester.pumpAndSettle();
    expect(tab.positions, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('索引：同名的桶（记号在码点上分几段）各画一格，不报重复 key（BUG-6391）', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..sectionsOf['DAIJIRIN'] = const <HeadwordSection>[
        HeadwordSection(bucket: 'symbol', startRank: 0, count: 1),
        HeadwordSection(bucket: 'a', startRank: 1, count: 1),
        HeadwordSection(bucket: 'symbol', startRank: 2, count: 2),
      ];
    final DictBrowseSession s = _mdxSession(prefs, engine);
    addTearDown(s.dispose);
    await tester.pumpWidget(
      _app(DictBrowseWideView(session: s, host: _FakeReaderHost())),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_nav:catalog')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_section:symbol:0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('dict_browse_section:symbol:2')),
      findsOneWidget,
    );
  });

  testWidgets('词典设置：隐藏前缀一行一个写回偏好；不能翻阅的词典不画分组', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine();
    await tester.pumpWidget(
      _app(
        ListView(
          children: <Widget>[
            DictBrowseDictionarySettingsSection(
              dictionaryName: 'DAIJIRIN',
              prefs: prefs,
              engine: engine,
            ),
            DictBrowseDictionarySettingsSection(
              dictionaryName: 'YOMITAN',
              prefs: prefs,
              engine: engine,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict-detail-browse-DAIJIRIN')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('dict-detail-browse-YOMITAN')),
      findsNothing,
      reason: '非 MDX（unsupported）不画',
    );
    expect(find.text(t.dict_browse_hidden_prefixes_none), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('dict-detail-browse-hidden-DAIJIRIN')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, '090\n:\n');
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_ok).last);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(prefs.dictBrowseHiddenKeyPrefixesOf('DAIJIRIN'), <String>[
      '090',
      ':',
    ]);
    expect(find.text('「090」 「:」'), findsOneWidget);

    expect(
      DictBrowseDictionarySettingsSection.parsePrefixes(' a\r\n\nb'),
      <String>[' a', 'b'],
      reason: '保留前导空格，丢空行与 \\r',
    );
  });

  test('词典组按钮文案 / 分段桶名', () {
    LocaleSettings.setLocale(AppLocale.zhCn);
    expect(dictBrowseBucketLabel('a'), 'A');
    expect(dictBrowseBucketLabel('あ'), 'あ');
    expect(dictBrowseBucketLabel('symbol'), t.dict_browse_bucket_symbol);
  });

  // ── 审查补测 ─────────────────────────────────────────────────────────

  testWidgets('M2：browseRoot 时词条页返回直接回根，根上的返回不被吃掉', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseSession s = _mdxSession(prefs, _engine());
    addTearDown(s.dispose);
    await tester.pumpWidget(
      _app(
        DictBrowseCompactFlow(
          session: s,
          host: _FakeReaderHost(),
          browseRoot: true,
          root: const Text('lookup-root'),
        ),
        size: const Size(400, 800),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('lookup-root'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
      findsOneWidget,
    );
    s.openCompactArticle();
    await tester.runAsync(() => s.controller.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_article_page')),
      findsOneWidget,
    );
    expect(s.popCompact(), isTrue);
    await tester.pumpAndSettle();
    expect(s.compactDepth, DictBrowseCompactDepth.none);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_compact_article_page')),
      findsNothing,
    );
    expect(s.popCompact(), isFalse, reason: '已在根（候选页）：这次返回交给页面，不能消耗掉却什么都不变');
  });

  testWidgets('M2：窄屏推入层在转宽屏时清零，宽屏接着翻阅', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseSession s = _mdxSession(prefs, _engine());
    addTearDown(s.dispose);
    addTearDown(
      () => DictBrowseSession.lastWideMode = DictionaryPageMode.lookup,
    );
    DictBrowseSession.lastWideMode = DictionaryPageMode.lookup;
    s.openCompactList(query: 'きく');
    s.openCompactArticle();
    expect(s.compactDepth, DictBrowseCompactDepth.article);
    s.adoptWideLayout();
    expect(s.compactDepth, DictBrowseCompactDepth.none);
    expect(DictBrowseSession.lastWideMode, DictionaryPageMode.browse);
    expect(s.wideViewMounted, isTrue);
    expect(s.popCompact(), isFalse);
  });

  testWidgets('M5：改字号等其他偏好不触发重取；改隐藏前缀才重取', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine();
    final DictBrowseSession s = _mdxSession(prefs, engine);
    addTearDown(s.dispose);
    s.ensureStarted();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    int sections() =>
        engine.log.where((String l) => l.startsWith('sections:')).length;
    final int before = sections();
    expect(before, greaterThan(0));
    await tester.runAsync(() => prefs.setDictBrowseFontScale(1.5));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(sections(), before, reason: '字号不是隐藏前缀');
    await tester.runAsync(
      () => prefs.setDictBrowseHiddenKeyPrefixes('DAIJIRIN', <String>['x']),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(sections(), before + 1);
  });

  testWidgets('M7：词典变更 / 补建完成的通知让停在翻阅页的会话就地重读词典组', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..stateOverrides['KOUJIEN'] = HeadwordIndexState.missing;
    final ValueNotifier<int> changed = ValueNotifier<int>(0);
    addTearDown(changed.dispose);
    final DictBrowseSession s = _mdxSession(prefs, engine, refreshOn: changed);
    addTearDown(s.dispose);
    s.ensureStarted();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(
      s.controller.buildingDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['KOUJIEN'],
    );
    final int revision = s.groupRevision;
    engine.stateOverrides.remove('KOUJIEN');
    changed.value++;
    changed.value++;
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(s.controller.buildingDictionaries, isEmpty);
    expect(
      s.controller.readyDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN', 'KOUJIEN'],
    );
    expect(s.groupRevision, revision + 1, reason: '同一轮的多次通知只重读一次');
  });

  testWidgets('M3：词条页把左右滑交给页面里认，回调翻条；竖排词典照样接着', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..traitsBy['KOUJIEN'] = const HeadwordTraits(vertical: true);
    final DictBrowseController c = DictBrowseController(
      engine: engine,
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(
      _app(
        DictBrowseReader(
          controller: c,
          host: host,
          prefs: prefs,
          swipeNavigation: true,
        ),
      ),
    );
    await tester.runAsync(() => c.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    expect(host.lastOnSwipe, isNotNull);
    host.lastOnSwipe!(1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(c.article!.location.key, 'きく【菊】');
    host.lastOnSwipe!(-1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(c.article!.location.key, 'きく');

    await tester.runAsync(() => c.openHeadword('KOUJIEN', 'きく'));
    await tester.pumpAndSettle();
    expect(host.lastArticle!.vertical, isTrue);
    final String first = c.article!.location.key;
    host.lastOnSwipe!(1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(c.article!.location.key, isNot(first), reason: '竖排词典也有横排的附录，由页面自己认');
  });

  testWidgets('换词条不重播入场：上一条还留在 WebView 里，正文一帧都不变淡、不挪位', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    await tester.pumpWidget(
      _app(
        DictBrowseReader(controller: c, host: _FakeReaderHost(), prefs: prefs),
      ),
    );
    await tester.runAsync(() => c.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    final Finder body = find.byKey(
      const ValueKey<String>('dict_browse_article_webview'),
    );
    final Rect at = tester.getRect(body);
    await tester.runAsync(c.goNext);
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(body), at, reason: '第 $i 帧');
      final Iterable<double> opacities = <double>[
        ...tester
            .widgetList<Opacity>(
              find.ancestor(of: body, matching: find.byType(Opacity)),
            )
            .map((Opacity o) => o.opacity),
        ...tester
            .widgetList<FadeTransition>(
              find.ancestor(of: body, matching: find.byType(FadeTransition)),
            )
            .map((FadeTransition f) => f.opacity.value),
      ];
      expect(opacities, everyElement(1.0), reason: '第 $i 帧');
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('M8：检索 / 正文出错时给错误状态与重试', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..fail = (String id) =>
          id.startsWith('search:') || id.startsWith('records:');
    final DictBrowseController c = DictBrowseController(
      engine: engine,
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    await tester.pumpWidget(
      _app(
        Row(
          children: <Widget>[
            Expanded(
              child: DictBrowseSearchPane(controller: c, onOpen: (_, _) {}),
            ),
            Expanded(
              child: DictBrowseReader(
                controller: c,
                host: _FakeReaderHost(),
                prefs: prefs,
              ),
            ),
          ],
        ),
      ),
    );
    c.setQuery('きく');
    await tester.runAsync(() => c.openHeadword('DAIJIRIN', 'きく'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_search_error')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('dict_browse_article_error')),
      findsOneWidget,
    );
    engine.fail = null;
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey<String>('dict_browse_search_error')),
        matching: find.byKey(const ValueKey<String>('dict_browse_retry')),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_search_error')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('dict_browse_row:DAIJIRIN:きく')),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey<String>('dict_browse_article_error')),
        matching: find.byKey(const ValueKey<String>('dict_browse_retry')),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('article:DAIJIRIN:false:<p>きく</p>'), findsOneWidget);
  });

  testWidgets('L1：检索框回车等这个词的检索落定，不打开上一次的结果', (WidgetTester tester) async {
    final FakeDictBrowseEngine engine = _engine();
    final DictBrowseController c = DictBrowseController(
      engine: engine,
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    final List<String> opened = <String>[];
    await tester.pumpWidget(
      _app(
        DictBrowseSearchPane(
          controller: c,
          onOpen: (String d, HeadwordRow r) => opened.add('$d/${r.key}'),
        ),
      ),
    );
    final Finder field = find.byKey(
      const ValueKey<String>('dict_browse_search_field'),
    );
    await tester.enterText(field, 'きか');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    engine.hold('search:きこ');
    await tester.enterText(field, 'きこ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(opened, isEmpty, reason: '「きこ」还没检索完，不能打开「きか」');
    engine.release('search:きこ');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(opened, <String>['KOUJIEN/きこう']);
  });

  testWidgets('L8：分段之间快速切换，列表不共用 ScrollController', (
    WidgetTester tester,
  ) async {
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpWidget(
      _app(
        DictBrowseIndexPane(
          controller: c,
          onOpenHeadword: (_, _) {},
          onOpenSpecial: (_, _) {},
          onOpenOutline: (_, _) {},
          onOpenAbout: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final HeadwordSection section = c.sections.first;
    await tester.runAsync(() => c.openIndexSection(section));
    await tester.pump();
    c.closeIndexSection();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => c.openIndexSection(
        HeadwordSection(
          bucket: 'か',
          startRank: section.startRank,
          count: section.count,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.drag(
      find.byKey(const ValueKey<String>('dict_browse_section_rows')).last,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('M9：删除词典时清掉翻阅里按词典名存的设置', () async {
    final PreferencesRepository prefs = await openMemoryPrefs();
    await prefs.setDictBrowseHiddenKeyPrefixes('A', <String>['x']);
    await prefs.setDictBrowseHiddenKeyPrefixes('B', <String>['y']);
    await prefs.setPref('dict_browse_vertical_dictionaries', '["A","B"]');
    await prefs.setDictBrowseDefaultDictionary('A');
    await prefs.forgetDictBrowseDictionaries(<String>['A']);
    expect(prefs.dictBrowseVerticalToCarryOver, <String>{'B'});
    expect(prefs.dictBrowseHiddenKeyPrefixes.keys, <String>['B']);
    expect(prefs.dictBrowseDefaultDictionary, '');
    await prefs.forgetDictBrowseDictionaries(<String>['A', 'B']);
    expect(prefs.dictBrowseHiddenKeyPrefixesRaw, '');
    expect(prefs.dictBrowseVerticalToCarryOver, isEmpty);
  });

  testWidgets('默认词典优先于词典排列顺序，决定首次进入索引时选中的词典', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    await tester.runAsync(
      () => prefs.setDictBrowseDefaultDictionary('KOUJIEN'),
    );
    final DictBrowseSession session = _mdxSession(prefs, _engine());
    addTearDown(session.dispose);
    await tester.runAsync(session.refresh);
    expect(session.controller.readyDictionaries.first.name, 'DAIJIRIN');
    expect(session.controller.indexDictionary, 'KOUJIEN');
  });

  testWidgets('本机导入都以 yomichan 落库：词典组按引擎状态认可翻阅的，不看 formatKey', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine();
    final DictBrowseSession s = DictBrowseSession(
      prefs: prefs,
      dictionaries: () => <Dictionary>[
        // Yomitan 词典排在最前：引擎回 unsupported，不能进组、也不能左右组的语言。
        Dictionary(name: 'YOMI', formatKey: 'yomichan', order: 0),
        Dictionary(name: 'DAIJIRIN', formatKey: 'yomichan', order: 1),
        Dictionary(name: 'KOUJIEN', formatKey: 'yomichan', order: 2),
      ],
      selection: () => DictionarySelection.nothingHidden,
      engine: engine,
    );
    addTearDown(s.dispose);
    await tester.runAsync(s.refresh);
    expect(s.groups.unsupported, <String>{'YOMI'});
    expect(
      s.controller.readyDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN', 'KOUJIEN'],
    );
    expect(
      s.groups.allVisible().map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN', 'KOUJIEN'],
    );
  });

  testWidgets('会话一次重读只问一次引擎：词典组、可翻阅状态与翻阅桥共用这一份', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..stateOverrides['KOUJIEN'] = HeadwordIndexState.missing;
    final DictBrowseSession s = DictBrowseSession(
      prefs: prefs,
      dictionaries: () => <Dictionary>[
        Dictionary(name: 'YOMI', formatKey: 'yomichan', order: 0),
        Dictionary(name: 'DAIJIRIN', formatKey: 'yomichan', order: 1),
        Dictionary(name: 'KOUJIEN', formatKey: 'yomichan', order: 2),
      ],
      selection: () => DictionarySelection.nothingHidden,
      engine: engine,
    );
    addTearDown(s.dispose);
    await tester.runAsync(s.refresh);
    expect(engine.statesCalls, 1);
    expect(s.groupRevision, 1);
    expect(
      s.controller.buildingDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['KOUJIEN'],
    );
    expect(
      s.bridgeDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN'],
      reason: '桥只给索引就绪的，建索引中的不给',
    );
    expect(dictBrowseBridgeFor(s.bridgeDictionaries)?.dictionaries, <String>[
      'DAIJIRIN',
    ]);
    expect(dictBrowseBridgeFor(const <DictBrowseDictionary>[]), isNull);
  });

  testWidgets('M6：词典组变了（补建完成）→ groupRevision 前进、桥换成新的；读失败不动桥', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..stateOverrides['KOUJIEN'] = HeadwordIndexState.missing;
    final ValueNotifier<int> indexes = ValueNotifier<int>(0);
    addTearDown(indexes.dispose);
    final DictBrowseSession s = _mdxSession(prefs, engine, refreshOn: indexes);
    addTearDown(s.dispose);
    final List<int> revisions = <int>[];
    s.addListener(() => revisions.add(s.groupRevision));
    s.ensureStarted();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(revisions.last, 1);
    expect(
      s.bridgeDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN'],
    );
    engine.stateOverrides.remove('KOUJIEN');
    indexes.value++;
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(revisions.last, 2, reason: '补建完成的通知让会话重读、桥按新状态重建');
    expect(
      s.bridgeDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN', 'KOUJIEN'],
    );
    engine.fail = (String id) => id == 'states';
    indexes.value++;
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(s.groupRevision, 2, reason: '读失败不算新的一版，词典页不据此重建桥');
    expect(s.controller.groupFailed, isTrue);
    expect(
      s.bridgeDictionaries.map((DictBrowseDictionary d) => d.name),
      <String>['DAIJIRIN', 'KOUJIEN'],
      reason: '读失败保留上一次的状态',
    );
  });

  testWidgets('首次读词典组失败：检索栏与索引栏给错误与重试，重试后恢复', (WidgetTester tester) async {
    final FakeDictBrowseEngine engine = _engine()
      ..fail = (String id) => id == 'states';
    final DictBrowseController c = DictBrowseController(
      engine: engine,
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    await tester.pumpWidget(
      _app(
        Row(
          children: <Widget>[
            Expanded(
              child: DictBrowseSearchPane(
                controller: c,
                onOpen: (String d, HeadwordRow r) {},
              ),
            ),
            Expanded(
              child: DictBrowseIndexPane(
                controller: c,
                onOpenHeadword: (String d, HeadwordRow r) {},
                onOpenSpecial: (String d, SpecialKeyPage p) {},
                onOpenOutline: (_, _) {},
                onOpenAbout: (String d) {},
              ),
            ),
          ],
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('dict_browse_group_error')),
      findsNWidgets(2),
    );
    expect(find.text(t.dict_browse_no_dictionaries), findsNothing);
    engine.fail = null;
    await tester.runAsync(c.retryGroup);
    // 重试成功后索引栏接着取分段（真异步），等它落定；索引栏取数中有不定进度动画，
    // 不用 pumpAndSettle。
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(c.groupFailed, isFalse);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_group_error')),
      findsNothing,
    );
    expect(find.text(t.dict_browse_search_prompt), findsOneWidget);
  });

  test('L9：「在 X 中翻阅」只认桥里推过去的词典、键非空', () {
    final DictionaryBrowseBridge bridge = dictBrowseBridgeFor(_group)!;
    expect(bridge.acceptOpenRequest(<Object?>['DAIJIRIN', 'きく']), (
      dictionary: 'DAIJIRIN',
      key: 'きく',
    ));
    expect(bridge.acceptOpenRequest(<Object?>['OTHER', 'きく']), isNull);
    expect(bridge.acceptOpenRequest(<Object?>['DAIJIRIN', '']), isNull);
    expect(bridge.acceptOpenRequest(<Object?>['DAIJIRIN']), isNull);
    expect(bridge.acceptOpenRequest(<Object?>[null, null]), isNull);
  });

  testWidgets('记录全被判空时：阅读区拿到「本条无可显示的内容」文案，上一条 / 下一条照常可用', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(
      _app(DictBrowseReader(controller: c, host: host, prefs: prefs)),
    );
    await tester.runAsync(() => c.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    // 判空在页面里做（popup.js __fushiArticleSyncEmpty，见 sandbox harness 场景 18）；
    // 这里守住文案随呈现下发、且邻条导航不依赖正文有没有内容。
    expect(host.lastArticle!.emptyLabel, t.dict_browse_record_all_hidden);
    await tester.tap(find.byKey(const ValueKey<String>('dict_browse_next')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(c.article!.location.key, 'きく【菊】');
  });

  testWidgets('检索栏：五种匹配方式都在底部条的菜单里，窄栏放得下；通配时输入框提示换成用法', (
    WidgetTester tester,
  ) async {
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await c.refreshGroup();
    await tester.pumpWidget(
      _app(
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            child: DictBrowseSearchPane(
              controller: c,
              onOpen: (String d, HeadwordRow r) {},
            ),
          ),
        ),
        size: const Size(360, 780),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_scope_button')),
      findsNothing,
      reason: '这组词典只能检索词头',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_match_button')),
    );
    await tester.pumpAndSettle();
    for (final HeadwordMatch m in HeadwordMatch.values) {
      expect(
        find.text(dictBrowseMatchLabel(m)),
        // 当前这一种在框里和菜单里各有一份。
        m == HeadwordMatch.prefix ? findsNWidgets(2) : findsOneWidget,
        reason: m.name,
      );
    }
    expect(find.text(t.dict_browse_match_pattern_hint), findsNothing);
    await tester.tap(find.text(t.dict_browse_match_exact).last);
    await tester.pumpAndSettle();
    expect(c.match, HeadwordMatch.exact);
    c.setQuery('く');
    c.setMatch(HeadwordMatch.suffix);
    await tester.pumpAndSettle();
    expect(find.text('きく'), findsNWidgets(2));
    c
      ..setQuery('')
      ..setMatch(HeadwordMatch.pattern);
    await tester.pumpAndSettle();
    expect(find.text(t.dict_browse_match_pattern_hint), findsOneWidget);
  });

  testWidgets('附录很多时先折叠：只露目录页，点「显示全部」才列出其余', (WidgetTester tester) async {
    final DictBrowseController c = DictBrowseController(
      engine: FakeDictBrowseEngine(
        <String, List<String>>{
          'DAIJIRIN': <String>['きか'],
        },
        specials: <String, List<SpecialKeyGroup>>{
          'DAIJIRIN': <SpecialKeyGroup>[
            for (int i = 0; i < 40; i++)
              SpecialKeyGroup(
                name: i == 0 ? '付録（目次）' : '表$i',
                isContents: i == 0,
                pages: <SpecialKeyPage>[
                  SpecialKeyPage(
                    key: i == 0 ? '付録（目次）' : '表$i（付録）',
                    page: 0,
                    pageCount: 0,
                    recordCount: 1,
                  ),
                ],
              ),
          ],
        },
      ),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await c.refreshGroup();
    String? opened;
    await tester.pumpWidget(
      _app(
        DictBrowseIndexPane(
          controller: c,
          onOpenHeadword: (String d, HeadwordRow r) {},
          onOpenSpecial: (String d, SpecialKeyPage p) => opened = p.key,
          onOpenOutline: (_, _) {},
          onOpenAbout: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('付録（目次）'), findsOneWidget);
    expect(find.text('表1'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_appendix_all')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dict_browse_appendix_all')),
      findsNothing,
    );
    await tester.tap(find.text('表1'));
    expect(opened, '表1（付録）');
    await tester.scrollUntilVisible(find.text('表39'), 300);
    expect(find.text('表39'), findsOneWidget);
  });

  testWidgets('付録：词典自带目录时照原书分组列，不再给「显示全部」', (WidgetTester tester) async {
    final DictBrowseController c = DictBrowseController(
      engine: FakeDictBrowseEngine(
        <String, List<String>>{
          'DAIJIRIN': <String>['きか'],
        },
        specials: <String, List<SpecialKeyGroup>>{
          'DAIJIRIN': <SpecialKeyGroup>[
            for (final String key in <String>[
              ':about',
              for (int i = 0; i < 40; i++) ':appendix-難読$i',
            ])
              SpecialKeyGroup(
                name: key.substring(1),
                pages: <SpecialKeyPage>[
                  SpecialKeyPage(
                    key: key,
                    page: 0,
                    pageCount: 0,
                    recordCount: 1,
                  ),
                ],
              ),
          ],
        },
        html: const <String, String>{
          ':about':
              '<ul><li>凡例<ul><li><a href="entry://HR1">編者のことば</a></li></ul></li>'
              '<li>索引<ul><li><a href="entry://NAN">難読語索引</a></li></ul></li></ul>',
          'HR1': '<p>x</p>',
          'NAN': '<p>x</p>',
        },
      ),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await c.refreshGroup();
    String? opened;
    await tester.pumpWidget(
      _app(
        DictBrowseIndexPane(
          controller: c,
          onOpenHeadword: (String d, HeadwordRow r) {},
          onOpenSpecial: (String d, SpecialKeyPage p) {},
          onOpenOutline: (String d, DictBrowseOutlineItem i) => opened = i.key,
          onOpenAbout: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('凡例'), findsOneWidget);
    expect(find.text('索引'), findsOneWidget);
    expect(find.textContaining('難読0'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_appendix_all')),
      findsNothing,
    );
    await tester.tap(find.text('難読語索引'));
    expect(opened, 'NAN');
  });

  testWidgets('「关于」：没有简介的不列；开始保留简介之前导入的提示重新导入', (WidgetTester tester) async {
    Future<void> show(Map<String, String> descriptions) async {
      final DictBrowseController c = DictBrowseController(
        engine: FakeDictBrowseEngine(<String, List<String>>{
          'DAIJIRIN': <String>['きか'],
        }, descriptions: descriptions),
        groupOf: (_) => _group,
        hiddenPrefixesOf: (_) => const <String>[],
      );
      addTearDown(c.dispose);
      await c.refreshGroup();
      await tester.pumpWidget(
        _app(
          DictBrowseIndexPane(
            key: UniqueKey(),
            controller: c,
            onOpenHeadword: (String d, HeadwordRow r) {},
            onOpenSpecial: (String d, SpecialKeyPage p) {},
            onOpenOutline: (_, _) {},
            onOpenAbout: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final Finder about = find.byKey(
      const ValueKey<String>('dict_browse_about'),
    );
    await show(const <String, String>{'DAIJIRIN': ''});
    expect(about, findsNothing);
    await show(const <String, String>{'DAIJIRIN': '<p>x</p>'});
    expect(about, findsOneWidget);
    expect(find.text(t.dict_browse_about_reimport), findsNothing);
    await show(const <String, String>{});
    expect(find.text(t.dict_browse_about_reimport), findsOneWidget);
  });

  testWidgets('记住上次的匹配方式：每一档都存得住', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    expect(prefs.dictBrowseMatchMode, HeadwordMatch.prefix);
    for (final HeadwordMatch m in HeadwordMatch.values) {
      await tester.runAsync(() => prefs.setDictBrowseMatchMode(m));
      expect(prefs.dictBrowseMatchMode, m);
    }
  });

  // ── 分类、检索范围、竖排（物書堂式）──────────────────────────────────

  Dictionary dict(String name, {String? source, String? target}) => Dictionary(
    name: name,
    formatKey: 'yomichan',
    order: 0,
    metadata: <String, String>{
      'sourceLanguage': ?source,
      'targetLanguage': ?target,
    },
  );

  test('词典分类：专门辞书按书名，其余按语言；合订本不进专门类', () {
    for (final (Dictionary d, String want) in <(Dictionary, String)>[
      (dict('明鏡国語辞典'), 'lang:ja'),
      (dict('大辞林'), 'lang:ja'),
      (dict('ウィズダム英和・和英辞典'), 'lang:en-ja'),
      (dict('OALD 10', source: 'en', target: 'zh'), 'lang:en-zh'),
      (dict('小学館3日中', source: 'ja', target: 'zh'), 'lang:ja-zh'),
      (dict('新世纪日汉双解大辞典'), 'lang:ja-zh'),
      (dict('Oxford Advanced Learner’s Dictionary'), 'lang:en'),
      (dict('全訳漢辞海'), 'kanji'),
      (dict('漢字源'), 'kanji'),
      (dict('旺文社古語辞典'), 'classical'),
      (dict('NHK日本語発音アクセント新辞典'), 'pronunciation'),
      (dict('日本語文型辞典'), 'grammar'),
      (dict('Practical English Usage (4th ed.)'), 'grammar'),
      (dict('Oxford Collocations Dictionary'), 'thesaurus'),
      (dict('故事・ことわざ・慣用句オンライン'), 'idioms'),
      (dict('学研国語大辞典, 古語辞典, 故事ことわざ辞典, 学研漢和大字典'), 'lang:ja'),
      (dict('Namegen'), 'other'),
    ]) {
      expect(DictBrowseGroups.categoryOf(d), want, reason: d.name);
    }
    expect(DictBrowseGroups.labelOf('lang:en-ja'), contains('・'));
    expect(DictBrowseGroups.labelOf('kanji'), t.dict_browse_category_kanji);
  });

  testWidgets('分类条：默认停在第一本词典的分类，切换后只检索那一类；词头桥换到词典所在的分类', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = FakeDictBrowseEngine(
      <String, List<String>>{
        '大辞林': <String>['きく'],
        '漢字源': <String>['菊'],
        'YOMI辞典': <String>['きく'],
      },
      states: <String, HeadwordIndexState>{
        'YOMI辞典': HeadwordIndexState.unsupported,
      },
    );
    final DictBrowseSession s = DictBrowseSession(
      prefs: prefs,
      dictionaries: () => <Dictionary>[
        dict('大辞林'),
        dict('漢字源'),
        dict('YOMI辞典'),
      ],
      selection: () => DictionarySelection.nothingHidden,
      engine: engine,
    );
    addTearDown(s.dispose);
    await tester.pumpWidget(
      _app(
        DictBrowseCompactFlow(
          session: s,
          host: _FakeReaderHost(),
          browseRoot: true,
          root: const SizedBox(),
        ),
        size: const Size(400, 800),
      ),
    );
    await tester.pumpAndSettle();
    expect(s.groups.category, 'lang:ja');
    expect(s.controller.readyDictionaries.map((d) => d.name), <String>['大辞林']);
    expect(s.controller.indexDictionary, '大辞林');
    // 窄屏只露当前这一类，点开才列全部，不会被切掉。
    final Finder button = find.byKey(
      const ValueKey<String>('dict_browse_category_button'),
    );
    expect(
      find.descendant(
        of: button,
        matching: find.text(DictBrowseGroups.labelOf('lang:ja')),
      ),
      findsOneWidget,
    );
    expect(find.text(t.dict_browse_category_kanji), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text(DictBrowseGroups.labelOf('kanji')).last);
    await tester.pumpAndSettle();
    expect(s.controller.readyDictionaries.map((d) => d.name), <String>['漢字源']);
    expect(s.controller.indexDictionary, '漢字源', reason: '索引栏跟着换到这一类');

    await tester.runAsync(() => s.openFromLookup('大辞林', 'きく', compact: true));
    await tester.pumpAndSettle();
    expect(s.groups.category, 'lang:ja');
    expect(s.controller.article?.dictionary, '大辞林');
    expect(tester.takeException(), isNull);
  });

  testWidgets('检索范围：只查有那一栏的词典，行里是命中的句子 + 词头；同一词条的下一句只滚动', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..traitsBy['DAIJIRIN'] = const HeadwordTraits(
        scopes: <HeadwordScope>{HeadwordScope.headword, HeadwordScope.example},
      )
      ..scopeRows['DAIJIRIN'] =
          <HeadwordScope, List<(String, String, String?)>>{
            HeadwordScope.example: <(String, String, String?)>[
              ('話を聞く', 'きく', 'e1'),
              ('薬が効く・聞く', 'きく', 'e2'),
            ],
          };
    final DictBrowseSession s = _mdxSession(prefs, engine);
    addTearDown(s.dispose);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(_app(DictBrowseWideView(session: s, host: host)));
    await tester.pumpAndSettle();
    s.controller.setQuery('聞く');
    // 检索范围是下拉：平时只显示当前这一种。
    expect(find.text(t.dict_browse_scope_example), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_scope_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dict_browse_scope_example).last);
    await tester.pumpAndSettle();
    expect(engine.log.last, 'search:聞く:prefix:DAIJIRIN:example');
    expect(find.text('話を聞く'), findsOneWidget);
    expect(find.text('きく'), findsNWidgets(2), reason: '副标题是所属词头');

    await tester.tap(find.text('話を聞く'));
    await tester.pumpAndSettle();
    host.lastOnRendered!();
    expect(host.scrolledTo, <String>['e1']);
    final int serial = s.controller.article!.serial;
    await tester.tap(find.text('薬が効く・聞く'));
    await tester.pumpAndSettle();
    expect(s.controller.article!.serial, serial, reason: '没有重新加载');
    expect(host.scrolledTo, <String>['e1', 'e2']);

    // 物書堂 MDX 正文里的 ⌕ 链接：回到检索栏。
    s.controller.setPanel(DictBrowsePanel.catalog);
    final DictBrowseLinkOutcome outcome = await s.controller.followLink(
      'entry://:monokakido-search',
    );
    expect(outcome, isA<DictBrowseLinkCandidates>());
    expect(s.controller.panel, DictBrowsePanel.search);
    await tester.pumpAndSettle();
  });

  testWidgets('结果里词典多时右侧有跳转列，点了那本的组头到顶', (WidgetTester tester) async {
    final List<DictBrowseDictionary> group = <DictBrowseDictionary>[
      for (int i = 0; i < 6; i++)
        DictBrowseDictionary(name: 'D$i', displayName: '$i 辞典'),
    ];
    final DictBrowseController c = DictBrowseController(
      engine: FakeDictBrowseEngine(<String, List<String>>{
        for (final DictBrowseDictionary d in group)
          d.name: <String>[for (int k = 0; k < 40; k++) 'きく$k'],
      }),
      groupOf: (_) => group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await c.refreshGroup();
    c.setQuery('きく');
    await tester.pumpWidget(
      _app(
        DictBrowseSearchPane(
          controller: c,
          onOpen: (String d, HeadwordRow r) {},
        ),
        size: const Size(400, 800),
      ),
    );
    await tester.pumpAndSettle();
    // 方标要整块画出来：卡片的默认内边距比这一列还宽，会把它挤成半个字。
    final Finder jump = find.byKey(const ValueKey<String>('dict_browse_jump'));
    for (final DictBrowseDictionary d in group) {
      final Finder badge = find.descendant(
        of: find.byKey(ValueKey<String>('dict_browse_jump:${d.name}')),
        matching: find.byType(DictBrowseBadge),
      );
      expect(tester.getSize(badge), const Size(24, 24), reason: d.name);
      expect(
        tester.getRect(jump).contains(tester.getTopLeft(badge)) &&
            tester.getRect(jump).contains(tester.getBottomRight(badge)),
        isTrue,
        reason: d.name,
      );
    }
    for (final String target in <String>['D4', 'D1']) {
      await tester.tap(
        find.byKey(ValueKey<String>('dict_browse_jump:$target')),
      );
      await tester.pumpAndSettle();
      final double head = tester
          .getTopLeft(find.byKey(ValueKey<String>('dict_browse_group:$target')))
          .dy;
      final double list = tester
          .getTopLeft(find.byKey(const ValueKey<String>('dict_browse_results')))
          .dy;
      expect(head, moreOrLessEquals(list, epsilon: 1), reason: target);
    }
  });

  testWidgets('声明竖排的词典自动竖排，用户可以关掉，也能再打开', (WidgetTester tester) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final FakeDictBrowseEngine engine = _engine()
      ..traitsBy['DAIJIRIN'] = const HeadwordTraits(vertical: true);
    final DictBrowseSession s = _mdxSession(prefs, engine);
    addTearDown(s.dispose);
    final _FakeReaderHost host = _FakeReaderHost();
    await tester.pumpWidget(_app(DictBrowseWideView(session: s, host: host)));
    await tester.pumpAndSettle();
    await tester.runAsync(() => s.controller.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    expect(host.lastArticle!.vertical, isTrue);
    expect(
      find.byKey(const ValueKey<String>('dict_browse_reader_vertical')),
      findsNothing,
      reason: '按词典自带的排向，不给切换',
    );
  });

  testWidgets('字号：宽屏工具栏里直接是滑块，拖动即时生效、松手落盘；窄屏点图标展开一行', (
    WidgetTester tester,
  ) async {
    final PreferencesRepository prefs = await openMemoryPrefs(tester: tester);
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: (_) => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await tester.runAsync(c.refreshGroup);
    final _FakeReaderHost host = _FakeReaderHost();
    Widget reader(double width) => _app(
      Center(
        child: SizedBox(
          width: width,
          child: DictBrowseReader(controller: c, host: host, prefs: prefs),
        ),
      ),
    );
    final Finder slider = find.byKey(
      const ValueKey<String>('dict_browse_reader_font_slider'),
    );
    await tester.pumpWidget(reader(760));
    await tester.runAsync(() => c.openHeadword('DAIJIRIN', 'きく'));
    await tester.pumpAndSettle();
    expect(slider, findsOneWidget);
    expect(host.lastArticle!.scale, 1.0);

    final TestGesture drag = await tester.startGesture(
      tester.getCenter(slider),
    );
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    final double live = host.lastArticle!.scale;
    expect(live, greaterThan(1.3), reason: '拖着的时候正文就跟着变');
    expect(prefs.dictBrowseFontScale, 1.0, reason: '没松手不落盘');
    await drag.up();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(prefs.dictBrowseFontScale, closeTo(live, 0.001));
    expect(host.lastArticle!.scale, closeTo(live, 0.001));

    await tester.pumpWidget(reader(380));
    await tester.pumpAndSettle();
    expect(slider, findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('dict_browse_reader_font')),
    );
    await tester.pumpAndSettle();
    expect(slider, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
