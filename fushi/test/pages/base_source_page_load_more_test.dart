import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

/// TODO-962: the reader / audiobook (base_source_page) dictionary popup used to
/// hard-code `allLoaded: true` and never wired `onScrolledToBottom`, so the
/// popup was stuck on the first page (`maximumTerms`). Because `maximumTerms`
/// budgets by glossary **lines**, a single high-frequency headword's glossary
/// could eat the whole budget, leaving just 1 headword — while the home tab and
/// the video popup paged correctly (the only difference was this flag + the
/// load-more wiring).
///
/// These tests assert, via the `debugPopupStack` hook + the public
/// `loadMoreForLayer` entry point (the real [DictionaryPopupWebView] cannot be
/// instantiated in the unit-test harness), that:
///   (a) a truncated first page reports `allLoaded == false`;
///   (b) `loadMoreForLayer` grows the headword count;
///   (c) reaching the real end flips `allLoaded` back to true.
/// A source-scan guard locks the `onScrolledToBottom` wiring rendering can't.

/// Builds [count] distinct term entries (one headword each).
List<DictionaryEntry> _buildEntries(int count) {
  return List<DictionaryEntry>.generate(
    count,
    (int i) => DictionaryEntry(
      dictionaryName: 'dict',
      word: 'word$i',
      reading: 'reading$i',
      // A multi-line glossary mimics a high-frequency headword whose many
      // gloss lines eat the line-budget — the very shape that left only 1
      // headword before the fix. (The page only counts entries, so the line
      // count here is illustrative, not load-bearing for the assertions.)
      meaning: 'line a\nline b\nline c',
    ),
  );
}

class LoadMoreTestAppModel extends AppModel {
  LoadMoreTestAppModel({required this.totalAvailable})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _LoadMoreTestAppModelTheme();
  }

  /// Total headwords the (fake) dictionary can return for the query. A request
  /// with `overrideMaximumTerms < totalAvailable` is truncated (allLoaded
  /// false); once the cap reaches/exceeds it the full set returns (allLoaded
  /// true), exactly like the real FFI lookup honoring the cap.
  final int totalAvailable;

  int lastOverrideMaximumTerms = 0;

  /// 每次带来源 ruby 的查询收到的区间（[searchDictionaryWithRuby]）。
  final List<List<FushiRubySpan>> rubyQueries = <List<FushiRubySpan>>[];

  @override
  Future<DictionarySearchResult> searchDictionaryWithRuby({
    required String searchTerm,
    required List<FushiRubySpan> rubySpans,
    bool searchWithWildcards = false,
    int? overrideMaximumTerms,
  }) async {
    if (rubySpans.isEmpty) {
      return searchDictionary(
        searchTerm: searchTerm,
        searchWithWildcards: searchWithWildcards,
        overrideMaximumTerms: overrideMaximumTerms,
      );
    }
    rubyQueries.add(rubySpans);
    final DictionarySearchResult plain = await searchDictionary(
      searchTerm: searchTerm,
      searchWithWildcards: searchWithWildcards,
      overrideMaximumTerms: overrideMaximumTerms,
    );
    // 模拟引擎的读音排序：读音吻合来源 ruby 的那条提到最前。
    final String wanted = rubySpans.first.reading;
    final List<DictionaryEntry> ranked = <DictionaryEntry>[
      ...plain.entries.where((DictionaryEntry e) => e.reading == wanted),
      ...plain.entries.where((DictionaryEntry e) => e.reading != wanted),
    ];
    return DictionarySearchResult(
      searchTerm: searchTerm,
      entries: ranked,
      headwordCount: plain.headwordCount,
      truncated: plain.truncated,
    );
  }

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  // autoReadOnLookup defaults true; with non-empty results the lookup auto-reads
  // the first entry, which resolves audio via [audioSourceConfigs] → prefsRepo
  // (not wired in this fake). Return no sources so the auto-read resolves to no
  // audio instead of NPE-ing on prefsRepo — load-more behaviour is unaffected.
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  Future<DictionarySearchResult> searchDictionary({
    required String searchTerm,
    required bool searchWithWildcards,
    int? overrideMaximumTerms,
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    final int cap = overrideMaximumTerms ?? maximumTerms;
    lastOverrideMaximumTerms = cap;
    final int n = cap < totalAvailable ? cap : totalAvailable;
    // BUG-1478：假件必须自己声明「截断了没有 / 有几个词头」。
    // 以前消费方靠 `entries.length < cap` 反推，那个反推在预算单位=词头之后
    // 彻底错位（一个词头能带 N 条 entries），所以真值改由构造方显式给出。
    // 本假件里一条 entry 就是一个词头，故 headwordCount == n。
    return DictionarySearchResult(
      searchTerm: searchTerm,
      entries: _buildEntries(n),
      headwordCount: n,
      truncated: n < totalAvailable,
    );
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LoadMoreTestAppModelPrefs
            ? prefsRepo
            : _LoadMoreTestAppModelPrefs(prefsRepo),
      );
}

/// [LoadMoreTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _LoadMoreTestAppModelPrefs extends PreferencesRepository {
  _LoadMoreTestAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupMaxHeight => 360;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;
}

/// [LoadMoreTestAppModel] 覆写的 [ThemeNotifier] 成员。
class _LoadMoreTestAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class LoadMoreHostPage extends BaseSourcePage {
  const LoadMoreHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<LoadMoreHostPage> createState() =>
      LoadMoreHostPageState();
}

class LoadMoreHostPageState extends BaseSourcePageState<LoadMoreHostPage> {
  Future<void> search(
    String term, {
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
  }) {
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 8, 8),
      rubySpans: rubySpans,
    );
  }

  // Does NOT render buildDictionary(): the warm slot would mount a real
  // DictionaryPopupWebView the harness cannot instantiate. The popup-stack
  // lifecycle is asserted via debugPopupStack + loadMoreForLayer.
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

Widget _buildApp({
  required AppModel appModel,
  required GlobalKey<LoadMoreHostPageState> hostKey,
}) {
  return ProviderScope(
    overrides: [appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (context, child) => child ?? const SizedBox.shrink(),
        home: Scaffold(body: LoadMoreHostPage(key: hostKey)),
      ),
    ),
  );
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  testWidgets(
    'truncated first page reports allLoaded=false (not hard-coded true)',
    (WidgetTester tester) async {
      // 25 available, cap 10 → first page is truncated.
      final appModel = LoadMoreTestAppModel(totalAvailable: 25);
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<LoadMoreHostPageState>();

      await tester.pumpWidget(_buildApp(appModel: appModel, hostKey: hostKey));
      await tester.pump();
      await tester.pump();

      await hostKey.currentState!.search('高');
      final stack = hostKey.currentState!.debugPopupStack;
      expect(stack, hasLength(1));
      expect(stack.single.entryCount, 10);
      expect(
        stack.single.allLoaded,
        isFalse,
        reason: 'a truncated first page must keep load-more open',
      );
    },
  );

  testWidgets('full first page reports allLoaded=true', (
    WidgetTester tester,
  ) async {
    // Only 4 available, cap 10 → full set fits the first page.
    final appModel = LoadMoreTestAppModel(totalAvailable: 4);
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<LoadMoreHostPageState>();

    await tester.pumpWidget(_buildApp(appModel: appModel, hostKey: hostKey));
    await tester.pump();
    await tester.pump();

    await hostKey.currentState!.search('稀');
    final stack = hostKey.currentState!.debugPopupStack;
    expect(stack.single.entryCount, 4);
    expect(
      stack.single.allLoaded,
      isTrue,
      reason: 'a non-truncated first page must close load-more',
    );
  });

  testWidgets('loadMoreForLayer grows the headword count and ends correctly', (
    WidgetTester tester,
  ) async {
    // 25 available: page 1 = 10, page 2 = 20, page 3 = 25 (then allLoaded).
    final appModel = LoadMoreTestAppModel(totalAvailable: 25);
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<LoadMoreHostPageState>();

    await tester.pumpWidget(_buildApp(appModel: appModel, hostKey: hostKey));
    await tester.pump();
    await tester.pump();

    final state = hostKey.currentState!;
    await state.search('高');
    expect(state.debugPopupStack.single.entryCount, 10);
    expect(state.debugPopupStack.single.allLoaded, isFalse);

    // Simulate the popup scrolling to the bottom (onScrolledToBottom →
    // loadMoreForLayer) — the headword count must grow, not stay stuck at 1/10.
    await state.loadMoreForLayer(0);
    expect(state.debugPopupStack.single.entryCount, 20);
    expect(state.debugPopupStack.single.allLoaded, isFalse);

    await state.loadMoreForLayer(0);
    expect(state.debugPopupStack.single.entryCount, 25);
    expect(
      state.debugPopupStack.single.allLoaded,
      isTrue,
      reason: 'reaching the real end must flip allLoaded true',
    );

    // A further load-more is a no-op once allLoaded.
    await state.loadMoreForLayer(0);
    expect(state.debugPopupStack.single.entryCount, 25);
  });

  testWidgets('loadMoreForLayer 带着首查的来源 ruby 续查：读音排序在整份替换后不丢', (
    WidgetTester tester,
  ) async {
    final appModel = LoadMoreTestAppModel(totalAvailable: 25);
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<LoadMoreHostPageState>();
    await tester.pumpWidget(_buildApp(appModel: appModel, hostKey: hostKey));
    await tester.pump();
    await tester.pump();

    final state = hostKey.currentState!;
    // 'reading5' 按频率排第 6；来源 ruby 说这里就读它 → 首查应排第一。
    const List<FushiRubySpan> ruby = <FushiRubySpan>[
      FushiRubySpan(start: 0, end: 1, reading: 'reading5'),
    ];
    await state.search('高', rubySpans: ruby);
    String firstReading() =>
        state.debugPopupEntries.single.result!.entries.first.reading;
    expect(firstReading(), 'reading5');

    await state.loadMoreForLayer(0);
    expect(state.debugPopupStack.single.entryCount, 20);
    expect(appModel.rubyQueries, <List<FushiRubySpan>>[
      ruby,
      ruby,
    ], reason: '续查必须带首查那组 ruby');
    expect(firstReading(), 'reading5', reason: '加载更多后顺序不变');
  });

  test(
    'source guard: base_source_page wires onScrolledToBottom to load-more',
    () {
      final base = File(
        'lib/src/pages/base_source_page.dart',
      ).readAsStringSync();

      // allLoaded 仍必须反映真实截断（TODO-962 的原意），但判据从「按长度反推」
      // 升级成「读构造方给出的显式事实」（BUG-1472/BUG-1478）：预算单位改成词头之后
      // `entries.length < cap` 跨了单位、永久错位——一个词头能带 N 条 entries。
      expect(
        base.contains('allLoaded: !dictionaryResult.truncated'),
        isTrue,
        reason: 'allLoaded must reflect real truncation, not be hard-coded',
      );
      expect(
        base.contains('entries.length < overrideMaximumTerms'),
        isFalse,
        reason: '不得退回按 glossary 行数反推截断',
      );
      // load-more 的递增单位也必须是词头，不是 entries 条数。
      expect(
        base.contains('current.headwordCount + appModel.maximumTerms'),
        isTrue,
        reason: '按 entries.length 递增会让上限一次暴涨十几倍',
      );
      // The popup layer receives a non-null onScrolledToBottom when not allLoaded.
      expect(
        RegExp(
          r'item\.allLoaded[\s\S]{0,80}?loadMoreForLayer\(index\)',
        ).hasMatch(base),
        isTrue,
        reason:
            'the popup layer must wire onScrolledToBottom to loadMoreForLayer',
      );
      // load-more re-queries with a grown cap and refills the same layer.
      expect(
        base.contains('Future<void> loadMoreForLayer(int index)'),
        isTrue,
        reason: 'a loadMoreForLayer entry point must exist',
      );
      // 递增基数已在上面按词头钉过（BUG-1478）；这里只再确认**不得**退回按
      // entries 条数递增——那是 glossary 行数，与上限不是同一个单位。
      expect(
        base.contains('current.entries.length + appModel.maximumTerms'),
        isFalse,
        reason: 'load-more 的递增基数必须是词头数，不是 glossary 行数',
      );
    },
  );
}
