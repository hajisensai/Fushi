// tests-for-changes: fushi/lib/src/pages/base_source_page.dart fushi/lib/src/pages/implementations/dictionary_page_mixin.dart fushi/lib/src/pages/implementations/dictionary_popup_controller.dart fushi/lib/src/pages/implementations/dictionary_popup_layer.dart fushi/lib/src/pages/implementations/dictionary_popup_webview.dart fushi/lib/src/pages/implementations/popup_dictionary_page.dart fushi/lib/src/pages/implementations/video_fushi_page.dart

import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAnimatedOpacity;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupSurface;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart'
    show FushiSpringCurve;
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/test_platform_services.dart';

/// Issue #6275 组件测试：漫画（[BaseSourcePageState]）与视频（[DictionaryPageMixin]）
/// 两条查词弹窗路径共用同一份「占位卡 → 词条」过渡实现：
/// 1. 占位卡自身淡入，淡入中途切到正式弹窗时继承当前淡入进度平滑过渡，绝不闪回 0；
/// 2. 冷建 / 低内存路径挂起等渲染期间占位卡不提前消失；
/// 3. 搜索未完成时绝不显示「没有找到结果」，且热槽 WebView 绝不收到空结果写入 `.no-results`。
class _TransitionTestAppModel extends AppModel {
  _TransitionTestAppModel({this.lowMemory = false})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _TransitionTestTheme();
  }

  final bool lowMemory;
  final Map<String, Completer<DictionarySearchResult>> _pending =
      <String, Completer<DictionarySearchResult>>{};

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
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    _lookup,
  );

  Future<DictionarySearchResult> _lookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) {
    final Completer<DictionarySearchResult> c =
        Completer<DictionarySearchResult>();
    _pending[query.rawTerm] = c;
    return c.future;
  }

  void completeWithHit(String term) {
    final Completer<DictionarySearchResult>? c = _pending.remove(term);
    assert(c != null, 'no pending lookup for $term');
    c!.complete(
      DictionarySearchResult(
        searchTerm: term,
        entries: <DictionaryEntry>[
          DictionaryEntry(
            dictionaryName: 'test-dict',
            word: term,
            reading: 'よみ',
            meaning: '"meaning"',
          ),
        ],
      ),
    );
  }

  void completeEmpty(String term) {
    final Completer<DictionarySearchResult>? c = _pending.remove(term);
    assert(c != null, 'no pending lookup for $term');
    c!.complete(DictionarySearchResult(searchTerm: term));
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TransitionTestPrefs
            ? prefsRepo
            : _TransitionTestPrefs(prefsRepo, this),
      );
}

class _TransitionTestPrefs extends PreferencesRepository {
  _TransitionTestPrefs(super.base, this._app) : super.sharing();

  final _TransitionTestAppModel _app;

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => _app.lowMemory;
}

class _TransitionTestTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

// ── 漫画 / 小说车道宿主（BaseSourcePageState）──────────────────────────────

class _MangaHostPage extends BaseSourcePage {
  const _MangaHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<_MangaHostPage> createState() => _MangaHostPageState();
}

class _MangaHostPageState extends BaseSourcePageState<_MangaHostPage> {
  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.reader;

  @override
  ModuleId? get lookupHostModule => null;

  @override
  void dropLookupPauseMark() {}

  Future<int> mangaLookup(String term) {
    prunePopupStack(0);
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 12, 12),
    );
  }

  Future<int> novelDeferredLookup(String term) async {
    prunePopupStack(0);
    final int count = await searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 12, 12),
      deferDisplay: true,
    );
    showDeferredPopup(selectionRect: const Rect.fromLTWH(40, 40, 12, 12));
    return count;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: SizedBox.expand()),
        buildDictionary(),
      ],
    );
  }
}

// ── 视频车道宿主（DictionaryPageMixin）────────────────────────────────────

class _VideoHostPage extends ConsumerStatefulWidget {
  const _VideoHostPage({super.key});

  @override
  ConsumerState<_VideoHostPage> createState() => _VideoHostPageState();
}

class _VideoHostPageState extends ConsumerState<_VideoHostPage>
    with DictionaryPageMixin {
  @override
  ModuleId? get lookupHostModule => null;

  @override
  void dropLookupPauseMark() {}

  final DictionaryPopupController controller = DictionaryPopupController(
    lowMemory: false,
  );

  @override
  AppModel get mixinAppModel => ref.read(appProvider);

  @override
  ThemeData get mixinTheme => Theme.of(context);

  void seedWarmSlot() => setState(() => controller.seedWarmSlot());

  Future<int> videoLookup(String term) => pushNestedPopup(
    query: term,
    selectionRect: const Rect.fromLTWH(40, 40, 12, 12),
    controller: controller,
    replaceStack: true,
    reuseWarmSlot: true,
    autoRead: false,
  );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size screen = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            if (controller.isSearchingUi && controller.pendingRect != null)
              buildPopupLoadingPlaceholder(
                rect: controller.pendingRect!,
                screen: screen,
                controller: controller,
              ),
            for (int i = 0; i < controller.entries.length; i++)
              buildNestedPopupLayer(
                index: i,
                screen: screen,
                controller: controller,
                onPush:
                    (
                      String text,
                      Rect rect,
                      List<FushiRubySpan> rubySpans,
                      String contextSentence,
                    ) => pushNestedPopup(
                      query: text,
                      selectionRect: rect,
                      controller: controller,
                      rubySpans: rubySpans,
                      contextSentence: contextSentence,
                    ),
                onPop: (int idx) => popNestedPopupAt(idx, controller),
              ),
          ],
        );
      },
    );
  }
}

Widget _wrapHost(_TransitionTestAppModel appModel, Widget home) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((Ref _) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: Scaffold(body: home),
      ),
    ),
  );
}

const Key _kBasePlaceholderKey = ValueKey<String>(
  'base-source-popup-loading-placeholder',
);

double _descendantFadeOpacity(WidgetTester tester, Finder root) {
  final Finder surface = find.descendant(
    of: root,
    matching: find.byType(FushiPopupSurface),
  );
  expect(surface, findsOneWidget, reason: '占位卡必须由 FushiPopupSurface 承接');
  final Finder fade = find.descendant(
    of: root,
    matching: find.ancestor(of: surface, matching: find.byType(FadeTransition)),
  );
  expect(fade, findsOneWidget, reason: '占位卡必须套入场淡入（popupEntranceFade）');
  return tester.renderObject<RenderAnimatedOpacity>(fade).opacity.value;
}

double _popupFadeOpacity(WidgetTester tester) {
  final Finder fade = find
      .ancestor(
        of: find.byType(DictionaryPopupLayer).first,
        matching: find.byType(FadeTransition),
      )
      .first;
  return tester.renderObject<RenderAnimatedOpacity>(fade).opacity.value;
}

void main() {
  declareMemoryMediaSourceDb();
  setUpAll(installFakeInAppWebViewPlatform);
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('漫画车道（BaseSourcePageState）占位卡 → 词条过渡', () {
    testWidgets('占位卡淡入中途切到正式弹窗，继承当前淡入进度平滑过渡、绝不闪回 0，且搜索期绝不显示无结果', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_MangaHostPageState> key =
          GlobalKey<_MangaHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _MangaHostPage(key: key)));
      await tester.pump(); // post-frame warm-slot seed
      await tester.pump();

      // 发起漫画查词（deferDisplay: false），搜索未完成。
      final Future<int> lookup = key.currentState!.mangaLookup('漫画');
      await tester.pump();

      final Finder placeholder = find.byKey(_kBasePlaceholderKey);
      expect(placeholder, findsOneWidget, reason: '搜索中应显示占位卡');
      expect(
        find.byType(FushiPlaceholderMessage),
        findsNothing,
        reason: '搜索未完成时绝不显示「没有找到结果」',
      );
      // 占位卡自身应从 0 开始淡入，而非硬切满不透明突然闪出。
      expect(_descendantFadeOpacity(tester, placeholder), 0.0);

      // 占位卡淡入走到一半（100ms / 200ms = 0.5）。
      await tester.pump(const Duration(milliseconds: 100));
      final double midOpacity = _descendantFadeOpacity(tester, placeholder);
      expect(
        midOpacity,
        closeTo(FushiSpringCurve.effects.transform(0.5), 0.05),
        reason: '占位卡 100ms 时应处于淡入中途',
      );
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      // 搜索返回真词条，但 WebView 尚未回调 onRendered：占位卡仍留着、无假空态。
      appModel.completeWithHit('漫画');
      await lookup;
      await tester.pump();
      expect(placeholder, findsOneWidget, reason: '等 WebView 渲染期间占位卡不得提前撤除');
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      // WebView 渲染完成 → 翻可见：正式弹窗首帧必须接着占位卡的当前淡入进度，不闪回 0。
      final double handoffOpacity = _descendantFadeOpacity(tester, placeholder);
      key.currentState!.debugFirePopupRendered(0);
      await tester.pump();

      expect(placeholder, findsNothing, reason: '真弹窗翻可见后占位卡撤除');
      expect(find.byType(FushiPlaceholderMessage), findsNothing);
      final double popupFirstOpacity = _popupFadeOpacity(tester);
      expect(
        popupFirstOpacity,
        closeTo(handoffOpacity, 0.05),
        reason: '正式弹窗必须接着占位卡当前淡入进度过渡，绝不能闪回 0 重头淡入',
      );
      expect(popupFirstOpacity, greaterThan(0.3));

      // 剩余淡入走完，达到满不透明 1.0。
      await tester.pump(const Duration(milliseconds: 150));
      expect(_popupFadeOpacity(tester), 1.0);
    });

    testWidgets('低内存冷建路径：搜索完成等待 WebView 渲染期间占位卡不提前消失，渲染后接续淡入', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel(
        lowMemory: true,
      );
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_MangaHostPageState> key =
          GlobalKey<_MangaHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _MangaHostPage(key: key)));
      await tester.pump();
      await tester.pump();

      final Future<int> lookup = key.currentState!.mangaLookup('冷建');
      await tester.pump();

      final Finder placeholder = find.byKey(_kBasePlaceholderKey);
      expect(placeholder, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));

      // 搜索完成返回词条，但冷建 WebView 尚未渲染完。
      appModel.completeWithHit('冷建');
      await lookup;
      await tester.pump();

      expect(
        placeholder,
        findsOneWidget,
        reason: '冷建 WebView 尚未渲染完成前占位卡不得消失露真空',
      );
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      final double handoffOpacity = _descendantFadeOpacity(tester, placeholder);
      key.currentState!.debugFirePopupRendered(0);
      await tester.pump();

      expect(placeholder, findsNothing);
      expect(_popupFadeOpacity(tester), closeTo(handoffOpacity, 0.05));
      await tester.pumpAndSettle();
      expect(_popupFadeOpacity(tester), 1.0);
    });

    testWidgets('小说车道（deferDisplay: true）不出占位卡，渲染后从 0 单次平滑淡入', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_MangaHostPageState> key =
          GlobalKey<_MangaHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _MangaHostPage(key: key)));
      await tester.pump();
      await tester.pump();

      final Future<int> lookup = key.currentState!.novelDeferredLookup('小説');
      await tester.pump();
      expect(find.byKey(_kBasePlaceholderKey), findsNothing);

      appModel.completeWithHit('小説');
      await lookup;
      await tester.pump();
      expect(find.byKey(_kBasePlaceholderKey), findsNothing);
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      key.currentState!.debugFirePopupRendered(0);
      await tester.pump();
      expect(_popupFadeOpacity(tester), 0.0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(_popupFadeOpacity(tester), inExclusiveRange(0.0, 1.0));
      await tester.pumpAndSettle();
      expect(_popupFadeOpacity(tester), 1.0);
    });

    testWidgets('漫画车道：空结果时热槽 WebView 保持占位单例，原地换词搜索未完成绝不显示无结果', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_MangaHostPageState> key =
          GlobalKey<_MangaHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _MangaHostPage(key: key)));
      await tester.pump();
      await tester.pump();

      final Future<int> emptyLookup = key.currentState!.mangaLookup('存在しない');
      await tester.pump();
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      await tester.pump(const Duration(milliseconds: 100));
      final double handoffOpacity = _descendantFadeOpacity(
        tester,
        find.byKey(_kBasePlaceholderKey),
      );

      appModel.completeEmpty('存在しない');
      await emptyLookup;
      await tester.pump();

      // 空结果弹出也接着占位卡当前淡入进度，不闪回 0；热槽 WebView 仍保持空闲占位单例。
      expect(find.byKey(_kBasePlaceholderKey), findsNothing);
      expect(find.byType(FushiPlaceholderMessage), findsOneWidget);
      expect(_popupFadeOpacity(tester), closeTo(handoffOpacity, 0.05));
      final DictionaryPopupWebView webView = tester
          .widget<DictionaryPopupWebView>(find.byType(DictionaryPopupWebView));
      expect(
        identical(webView.result, kPopupSearchingPlaceholderResult),
        isTrue,
      );

      // 原地换词（onRefineQuery）搜索未完成时，立刻撤掉无结果占位。
      final DictionaryPopupLayer layer = tester.widget<DictionaryPopupLayer>(
        find.byType(DictionaryPopupLayer),
      );
      layer.onRefineQuery!('漫画', '存在しない');
      await tester.pump();
      expect(
        find.byType(FushiPlaceholderMessage),
        findsNothing,
        reason: '原地换词搜索未完成时绝不继续显示「没有找到结果」',
      );

      appModel.completeWithHit('漫画');
      await tester.pump();
      expect(find.byType(FushiPlaceholderMessage), findsNothing);
    });
  });

  group('视频车道（DictionaryPageMixin）占位卡 → 词条过渡与无结果门控', () {
    testWidgets('占位卡淡入中途切到正式弹窗，继承当前淡入进度平滑过渡，且搜索未完成绝不显示无结果', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_VideoHostPageState> key =
          GlobalKey<_VideoHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _VideoHostPage(key: key)));
      key.currentState!.seedWarmSlot();
      await tester.pump();

      final Future<int> lookup = key.currentState!.videoLookup('動画');
      await tester.pump();

      final Finder placeholder = find.byKey(kLookupSearchPlaceholderKey);
      expect(placeholder, findsOneWidget);
      expect(
        find.byType(FushiPlaceholderMessage),
        findsNothing,
        reason: '搜索未完成时绝不显示「没有找到结果」',
      );
      expect(_descendantFadeOpacity(tester, placeholder), 0.0);

      // 假时钟推进 100ms（淡入进度 0.5）。
      await tester.pump(const Duration(milliseconds: 100));
      final double midOpacity = _descendantFadeOpacity(tester, placeholder);
      expect(
        midOpacity,
        closeTo(FushiSpringCurve.effects.transform(0.5), 0.05),
      );
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      // 搜索返回真词条，等待 WebView onRendered。
      appModel.completeWithHit('動画');
      await lookup;
      await tester.pump();
      expect(placeholder, findsOneWidget);
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      final double handoffOpacity = _descendantFadeOpacity(tester, placeholder);
      final DictionaryPopupLayer layer = tester.widget<DictionaryPopupLayer>(
        find.byType(DictionaryPopupLayer),
      );
      layer.onRendered!();
      await tester.pump();

      expect(placeholder, findsNothing);
      expect(find.byType(FushiPlaceholderMessage), findsNothing);
      final double popupFirstOpacity = _popupFadeOpacity(tester);
      expect(
        popupFirstOpacity,
        closeTo(handoffOpacity, 0.05),
        reason: '真弹窗必须按占位卡实时淡入进度接续，不闪回 0 也不跳满',
      );
      expect(popupFirstOpacity, greaterThan(0.3));

      await tester.pump(const Duration(milliseconds: 150));
      expect(_popupFadeOpacity(tester), 1.0);
    });

    testWidgets('热槽真实空结果不把空结果灌进 WebView（绝不残留 .no-results），且原地换词搜索中立刻撤掉无结果', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_VideoHostPageState> key =
          GlobalKey<_VideoHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _VideoHostPage(key: key)));
      key.currentState!.seedWarmSlot();
      await tester.pump();

      // 先查一个无结果词。
      final Future<int> emptyLookup = key.currentState!.videoLookup('存在しない');
      await tester.pump();
      expect(find.byType(FushiPlaceholderMessage), findsNothing);

      appModel.completeEmpty('存在しない');
      await emptyLookup;
      await tester.pump();

      // Flutter 盖板显示「未找到」，但底层热槽 WebView 必须保持空闲占位单例，
      // 绝不把真实空结果推进 WebView 画出 `.no-results`（避免下次换词闪现）。
      expect(find.byType(FushiPlaceholderMessage), findsOneWidget);
      final DictionaryPopupWebView webView = tester
          .widget<DictionaryPopupWebView>(find.byType(DictionaryPopupWebView));
      expect(
        identical(webView.result, kPopupSearchingPlaceholderResult),
        isTrue,
        reason: '热槽 WebView 在空结果时必须保持空闲占位单例，绝不渲染 .no-results DOM',
      );

      // 从无结果页原地换词重查（onRefineQuery），在搜索未完成时绝不能继续画「没有找到结果」。
      final DictionaryPopupLayer layer = tester.widget<DictionaryPopupLayer>(
        find.byType(DictionaryPopupLayer),
      );
      layer.onRefineQuery!('動画', '存在しない');
      await tester.pump();
      expect(
        find.byType(FushiPlaceholderMessage),
        findsNothing,
        reason: '原地换词搜索未完成时绝不显示「没有找到结果」',
      );

      appModel.completeWithHit('動画');
      await tester.pump();
      expect(find.byType(FushiPlaceholderMessage), findsNothing);
    });

    testWidgets('旧查词会话迟到的 onRendered 不会提前翻出新查词的挂起弹窗', (
      WidgetTester tester,
    ) async {
      final _TransitionTestAppModel appModel = _TransitionTestAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final GlobalKey<_VideoHostPageState> key =
          GlobalKey<_VideoHostPageState>();

      await tester.pumpWidget(_wrapHost(appModel, _VideoHostPage(key: key)));
      key.currentState!.seedWarmSlot();
      await tester.pump();

      // 第一次查词完成并显示。
      final Future<int> first = key.currentState!.videoLookup('一');
      await tester.pump();
      appModel.completeWithHit('一');
      await first;
      await tester.pump();
      final DictionaryPopupLayer firstLayer = tester
          .widget<DictionaryPopupLayer>(find.byType(DictionaryPopupLayer));
      final VoidCallback staleOnRendered = firstLayer.onRendered!;
      staleOnRendered();
      await tester.pump();
      expect(key.currentState!.controller.entries.single.visible, isTrue);

      // 发起第二次查词，结果已返回并挂起等待新结果的 WebView 渲染。
      final Future<int> second = key.currentState!.videoLookup('二');
      await tester.pump();
      appModel.completeWithHit('二');
      await second;
      // 故意先不 pump 新会话的 widget 重建，模拟上一会话的 onRendered 在此窗口到达。
      staleOnRendered();
      await tester.pump();

      expect(
        key.currentState!.controller.entries.single.visible,
        isFalse,
        reason: '上一查词会话的 onRendered 不得提前翻出当前会话尚未渲染的弹窗',
      );
      expect(find.byKey(kLookupSearchPlaceholderKey), findsOneWidget);

      // 当前会话真正渲染完成后才翻可见。
      final DictionaryPopupLayer secondLayer = tester
          .widget<DictionaryPopupLayer>(find.byType(DictionaryPopupLayer));
      secondLayer.onRendered!();
      await tester.pump();
      expect(key.currentState!.controller.entries.single.visible, isTrue);
      expect(find.byKey(kLookupSearchPlaceholderKey), findsNothing);
    });
  });
}
