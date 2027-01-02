import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart'
    show HoverLookupModifier;
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/test_platform_services.dart';

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _TestThemeNotifier();
    shortcutRegistry.loadDefaults(TargetPlatform.windows);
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
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    (
      LookupQuery query, {
      bool useCache = true,
      bool allowRemoteLookup = true,
    }) async => DictionarySearchResult(searchTerm: query.rawTerm),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TestPrefs ? prefsRepo : _TestPrefs(prefsRepo),
      );
}

class _TestPrefs extends PreferencesRepository {
  _TestPrefs(super.base) : super.sharing();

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
}

class _TestThemeNotifier extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class _SingleLayerHostPage extends BaseSourcePage {
  const _SingleLayerHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<_SingleLayerHostPage> createState() =>
      _SingleLayerHostPageState();
}

class _SingleLayerHostPageState
    extends BaseSourcePageState<_SingleLayerHostPage> {
  int allDismissedCount = 0;

  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  @override
  ModuleId? get lookupHostModule => null;

  @override
  void dropLookupPauseMark() {}

  @override
  ShortcutSurface? get dictionaryPopupInputSurface => ShortcutSurface.reader;

  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions =>
      const <ShortcutAction>{
        ShortcutAction.globalBack,
        ShortcutAction.readerDismissDict,
      };

  @override
  void onAllPopupsDismissed() {
    allDismissedCount++;
    super.onAllPopupsDismissed();
  }

  Future<void> pushLayer(String term, {required int pruneDepth}) {
    prunePopupStack(pruneDepth);
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: Rect.fromLTWH(40.0 + pruneDepth * 20, 40, 8, 8),
    );
  }

  void tapBarrier(Offset position) => onDismissBarrierTap(position);

  bool sendPopupToken(String token) => onDictionaryPopupInputToken(token);

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(children: <Widget>[const SizedBox.expand(), buildDictionary()]),
  );
}

class _FakeMangaInputHost implements MangaReaderInputHost {
  _FakeMangaInputHost(this.registry);

  final FushiShortcutRegistry registry;
  int clearCalls = 0;
  int dismissTopCalls = 0;
  int turnCalls = 0;
  final List<String> scripts = <String>[];
  bool dictionaryShown = true;

  @override
  bool get inputHostAlive => true;

  @override
  FushiShortcutRegistry get inputHostRegistry => registry;

  @override
  bool get inputHostReverseArrowPageTurn => false;

  @override
  bool get inputHostRtl => true;

  @override
  MangaReadingMode get inputHostMode => MangaReadingMode.spread;

  @override
  bool get inputHostDictionaryShown => dictionaryShown;

  @override
  void inputHostClearDictionary() => clearCalls++;

  @override
  void inputHostDismissTopDictionary() => dismissTopCalls++;

  @override
  bool get inputHostReadAloudActive => false;

  @override
  bool get inputHostTurnInFlight => false;

  @override
  Duration get inputHostTurnAnimation => Duration.zero;

  @override
  bool get inputHostSourceReviewActive => false;

  @override
  Future<Object?>? inputHostEvaluateJavascript(String source) {
    scripts.add(source);
    return null;
  }

  @override
  void inputHostChanged() {}

  @override
  void inputHostTouchStudy() {}

  @override
  void inputHostToggleFullscreen() {}

  @override
  void inputHostToggleChrome() {}

  @override
  void inputHostOpenStatistics() {}

  @override
  void inputHostToggleStudyClock() {}

  @override
  void inputHostToggleBookmark() {}

  @override
  void inputHostReadAloudShortcut(MangaReaderInputAction action) {}

  @override
  void inputHostExit() {}

  @override
  void inputHostTurn({required bool forward}) => turnCalls++;

  @override
  HoverLookupModifier get inputHostHoverLookupModifier =>
      HoverLookupModifier.shift;

  @override
  void inputHostTriggerHoverLookup() {}
}

void main() {
  setUpAll(installFakeInAppWebViewPlatform);
  declareMemoryMediaSourceDb();

  testWidgets(
    '3 层嵌套弹窗按 Esc / 绑定侧键逐层关闭：第 1 次只关顶层剩 2 层，第 3 次才清空并触发 onAllPopupsDismissed',
    (WidgetTester tester) async {
      final _TestAppModel appModel = _TestAppModel();
      final ShortcutBindingSet oldDismiss = appModel.shortcutRegistry
          .bindingsFor(ShortcutAction.readerDismissDict);
      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.readerDismissDict,
        ShortcutBindingSet(
          keyboardBindings: oldDismiss.keyboardBindings,
          gamepadBindings: oldDismiss.gamepadBindings,
          mouseBindings: const <MouseBinding>[MouseBinding(3)],
          wheelBindings: oldDismiss.wheelBindings,
        ),
      );

      final GlobalKey<_SingleLayerHostPageState> hostKey =
          GlobalKey<_SingleLayerHostPageState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref _) => appModel),
            ...popupMiningTargetTestOverrides(),
          ],
          child: TranslationProvider(
            child: MaterialApp(home: _SingleLayerHostPage(key: hostKey)),
          ),
        ),
      );
      await tester.pump();

      final _SingleLayerHostPageState state = hostKey.currentState!;
      await state.pushLayer('表紙', pruneDepth: 0);
      await state.pushLayer('本', pruneDepth: 1);
      await state.pushLayer('文章', pruneDepth: 2);
      await tester.pump();

      int visibleCount() =>
          state.debugPopupStack.where((e) => e.visible).length;

      expect(visibleCount(), 3, reason: '前提：3 层嵌套弹窗均可见');
      expect(state.allDismissedCount, 0);

      // 第 1 次 Esc（globalBack）：只关最顶层，剩 2 层。
      expect(state.sendPopupToken('Escape'), isTrue);
      await tester.pump();
      expect(visibleCount(), 2, reason: '按 1 次 Esc 只关最顶层，保留父层');
      expect(state.allDismissedCount, 0, reason: '栈未空，不得提前触发全关收尾');

      // 第 2 次鼠标侧键（readerDismissDict）：再关一层，剩 1 层。
      expect(state.sendPopupToken('Mouse3'), isTrue);
      await tester.pump();
      expect(visibleCount(), 1, reason: '按 1 次 readerDismissDict 只关当前顶层');
      expect(state.allDismissedCount, 0);

      // 第 3 次 Esc：关掉最后一层，栈空并触发 onAllPopupsDismissed。
      expect(state.sendPopupToken('Escape'), isTrue);
      await tester.pump();
      expect(visibleCount(), 0);
      expect(state.allDismissedCount, 1);

      // 对比验证：点空白 barrier 仍一次性清整栈。
      await state.pushLayer('表紙', pruneDepth: 0);
      await state.pushLayer('本', pruneDepth: 1);
      await state.pushLayer('文章', pruneDepth: 2);
      await tester.pump();
      expect(visibleCount(), 3);
      state.tapBarrier(Offset.zero);
      await tester.pump();
      expect(visibleCount(), 0, reason: '点 barrier 空白区保持一次性清整栈');
      expect(state.allDismissedCount, 2);
    },
  );

  test('漫画输入控制器：Esc / 关词典逐层关闭，翻页关弹窗保持整栈清理', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final _FakeMangaInputHost host = _FakeMangaInputHost(registry);
    final MangaReaderInputController controller = MangaReaderInputController(
      host: host,
    );
    addTearDown(controller.dispose);

    // Esc 经桥回传 → dismissDictionary → 只关顶层。
    expect(controller.handleBridgeToken('Escape'), isTrue);
    expect(host.dismissTopCalls, 1);
    expect(host.clearCalls, 0);

    // 同源连续再次执行 dismissDictionary（跨源 60ms 内故意去抖）→ 再次只关顶层。
    controller.execute(
      MangaReaderInputAction.dismissDictionary,
      source: MangaReaderInputSource.nativeWebView,
    );
    expect(host.dismissTopCalls, 2);
    expect(host.clearCalls, 0);

    // 气泡放大浮层上叠着查词弹窗：先逐层关弹窗，弹窗关净后才收浮层，全程不退书。
    controller.onBubbleZoom(<dynamic>['open']);
    void back() => controller.execute(
      MangaReaderInputAction.dismissDictionary,
      source: MangaReaderInputSource.nativeWebView,
    );
    back();
    expect(host.dismissTopCalls, 3);
    expect(host.clearCalls, 0);
    expect(host.scripts, isEmpty, reason: '弹窗还开着，浮层不收');
    host.dictionaryShown = false;
    back();
    expect(host.dismissTopCalls, 3);
    expect(host.scripts.single, contains('__mangaBubbleZoomClose'));

    // 确认 Esc 按键绑定确实解析到 dismissDictionary（不直接退出）。
    expect(
      registry.resolve(
        ShortcutSurface.manga,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.escape,
          modifiers: <ModifierKey>{},
        ),
      ),
      ShortcutAction.globalBack,
    );
  });
}
