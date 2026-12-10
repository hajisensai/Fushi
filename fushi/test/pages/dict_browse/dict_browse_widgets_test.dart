import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_dictionary_settings.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_reader.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/memory_prefs.dart';
import 'fake_dict_browse_engine.dart';

/// 阅读区宿主替身：不起 WebView，画一行「呈现 + 记录」文字，链接 / 划词由用例直接调。
class _FakeReaderHost implements DictBrowseReaderHost {
  final List<String> lookedUp = <String>[];
  void Function(String href, String text, Rect rect)? lastOnEntryLink;
  DictionaryArticlePresentation? lastArticle;

  @override
  Widget buildArticleWebView({
    required GlobalKey<DictionaryPopupWebViewState> webViewKey,
    required DictionarySearchResult result,
    required DictionaryArticlePresentation article,
    required void Function(String href, String text, Rect localRect)
    onEntryLink,
    required VoidCallback onRendered,
  }) {
    lastOnEntryLink = onEntryLink;
    lastArticle = article;
    return Text(
      'article:${article.dictionary}:${article.vertical}:'
      '${result.entries.map((DictionaryEntry e) => e.meaning).join("|")}',
      key: const ValueKey<String>('fake_article'),
    );
  }

  @override
  void lookupLinkText(
    GlobalKey<DictionaryPopupWebViewState> webViewKey,
    String text,
    Rect localRect,
  ) => lookedUp.add(text);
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

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  testWidgets('检索栏：候选按词典分组，组头带词典名与计数，点行打开阅读', (WidgetTester tester) async {
    final DictBrowseController c = DictBrowseController(
      engine: _engine(),
      groupOf: () => _group,
      hiddenPrefixesOf: (_) => const <String>[],
    );
    addTearDown(c.dispose);
    await c.refreshGroup();
    String? opened;
    await tester.pumpWidget(
      _app(
        DictBrowseSearchPane(
          controller: c,
          onOpen: (String d, String k) => opened = '$d/$k',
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

    // 匹配方式只有前方 / 完全一致两档。
    expect(find.text(t.dict_browse_match_prefix), findsOneWidget);
    expect(find.text(t.dict_browse_match_exact), findsOneWidget);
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
      groupOf: () => _group,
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

    // 竖排：词典设了竖排且总开关开着时阅读区按竖排呈现。
    await tester.runAsync(() => prefs.setDictBrowseVertical('DAIJIRIN', true));
    await tester.pump();
    expect(host.lastArticle!.vertical, isTrue);
    await tester.runAsync(() => prefs.setDictBrowseVerticalEnabled(false));
    await tester.pump();
    expect(host.lastArticle!.vertical, isFalse, reason: '总开关关掉一律横排');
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

  testWidgets('词典设置：隐藏前缀一行一个写回偏好；不能翻阅的词典不画分组', (WidgetTester tester) async {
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
}
