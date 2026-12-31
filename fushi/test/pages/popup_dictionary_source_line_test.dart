import 'dart:async';
import 'dart:convert';

import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/popup_main.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:drift/native.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart' show FavoriteWordRow, FushiDatabase;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/shaped_lookup_text_test_helpers.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

/// BUG-2899 / BUG-2900：截屏识字 / 悬浮字幕点字把「被点字所在的整行 + 被点字下标」
/// 交给 app 外查词窗。查词窗必须：
///   - 源文本条保留整行（此前宿主先切成单词，整行就此丢失，条上只剩那个词）；
///   - 首查从被点字起做扫描查词，高亮锚在被点字上；
///   - 制卡时用整行补 `{sentence}`（此前句子恒空）。
/// 真页面 + 假词典 + 假 Anki 仓库跑，查词与制卡两段真实代码都在测试路径上。
class _SourceLineAppModel extends AppModel {
  _SourceLineAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _SourceLineAppModelTheme();
  }

  final List<String> searched = <String>[];

  /// 这些查询串返回一条汉字结果（其余一律空结果）：原地跳转（[navigatePopupInPlace]）
  /// 只在有结果时才换词，汉字结果不触发自动朗读，测试路径最短。
  final Set<String> kanjiHits = <String>{};

  /// Query -> headword of the one term entry it returns.
  final Map<String, String> wordHits = <String, String>{};

  /// A term entry triggers auto-read on lookup: no audio sources here.
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

  @override
  bool get isInitialised => true;

  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(this);

  @override
  int get maximumTerms => 10;

  // 外部查词卡宽高读「app 外覆盖窗有效最大宽高」（K9YPrjtZE1），本桩没有 prefsRepo。
  @override
  LookupSize get overlayLookupEffectiveSize =>
      LookupSize(prefsRepo.popupMaxWidth, kLookupPopupDefaultHeight);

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
    searched.add(query.rawTerm);
    final String? word = wordHits[query.rawTerm];
    if (word != null) {
      return DictionarySearchResult(
        searchTerm: query.rawTerm,
        entries: <DictionaryEntry>[
          DictionaryEntry(word: word, reading: '', meaning: 'm'),
        ],
      );
    }
    if (kanjiHits.contains(query.rawTerm)) {
      return DictionarySearchResult(
        searchTerm: query.rawTerm,
        kanjiResults: <FushiKanjiResult>[
          FushiKanjiResult(
            character: query.rawTerm,
            onyomi: '',
            kunyomi: '',
            radical: '',
            strokes: 0,
            meanings: const <String>[],
            dictName: 'test',
          ),
        ],
      );
    }
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _SourceLineAppModelPrefs
            ? prefsRepo
            : _SourceLineAppModelPrefs(prefsRepo),
      );
}

/// [_SourceLineAppModel] 覆写的 [ThemeNotifier] 成员。
class _SourceLineAppModelTheme extends Fake implements ThemeNotifier {
  @override
  ThemeData get theme => ThemeData.light();

  @override
  ThemeData get darkTheme => ThemeData.dark();

  @override
  ThemeMode get themeMode => ThemeMode.light;

  @override
  double get appUiScale => 1.0;
}

/// [_SourceLineAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _SourceLineAppModelPrefs extends PreferencesRepository {
  _SourceLineAppModelPrefs(super.base) : super.sharing();

  @override
  bool get lowMemoryMode => false;

  @override
  double get popupMaxWidth => 400;

  @override
  double get dictionaryFontSize => 16;
}

/// 带内存主库的桩：收藏真写 FavoriteWords 表（反馈 z26A3IZcKZ）。
class _FavoriteAppModel extends _SourceLineAppModel {
  _FavoriteAppModel(this._db);

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

class _RecordingAnkiRepo extends BaseAnkiRepository {
  final List<AnkiMiningContext> contexts = <AnkiMiningContext>[];
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];

  @override
  Future<AnkiSettings> loadSettings() async => AnkiSettings();

  @override
  Future<void> saveSettings(AnkiSettings s) async {}

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('unused');

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    contexts.add(context);
    payloads.add(jsonDecode(rawPayloadJson) as Map<String, dynamic>);
    return MineOutcome.failure('recorded');
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createDeck(String name) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;
}

Widget _buildApp({
  required AppModel appModel,
  required BaseAnkiRepository repo,
  required String text,
  required int charIndex,
  String? sourceBlock,
  int sourceBlockOffset = -1,
  ValueChanged<String>? onHeadword,
  bool sourceTextCollapsed = false,
  bool embedded = false,
  VoidCallback? onClosed,
}) {
  return ProviderScope(
    overrides: [
      appProvider.overrideWith((ref) => appModel),
      ankiRepositoryProvider.overrideWithValue(repo),
      ...popupMiningTargetTestOverrides(anki: false),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: appModel.navigatorKey,
        home: PopupDictionaryPage(
          lookupEventSource: SrsLookupSource.global,
          searchTerm: text,
          sourceCharIndex: charIndex,
          sourceBlock: sourceBlock,
          sourceBlockOffset: sourceBlockOffset,
          sourceTextCollapsed: sourceTextCollapsed,
          embedded: embedded,
          closeInApp: onClosed ?? () {},
          onHeadword: onHeadword,
        ),
      ),
    ),
  );
}

/// 宿主推来的一次查词（整行 + 被点字下标），与 popup_main 透传给页面的字段同形。
class _Push {
  const _Push(this.text, this.charIndex, this.generation);

  final String text;
  final int charIndex;
  final int generation;
}

/// 常驻同一个 [PopupDictionaryPage] State、经 didUpdateWidget 反复推新词——与 :popup
/// 引擎常驻时第二次及以后的查词同一条路径。
Widget _buildHostedApp({
  required AppModel appModel,
  required BaseAnkiRepository repo,
  required ValueNotifier<_Push> push,
  VoidCallback? onClosed,
}) {
  return ProviderScope(
    overrides: [
      appProvider.overrideWith((ref) => appModel),
      ankiRepositoryProvider.overrideWithValue(repo),
      ...popupMiningTargetTestOverrides(anki: false),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: appModel.navigatorKey,
        home: ValueListenableBuilder<_Push>(
          valueListenable: push,
          builder: (BuildContext context, _Push value, Widget? _) =>
              PopupDictionaryPage(
                lookupEventSource: SrsLookupSource.global,
                searchTerm: value.text,
                searchGeneration: value.generation,
                sourceCharIndex: value.charIndex,
                closeInApp: onClosed ?? () {},
              ),
        ),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

/// 原文条里的那个字。查不到结果时空态会把查询词拆成可点的词块
/// （`LookupRefinePanel`，拍板台 Um72dWD9Cz），同一个字会在词块里再出现一次，
/// 所以按字找必须限定在原文条 [SourceLookupTextPanel] 里。
Rect _sourceGlyphRect(WidgetTester tester, String glyph) => shapedGraphemeRect(
  tester,
  glyph,
  within: find.byType(SourceLookupTextPanel),
);

Offset _sourceGlyphCenter(WidgetTester tester, String glyph) =>
    _sourceGlyphRect(tester, glyph).center;

DictionaryPopupLayer _baseLayer(WidgetTester tester) =>
    tester.widget(find.byType(DictionaryPopupLayer).first);

Future<String?> _mineSentence(
  WidgetTester tester,
  _RecordingAnkiRepo repo,
) async {
  final DictionaryPopupLayer base = _baseLayer(tester);
  final int before = repo.contexts.length;
  await tester.runAsync(
    () =>
        base.onMineEntry!(<String, String>{'expression': 'x', 'sentence': ''}),
  );
  expect(repo.contexts.length, before + 1);
  return repo.contexts.last.sentence;
}

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  // 反馈 Pj1CjbIZel 同类：外部查词窗声明听「查词」那一行，却没有任何制卡出口接过来。
  testWidgets('after-mining setting of the lookup row closes the window', (
    tester,
  ) async {
    Future<int> closesWith(
      AfterMiningPopupAction action, {
      bool embedded = false,
    }) async {
      await tester.runAsync(
        () => ReaderFushiSource.instance.setAfterMiningPopupAction(
          ModuleId.lookup,
          action,
        ),
      );
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      int closed = 0;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: '猫がいる',
          charIndex: 0,
          embedded: embedded,
          onClosed: () => closed++,
        ),
      );
      await _settle(tester);
      _baseLayer(tester).mineSettlement!.begin().settleAccepted();
      await _settle(tester);
      return closed;
    }

    expect(await closesWith(AfterMiningPopupAction.keepOpen), 0);
    expect(await closesWith(AfterMiningPopupAction.close), 1);
    // 伴屏里嵌着的是常驻面板，不是弹窗。
    expect(await closesWith(AfterMiningPopupAction.close, embedded: true), 0);
  });

  // BUG-6937：常驻引擎的热槽在两次查词之间是同一层，只有查词代次会变。
  testWidgets('a card landing after the next lookup leaves the window open', (
    tester,
  ) async {
    await tester.runAsync(
      () => ReaderFushiSource.instance.setAfterMiningPopupAction(
        ModuleId.lookup,
        AfterMiningPopupAction.close,
      ),
    );
    final _SourceLineAppModel appModel = _SourceLineAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final ValueNotifier<_Push> push = ValueNotifier<_Push>(
      const _Push('猫がいる', 0, 1),
    );
    addTearDown(push.dispose);
    int closed = 0;
    await tester.pumpWidget(
      _buildHostedApp(
        appModel: appModel,
        repo: _RecordingAnkiRepo(),
        push: push,
        onClosed: () => closed++,
      ),
    );
    await _settle(tester);
    final PendingMine first = _baseLayer(tester).mineSettlement!.begin();

    push.value = const _Push('犬がいる', 0, 2);
    await _settle(tester);
    first.settleAccepted();
    await _settle(tester);
    expect(closed, 0, reason: 'the window now shows a later lookup');

    _baseLayer(tester).mineSettlement!.begin().settleAccepted();
    await _settle(tester);
    expect(closed, 1);
  });

  testWidgets(
    'embedded dictionary bounds the source like the external popup and keeps '
    'definitions at a fixed size',
    (tester) async {
      final String text = List<String>.generate(
        1600,
        (int i) => String.fromCharCode(0x4e00 + i),
      ).join();
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: text,
          charIndex: 0,
          embedded: true,
        ),
      );
      await _settle(tester);
      final Finder viewport = find.byKey(
        const ValueKey<String>('popup_source_scroll'),
      );
      expect(viewport, findsOneWidget);
      final Finder scrollable = find
          .descendant(of: viewport, matching: find.byType(Scrollable))
          .first;
      final ScrollableState state = tester.state<ScrollableState>(scrollable);
      final double viewportHeight = tester.getSize(viewport).height;
      expect(viewportHeight, greaterThan(0));
      expect(
        tester.getSize(find.byType(SourceLookupTextPanel)).height,
        greaterThan(viewportHeight),
      );
      final Finder definitions = find.byType(DictionaryPopupLayer).first;
      final Rect definitionsBefore = tester.getRect(definitions);
      expect(definitionsBefore.height, greaterThan(0));
      expect(
        definitionsBefore.top,
        greaterThanOrEqualTo(tester.getRect(viewport).bottom),
      );
      await scrollShapedGraphemeIntoViewport(
        tester,
        viewport: viewport,
        grapheme: text[1599],
      );
      await tester.pumpAndSettle();
      expect(state.position.pixels, greaterThan(0));
      expect(tester.getRect(definitions), definitionsBefore);
      await tester.tapAt(_sourceGlyphCenter(tester, text[1599]));
      await _settle(tester);
      expect(appModel.searched.last, text.substring(1599));
      expect(
        tester
            .widget<SourceLookupTextPanel>(find.byType(SourceLookupTextPanel))
            .text,
        text,
      );
      expect(tester.getRect(definitions), definitionsBefore);
      final double scrolled = state.position.pixels;
      await tester.drag(viewport, const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(state.position.pixels, lessThan(scrolled));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'source selection stays visible when the external window shrinks',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 700);
      addTearDown(tester.view.reset);
      final String text = List<String>.generate(
        400,
        (int i) => String.fromCharCode(0x4e00 + i),
      ).join();
      final _SourceLineAppModel hostApp = _SourceLineAppModel();
      await ensureMemoryPrefs(hostApp, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: hostApp,
          repo: _RecordingAnkiRepo(),
          text: text,
          charIndex: 360,
        ),
      );
      await _settle(tester);
      tester.view.physicalSize = const Size(700, 300);
      await tester.pumpAndSettle();
      final Finder viewport = find.byKey(
        const ValueKey<String>('popup_source_scroll'),
      );
      expect(
        tester
            .getRect(viewport)
            .contains(_sourceGlyphCenter(tester, text[360])),
        isTrue,
      );
      expect(
        tester.getSize(find.byType(DictionaryPopupLayer).first).height,
        greaterThan(0),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'collapsed source keeps the complete mining sentence and can reopen',
    (tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      const String text = '今日は良い天気ですね';
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: text,
          charIndex: 5,
          sourceTextCollapsed: true,
        ),
      );
      await _settle(tester);
      expect(find.byType(SourceLookupTextPanel), findsNothing);
      expect(await _mineSentence(tester, repo), text);
      await tester.tap(
        find.byKey(const ValueKey<String>('popup_source_toggle')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SourceLookupTextPanel>(find.byType(SourceLookupTextPanel))
            .text,
        text,
      );
    },
  );

  testWidgets(
    'fypA6aWBRE: toggling source text resizes the definition WebView once '
    'with no per-frame intermediate heights and keeps steady-state height '
    'equal to the visible area',
    (WidgetTester tester) async {
      // 上报手机视口（384×853）：展开长句后源文本占 1/3 高，下方 WebView 与跳转条
      // 跨过矮视口阈值。此前源文本区包 FushiAnimatedSize，每帧改下方 Expanded 的
      // BoxConstraints，Android :popup 的 TLHC WebView 连吃十余次 setSize 停顿跳变。
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(384, 853);
      addTearDown(tester.view.reset);

      const String longSentence =
          '「グラクロ」対人戦で念願の最高クラスに到達したので、自分に戦い方を教えてくれた'
          '“師匠”に勝負を挑む無謀な挑戦記';
      final int tapIndex = longSentence.indexOf('師匠');
      final _SourceLineAppModel appModel = _SourceLineAppModel()
        ..wordHits[longSentence.substring(tapIndex)] = '師匠';
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: longSentence,
          charIndex: tapIndex,
          sourceTextCollapsed: true,
        ),
      );
      await _settle(tester);

      final Finder webViewFinder = find.byType(DictionaryPopupWebView).first;
      final Finder layerFinder = find.byType(DictionaryPopupLayer).first;
      expect(webViewFinder, findsOneWidget);
      final State webViewStateBefore = tester.state(webViewFinder);
      final double collapsedHeight = tester.getSize(webViewFinder).height;
      expect(collapsedHeight, greaterThan(0));
      expect(
        collapsedHeight,
        moreOrLessEquals(tester.getSize(layerFinder).height, epsilon: 0.5),
        reason: '稳态（收起）下 WebView 布局高度必须等于可见层高度，不能靠裁剪藏掉底边。',
      );

      // 点击展开：逐帧泵 400ms（覆盖原 FushiMotion.short 动画窗口），记录每一帧高度。
      await tester.tap(
        find.byKey(const ValueKey<String>('popup_source_toggle')),
      );
      final List<double> expandFrames = <double>[];
      await tester.pump();
      expandFrames.add(tester.getSize(webViewFinder).height);
      for (int i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expandFrames.add(tester.getSize(webViewFinder).height);
      }
      final Set<double> distinctExpandHeights = expandFrames
          .map((double h) => (h * 10).round() / 10)
          .toSet();
      expect(
        distinctExpandHeights,
        hasLength(1),
        reason: '展开源文本期间 WebView 只能一次切到终态高度，不得逐帧变化: $expandFrames',
      );
      final double expandedHeight = distinctExpandHeights.single;
      expect(
        expandedHeight,
        lessThan(collapsedHeight),
        reason: '展开源文本后 WebView 应让出源文本区高度',
      );
      expect(
        expandedHeight,
        moreOrLessEquals(tester.getSize(layerFinder).height, epsilon: 0.5),
        reason: '稳态（展开）下 WebView 布局高度必须等于真实可见高度，否则末尾滚不到。',
      );
      expect(
        tester.getRect(layerFinder).top,
        greaterThanOrEqualTo(
          tester
              .getRect(
                find.byKey(const ValueKey<String>('popup_source_scroll')),
              )
              .bottom,
        ),
      );
      expect(
        tester.state(webViewFinder),
        same(webViewStateBefore),
        reason: '展开源文本不得拆建下方 WebView State',
      );

      // 点击收起：同样验证最多 1 次高度变化，且回到收起稳态高度。
      await tester.tap(
        find.byKey(const ValueKey<String>('popup_source_toggle')),
      );
      final List<double> collapseFrames = <double>[];
      await tester.pump();
      collapseFrames.add(tester.getSize(webViewFinder).height);
      for (int i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        collapseFrames.add(tester.getSize(webViewFinder).height);
      }
      final Set<double> distinctCollapseHeights = collapseFrames
          .map((double h) => (h * 10).round() / 10)
          .toSet();
      expect(
        distinctCollapseHeights,
        hasLength(1),
        reason: '收起源文本期间 WebView 只能一次切回终态高度，不得逐帧变化: $collapseFrames',
      );
      expect(
        distinctCollapseHeights.single,
        moreOrLessEquals(collapsedHeight, epsilon: 0.5),
      );
      expect(
        tester.state(webViewFinder),
        same(webViewStateBefore),
        reason: '收起源文本不得拆建下方 WebView State',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'changing only the collapse flag toggles the source without a new lookup',
    (tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final ValueNotifier<bool> collapsed = ValueNotifier<bool>(false);
      addTearDown(collapsed.dispose);
      const String text = '今日は良い天気ですね';
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appProvider.overrideWith((ref) => appModel),
            ankiRepositoryProvider.overrideWithValue(_RecordingAnkiRepo()),
            ...popupMiningTargetTestOverrides(anki: false),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: appModel.navigatorKey,
              home: ValueListenableBuilder<bool>(
                valueListenable: collapsed,
                builder: (BuildContext context, bool value, Widget? _) =>
                    PopupDictionaryPage(
                      lookupEventSource: SrsLookupSource.global,
                      searchTerm: text,
                      sourceCharIndex: 5,
                      sourceTextCollapsed: value,
                      closeInApp: () {},
                    ),
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.byType(SourceLookupTextPanel), findsOneWidget);
      final int lookups = appModel.searched.length;
      collapsed.value = true;
      await tester.pumpAndSettle();
      expect(find.byType(SourceLookupTextPanel), findsNothing);
      expect(
        appModel.searched.length,
        lookups,
        reason: 'the collapse flag changes visibility only, not the query',
      );
    },
  );

  testWidgets(
    'long external source is bounded and leaves a definition viewport',
    (tester) async {
      final String text = List<String>.generate(
        400,
        (int i) => String.fromCharCode(0x4e00 + i),
      ).join();
      final _SourceLineAppModel hostApp = _SourceLineAppModel();
      await ensureMemoryPrefs(hostApp, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: hostApp,
          repo: _RecordingAnkiRepo(),
          text: text,
          charIndex: 360,
        ),
      );
      await _settle(tester);
      final Finder viewport = find.byKey(
        const ValueKey<String>('popup_source_scroll'),
      );
      final double height = tester.getSize(viewport).height;
      expect(height, greaterThan(0));
      expect(height, lessThan(200));
      final Rect selected = _sourceGlyphRect(tester, text[360]);
      expect(tester.getRect(viewport).contains(selected.center), isTrue);
      expect(
        tester.getSize(find.byType(DictionaryPopupLayer).first).height,
        greaterThan(height),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'BUG-2899: tapped-glyph entry keeps the whole line on the source strip '
    'and scans from the tapped glyph',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      // 截屏识字的行文本是原生字符串；被点的是「天」（UTF-16 下标 5）。
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: '今日は良い天気ですね',
          charIndex: 5,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(appModel.searched, <String>[
        '天気ですね',
      ], reason: '首查是从被点字到行尾的后缀，与在条上点「天」同一条扫描路径。');
      final SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      expect(panel.text, '今日は良い天気ですね', reason: '条上必须是整行，不是切出来的那个词。');
      expect(panel.highlight?.start, 5, reason: '高亮锚在被点的那个字上。');

      // 条上仍能点同一行的别的字（此前整行丢了，左边的字根本不在条上）。
      await tester.tapAt(_sourceGlyphCenter(tester, '今'));
      await tester.pump();
      await tester.pump();
      expect(appModel.searched.last, '今日は良い天気ですね');
    },
  );

  testWidgets(
    'the host lookup reports its matched headword once; a re-scan on the '
    'strip does not',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel()
        ..wordHits['呼んでいた'] = '呼ぶ'
        ..wordHits['私は'] = '私';
      await ensureMemoryPrefs(appModel, tester: tester);
      final List<String> headwords = <String>[];
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: '先生と呼んでいた',
          charIndex: 3,
          onHeadword: headwords.add,
        ),
      );
      await _settle(tester);
      expect(appModel.searched.first, '呼んでいた');
      expect(headwords, <String>['呼ぶ']);

      await tester.tapAt(_sourceGlyphCenter(tester, '先'));
      await _settle(tester);
      expect(headwords, <String>['呼ぶ']);
    },
  );

  testWidgets(
    'BUG-2899: whole-string entries (system PROCESS_TEXT) still look up the '
    'whole string',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: '天気',
          charIndex: -1,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(appModel.searched, <String>['天気']);
      final SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      expect(panel.highlight?.start, 0);
    },
  );

  testWidgets(
    'BUG-2900: mining from the base layer fills {sentence} with the source '
    'line',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: '  今日は良い天気ですね ',
          charIndex: 7,
        ),
      );
      await tester.pump();
      await tester.pump();

      final DictionaryPopupLayer base = tester.widget(
        find.byType(DictionaryPopupLayer).first,
      );
      await tester.runAsync(
        () => base.onMineEntry!(<String, String>{
          'expression': '天気',
          'sentence': '',
        }),
      );

      expect(repo.contexts.single.sentence, '今日は良い天気ですね');
      expect(repo.payloads.single['sentence'], '今日は良い天気ですね');

      // JS 送来的非空句子仍然优先。
      await tester.runAsync(
        () => base.onMineEntry!(<String, String>{
          'expression': '天気',
          'sentence': '別の文',
        }),
      );
      expect(repo.contexts.last.sentence, '別の文');
    },
  );

  testWidgets('BUG-2900: whole-string entries do not invent a sentence', (
    WidgetTester tester,
  ) async {
    final _SourceLineAppModel appModel = _SourceLineAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
    await tester.pumpWidget(
      _buildApp(appModel: appModel, repo: repo, text: '天気', charIndex: -1),
    );
    await tester.pump();
    await tester.pump();

    final DictionaryPopupLayer base = tester.widget(
      find.byType(DictionaryPopupLayer).first,
    );
    await tester.runAsync(
      () => base.onMineEntry!(<String, String>{
        'expression': '天気',
        'sentence': '',
      }),
    );
    expect(repo.contexts.single.sentence, '');
  });

  testWidgets(
    'BUG-2899: the resident page re-looks-up every pushed line through '
    'didUpdateWidget (second and later lookups)',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      final ValueNotifier<_Push> push = ValueNotifier<_Push>(
        const _Push('今日は良い天気ですね', 5, 1),
      );
      addTearDown(push.dispose);
      await tester.pumpWidget(
        _buildHostedApp(appModel: appModel, repo: repo, push: push),
      );
      await _settle(tester);
      final State first = tester.state(find.byType(PopupDictionaryPage));
      expect(appModel.searched, <String>['天気ですね']);

      // 第二次：同一 State，宿主推来另一行、点的是「雨」（UTF-16 下标 3）。
      push.value = const _Push('明日は雨が降る', 3, 2);
      await _settle(tester);
      expect(
        tester.state(find.byType(PopupDictionaryPage)),
        same(first),
        reason: '常驻热页：第二次查词必须走 didUpdateWidget，不是重建',
      );
      expect(appModel.searched.last, '雨が降る');
      final SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      expect(panel.text, '明日は雨が降る');
      expect(panel.highlight?.start, 3);
      expect(await _mineSentence(tester, repo), '明日は雨が降る');

      // 第三次：同一行同一字（只有 generation 变）也要重查。
      push.value = const _Push('明日は雨が降る', 3, 3);
      await _settle(tester);
      expect(appModel.searched.last, '雨が降る');
      expect(appModel.searched.where((String q) => q == '雨が降る').length, 2);
    },
  );

  testWidgets(
    'BUG-2900: a whole-string push after a line push does not keep the '
    'previous line as the sentence',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      final ValueNotifier<_Push> push = ValueNotifier<_Push>(
        const _Push('今日は良い天気ですね', 5, 1),
      );
      addTearDown(push.dispose);
      await tester.pumpWidget(
        _buildHostedApp(appModel: appModel, repo: repo, push: push),
      );
      await _settle(tester);
      expect(await _mineSentence(tester, repo), '今日は良い天気ですね');

      // 系统划词复用常驻窗：查询串「天気」恰好也是上一行的子串，句子仍不得残留。
      push.value = const _Push('天気', -1, 2);
      await _settle(tester);
      expect(appModel.searched.last, '天気');
      expect(await _mineSentence(tester, repo), '');
    },
  );

  testWidgets(
    'BUG-2900: mining after a search-bar submit carries no source sentence',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: '今日は良い天気ですね',
          charIndex: 5,
        ),
      );
      await _settle(tester);

      final PopupDictionarySearchBar bar = tester.widget(
        find.byType(PopupDictionarySearchBar),
      );
      // 用户在搜索栏另查一个词：结果与那一行无关（即便它恰是行的子串）。
      bar.onSubmit('天気');
      await _settle(tester);
      expect(appModel.searched.last, '天気');
      expect(await _mineSentence(tester, repo), '');
    },
  );

  testWidgets(
    'BUG-2900: in-place navigation to a link whose term is a substring of '
    'the line does not fill the line as the sentence',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel()
        ..kanjiHits.add('天');
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: '今日は良い天気ですね',
          charIndex: 5,
        ),
      );
      await _settle(tester);
      expect(await _mineSentence(tester, repo), '今日は良い天気ですね');

      // 基础层点释义里的汉字链接「天」：原地跳转，基础层查询串变成「天」。
      _baseLayer(tester).onLinkClick('天', Rect.zero);
      await _settle(tester);
      expect(appModel.searched.last, '天');
      expect(
        await _mineSentence(tester, repo),
        '',
        reason: '「天」是行的子串，但这条词条出自释义链接，不出自这一行',
      );

      // 再在源文本条上点行里的字：词条重新出自这一行，句子回来。
      await tester.tapAt(_sourceGlyphCenter(tester, '今'));
      await _settle(tester);
      expect(appModel.searched.last, '今日は良い天気ですね');
      expect(await _mineSentence(tester, repo), '今日は良い天気ですね');
    },
  );

  testWidgets(
    'BUG-3487: a screen-OCR line mines the whole sentence from its text block',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      // 竖排：一句被 ML Kit 拆成三行；用户点的是第二行「良」。
      const String block = '今日は\n良い天気ですね。\n散歩に行こう。';
      const String line = '良い天気ですね。';
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: line,
          charIndex: 0,
          sourceBlock: block,
          sourceBlockOffset: block.indexOf(line),
        ),
      );
      await _settle(tester);

      final SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      // 反馈 8Su1XoCjtl：源文本条也是跨行拼回的整句，被点的「良」在条上第 3 个字。
      expect(panel.text, '今日は良い天気ですね。');
      expect(panel.initialCharIndex, 3);
      expect(appModel.searched.first, '良い天気ですね。散歩に行こう。');
      expect(
        await _mineSentence(tester, repo),
        '今日は良い天気ですね。',
        reason: '句子是块里含被点字的整句，跨行拼回，不含下一句',
      );
    },
  );

  testWidgets(
    'BUG-3487: tapping another glyph on the strip re-picks its sentence',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      const String block = 'まだ早い。\nもう行く。今日は雨';
      const String line = 'もう行く。今日は雨';
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: line,
          charIndex: 0,
          sourceBlock: block,
          sourceBlockOffset: block.indexOf(line),
        ),
      );
      await _settle(tester);
      expect(await _mineSentence(tester, repo), 'もう行く。');

      // 同一行上点「雨」：它在块里的下一句。
      await tester.tapAt(_sourceGlyphCenter(tester, '雨'));
      await _settle(tester);
      expect(appModel.searched.last, '雨');
      expect(await _mineSentence(tester, repo), '今日は雨');
    },
  );

  testWidgets(
    'feedback 8Su1XoCjtl: the source strip shows the whole sentence across '
    'OCR line breaks, not only the tapped line',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      // 「スタンプ」被折成「…スタン」/「プが…」两行，句首还在上一行。点的是「ス」。
      const String block = 'さっき\n新しいコラボLINEスタン\nプが映りました。次は';
      const String line = '新しいコラボLINEスタン';
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: line,
          charIndex: line.indexOf('ス'),
          sourceBlock: block,
          sourceBlockOffset: block.indexOf(line),
        ),
      );
      await _settle(tester);

      final SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      expect(panel.text, 'さっき新しいコラボLINEスタンプが映りました。');
      expect(
        panel.initialCharIndex,
        'さっき新しいコラボLINE'.length,
        reason: '被点的「ス」换算到整句里的位置',
      );
      expect(appModel.searched.first, 'スタンプが映りました。次は');
      expect(await _mineSentence(tester, repo), 'さっき新しいコラボLINEスタンプが映りました。');

      // 下一行折过来的字也在条上，能直接点。
      await tester.tapAt(_sourceGlyphCenter(tester, '映'));
      await _settle(tester);
      expect(appModel.searched.last, '映りました。次は');
      expect(await _mineSentence(tester, repo), 'さっき新しいコラボLINEスタンプが映りました。');
    },
  );

  testWidgets(
    'BUG-4707: a word wrapped onto the next OCR line is looked up across the '
    'line break, from the host and from the strip',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      // 「天気」被折成两行：第一行末尾「天」、第二行开头「気」。用户点的是「天」。
      const String block = '今日は良い天\n気ですね。\n散歩に行こう。';
      const String line = '今日は良い天';
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: repo,
          text: line,
          charIndex: 5,
          sourceBlock: block,
          sourceBlockOffset: block.indexOf(line),
        ),
      );
      await _settle(tester);

      expect(
        appModel.searched.first,
        '天気ですね。散歩に行こう。',
        reason: '查词串从被点字起跨过折行接上块里的后续行，不在行尾截断',
      );
      final SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      // 反馈 8Su1XoCjtl：条上是跨行拼回的整句，被点的「天」在条上第 5 个字。
      expect(panel.text, '今日は良い天気ですね。');
      expect(panel.initialCharIndex, 5);
      expect(await _mineSentence(tester, repo), '今日は良い天気ですね。');

      // 条上再点「良」：后缀同样接上下一行。
      await tester.tapAt(_sourceGlyphCenter(tester, '良'));
      await _settle(tester);
      expect(appModel.searched.last, '良い天気ですね。散歩に行こう。');
      expect(await _mineSentence(tester, repo), '今日は良い天気ですね。');
    },
  );

  testWidgets(
    'BUG-4707: a Latin line with trailing whitespace still joins the next '
    'line with one space',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      // 行内后缀是 trim 后的行，续文的空格要按去掉行尾空白后的末字判断。
      const String block = 'I like the \nweather today';
      const String line = 'I like the ';
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: line,
          charIndex: 7,
          sourceBlock: block,
          sourceBlockOffset: 0,
        ),
      );
      await _settle(tester);
      expect(appModel.searched.first, 'the weather today');
    },
  );

  testWidgets(
    'BUG-3487: a block that does not contain the line at the given offset '
    'falls back to the whole line',
    (WidgetTester tester) async {
      final _RecordingAnkiRepo repo = _RecordingAnkiRepo();
      final _SourceLineAppModel hostApp = _SourceLineAppModel();
      await ensureMemoryPrefs(hostApp, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: hostApp,
          repo: repo,
          text: 'もう行く。今日は雨',
          charIndex: 0,
          sourceBlock: 'まだ早い。もう行く。今日は雨',
          sourceBlockOffset: 1,
        ),
      );
      await _settle(tester);
      expect(
        await _mineSentence(tester, repo),
        'もう行く。今日は雨',
        reason: '偏移错位时绝不截错位的句子',
      );
    },
  );

  testWidgets('PopupDictApp hands its shortcut registry to the whole window', (
    WidgetTester tester,
  ) async {
    // 查词窗不经 app 根的 wrapWithGlobalNavigation；「弹窗设置」面板外的按键从
    // ShortcutBindingScope 取绑定，缺了就在按下的那一刻抛。
    final _SourceLineAppModel appModel = _SourceLineAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appProvider.overrideWith((ref) => appModel),
          ...popupMiningTargetTestOverrides(),
        ],
        child: const PopupDictApp(),
      ),
    );
    await _settle(tester);
    final NavigatorState navigator = tester.state(find.byType(Navigator).first);
    expect(
      ShortcutBindingScope.of(navigator.context),
      same(appModel.shortcutRegistry),
    );
  });

  testWidgets(
    'BUG-2899: PopupDictApp hands the whole line from the native channel to '
    'the page without cutting it into a word',
    (WidgetTester tester) async {
      final _SourceLineAppModel appModel = _SourceLineAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      const MethodChannel channel = FushiChannels.popup;
      final TestDefaultBinaryMessengerBinding binding =
          TestDefaultBinaryMessengerBinding.instance;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (MethodCall call) async => call.method == 'getInitialProcessText'
            ? <String, Object>{
                'text': 'initial sentence',
                'charIndex': 0,
                'sourceTextCollapsed': true,
              }
            : null,
      );
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appProvider.overrideWith((ref) => appModel),
            ...popupMiningTargetTestOverrides(),
          ],
          child: const PopupDictApp(),
        ),
      );
      await _settle(tester);

      expect(
        find.byType(SourceLookupTextPanel),
        findsNothing,
        reason: 'the cold request can initially collapse the source',
      );
      expect(
        tester
            .widget<PopupDictionaryPage>(find.byType(PopupDictionaryPage))
            .sourceTextCollapsed,
        isTrue,
      );
      appModel.searched.clear();

      Future<void> nativePush(
        String text,
        int charIndex, {
        String? block,
        int blockOffset = -1,
        bool? sourceTextCollapsed,
      }) async {
        final ByteData message = const StandardMethodCodec().encodeMethodCall(
          MethodCall('onNewProcessText', <String, Object>{
            'text': text,
            'charIndex': charIndex,
            if (block != null) 'sourceBlock': block,
            if (block != null) 'sourceBlockOffset': blockOffset,
            if (sourceTextCollapsed != null)
              'sourceTextCollapsed': sourceTextCollapsed,
          }),
        );
        unawaited(
          binding.defaultBinaryMessenger.handlePlatformMessage(
            channel.name,
            message,
            (ByteData? _) {},
          ),
        );
        await _settle(tester);
      }

      await nativePush('今日は良い天気ですね', 5);
      expect(appModel.searched, <String>[
        '天気ですね',
      ], reason: '宿主不再切词：首查是整行里被点字起的后缀，由查词页做扫描');
      SourceLookupTextPanel panel = tester.widget(
        find.byType(SourceLookupTextPanel),
      );
      expect(panel.text, '今日は良い天気ですね');

      // 热页第二次推词：仍是整行进页面。
      await nativePush('明日は雨が降る', 3);
      expect(appModel.searched.last, '雨が降る');
      panel = tester.widget(find.byType(SourceLookupTextPanel));
      expect(panel.text, '明日は雨が降る');

      await nativePush('明日は雨が降る', 3, sourceTextCollapsed: true);
      expect(find.byType(SourceLookupTextPanel), findsNothing);
      await nativePush('明日は雨が降る', 3);
      expect(
        find.byType(SourceLookupTextPanel),
        findsOneWidget,
        reason:
            'omitted visibility on an identical warm request restores the default',
      );

      // BUG-3487：截屏识字带上所属块，页面拿到块全文与本行起点。
      const String block = '朝から\n明日は雨が降る\nらしい。';
      await nativePush('明日は雨が降る', 3, block: block, blockOffset: 4);
      PopupDictionaryPage page = tester.widget(
        find.byType(PopupDictionaryPage),
      );
      expect(page.sourceBlock, block);
      expect(page.sourceBlockOffset, 4);

      // 再推一个不带块的（悬浮字幕 / 系统划词）：块不得残留。
      await nativePush('明日は雨が降る', 3);
      page = tester.widget(find.byType(PopupDictionaryPage));
      expect(page.sourceBlock, isNull);
      expect(page.sourceBlockOffset, -1);
    },
  );

  testWidgets(
    'z26A3IZcKZ: the external popup wires the star to FavoriteWords and '
    'stores the source line as the sentence',
    (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final _FavoriteAppModel appModel = _FavoriteAppModel(db)
        ..wordHits['天気ですね'] = '天気';
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(
        _buildApp(
          appModel: appModel,
          repo: _RecordingAnkiRepo(),
          text: '今日は良い天気ですね',
          charIndex: 5,
        ),
      );
      await _settle(tester);
      final DictionaryPopupLayer base = _baseLayer(tester);
      expect(
        base.onFavoriteEntry,
        isNotNull,
        reason: '回调为 null 时 favoriteEntry 桥直接回 false：☆ 点了没反应、不落库。',
      );
      expect(base.onFavoriteCheck, isNotNull);
      // BUG-6307：「复制当前句」此前没接，与 ☆ 同一句。
      expect(await base.onCopySentence?.call(), '今日は良い天気ですね');

      final Map<String, String> fields = <String, String>{
        'expression': '天気',
        'reading': 'てんき',
        'glossary': 'weather',
        'sentence': '',
      };
      expect(await tester.runAsync(() => base.onFavoriteEntry!(fields)), true);
      expect(
        await tester.runAsync(() => base.onFavoriteCheck!('天気', 'てんき')),
        true,
      );
      final List<FavoriteWordRow> rows = (await tester.runAsync(
        db.getAllFavoriteWords,
      ))!;
      expect(rows, hasLength(1));
      expect(rows.single.expression, '天気');
      expect(rows.single.glossary, 'weather');
      expect(
        rows.single.sentence,
        '今日は良い天気ですね',
        reason: '原句与基础层制卡的 `{sentence}` 同源：外部入口带来的那一行。',
      );

      // 再点一次是取消收藏。
      expect(await tester.runAsync(() => base.onFavoriteEntry!(fields)), false);
      expect(await tester.runAsync(db.getAllFavoriteWords), isEmpty);

      // 收起 toast 的计时器，再关库。
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(db.close);
    },
  );
}
