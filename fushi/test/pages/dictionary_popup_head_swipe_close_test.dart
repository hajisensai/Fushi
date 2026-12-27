import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layout_view.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/reader/fushi_layout_runtime.dart';
import 'package:fushi/src/reader/popup_swipe_close_script.dart';
import 'package:fushi/src/utils/misc/swipe_dismiss_threshold.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/node_runtime.dart';
import 'dictionary_popup_push_dedup_test.dart'
    show
        PushDedupAppModel,
        RecordingInAppWebViewPlatform,
        RecordingWebViewHarness,
        makeResult,
        wireTempAppDirectory,
        wrapPopup;

/// 词头行画在网页里之后，鼠标 / 触控板从那一行横拖关闭弹窗有两条互斥的路：指针先到 Flutter 的
/// 平台（Windows）与词头由 Flutter 画的状态走 [DictionaryPopupLayer] 的 Listener；其余平台的
/// WebView 自己吃掉指针，由页面脚本 [kPopupHeadSwipeReleaseJs] 认手势、经 `sideSwipeReleased` 上报。
void main() {
  declareMemoryMediaSourceDb();
  late RecordingWebViewHarness harness;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    harness = RecordingWebViewHarness();
    InAppWebViewPlatform.instance = RecordingInAppWebViewPlatform(harness);
    await ReaderFushiSource.instance.setDismissSwipeSensitivity(0.6);
  });
  tearDownAll(installFakeInAppWebViewPlatform);

  final double threshold = swipeDismissThreshold(0.6);

  Future<List<String>> pumpLayer(
    WidgetTester tester, {
    DictionarySearchResult? result,
    bool enableSwipeToClose = true,
    bool hostOwnsPointer = false,
    bool layoutEngine = false,
  }) async {
    final List<String> dismissed = <String>[];
    final PushDedupAppModel model = PushDedupAppModel();
    await ensureMemoryDictionaries(model, tester: tester);
    wireTempAppDirectory(model);
    // ensureMemoryDictionaries 会把来源偏好换到 model 的新库上，引擎设置要写在那之后。
    if (layoutEngine) {
      await tester.runAsync(
        () => ReaderFushiSource.instance.setPopupRenderEngine('fushi_layout'),
      );
    }
    await tester.pumpWidget(
      wrapPopup(
        appModel: model,
        popup: DictionaryPopupLayer(
          result: result ?? makeResult('語'),
          webViewKey: GlobalKey<DictionaryPopupWebViewState>(),
          enableSwipeToClose: enableSwipeToClose,
          debugHostOwnsPointer: hostOwnsPointer,
          onClose: () => dismissed.add('close'),
          onDismiss: () => dismissed.add('dismiss'),
          onTextSelected: (_, _, _, _) {},
          onLinkClick: (_, _) {},
          onMineEntry: (_) async => const MinePopupResult(),
          onDuplicateCheck: (_, _, _) async => false,
        ),
      ),
    );
    if (layoutEngine) {
      expect(
        find.byType(DictionaryPopupLayoutView),
        findsOneWidget,
        reason: '每个新结果都先由排版引擎试画，退回网页是之后的事',
      );
    }
    await tester.pump();
    await tester.pump();
    return dismissed;
  }

  Future<void> report(String kind, double dx) async =>
      harness.handlers[PopupBridge.sideSwipeReleased.wireName]!(<dynamic>[
        kind,
        dx,
      ]);

  Future<void> dragHead(WidgetTester tester) async {
    final TestGesture gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(DictionaryPopupLayer)) +
          const Offset(80, 20),
      kind: PointerDeviceKind.mouse,
    );
    for (int i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(20, 0));
    }
    await gesture.up();
    await tester.pump();
  }

  testWidgets('网页上报的横拖过阈值就关一层，没过、开关关着都不关', (WidgetTester tester) async {
    final List<String> dismissed = await pumpLayer(tester);
    await report('mouse', threshold - 1);
    expect(dismissed, isEmpty);
    await report('mouse', -(threshold + 1));
    expect(dismissed, <String>['dismiss']);
    await report('trackpad', threshold + 1);
    expect(dismissed, <String>['dismiss', 'dismiss']);

    final List<String> off = await pumpLayer(tester, enableSwipeToClose: false);
    await report('mouse', threshold + 1);
    expect(off, isEmpty);
  });

  testWidgets('同一划只走一条路：指针归谁就由谁认', (WidgetTester tester) async {
    final List<String> page = await pumpLayer(tester);
    await dragHead(tester);
    expect(page, isEmpty, reason: '指针归网页时 Flutter 这边不再认词头横拖');

    final List<String> host = await pumpLayer(tester, hostOwnsPointer: true);
    await report('mouse', threshold + 1);
    expect(host, isEmpty, reason: '指针归宿主时不认网页上报');
    await dragHead(tester);
    expect(host, <String>['dismiss']);
  });

  testWidgets('词头由 Flutter 画的状态（查无结果）不论平台都能横拖关闭', (WidgetTester tester) async {
    final List<String> dismissed = await pumpLayer(
      tester,
      result: DictionarySearchResult(searchTerm: 'x'),
    );
    await dragHead(tester);
    expect(dismissed, <String>['dismiss']);
  });

  group('轻量排版引擎', () {
    // 超过单帧协议上限的词条：排版视图不启动宿主进程就交还网页。
    DictionarySearchResult oversized() => DictionarySearchResult(
      searchTerm: '語',
      entries: <DictionaryEntry>[
        DictionaryEntry(
          dictionaryName: 'd',
          word: '語',
          reading: 'ご',
          meaning: jsonEncode('a' * FushiLayoutRuntime.maxChapterHtmlBytes),
        ),
      ],
    );

    setUp(
      () => FushiLayoutRuntime.setExecutableOverrideForTest('fl_view_host'),
    );
    tearDown(() => FushiLayoutRuntime.setExecutableOverrideForTest(null));

    void expectWebHead() {
      expect(find.byType(DictionaryPopupLayoutView), findsNothing);
      expect(find.byType(DictionaryPopupWebView), findsOneWidget);
    }

    testWidgets('引擎在画时词头归 Flutter；换到画不了的词条退回网页后归页面', (
      WidgetTester tester,
    ) async {
      final List<String> layout = await pumpLayer(tester, layoutEngine: true);
      expect(find.byType(DictionaryPopupLayoutView), findsOneWidget);
      await dragHead(tester);
      expect(layout, <String>['dismiss']);

      final List<String> web = await pumpLayer(
        tester,
        result: oversized(),
        layoutEngine: true,
      );
      expectWebHead();
      await report('mouse', threshold + 1);
      expect(web, <String>['dismiss'], reason: '词头已由网页画，页面上报的横拖要能关');
      await dragHead(tester);
      expect(web, <String>['dismiss'], reason: 'Flutter 这边不再认，同一划不关两层');

      // 退回只对那一次结果有效：下一个词重新由引擎画。
      final List<String> next = await pumpLayer(tester, layoutEngine: true);
      expect(find.byType(DictionaryPopupLayoutView), findsOneWidget);
      await dragHead(tester);
      expect(next, <String>['dismiss']);
    });

    testWidgets('首次加载就退回网页：页面上报能关；指针归宿主的平台仍由 Flutter 认', (
      WidgetTester tester,
    ) async {
      final List<String> page = await pumpLayer(
        tester,
        result: oversized(),
        layoutEngine: true,
      );
      expectWebHead();
      await report('trackpad', -(threshold + 1));
      expect(page, <String>['dismiss'], reason: '退回网页后双指横扫要能关');

      final List<String> host = await pumpLayer(
        tester,
        result: oversized(),
        hostOwnsPointer: true,
        layoutEngine: true,
      );
      expectWebHead();
      await report('mouse', threshold + 1);
      expect(host, isEmpty);
      await dragHead(tester);
      expect(host, <String>['dismiss']);
    });
  });

  final NodeTestRuntime runtime = NodeTestRuntime.probe();
  test('页面脚本只认从词头行起手的横拖 / 双指横扫', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_head_swipe_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/harness.js')
      ..writeAsStringSync(_pageHarness(kPopupHeadSwipeReleaseJs));
    final ProcessResult result = await Process.run(
      runtime.requireNode(),
      <String>[file.path],
    );
    expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
    expect(jsonDecode((result.stdout as String).trim()), <String, Object?>{
      'right': <Object?>[
        <Object?>['sideSwipeReleased', 'mouse', 120],
      ],
      'left': <Object?>[
        <Object?>['sideSwipeReleased', 'mouse', -90],
      ],
      'body': <Object?>[],
      'inactiveHead': <Object?>[],
      'vertical': <Object?>[],
      'verticalThenHorizontal': <Object?>[],
      'tiny': <Object?>[],
      'touch': <Object?>[],
      'secondaryButton': <Object?>[],
      'selection': <Object?>[],
      'staleSelection': <Object?>[
        <Object?>['sideSwipeReleased', 'mouse', 160],
      ],
      'headScrolled': <Object?>[],
      'bodyScrolled': <Object?>[
        <Object?>['sideSwipeReleased', 'mouse', 160],
      ],
      'cancelled': <Object?>[],
      'releasedOutside': <Object?>[],
      'wheel': <Object?>[
        <Object?>['sideSwipeReleased', 'trackpad', -150],
      ],
      'wheelVertical': <Object?>[],
      'wheelBody': <Object?>[],
      'wheelIntoHead': <Object?>[],
      'wheelZoom': <Object?>[],
      'wheelScrolledHead': <Object?>[],
    });
  }, skip: runtime.skipReason);
}

String _pageHarness(String script) =>
    '''
const listeners = {};
let selection = '';
let timers = new Map();
let nextTimer = 1;
const calls = [];
const on = (type, fn) => { (listeners[type] = listeners[type] || []).push(fn); };
global.setTimeout = (fn) => { timers.set(nextTimer, fn); return nextTimer++; };
global.clearTimeout = (id) => { timers.delete(id); };
const idle = () => { const due = [...timers.values()]; timers.clear(); due.forEach((fn) => fn()); };
global.document = { addEventListener: on };
global.window = {
  addEventListener: on,
  getSelection() { return { isCollapsed: selection === '', toString() { return selection; } }; },
  flutter_inappwebview: { callHandler(...args) { calls.push(args); } },
};
const install = () => { (new Function(${jsonEncode(script)}))(); };
install();
install();
const node = (selectors) => ({ closest: (s) => (selectors.includes(s) ? {} : null) });
const HEAD = node(['.entry-header.is-active', '.entry-header']);
const OTHER = node(['.entry-header']);
const BODY = node([]);
const fire = (type, e) => { for (const fn of listeners[type] || []) fn(e); };
const pointer = (type, target, [x, y], extra = {}) => fire(type, {
  target, pointerId: 1, pointerType: 'mouse', button: 0, buttons: type === 'pointerup' ? 0 : 1, screenX: x, screenY: y, ...extra });
function drag(points, target = HEAD, extra = {}, mid = () => {}) {
  pointer('pointerdown', target, points[0], extra);
  for (const p of points.slice(1)) pointer('pointermove', BODY, p, { pointerType: extra.pointerType || 'mouse' });
  mid();
  pointer('pointerup', BODY, points[points.length - 1], { pointerType: extra.pointerType || 'mouse' });
}
const wheel = (target, dx, dy, extra = {}) => fire('wheel', { target, deltaX: dx, deltaY: dy, deltaMode: 0, ...extra });
const out = {};
function run(name, fn) { calls.length = 0; selection = ''; fn(); idle(); out[name] = calls.slice(); }
const FAR = [[0, 0], [60, 2], [160, 4]];
run('right', () => drag([[100, 100], [120, 102], [220, 110]]));
run('left', () => drag([[300, 100], [280, 98], [210, 95]]));
run('body', () => drag(FAR, BODY));
run('inactiveHead', () => drag(FAR, OTHER));
run('vertical', () => drag([[0, 0], [5, 40], [160, 200]]));
run('verticalThenHorizontal', () => drag([[0, 0], [2, 20], [300, 20]]));
run('tiny', () => drag([[0, 0], [3, 1]]));
run('touch', () => drag(FAR, HEAD, { pointerType: 'touch' }));
run('secondaryButton', () => drag(FAR, HEAD, { button: 2 }));
run('selection', () => drag(FAR, HEAD, {}, () => { selection = '語'; }));
run('staleSelection', () => { selection = '前'; drag(FAR); });
run('headScrolled', () => drag(FAR, HEAD, {}, () => fire('scroll', { target: HEAD })));
run('bodyScrolled', () => drag(FAR, HEAD, {}, () => fire('scroll', { target: BODY })));
run('cancelled', () => { pointer('pointerdown', HEAD, [0, 0]); pointer('pointermove', HEAD, [160, 0]); fire('pointercancel', { pointerId: 1 }); pointer('pointerup', HEAD, [160, 0]); });
run('releasedOutside', () => { pointer('pointerdown', HEAD, [0, 0]); pointer('pointermove', HEAD, [160, 0]); pointer('pointermove', HEAD, [170, 0], { buttons: 0 }); pointer('pointerup', HEAD, [180, 0]); });
run('wheel', () => { for (let i = 0; i < 5; i++) wheel(i ? BODY : HEAD, 30, 1); });
run('wheelVertical', () => { for (let i = 0; i < 5; i++) wheel(HEAD, 10, 30); });
run('wheelBody', () => { for (let i = 0; i < 5; i++) wheel(BODY, 30, 0); });
run('wheelIntoHead', () => { wheel(BODY, 0, 30); for (let i = 0; i < 5; i++) wheel(HEAD, 30, 0); });
run('wheelZoom', () => { for (let i = 0; i < 5; i++) wheel(HEAD, 30, 0, { ctrlKey: true }); });
run('wheelScrolledHead', () => { wheel(HEAD, 30, 0); fire('scroll', { target: HEAD }); for (let i = 0; i < 5; i++) wheel(HEAD, 30, 0); });
console.log(JSON.stringify(out));
''';
