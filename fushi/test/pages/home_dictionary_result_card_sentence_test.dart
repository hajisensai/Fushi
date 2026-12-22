import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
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

/// BUG-4209：查词页结果区点 ✓（这个词以前制过卡）→ 操作单「覆写」，以及 ☆ 收藏，
/// 都要带上源文本条那一句作例句。真 [HomeDictionaryPage] + 注入的假 Anki 后端 /
/// 内存 DB：从结果区 [DictionaryPopupWebView] 上真正接的那几个回调发起，断言落到
/// 后端 / DB 的 sentence。
///
/// 源文本 `_source` 有两句：主查词的命中段锚在条首，所以结果区语境是第一句。
const String _source = 'と言いつつ。次の文';
const String _firstSentence = 'と言いつつ。';

class _AppModel extends AppModel {
  _AppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _AppModelTheme
        ? theme
        : (_AppModelTheme(theme)..onPreferencesLoaded()),
  );

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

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
  }) async => DictionarySearchResult(
    searchTerm: query.rawTerm,
    // 引擎按最长匹配回报命中长度：查询串都以这个词开头。
    bestLength: 'と言いつつ'.length,
    entries: <DictionaryEntry>[DictionaryEntry(word: 'と言いつつ')],
    headwordCount: 1,
  );

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _AppModelDict _unwiredDict = _AppModelDict(unwiredTestDatabase());

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _AppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _AppModelPrefs ? prefsRepo : _AppModelPrefs(prefsRepo),
      );
}

/// [_AppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _AppModelDict extends DictionaryRepository {
  _AppModelDict(super.db, {super.onHistoryLoaded, super.isLowMemory});

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

/// [_AppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _AppModelPrefs extends PreferencesRepository {
  _AppModelPrefs(super.base) : super.sharing();

  @override
  bool get autoSearchEnabled => false;

  @override
  double get defaultDictionaryFontSize => 26;

  @override
  double get dictionaryFontSize => 26;
}

/// [_AppModel] 覆写的 [ThemeNotifier] 成员。
class _AppModelTheme extends ThemeNotifier {
  _AppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

/// 卡已在 Anki 里（一张 noteId=42）；按 id 覆写成功并记下落卡用的句子。
class _ExistingCardRepo extends BaseAnkiRepository {
  final List<String> overwriteSentences = <String>[];
  final List<Map<String, dynamic>> overwritePayloads = <Map<String, dynamic>>[];

  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) async => const <MinedNoteRef>[
    MinedNoteRef(
      note: AnkiNoteHandle(collection: 'test', noteId: 42),
      preview: 'と言いつつ',
    ),
  ];

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    overwriteSentences.add(context.sentence);
    overwritePayloads.add(jsonDecode(rawPayloadJson) as Map<String, dynamic>);
    return MineOutcome.success(note: note);
  }

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('unused');
  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => const MineOutcome.success();
  @override
  Future<bool> isDuplicate(String expression, String reading) async => true;
  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;
  @override
  Future<bool> createDeck(String name) async => false;
}

Widget _wrap(_AppModel appModel, BaseAnkiRepository repo) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      ankiRepositoryProvider.overrideWith((ref) => repo),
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

Future<void> _search(WidgetTester tester, String term) async {
  final HomeDictionarySearchDebug debug =
      tester.state(find.byType(HomeDictionaryPage))
          as HomeDictionarySearchDebug;
  await tester.runAsync(() => debug.debugSearch(term));
  await tester.pump();
}

/// 结果区那一个 WebView（浮层各层没有「顶部下拉清空」回调，只有结果区接）。
DictionaryPopupWebView _resultWebView(WidgetTester tester) {
  final Finder finder = find.byWidgetPredicate(
    (Widget w) =>
        w is DictionaryPopupWebView && w.host.layout?.onTopPullReleased != null,
  );
  expect(finder, findsOneWidget);
  return tester.widget<DictionaryPopupWebView>(finder);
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

  testWidgets('结果区 ✓ →「覆写」：落卡的 sentence 是源文本条那一句', (WidgetTester tester) async {
    final _AppModel appModel = _AppModel();
    final _ExistingCardRepo repo = _ExistingCardRepo();
    await tester.pumpWidget(_wrap(appModel, repo));
    await tester.pump();
    await _search(tester, _source);

    final DictionaryPopupWebView web = _resultWebView(tester);
    expect(
      web.host.mining!.onMinedCardAction,
      isNotNull,
      reason: '没接时桥回空结果，点 ✓ 静默无反应（BUG-4209 原症状）',
    );

    // popup.js 交给 minedCardAction 桥的字段不带 sentence（查词页没有「当前句」）。
    final Future<MinePopupResult> pending = web.host.mining!.onMinedCardAction!(
      <String, String>{'expression': 'と言いつつ', 'reading': 'といいつつ'},
    );
    await tester.pumpAndSettle();
    // 操作单：每张命中卡一颗「覆写」（编辑图标）。
    await tester.tap(find.byIcon(FushiIcons.edit).last);
    await tester.pumpAndSettle();
    final MinePopupResult result = await pending;

    expect(result.note?.noteId, 42);
    expect(repo.overwriteSentences, <String>[_firstSentence]);
    expect(repo.overwritePayloads.single['sentence'], _firstSentence);
  });

  testWidgets('结果区 ☆：收藏随词落源文本条那一句', (WidgetTester tester) async {
    final FushiDatabase db = _testHost.db;
    final _AppModel appModel = _AppModel();
    await tester.pumpWidget(_wrap(appModel, _ExistingCardRepo()));
    await tester.pump();
    await _search(tester, _source);

    final DictionaryPopupWebView web = _resultWebView(tester);
    final bool? added = await tester.runAsync(
      () => web.host.favorites!.onFavoriteEntry!(<String, String>{
        'expression': 'と言いつつ',
        'reading': 'といいつつ',
        'glossary': 'while saying',
      }),
    );
    expect(added, isTrue);
    final List<FavoriteWordRow>? rows = await tester.runAsync(
      db.getAllFavoriteWords,
    );
    expect(rows!.single.sentence, _firstSentence);
  });

  testWidgets('结果区「复制当前句」：给源文本条那一句；只查一个词时不画按钮（BUG-6307）', (
    WidgetTester tester,
  ) async {
    final _AppModel appModel = _AppModel();
    await tester.pumpWidget(_wrap(appModel, _ExistingCardRepo()));
    await tester.pump();
    await _search(tester, _source);
    final PopupSentenceBridge? withSource = _resultWebView(
      tester,
    ).host.sentences;
    expect(await withSource?.onCopySentence?.call(), _firstSentence);

    await _search(tester, 'と言いつつ');
    expect(_resultWebView(tester).host.sentences?.onCopySentence, isNull);
  });

  testWidgets('结果区接了排队覆写与高级制卡入口（与浮层各层同一套）', (WidgetTester tester) async {
    final _AppModel appModel = _AppModel();
    await tester.pumpWidget(_wrap(appModel, _ExistingCardRepo()));
    await tester.pump();
    await _search(tester, _source);

    final DictionaryPopupWebView web = _resultWebView(tester);
    for (final PopupBridge bridge in <PopupBridge>[
      PopupBridge.mineEntry,
      PopupBridge.updateEntry,
      PopupBridge.minedCardAction,
      PopupBridge.duplicateCheck,
      PopupBridge.overwriteTargetNoteId,
      PopupBridge.queueOverwrite,
      PopupBridge.openInAnki,
      PopupBridge.openAdvancedMining,
      PopupBridge.favoriteEntry,
      PopupBridge.favoriteCheck,
    ]) {
      expect(
        web.host.supports(bridge),
        isTrue,
        reason: '结果区缺少 ${bridge.wireName}',
      );
    }
    expect(web.host.supports(PopupBridge.hostInputToken), isFalse);
  });
}
