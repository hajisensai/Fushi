// 复习卡面查词：原生区按字取词 → 查词弹窗（与阅读器同一套弹窗引擎）；弹窗里继续嵌套查；
// 卡面原有点击（点例句显示注音）不被取词吃掉，取词 / 显示注音用掉的点按也不报卡面手势；卡面链接只放行 Fushi 来源跳转。
// 复习页整页（按键不评分、Esc 关弹窗回焦点）见 srs_pages_test.dart 的「卡面查词」组。
import 'dart:convert' show base64Decode;
import 'dart:async';
import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/rendering.dart' show RenderParagraph, TextBox;
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show NavigationActionPolicy;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart'
    show sentenceTtsAppliesTo;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show MinePopupResult;
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/srs/srs_fushi_card_view.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_sample.dart';
import 'package:fushi/src/srs/srs_fushi_card_fields.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';

/// 弹窗几何 / 历史读偏好的那几项钉成常量（测试里偏好层没初始化）。
class _LookupApp extends AppModel {
  _LookupApp() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _LookupAppTheme();
  }

  @override
  int get maximumTerms => 10;
  @override
  List<String> get enabledAudioSources => const <String>[];
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];
  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}
  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LookupAppPrefs ? prefsRepo : _LookupAppPrefs(prefsRepo),
      );
}

/// [_LookupApp] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _LookupAppPrefs extends PreferencesRepository {
  _LookupAppPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;

  @override
  SrsCardAppearance get srsCardAppearance => const SrsCardAppearance();
}

/// [_LookupApp] 覆写的 [ThemeNotifier] 成员。
class _LookupAppTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

Future<DictionarySearchResult> _fakeSearch(String term, int max) async =>
    DictionarySearchResult(
      searchTerm: term,
      // 引擎按最长匹配回报命中长度：假词典整串命中（卡面高亮据此标出整个查询串）。
      bestLength: term.length,
      entries: <DictionaryEntry>[
        DictionaryEntry(word: term, reading: 'よみ', meaning: 'm'),
      ],
    );

Map<String, String> _fields() => <String, String>{
  for (final String f in FushiCardNoteType.fields) f: '',
  ...srsSampleCardFields(),
  // 例句字段自带 Anki 方括号注音（导入的笔记常见）：例句注音的点按显示走这一份。
  'Sentence': '毎日[まいにち]のように 図書館[としょかん]に<b>通[かよ]って</b>いる。',
};

void main() {
  setUpAll(installFakeInAppWebViewPlatform);
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<SrsCardLookupController> pumpCard(
    WidgetTester tester, {
    required bool answer,
    bool apple = false,
    SrsCardLookupCardSource? Function()? cardSource,
    void Function(SrsCardGestureEvent)? onCardGesture,
    VoidCallback? onClosed,
    FakeAnkiRepository? ankiRepository,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final SrsCardLookupController lookup = SrsCardLookupController(
      settings: () => (tap: true, hoverAuto: false),
    );
    addTearDown(lookup.dispose);
    final _LookupApp app = _LookupApp();
    await ensureMemoryDictionaries(app, tester: tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          if (ankiRepository != null)
            ankiRepositoryProvider.overrideWith((Ref ref) => ankiRepository),
          ...popupMiningTargetTestOverrides(anki: ankiRepository == null),
          srsCardLookupSearchProvider.overrideWithValue(_fakeSearch),
          srsMediaStoreProvider.overrideWith(
            (Ref ref) async => null as SrsMediaStore?,
          ),
          srsCardFaceBuilderProvider.overrideWithValue(
            (BuildContext context, SrsCardFace face) =>
                const SizedBox(key: ValueKey<String>('defs-webview')),
          ),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: apple,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(
              // 复习页里卡面是撑满的（Expanded）：正面的 Stack 只有定位子项，松约束下会缩成 0。
              body: SizedBox.expand(
                child: SrsCardLookupHost(
                  lookupEventSource: SrsLookupSource.srsReview,
                  controller: lookup,
                  cardSource: cardSource,
                  onClosed: onClosed,
                  child: SrsFushiCardView(
                    face: SrsCardFace(
                      cardId: 'c1',
                      showingAnswer: answer,
                      bodyHtml: '',
                      css: FushiCardNoteType.template.css,
                      languageCode: 'ja',
                      onBridgeKey: (_) {},
                      onCardGesture: onCardGesture,
                    ),
                    fields: _fields(),
                    definitionsHtml: '<div class="fc-defs-only">defs</div>',
                    nsfw: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    return lookup;
  }

  /// [finder] 子树里文字 [chars] 第一个字的屏幕中心（按真实字形盒找，注音段 / 普通段都行）。
  Offset rubyBaseCenter(WidgetTester tester, Finder finder, String chars) {
    for (final Element e
        in find
            .descendant(of: finder, matching: find.byType(RichText))
            .evaluate()) {
      final RenderParagraph p = e.renderObject! as RenderParagraph;
      final String text = p.text.toPlainText(includeSemanticsLabels: false);
      final int i = text.indexOf(chars);
      if (i < 0) continue;
      final List<TextBox> boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      return p.localToGlobal(boxes.first.toRect().center);
    }
    fail('没找到文字 $chars');
  }

  Future<void> settlePopup(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // 冷建 WebView 没有 popupRendered：翻可见兜底计时 1.8s。
    await tester.pump(const Duration(seconds: 2));
  }

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';

    testWidgets('[$ds] 原生区：点词条的字 → 查词弹窗打开，查询串从被点的字起', (
      WidgetTester tester,
    ) async {
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        apple: apple,
      );
      final Finder term = find.byKey(const ValueKey<String>('srs-fushi-term'));
      expect(term, findsOneWidget);
      // 词条「通[かよ]う」：点注音段的基字「通」→ 查「通う」。
      await tester.tapAt(rubyBaseCenter(tester, term, '通'));
      await settlePopup(tester);
      expect(lookup.isOpen, isTrue);
      expect(lookup.debugQueries, <String>['通う']);
      expect(lookup.debugVisibleDepth, 1);

      // BUG-6307：「复制当前句」给卡上那一句，不再是点了没内容的按钮。
      final Future<String> Function()? copy = tester
          .widget<DictionaryPopupLayer>(
            find.byType(DictionaryPopupLayer, skipOffstage: false).first,
          )
          .onCopySentence;
      expect(await copy?.call(), contains('通う'));

      // 弹窗释义里点词 → 嵌套第二层。
      await lookup.pushNested('図書館', const Rect.fromLTWH(40, 200, 20, 20));
      await settlePopup(tester);
      expect(lookup.debugVisibleDepth, 2);
      expect(lookup.debugQueries.last, '図書館');

      // Esc（关一层）语义：先关嵌套层，再关整栈。
      expect(lookup.closeTop(), isTrue);
      await tester.pump();
      expect(lookup.debugVisibleDepth, 1);
      lookup.closeAll();
      await tester.pump();
      expect(lookup.isOpen, isFalse);
      await tester.pump(const Duration(seconds: 2));
    });
  }

  // BUG-7054：浏览预览这类只挂宿主、自己没有返回判断的页面，返回曾连页带弹窗一起退出。
  testWidgets('宿主自己拦返回：逐层关弹窗，关完才放行离开页面', (WidgetTester tester) async {
    final SrsCardLookupController lookup = await pumpCard(tester, answer: true);
    final ModalRoute<Object?> route = ModalRoute.of(
      tester.element(find.byType(SrsFushiCardView)),
    )!;
    expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
    for (final String term in <String>['図書館', '図書館']) {
      await lookup.pushNested(term, const Rect.fromLTWH(40, 200, 20, 20));
      await settlePopup(tester);
    }
    expect(lookup.debugVisibleDepth, 2);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(lookup.debugVisibleDepth, 1);
    expect(route.popDisposition, RoutePopDisposition.doNotPop);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(lookup.isOpen, isFalse);
    expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
    await tester.pump(const Duration(seconds: 2));
  });

  // 反馈 hbre3AQKXS：原生卡面查词后卡面上没有被查词的高亮（WebView 卡面有）。
  testWidgets('原生区：查到结果后卡面高亮被查词（注音段 + 普通字），关弹窗后清掉', (
    WidgetTester tester,
  ) async {
    final SrsCardLookupController lookup = await pumpCard(tester, answer: true);
    final Finder term = find.byKey(const ValueKey<String>('srs-fushi-term'));
    final Finder regionFinder = find
        .ancestor(of: term, matching: find.byType(SrsNativeLookupRegion))
        .first;
    final SrsNativeLookupRegionState region = tester
        .state<SrsNativeLookupRegionState>(regionFinder);
    expect(region.debugHighlightRects, isEmpty);

    final Offset tsu = rubyBaseCenter(tester, term, '通');
    final Offset u = rubyBaseCenter(tester, term, 'う');
    await tester.tapAt(tsu);
    await settlePopup(tester);
    expect(lookup.isOpen, isTrue);
    expect(lookup.debugQueries, <String>['通う']);

    final RenderBox regionBox = tester.renderObject<RenderBox>(regionFinder);
    bool covered(Offset global) {
      final Offset local = regionBox.globalToLocal(global);
      return region.debugHighlightRects.any((Rect r) => r.contains(local));
    }

    expect(region.debugHighlightRects, isNotEmpty);
    expect(covered(tsu), isTrue, reason: '注音段「通」整段高亮');
    expect(covered(u), isTrue, reason: '命中 2 字：普通段「う」也高亮');

    lookup.closeAll();
    await tester.pump();
    expect(lookup.isOpen, isFalse);
    expect(region.debugHighlightRects, isEmpty);
    await tester.pump(const Duration(seconds: 2));
  });

  test('SrsLookupTextData.outerRangesFor：普通段按偏移平移，注音段整段占位符', () {
    const SrsLookupTextData data = SrsLookupTextData(
      '毎日のように通う',
      segments: <SrsLookupTextSegment>[
        SrsLookupTextSegment(
          outerStart: 0,
          outerLength: 1,
          fullStart: 0,
          placeholder: true,
        ),
        SrsLookupTextSegment(
          outerStart: 1,
          outerLength: 4,
          fullStart: 2,
          placeholder: false,
        ),
        SrsLookupTextSegment(
          outerStart: 5,
          outerLength: 1,
          fullStart: 6,
          placeholder: true,
        ),
        SrsLookupTextSegment(
          outerStart: 6,
          outerLength: 1,
          fullStart: 7,
          placeholder: false,
        ),
      ],
    );
    expect(data.outerRangesFor(1, 3), const <TextRange>[
      TextRange(start: 0, end: 1),
      TextRange(start: 1, end: 2),
    ]);
    expect(data.outerRangesFor(6, 8), const <TextRange>[
      TextRange(start: 5, end: 6),
      TextRange(start: 6, end: 7),
    ]);
    expect(data.outerRangesFor(3, 3), isEmpty);
    expect(
      const SrsLookupTextData('abc').outerRangesFor(1, 3),
      const <TextRange>[TextRange(start: 1, end: 3)],
    );
  });

  group('制卡来源（cardSource）', () {
    Future<List<AnkiMiningContext>> mineBoth(WidgetTester tester) async {
      final Finder host = find.byType(SrsCardLookupHost);
      final DictionaryPageMixin page =
          tester.state(host) as DictionaryPageMixin;
      final FakeAnkiRepository repo =
          ProviderScope.containerOf(
                tester.element(host),
              ).read(ankiRepositoryProvider)
              as FakeAnkiRepository;
      // 假仓库的 mineEntry 记下上下文后抛 UnimplementedError（不落卡）。
      await expectLater(
        page.onMineEntry(<String, String>{'sentence': 's'}),
        throwsUnimplementedError,
      );
      await page.onUpdateEntry(
        const AnkiNoteHandle(collection: 'test', noteId: 7),
        <String, String>{'sentence': 's'},
      );
      await tester.pump(const Duration(seconds: 5));
      expect(repo.minedContexts, hasLength(2));
      return repo.minedContexts;
    }

    testWidgets('不传：标题 / 网址都不带（复习卡面行为不变）', (WidgetTester tester) async {
      await pumpCard(tester, answer: true);
      for (final AnkiMiningContext c in await mineBoth(tester)) {
        expect(c.documentTitle, isNull);
        expect(c.sourceUrl, isNull);
        expect(c.sourceLink, isNull);
      }
    });

    testWidgets('传：制卡与覆写都带当前网页标题与网址；返回 null 时不带', (WidgetTester tester) async {
      SrsCardLookupCardSource? current = (
        title: '  ニュース  ',
        url: Uri.parse('https://example.jp/a?b=1'),
      );
      await pumpCard(tester, answer: true, cardSource: () => current);
      for (final AnkiMiningContext c in await mineBoth(tester)) {
        expect(c.documentTitle, 'ニュース');
        expect(c.sourceUrl, 'https://example.jp/a?b=1');
      }
      current = null; // 例如切到无痕标签页
      final Finder host = find.byType(SrsCardLookupHost);
      final FakeAnkiRepository repo =
          ProviderScope.containerOf(
                tester.element(host),
              ).read(ankiRepositoryProvider)
              as FakeAnkiRepository;
      repo.minedContexts.clear();
      final AnkiMiningContext c = (await mineBoth(tester)).last;
      expect(c.documentTitle, isNull);
      expect(c.sourceUrl, isNull);
    });
  });

  // app 内浏览器的扩展查词（用户报「fushi 内浏览器的浏览器插件制卡没有媒体」）：发起表面能给
  // 媒体素材时带媒体制卡，说没有媒体时照常走纯文本制卡。两条路都落**本机制卡链**
  // （ankiRepositoryProvider），结局走同一个呈现口（PR#5193 复审：此前带媒体那条借了主机替对端
  // 制卡的服务，落进主机链、绕过待发队列 / 制卡到已配对设备，结局另写一份呈现）。
  group('发起表面带媒体制卡（SrsCardLookupMediaSource）', () {
    testWidgets('有媒体：落本机制卡链，带卡片来源，结局带 note id', (WidgetTester tester) async {
      final _LandingAnkiRepository repo = _LandingAnkiRepository();
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        ankiRepository: repo,
        cardSource: () =>
            (title: 'ページ', url: Uri.parse('https://example.jp/v/1')),
      );
      final _FakeMediaSource source = _FakeMediaSource();
      lookup.lookup(
        SrsCardLookupRequest(
          term: '図書館',
          anchor: const Rect.fromLTWH(10, 10, 20, 20),
          sentence: '図書館に通う。',
          origin: source,
        ),
      );
      await settlePopup(tester);
      final DictionaryPageMixin page =
          tester.state(find.byType(SrsCardLookupHost)) as DictionaryPageMixin;
      final MinePopupResult? result = await tester.runAsync(
        () => page.onMineEntry(<String, String>{
          'expression': '図書館',
          'sentence': '',
        }),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(source.calls, hasLength(1));
      expect(
        source.calls.single.fields['sentence'],
        '図書館に通う。',
        reason: '例句兜底与纯文本制卡同一份',
      );
      expect(source.calls.single.documentTitle, 'ページ');
      expect(source.calls.single.sourceUrl, 'https://example.jp/v/1');
      expect(repo.minedContexts, hasLength(1), reason: '卡落进本机制卡链');
      expect(repo.minedContexts.single.sourceUrl, 'https://example.jp/v/1');
      expect(repo.minedContexts.single.documentTitle, 'ページ');
      expect(result!.ankiConnect, isTrue);
      expect(result.note?.noteId, 7, reason: '与纯文本制卡同一呈现口：带回 note id 进「最新可改」');
    });

    testWidgets('没有媒体（表面回 null）：照常走纯文本制卡', (WidgetTester tester) async {
      final _LandingAnkiRepository repo = _LandingAnkiRepository();
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        ankiRepository: repo,
      );
      final _FakeMediaSource source = _FakeMediaSource()..hasMedia = false;
      lookup.lookup(
        SrsCardLookupRequest(
          term: '図書館',
          anchor: const Rect.fromLTWH(10, 10, 20, 20),
          origin: source,
        ),
      );
      await settlePopup(tester);
      final DictionaryPageMixin page =
          tester.state(find.byType(SrsCardLookupHost)) as DictionaryPageMixin;
      final MinePopupResult? result = await tester.runAsync(
        () => page.onMineEntry(<String, String>{'sentence': 's'}),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(source.calls, hasLength(1));
      expect(repo.minedContexts, hasLength(1));
      expect(result!.note?.noteId, 7);
    });

    testWidgets('视频字幕行但取不到媒体：走纯文本制卡，标明本来有原声、不配合成例句音', (
      WidgetTester tester,
    ) async {
      final _LandingAnkiRepository repo = _LandingAnkiRepository();
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        ankiRepository: repo,
      );
      final _FakeMediaSource source = _FakeMediaSource()
        ..cueWithoutMedia = true;
      lookup.lookup(
        SrsCardLookupRequest(
          term: '図書館',
          anchor: const Rect.fromLTWH(10, 10, 20, 20),
          origin: source,
        ),
      );
      await settlePopup(tester);
      final DictionaryPageMixin page =
          tester.state(find.byType(SrsCardLookupHost)) as DictionaryPageMixin;
      Future<void> mine() async {
        await tester.runAsync(
          () => page.onMineEntry(<String, String>{'sentence': 's'}),
        );
        await tester.pump(const Duration(seconds: 5));
      }

      await mine();
      expect(repo.minedContexts, hasLength(1));
      expect(repo.minedContexts.single.sentence, 's');
      expect(repo.minedContexts.single.originalSentenceAudioMissed, isTrue);
      expect(sentenceTtsAppliesTo(repo.minedContexts.single), isFalse);

      // 对照：表面说没有素材（普通网页）时不带这个标记，照常可配例句音。
      source
        ..cueWithoutMedia = false
        ..hasMedia = false;
      await mine();
      expect(sentenceTtsAppliesTo(repo.minedContexts.last), isTrue);
    });

    testWidgets('落卡前就中止（时间窗无效）：原因交给弹窗就地说，不碰仓库', (WidgetTester tester) async {
      final _LandingAnkiRepository repo = _LandingAnkiRepository();
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        ankiRepository: repo,
      );
      final _FakeMediaSource source = _FakeMediaSource()
        ..youtubeZeroWindow = true;
      lookup.lookup(
        SrsCardLookupRequest(
          term: '図書館',
          anchor: const Rect.fromLTWH(10, 10, 20, 20),
          origin: source,
        ),
      );
      await settlePopup(tester);
      final DictionaryPageMixin page =
          tester.state(find.byType(SrsCardLookupHost)) as DictionaryPageMixin;
      final MinePopupResult? failed = await tester.runAsync(
        () => page.onMineEntry(<String, String>{}),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(repo.minedContexts, isEmpty);
      expect(failed!.ankiConnect, isFalse);
      expect(failed.duplicate, isFalse);
      expect(
        failed.message,
        contains(t.mining_immersion_invalid_clip_window(source: 'YouTube')),
      );
    });
  });

  testWidgets('原生区：例句注音收起时第一下点按只显示注音（原有操作），之后点字才查词', (
    WidgetTester tester,
  ) async {
    final SrsCardLookupController lookup = await pumpCard(tester, answer: true);
    final Finder sentence = find.byKey(
      const ValueKey<String>('srs-fushi-sentence'),
    );
    expect(sentence, findsOneWidget);
    // 注音收起：基字段落里只有「毎日」，没有「まいにち」。
    expect(
      find.descendant(of: sentence, matching: find.text('まいにち')),
      findsNothing,
    );
    await tester.tapAt(tester.getTopLeft(sentence) + const Offset(6, 12));
    await tester.pump();
    expect(lookup.isOpen, isFalse, reason: '第一下是显示注音，不取词');
    expect(
      find.descendant(of: sentence, matching: find.text('まいにち')),
      findsOneWidget,
    );

    // 注音显示后点基字 → 查词，注音不被收回。
    await tester.tapAt(rubyBaseCenter(tester, sentence, '図書館'));
    await settlePopup(tester);
    expect(lookup.isOpen, isTrue);
    expect(lookup.debugQueries.single, startsWith('図書館に'));
    expect(
      find.descendant(of: sentence, matching: find.text('まいにち')),
      findsOneWidget,
      reason: '这一下被取词用掉了，不再切换注音',
    );
    lookup.closeAll();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('原生区卡面手势：取词 / 显示注音用掉的点按不报单击，空白处照报', (WidgetTester tester) async {
    final List<SrsCardGestureEvent> events = <SrsCardGestureEvent>[];
    final SrsCardLookupController lookup = await pumpCard(
      tester,
      answer: true,
      onCardGesture: events.add,
    );
    final Finder term = find.byKey(const ValueKey<String>('srs-fushi-term'));
    final Finder sentence = find.byKey(
      const ValueKey<String>('srs-fushi-sentence'),
    );

    // 点例句（注音收起）：显示注音，不是单击空白。
    await tester.tapAt(tester.getTopLeft(sentence) + const Offset(6, 12));
    await tester.pump();
    expect(
      find.descendant(of: sentence, matching: find.text('まいにち')),
      findsOneWidget,
    );
    expect(events, isEmpty, reason: '显示注音用掉了这一下');

    // 点词条的字：查词，不是单击空白。
    await tester.tapAt(rubyBaseCenter(tester, term, '通'));
    await settlePopup(tester);
    expect(lookup.isOpen, isTrue);
    expect(events, isEmpty, reason: '取词用掉了这一下');
    lookup.closeAll();
    await tester.pump(const Duration(seconds: 2));

    // 卡面底部右下角的页边空白：报单击（带落点）。
    const Offset blank = Offset(386, 836);
    await tester.tapAt(blank);
    await tester.pump();
    expect(events, <SrsCardGestureEvent>[
      const SrsCardGestureEvent(SrsCardGestureKind.tap, position: blank),
    ]);
    expect(lookup.isOpen, isFalse);
  });

  testWidgets('原生区：正面预热的释义区不登记为取词表面（只有原生词条可查）', (WidgetTester tester) async {
    final SrsCardLookupController lookup = await pumpCard(
      tester,
      answer: false,
    );
    final Finder term = find.byKey(
      const ValueKey<String>('srs-fushi-front-term'),
    );
    final Offset pos = rubyBaseCenter(tester, term, '通');
    await tester.tapAt(pos);
    await settlePopup(tester);
    expect(lookup.debugQueries, <String>['通う']);
    lookup.closeAll();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('注音拼接文字的命中换算：点基字 / 注音 / 普通段都回到整段偏移', (WidgetTester tester) async {
    final GlobalKey root = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: root,
            child: const SrsRubyText(
              segments: <SrsInline>[
                SrsInline('毎日', ruby: 'まいにち'),
                SrsInline('のように'),
                SrsInline('通', ruby: 'かよ'),
                SrsInline('う'),
              ],
              style: TextStyle(fontSize: 20),
              rubyStyle: TextStyle(fontSize: 10),
              lookup: true,
            ),
          ),
        ),
      ),
    );
    final RenderBox box = root.currentContext!.findRenderObject()! as RenderBox;
    String? termAt(String chars) => srsNativeLookupHitAt(
      box,
      rubyBaseCenter(tester, find.byKey(root), chars),
    )?.term;
    expect(termAt('毎'), '毎日のように通う');
    expect(termAt('よ'), 'ように通う');
    expect(termAt('通'), '通う');
    expect(termAt('か'), '通う', reason: '点注音按该段起点取词');
  });

  // 用户 2026-10-21「弹窗位置不对，高了一点」：复习页不在界面缩放中和层之下（实测用户
  // 界面缩放 1.4），取词锚点只平移原点时高宽 / 位置留在 1/缩放，弹窗按偏高的下沿摆、
  // 盖住被查的那一行。锚点必须是字形盒经完整变换后的全局矩形。
  testWidgets('原生区取词锚点随界面缩放：盒子含点按位置、高度 = 字形高 × 缩放', (
    WidgetTester tester,
  ) async {
    const double scale = 1.4;
    final GlobalKey root = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 30, top: 40),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: root,
                child: const SrsRubyText(
                  segments: <SrsInline>[SrsInline('手足を動かして水中を進む')],
                  style: TextStyle(fontSize: 20),
                  rubyStyle: TextStyle(fontSize: 10),
                  lookup: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final RenderBox box = root.currentContext!.findRenderObject()! as RenderBox;
    final Offset tap = rubyBaseCenter(tester, find.byKey(root), '水');
    final SrsNativeLookupHit hit = srsNativeLookupHitAt(box, tap)!;
    expect(hit.term, '水中を進む');
    final RenderParagraph paragraph = hit.paragraph;
    final String text = paragraph.text.toPlainText(
      includeSemanticsLabels: false,
    );
    final int i = text.indexOf('水');
    final Rect glyph = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: i, extentOffset: i + 1),
          boxHeightStyle: BoxHeightStyle.max,
        )
        .first
        .toRect();
    expect(hit.anchor.contains(tap), isTrue, reason: '${hit.anchor} vs $tap');
    expect(hit.anchor.height, moreOrLessEquals(glyph.height * scale));
    expect(hit.anchor.width, moreOrLessEquals(glyph.width * scale));
    // 下沿 = 字形真实下沿（弹窗贴着它往下摆，不能压进这一行）。
    expect(
      hit.anchor.bottom,
      moreOrLessEquals(paragraph.localToGlobal(glyph.bottomLeft).dy),
    );
  });

  group('卡面链接', () {
    final CardSourceLink link = CardSourceLink(
      kind: CardSourceKind.video,
      uid: 'video-uid',
      sourceId: CardSourceLink.newSourceId(),
      fingerprint: '0123456789abcdef' * 4,
      episodeIndex: 0,
      startMs: 1000,
      endMs: 2000,
    );

    test('Fushi 来源链接交给宿主并取消导航', () {
      final List<CardSourceLink> opened = <CardSourceLink>[];
      final NavigationActionPolicy policy = srsCardNavigationPolicy(
        link.toUri(),
        origin: SrsCardOrigin.interceptHttps,
        isForMainFrame: true,
        hasGesture: true,
        onSourceLink: opened.add,
      );
      expect(policy, NavigationActionPolicy.CANCEL);
      expect(opened.single.uid, 'video-uid');
      expect(opened.single.startMs, 1000);
    });

    // BUG-5953：模板脚本自己 `location = 'fushi://source…'` 没有用户手势，只取消、不跳转。
    test('没有用户手势的来源链接导航只取消，不交宿主', () {
      final List<CardSourceLink> opened = <CardSourceLink>[];
      for (final bool? gesture in <bool?>[false, null]) {
        expect(
          srsCardNavigationPolicy(
            link.toUri(),
            origin: SrsCardOrigin.interceptHttps,
            isForMainFrame: true,
            hasGesture: gesture,
            onSourceLink: opened.add,
          ),
          NavigationActionPolicy.CANCEL,
        );
      }
      expect(opened, isEmpty);
    });

    test('其它链接不放行导航；外壳载入与子框架放行', () {
      NavigationActionPolicy of(
        String url, {
        bool main = true,
        SrsCardOrigin origin = SrsCardOrigin.interceptHttps,
      }) => srsCardNavigationPolicy(
        Uri.parse(url),
        origin: origin,
        isForMainFrame: main,
      );
      expect(of('https://example.com/'), NavigationActionPolicy.CANCEL);
      expect(of('fushi://source?bogus=1'), NavigationActionPolicy.CANCEL);
      expect(of('about:blank'), NavigationActionPolicy.ALLOW);
      // 外壳挂在媒体前缀上（BUG-5950）：外壳自己（含 `location.href = '#x'` 的同文档跳转）
      // 放行；指向媒体文件 / 别的地址的主框架导航不许把外壳换掉。
      // Linux 的卡面挂在回环服务上自己的一段（BUG-5964）：同一套判据，别的卡面的源不算外壳。
      final SrsCardOrigin loopback = SrsCardOrigin.loopback(
        port: 41234,
        token: 'a1b2',
      );
      for (final SrsCardOrigin origin in <SrsCardOrigin>[
        SrsCardOrigin.interceptHttps,
        SrsCardOrigin.customScheme,
        loopback,
      ]) {
        final String m = origin.mediaPrefix;
        expect(of(m, origin: origin), NavigationActionPolicy.ALLOW);
        expect(of('$m#target', origin: origin), NavigationActionPolicy.ALLOW);
        expect(of('${m}_x.png', origin: origin), NavigationActionPolicy.CANCEL);
        expect(of('$m?q=1', origin: origin), NavigationActionPolicy.CANCEL);
      }
      expect(
        of('http://127.0.0.1:41234/other/media/', origin: loopback),
        NavigationActionPolicy.CANCEL,
      );
      expect(
        of('https://srs.local/media/', origin: loopback),
        NavigationActionPolicy.CANCEL,
      );
      expect(
        of('https://www.youtube.com/embed/x', main: false),
        NavigationActionPolicy.ALLOW,
      );
    });

    test('页内链接脚本只把 fushi://source 交回宿主', () {
      expect(kSrsCardLinkScript, contains("closest('a[href]')"));
      expect(kSrsCardLinkScript, contains('e.preventDefault()'));
      expect(kSrsCardLinkScript, contains(kSrsSourceLinkHandler));
    });
  });

  // BUG-4942（反馈 4YiquMnaSc）：app 内浏览器把扩展的查词交给本宿主，点「高级制卡」弹的
  // 对话框是压在浏览器页之上的路由；宿主曾把「本页不在栈顶」一律当成「被别的页面盖住」
  // 关掉整栈 → onClosed → 扩展续播视频，对话框确认时要回点的那层弹窗也没了。
  group('查词会话自己的对话框（BUG-4942）', () {
    Future<void> openLookup(
      WidgetTester tester,
      SrsCardLookupController lookup,
    ) async {
      lookup.lookup(
        const SrsCardLookupRequest(
          term: '通う',
          anchor: Rect.fromLTWH(40, 200, 20, 20),
          sentence: '図書館に通っている。',
        ),
      );
      await settlePopup(tester);
      expect(lookup.isOpen, isTrue);
    }

    testWidgets('经 runWithLookupPopupHidden 弹的对话框：不关栈、不回调 onClosed，关窗后弹窗还在', (
      WidgetTester tester,
    ) async {
      int closed = 0;
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        onClosed: () => closed++,
      );
      await openLookup(tester, lookup);
      final Finder host = find.byType(SrsCardLookupHost);
      final DictionaryPageMixin page =
          tester.state(host) as DictionaryPageMixin;
      final BuildContext context = tester.element(host);
      final Future<void> dialog = page.runWithLookupPopupHidden<void>(
        () => showDialog<void>(
          context: context,
          builder: (BuildContext _) =>
              const Dialog(child: SizedBox(key: ValueKey<String>('dlg'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey<String>('dlg')), findsOneWidget);
      expect(lookup.isOpen, isTrue);
      expect(closed, 0);
      // 反馈 F-B3nyup5x：对话框期间浮层（含停靠的弹窗 WebView）必须还挂着，不然对话框
      // 确认回点「+」时那层弹窗的 State 已释放，制卡报「查词弹窗已经关掉了」。
      expect(
        find.byType(LookupOverlayNavigator, skipOffstage: false),
        findsOneWidget,
      );

      Navigator.of(
        tester.element(find.byKey(const ValueKey<String>('dlg'))),
      ).pop();
      await dialog;
      await tester.pump(const Duration(milliseconds: 400));
      expect(lookup.isOpen, isTrue);
      expect(lookup.debugVisibleDepth, 1);
      expect(closed, 0);

      lookup.closeAll();
      await tester.pump();
      expect(closed, 1);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('别的路由盖住本页（不是查词会话的对话框）：照旧关栈并回调 onClosed', (
      WidgetTester tester,
    ) async {
      int closed = 0;
      final SrsCardLookupController lookup = await pumpCard(
        tester,
        answer: true,
        onClosed: () => closed++,
      );
      await openLookup(tester, lookup);
      final BuildContext context = tester.element(
        find.byType(SrsCardLookupHost),
      );
      unawaited(
        showDialog<void>(
          context: context,
          builder: (BuildContext _) =>
              const Dialog(child: SizedBox(key: ValueKey<String>('other'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(lookup.isOpen, isFalse);
      expect(closed, 1);
      await tester.pump(const Duration(seconds: 2));
    });

    test('高级制卡语境 = 查词所在那句；没有句子时为 null', () {
      expect(srsLookupMiningContext('図書館に通っている。')?.sentence, '図書館に通っている。');
      expect(srsLookupMiningContext(''), isNull);
    });
  });

  test('弹窗打开时按键闸：翻面 / 评分键吞掉，Esc 关一层；没开时不管', () {
    final SrsCardLookupController lookup = SrsCardLookupController(
      settings: () => (tap: true, hoverAuto: false),
    );
    addTearDown(lookup.dispose);
    expect(lookup.guardBridgeToken('Space'), isFalse);
    expect(srsLookupSwallowedKeys, contains(LogicalKeyboardKey.space));
    expect(srsLookupSwallowedKeys, contains(LogicalKeyboardKey.digit3));
    expect(srsLookupSwallowedKeys, contains(LogicalKeyboardKey.enter));
  });
}

const String _onePixelPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// 落卡成功并带回 note id 的本机制卡仓库替身。
class _LandingAnkiRepository extends FakeAnkiRepository {
  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    minedContexts.add(context);
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 7),
      deckName: 'Deck',
    );
  }
}

/// 能给制卡提供媒体素材的假取词表面（app 内浏览器扩展查词表面的替身）。
class _FakeMediaSource
    implements SrsCardLookupSurface, SrsCardLookupMediaSource {
  /// false = 此刻没有媒体（回 null）。
  bool hasMedia = true;

  /// 给一个 YouTube 零长度时间窗（管线在落卡前就中止）。
  bool youtubeZeroWindow = false;

  /// 只有字幕时间窗、没有帧也没有可裁流（受保护画面）。
  bool cueWithoutMedia = false;

  final List<
    ({Map<String, String> fields, String? documentTitle, String? sourceUrl})
  >
  calls =
      <
        ({Map<String, String> fields, String? documentTitle, String? sourceUrl})
      >[];

  @override
  Future<ImmersionMinePayload?> miningMediaPayload(
    Map<String, String> fields, {
    required String? documentTitle,
    required String? sourceUrl,
  }) async {
    calls.add((
      fields: fields,
      documentTitle: documentTitle,
      sourceUrl: sourceUrl,
    ));
    if (!hasMedia) return null;
    if (cueWithoutMedia) {
      return ImmersionMinePayload(
        fields: fields,
        sentence: fields['sentence'] ?? '',
        cueStartMs: 61000,
        clipStartMs: 60800,
        clipEndMs: 64700,
      );
    }
    return ImmersionMinePayload(
      fields: fields,
      sentence: fields['sentence'] ?? '',
      documentTitle: documentTitle,
      sourceUrl: sourceUrl,
      // 页面的当前解码帧（1×1 PNG）：沉浸制卡不出无媒体的空壳卡。
      screenshotBytes: youtubeZeroWindow ? null : base64Decode(_onePixelPng),
      youtubeVideoId: youtubeZeroWindow ? 'vid' : null,
      clipStartMs: youtubeZeroWindow ? 1000 : null,
      clipEndMs: youtubeZeroWindow ? 1000 : null,
    );
  }

  @override
  bool lookupAt(Offset globalPosition, {required bool fromHover}) => false;

  @override
  void onLookupStateChanged({
    required bool open,
    required SrsCardLookupSurface? origin,
  }) {}
}
