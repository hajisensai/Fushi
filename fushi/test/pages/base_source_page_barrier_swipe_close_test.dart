import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/misc/swipe_dismiss_threshold.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// TODO-716: desktop aligns with mobile swipe-to-close. On mobile only the popup
/// top bar is swipeable (SwipeDismissWrapper); desktop defaults swipe OFF so a
/// horizontal drag over the popup body did nothing (the "switch does nothing"
/// complaint). This guard locks the gesture-routing contract of the full-screen
/// barrier in [BaseSourcePageState.buildDictionary]:
///   - switch ON: horizontal drag past threshold -> close ONE layer
///     (dismissTopPopup, keeping the parent). Swipe-to-close is a directed
///     dismiss gesture (mobile parity) and stays layer-by-layer.
///   - bidirectional horizontal (left or right), like mobile _dragX.abs().
///   - threshold reuses [swipeDismissThreshold] (default sensitivity 0.6 ~94px);
///     below-threshold springs back without closing.
///   - TODO-834: a tap on the bare barrier (true blank outside all popups) now
///     routes through onTap -> clearDictionaryResult, clearing the WHOLE stack
///     (reverts TODO-720's close-one-layer) and keeping the hidden warm slot.
///     Tap/drag arena is mutually exclusive, no swallowing.
///   - switch OFF: barrier only taps, horizontal drag is inert (old desktop).
///   - hover is not swallowed (onDismissBarrierHover still reachable).
///
/// Empty results make a lookup reveal immediately (no WebView render callback
/// needed) so nested layers become visible in the unit harness and the barrier
/// renders (hasVisiblePopup).
class BarrierSwipeAppModel extends AppModel {
  BarrierSwipeAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _BarrierSwipeAppModelTheme();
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
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _BarrierSwipeAppModelPrefs
            ? prefsRepo
            : _BarrierSwipeAppModelPrefs(prefsRepo),
      );
}

/// [BarrierSwipeAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _BarrierSwipeAppModelPrefs extends PreferencesRepository {
  _BarrierSwipeAppModelPrefs(super.base) : super.sharing();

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

/// [BarrierSwipeAppModel] 覆写的 [ThemeNotifier] 成员。
class _BarrierSwipeAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class BarrierSwipeHostPage extends BaseSourcePage {
  const BarrierSwipeHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<BarrierSwipeHostPage> createState() =>
      BarrierSwipeHostPageState();
}

class BarrierSwipeHostPageState
    extends BaseSourcePageState<BarrierSwipeHostPage> {
  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  // 测试宿主不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  // 测试宿主不因查词暂停播放，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  int barrierHoverCalls = 0;
  int barrierPointerSignalCalls = 0;
  Offset? barrierPointer;

  @override
  void onDismissBarrierHover(PointerHoverEvent event) {
    barrierHoverCalls++;
    barrierPointer = event.position;
  }

  @override
  void onDismissBarrierEnter(PointerEnterEvent event) =>
      barrierPointer = event.position;

  @override
  void onDismissBarrierExit(PointerExitEvent event) => barrierPointer = null;

  @override
  void onDismissBarrierPointerSignal(PointerSignalEvent event) {
    barrierPointerSignalCalls++;
  }

  Future<void> topSearch(String term) {
    prunePopupStack(0);
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 8, 8),
    );
  }

  Future<void> nestedSearch(String term) {
    prunePopupStack(1);
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(120, 120, 8, 8),
    );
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

Widget buildBarrierSwipeApp({
  required AppModel appModel,
  required GlobalKey<BarrierSwipeHostPageState> hostKey,
}) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        // 与真 app 一样挂注册表（`wrapWithGlobalNavigation` 恒挂）：barrier 在滚轮到达时
        // 读它解析查词弹窗动作。
        builder: (context, child) => ShortcutBindingScope(
          registry: FushiShortcutRegistry()
            ..loadDefaults(TargetPlatform.windows),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(body: BarrierSwipeHostPage(key: hostKey)),
      ),
    ),
  );
}

/// BUG-1757：barrier 现在是唯一的 [LookupDismissBarrier] 原语（此前是页面里手拼的
/// `GestureDetector` + 透明 `Container`，横拖挂在竞技场里堵死下层 platform view 的
/// 滚动）。按类型找比按「透明 Container」找更精确，也不会被别处的透明填充误命中。
Finder _barrierFinder() => find.byType(LookupDismissBarrier);

/// A point on the bare barrier that is NOT covered by any popup layer.
/// Popups seed near (40,40) and (120,120) with up to 360px boxes, covering
/// the top-left quadrant of the 800x600 test screen; the bottom-right corner
/// is guaranteed bare barrier so the gesture lands on it, not on a popup.
const Offset _bareBarrierPoint = Offset(740, 560);

Future<void> _dragBarrier(
  WidgetTester tester, {
  required double dx,
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  final Finder barrier = _barrierFinder();
  expect(
    barrier,
    findsOneWidget,
    reason:
        'buildDictionary should render exactly one full-screen barrier '
        'while a popup is visible',
  );
  final TestGesture gesture = await tester.startGesture(
    _bareBarrierPoint,
    kind: kind,
  );
  const int steps = 12;
  final double step = dx / steps;
  for (int i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(step, 0));
    await tester.pump();
  }
  await gesture.up();
  await tester.pump();
}

Future<void> _seedTwoVisibleLayers(
  WidgetTester tester,
  BarrierSwipeHostPageState host,
) async {
  await host.topSearch('first');
  await tester.pump();
  await host.nestedSearch('second');
  await tester.pump();
}

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUpAll(installFakeInAppWebViewPlatform);
  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    await ReaderFushiSource.instance.setDismissSwipeSensitivity(0.6);
  });

  testWidgets(
    'switch ON: horizontal drag past threshold on the barrier closes ONE '
    'layer (keeps parent)',
    (WidgetTester tester) async {
      await ReaderFushiSource.instance.setEnableSwipeToClose(true);
      final appModel = BarrierSwipeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<BarrierSwipeHostPageState>();
      await tester.pumpWidget(
        buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
      );
      await tester.pump();
      await tester.pump();

      final host = hostKey.currentState!;
      await _seedTwoVisibleLayers(tester, host);
      expect(host.debugPopupStack, hasLength(2));
      expect(host.debugPopupStack.every((e) => e.visible), isTrue);

      await _dragBarrier(tester, dx: 240);

      expect(
        host.debugPopupStack,
        hasLength(1),
        reason: 'an over-threshold drag closes only the top layer',
      );
      expect(
        host.debugPopupStack.single.visible,
        isTrue,
        reason: 'parent layer stays visible',
      );
    },
  );

  testWidgets(
    'switch ON: leftward (negative) drag past threshold also closes one '
    'layer (bidirectional like mobile)',
    (WidgetTester tester) async {
      await ReaderFushiSource.instance.setEnableSwipeToClose(true);
      final appModel = BarrierSwipeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<BarrierSwipeHostPageState>();
      await tester.pumpWidget(
        buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
      );
      await tester.pump();
      await tester.pump();

      final host = hostKey.currentState!;
      await _seedTwoVisibleLayers(tester, host);
      expect(host.debugPopupStack, hasLength(2));

      await _dragBarrier(tester, dx: -240);

      expect(
        host.debugPopupStack,
        hasLength(1),
        reason: 'a leftward over-threshold drag also closes one layer',
      );
    },
  );

  testWidgets('switch ON: drag below threshold does NOT close any layer', (
    WidgetTester tester,
  ) async {
    await ReaderFushiSource.instance.setEnableSwipeToClose(true);
    final appModel = BarrierSwipeAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<BarrierSwipeHostPageState>();
    await tester.pumpWidget(
      buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
    );
    await tester.pump();
    await tester.pump();

    final host = hostKey.currentState!;
    await _seedTwoVisibleLayers(tester, host);
    expect(host.debugPopupStack, hasLength(2));

    await _dragBarrier(tester, dx: 40);

    expect(
      host.debugPopupStack,
      hasLength(2),
      reason: 'a below-threshold drag must spring back, closing nothing',
    );
  });

  testWidgets(
    'switch OFF: horizontal drag past threshold does NOT close (no swipe), '
    'tap clears the whole stack (TODO-834)',
    (WidgetTester tester) async {
      await ReaderFushiSource.instance.setEnableSwipeToClose(false);
      final appModel = BarrierSwipeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<BarrierSwipeHostPageState>();
      await tester.pumpWidget(
        buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
      );
      await tester.pump();
      await tester.pump();

      final host = hostKey.currentState!;
      await _seedTwoVisibleLayers(tester, host);
      expect(host.debugPopupStack, hasLength(2));

      await _dragBarrier(tester, dx: 240, kind: PointerDeviceKind.mouse);
      expect(
        host.debugPopupStack,
        hasLength(2),
        reason: 'with the switch off the barrier only taps, drag is inert',
      );

      // TODO-834：点 barrier（所有弹窗外真空白）一次性清整栈，保留隐藏热槽。
      await tester.tapAt(_bareBarrierPoint);
      await tester.pump();
      expect(
        host.dictionaryPopupShown,
        isFalse,
        reason: 'tap-barrier clears the whole stack regardless of swipe switch',
      );
      expect(
        host.debugPopupStack,
        hasLength(1),
        reason: 'the hidden warm slot survives (BUG-092)',
      );
      expect(host.debugPopupStack.single.visible, isFalse);
      expect(host.debugPopupStack.single.isWarmSlot, isTrue);
    },
  );

  testWidgets('switch ON: a tap (not a drag) clears the whole stack (TODO-834; '
      'tap/drag arena does not swallow each other)', (
    WidgetTester tester,
  ) async {
    await ReaderFushiSource.instance.setEnableSwipeToClose(true);
    final appModel = BarrierSwipeAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<BarrierSwipeHostPageState>();
    await tester.pumpWidget(
      buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
    );
    await tester.pump();
    await tester.pump();

    final host = hostKey.currentState!;
    await _seedTwoVisibleLayers(tester, host);
    expect(host.debugPopupStack, hasLength(2));

    await tester.tapAt(_bareBarrierPoint);
    await tester.pump();

    // TODO-834：tap 经手势竞技场仍走 onTap → clearDictionaryResult 清整栈。
    expect(
      host.dictionaryPopupShown,
      isFalse,
      reason: 'a tap still routes through onTap and clears the whole stack',
    );
    expect(
      host.debugPopupStack,
      hasLength(1),
      reason: 'the hidden warm slot survives',
    );
    expect(host.debugPopupStack.single.visible, isFalse);
  });

  testWidgets('switch ON: pointer hover on the barrier still reaches '
      'onDismissBarrierHover (drag handlers do not swallow hover)', (
    WidgetTester tester,
  ) async {
    await ReaderFushiSource.instance.setEnableSwipeToClose(true);
    final appModel = BarrierSwipeAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<BarrierSwipeHostPageState>();
    await tester.pumpWidget(
      buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
    );
    await tester.pump();
    await tester.pump();

    final host = hostKey.currentState!;
    await _seedTwoVisibleLayers(tester, host);
    expect(host.debugPopupStack, hasLength(2));
    host.barrierHoverCalls = 0;

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: _bareBarrierPoint + const Offset(-5, -5));
    await mouse.moveTo(_bareBarrierPoint);
    await tester.pump();
    await mouse.removePointer();

    expect(
      host.barrierHoverCalls,
      greaterThan(0),
      reason: 'the drag handlers must not swallow onPointerHover',
    );
    expect(host.debugPopupStack, hasLength(2));
  });

  // PR #6415 复核：宿主记着「鼠标在正文哪一点」，鼠标穿过遮罩移进弹窗后这份位置必须作废，
  // 否则在弹窗里按查词键会拿弹窗边缘外的旧点去换正文的词。走真弹窗栈 + 真鼠标命中测试。
  testWidgets('鼠标从遮罩移进弹窗：宿主收到离开；弹窗开着时移回遮罩收到进入', (WidgetTester tester) async {
    final appModel = BarrierSwipeAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<BarrierSwipeHostPageState>();
    await tester.pumpWidget(
      buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
    );
    await tester.pump();
    await tester.pump();
    final host = hostKey.currentState!;

    // 鼠标先停在正文上，弹窗随后打开：不动鼠标也要知道它在哪。
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: _bareBarrierPoint);
    addTearDown(mouse.removePointer);
    await _seedTwoVisibleLayers(tester, host);
    await tester.pump();
    expect(host.barrierHoverCalls, 0, reason: '前提：鼠标一直没动');
    expect(host.barrierPointer, _bareBarrierPoint);

    // 弹窗从 (40,40) / (120,120) 起铺开，这一点在弹窗里（见 [_bareBarrierPoint]）。
    await mouse.moveTo(const Offset(200, 200));
    await tester.pump();
    expect(host.barrierPointer, isNull, reason: '进了弹窗，鼠标已不在正文上');

    await mouse.moveTo(_bareBarrierPoint);
    await tester.pump();
    expect(host.barrierPointer, _bareBarrierPoint);
  });

  testWidgets('wheel on the bare popup barrier reaches the source hook', (
    WidgetTester tester,
  ) async {
    final appModel = BarrierSwipeAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<BarrierSwipeHostPageState>();
    await tester.pumpWidget(
      buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
    );
    await tester.pump();
    await tester.pump();

    final host = hostKey.currentState!;
    await host.topSearch('first');
    await tester.pump();
    host.barrierPointerSignalCalls = 0;

    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: _bareBarrierPoint,
        scrollDelta: Offset(0, 120),
      ),
    );
    await tester.pump();

    expect(
      host.barrierPointerSignalCalls,
      1,
      reason: 'the full-screen barrier must not swallow the reader wheel',
    );
    expect(
      host.dictionaryPopupShown,
      isTrue,
      reason: 'the generic hook does not dismiss; the source owns semantics',
    );
  });

  testWidgets(
    'TODO-880 switch ON: horizontal drag on the TOP popup BODY closes only '
    'the top layer (keeps parent)',
    (WidgetTester tester) async {
      await ReaderFushiSource.instance.setEnableSwipeToClose(true);
      final appModel = BarrierSwipeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<BarrierSwipeHostPageState>();
      await tester.pumpWidget(
        buildBarrierSwipeApp(appModel: appModel, hostKey: hostKey),
      );
      await tester.pump();
      await tester.pump();

      final host = hostKey.currentState!;
      await _seedTwoVisibleLayers(tester, host);
      expect(host.debugPopupStack, hasLength(2));

      // The top (nested) layer is the last DictionaryPopupLayer; drag across its
      // own body, not the bare barrier.
      final Finder topLayer = find.byType(DictionaryPopupLayer).last;
      final Offset topCenter = tester.getCenter(topLayer);
      final TestGesture g = await tester.startGesture(topCenter);
      for (int i = 0; i < 12; i++) {
        await g.moveBy(const Offset(20, 0));
        await tester.pump();
      }
      await g.up();
      // TODO-890: the top layer slides out before the host removes it; settle
      // the 200ms tween so the dismiss completes.
      await tester.pumpAndSettle();

      expect(
        host.debugPopupStack,
        hasLength(1),
        reason: 'a body drag on the top layer closes only the top layer',
      );
      expect(
        host.debugPopupStack.single.visible,
        isTrue,
        reason: 'the parent layer survives',
      );
    },
  );

  group('swipeDismissThreshold pure function', () {
    test('default sensitivity 0.6 yields ~94px', () {
      expect(swipeDismissThreshold(0.6), closeTo(94, 0.5));
    });
    test('higher sensitivity lowers the threshold', () {
      expect(swipeDismissThreshold(1.0), 30);
      expect(swipeDismissThreshold(0.0), 190);
      expect(swipeDismissThreshold(0.9), lessThan(swipeDismissThreshold(0.1)));
    });
  });
}
