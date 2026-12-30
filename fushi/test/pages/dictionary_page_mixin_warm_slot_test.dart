import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// BUG-094: the video player seeds one persistent hidden warm popup slot and
/// reuses it for every lookup (via [DictionaryPageMixin.pushNestedPopup] with
/// `reuseWarmSlot: true`), so the popup WebView is never cold-loaded per lookup.
/// These tests exercise the shared mixin reuse contract directly (the real
/// VideoFushiPage needs media_kit, which is unavailable in the test harness).
class MixinTestAppModel extends AppModel {
  MixinTestAppModel({this.results = const <DictionaryEntry>[]})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _MixinTestAppModelTheme();
  }

  final List<DictionaryEntry> results;

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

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
    return DictionarySearchResult(searchTerm: query.rawTerm, entries: results);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _MixinTestAppModelPrefs
            ? prefsRepo
            : _MixinTestAppModelPrefs(prefsRepo),
      );
}

/// [MixinTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _MixinTestAppModelPrefs extends PreferencesRepository {
  _MixinTestAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupMaxHeight => 360;

  // TODO-108: popupBottomDocked 读 prefsRepo（本 fake 未 wire），与现有
  // popupMaxWidth/Height 同属弹窗布局路径，照例覆写避免 prefsRepo 空指针。
  @override
  bool get popupBottomDocked => false;
}

/// [MixinTestAppModel] 覆写的 [ThemeNotifier] 成员。
class _MixinTestAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class MixinHostPage extends ConsumerStatefulWidget {
  const MixinHostPage({super.key});

  @override
  ConsumerState<MixinHostPage> createState() => MixinHostPageState();
}

class MixinHostPageState extends ConsumerState<MixinHostPage>
    with DictionaryPageMixin {
  // 测试宿主不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  // 测试宿主不因查词暂停播放，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  final DictionaryPopupController controller = DictionaryPopupController(
    lowMemory: false,
  );

  /// 宿主被要求关掉的层下标。
  final List<int> popped = <int>[];

  /// 覆写的落地由测试决定（视频裁音频、截图、写 Anki 要几秒）。
  Completer<MinePopupResult>? overwriteLanding;

  @override
  Future<MinePopupResult> onUpdateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => overwriteLanding?.future ?? super.onUpdateEntry(note, fields);

  @override
  AppModel get mixinAppModel => ref.read(appProvider);

  @override
  ThemeData get mixinTheme => Theme.of(context);

  /// Mirror VideoFushiPage._seedWarmPopup.
  void seedWarmSlot() {
    setState(() => controller.seedWarmSlot());
  }

  Future<void> lookup(String term) => pushNestedPopup(
    query: term,
    selectionRect: const Rect.fromLTWH(20, 20, 4, 4),
    controller: controller,
    replaceStack: true,
    reuseWarmSlot: true,
    autoRead: false,
  );

  void pushChild(String term) => pushNestedPopup(
    query: term,
    selectionRect: const Rect.fromLTWH(30, 30, 4, 4),
    controller: controller,
    autoRead: false,
  );

  void reveal(DictionaryPopupEntry entry) {
    setState(() {
      controller.revealRendered(entry);
      controller.endSearchUi();
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final Size screen = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(
          children: <Widget>[
            if (controller.isSearchingUi && controller.pendingRect != null)
              buildPopupLoadingPlaceholder(
                rect: controller.pendingRect!,
                screen: screen,
              ),
            for (int i = 0; i < controller.entries.length; i++)
              buildNestedPopupLayer(
                index: i,
                screen: screen,
                controller: controller,
                onPush: (text, rect, rubySpans, contextSentence) async => 0,
                onPop: popped.add,
              ),
          ],
        );
      },
    );
  }
}

/// [wrap] 之前给替身接上内存偏好（AppModel 的偏好 getter 装载前读会抛）。
Future<Widget> ensuredWrap(
  WidgetTester tester,
  AppModel appModel,
  GlobalKey<MixinHostPageState> key,
) async {
  await ensureMemoryPrefs(appModel, tester: tester);
  return wrap(appModel, key);
}

Widget wrap(AppModel appModel, GlobalKey<MixinHostPageState> key) {
  return ProviderScope(
    overrides: [
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (context, child) => child ?? const SizedBox.shrink(),
        home: Scaffold(body: MixinHostPage(key: key)),
      ),
    ),
  );
}

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUpAll(installFakeInAppWebViewPlatform);

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('reuseWarmSlot reuses the seeded warm slot (same webViewKey)', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey<MixinHostPageState>();
    await tester.pumpWidget(
      await ensuredWrap(tester, MixinTestAppModel(), key),
    );
    key.currentState!.seedWarmSlot();
    await tester.pump();

    final state = key.currentState!;
    expect(state.controller.entries, hasLength(1));
    expect(state.controller.entries.single.isWarmSlot, isTrue);
    expect(state.controller.entries.single.visible, isFalse);
    final warmKey = state.controller.entries.single.webViewKey;

    await state.lookup('一');
    await tester.pump();

    // Same warm slot object/key reused (not a fresh entry) and now visible.
    expect(state.controller.entries, hasLength(1));
    expect(state.controller.entries.single.webViewKey, same(warmKey));
    expect(state.controller.entries.single.isWarmSlot, isTrue);
    expect(state.controller.entries.single.visible, isTrue);

    await state.lookup('二');
    await tester.pump();
    expect(state.controller.entries, hasLength(1));
    expect(state.controller.entries.single.webViewKey, same(warmKey));
  });

  // BUG-6908：点「✓↩」覆写 → 手动关掉弹窗 → 查下一个词 → 覆写才落地。
  testWidgets('slow overwrite does not close the popup of the next lookup', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(
      () => ReaderFushiSource.instance.setAfterMiningPopupAction(
        ModuleId.lookup,
        AfterMiningPopupAction.close,
      ),
    );
    final key = GlobalKey<MixinHostPageState>();
    await tester.pumpWidget(
      await ensuredWrap(tester, MixinTestAppModel(), key),
    );
    final MixinHostPageState state = key.currentState!;
    state.seedWarmSlot();
    await tester.pump();

    Future<MinePopupResult> overwrite() {
      state.overwriteLanding = Completer<MinePopupResult>();
      return tester
          .widget<DictionaryPopupWebView>(find.byType(DictionaryPopupWebView))
          .host
          .mining!
          .begin()
          .onUpdateEntry!(
        const AnkiNoteHandle(collection: null, noteId: 1),
        <String, String>{'expression': '一'},
      );
    }

    await state.lookup('一');
    await tester.pump();
    final DictionaryPopupEntry entry = state.controller.entries.single;
    final Future<MinePopupResult> pending = overwrite();

    state.controller.dismissAt(0);
    await tester.pump();
    await state.lookup('二');
    await tester.pump();
    expect(state.controller.entries.single, same(entry), reason: '热槽复用同一层');

    state.overwriteLanding!.complete(const MinePopupResult(ankiConnect: true));
    await pending;
    expect(state.popped, isEmpty, reason: '新弹窗不归上一张卡关');

    // 对照：发起它的查词还在屏上，照设置关整栈。
    final Future<MinePopupResult> second = overwrite();
    state.overwriteLanding!.complete(const MinePopupResult(ankiConnect: true));
    await second;
    expect(state.popped, <int>[0]);
  });

  testWidgets(
    'reuseWarmSlot with entries waits for popupRendered before reveal',
    (WidgetTester tester) async {
      final key = GlobalKey<MixinHostPageState>();
      await tester.pumpWidget(
        await ensuredWrap(
          tester,
          MixinTestAppModel(
            results: <DictionaryEntry>[
              DictionaryEntry(word: '語', reading: 'ご', meaning: 'word'),
            ],
          ),
          key,
        ),
      );
      key.currentState!.seedWarmSlot();
      await tester.pump();

      final state = key.currentState!;
      final warmKey = state.controller.entries.single.webViewKey;

      await state.lookup('語');
      await tester.pump();

      final entry = state.controller.entries.single;
      expect(entry.webViewKey, same(warmKey));
      expect(entry.isWarmSlot, isTrue);
      expect(
        entry.visible,
        isFalse,
        reason:
            'Renderable warm-slot results must wait for popupRendered '
            'instead of exposing a possibly stale hidden WebView.',
      );
      expect(entry.revealOnRender, isTrue);
      expect(
        state.controller.isSearchingUi,
        isTrue,
        reason:
            'The lightweight placeholder stays up while the WebView '
            'renders off-screen.',
      );

      expect(state.controller.revealRendered(entry), isTrue);
      state.controller.endSearchUi();
      await tester.pump();

      expect(entry.visible, isTrue);
      expect(entry.revealOnRender, isFalse);
      expect(state.controller.isSearchingUi, isFalse);
    },
  );

  testWidgets(
    'cold popup keeps its keyed layer element when loading placeholder is removed',
    (WidgetTester tester) async {
      final key = GlobalKey<MixinHostPageState>();
      await tester.pumpWidget(
        await ensuredWrap(
          tester,
          MixinTestAppModel(
            results: <DictionaryEntry>[
              DictionaryEntry(word: '語', reading: 'ご', meaning: 'word'),
            ],
          ),
          key,
        ),
      );

      final MixinHostPageState state = key.currentState!;
      await state.lookup('語');
      await tester.pump();

      final DictionaryPopupEntry entry = state.controller.entries.single;
      final Finder popupLayer = find.byKey(ObjectKey(entry));
      expect(state.controller.isSearchingUi, isTrue);
      expect(
        popupLayer,
        findsOneWidget,
        reason:
            'The parked platform-view layer needs an entry-identity key so '
            'removing the preceding loading placeholder moves, rather than '
            'recreates, the Windows WebView subtree.',
      );
      final Element beforeReveal = tester.element(popupLayer);
      final Object? webViewBeforeReveal = entry.webViewKey.currentState;
      expect(webViewBeforeReveal, isNotNull);

      state.reveal(entry);
      await tester.pump();

      expect(state.controller.isSearchingUi, isFalse);
      expect(popupLayer, findsOneWidget);
      expect(tester.element(popupLayer), same(beforeReveal));
      expect(entry.webViewKey.currentState, same(webViewBeforeReveal));
    },
  );

  testWidgets(
    'reuseWarmSlot drops nested children but keeps the warm WebView',
    (WidgetTester tester) async {
      final key = GlobalKey<MixinHostPageState>();
      await tester.pumpWidget(
        await ensuredWrap(tester, MixinTestAppModel(), key),
      );
      key.currentState!.seedWarmSlot();
      await tester.pump();

      final state = key.currentState!;
      await state.lookup('親');
      await tester.pump();
      final warmKey = state.controller.entries.first.webViewKey;

      state.pushChild('子');
      await tester.pump();
      expect(state.controller.entries.length, greaterThan(1));

      await state.lookup('新');
      await tester.pump();
      // Children dropped, warm slot (same key) survives.
      expect(state.controller.entries, hasLength(1));
      expect(state.controller.entries.single.webViewKey, same(warmKey));
      expect(state.controller.entries.single.visible, isTrue);
    },
  );

  testWidgets('without a warm slot, reuseWarmSlot falls back to a fresh entry', (
    WidgetTester tester,
  ) async {
    // Mirrors low-memory mode (no seed): a fresh entry is created each lookup.
    final key = GlobalKey<MixinHostPageState>();
    await tester.pumpWidget(
      await ensuredWrap(tester, MixinTestAppModel(), key),
    );
    await tester.pump();

    final state = key.currentState!;
    expect(state.controller.entries, isEmpty);
    await state.lookup('語');
    await tester.pump();
    expect(state.controller.entries, hasLength(1));
    expect(state.controller.entries.single.isWarmSlot, isFalse);
  });

  testWidgets(
    'BUG-715: nested lookup keeps searching-UI off while a parent popup is '
    'visible (no placeholder behind the parent -> no z-order flip)',
    (WidgetTester tester) async {
      final key = GlobalKey<MixinHostPageState>();
      await tester.pumpWidget(
        await ensuredWrap(
          tester,
          MixinTestAppModel(
            results: <DictionaryEntry>[
              DictionaryEntry(word: '語', reading: 'ご', meaning: 'word'),
            ],
          ),
          key,
        ),
      );
      key.currentState!.seedWarmSlot();
      await tester.pump();
      final state = key.currentState!;

      // Open + reveal the top-level (parent) popup.
      await state.lookup('親');
      await tester.pump();
      final DictionaryPopupEntry parent = state.controller.entries.single;
      state.controller.revealRendered(parent);
      state.controller.endSearchUi();
      await tester.pump();
      expect(parent.visible, isTrue);
      expect(state.controller.hasVisiblePopup, isTrue);
      expect(state.controller.isSearchingUi, isFalse);

      // Nested lookup while the parent is visible. The searching placeholder must
      // NOT engage: in the three mixin hosts (video / 首页 / 悬浮歌词) it is
      // stacked BELOW the popup entries, so drawing it during a nested search
      // paints the searching child *behind* the visible parent; when the child
      // WebView renders it reveals on top -> the BUG-715 底层->上层 z-order flip.
      // With the fix, isSearchingUi stays false and the hidden child simply
      // reveals on top once rendered (reveal timing still guarded by BUG-170).
      //
      // Regression signature: beginSearchUi runs synchronously (before the first
      // await) in pushNestedPopup, so the buggy path flips isSearchingUi true the
      // moment a nested search starts. pushChild returns void (Future discarded),
      // but the append + the gate both happen in that synchronous prefix, so a
      // single pump captures the decision without racing the async lookup.
      state.pushChild('子');
      await tester.pump();
      expect(
        state.controller.isSearchingUi,
        isFalse,
        reason:
            'nested search must not paint a loading placeholder behind the '
            'already-visible parent popup',
      );
      expect(state.controller.entries.length, greaterThan(1));
      expect(parent.visible, isTrue);
      final DictionaryPopupEntry child = state.controller.entries.last;
      expect(child.visible, isFalse);
      expect(child.revealOnRender, isTrue);

      // The renderable child armed a reveal-failsafe Timer (markPendingReveal,
      // BUG-170). Cancel it so the harness's "no pending timers after dispose"
      // invariant holds — mirrors the warm-slot reveal test above.
      state.controller.revealRendered(child);
      await tester.pump();
    },
  );
}
