import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/node_runtime.dart';
import 'manga_script.dart';

class _FakeMangaInputHost implements MangaReaderInputHost {
  _FakeMangaInputHost(
    this.registry, {
    this.modifier = HoverLookupModifier.shift,
  });

  final FushiShortcutRegistry registry;
  HoverLookupModifier modifier;
  int triggerHoverLookupCalls = 0;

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
  bool get inputHostDictionaryShown => false;

  @override
  void inputHostClearDictionary() {}

  @override
  void inputHostDismissTopDictionary() {}

  @override
  bool get inputHostReadAloudActive => false;

  @override
  bool get inputHostTurnInFlight => false;

  @override
  Duration get inputHostTurnAnimation => Duration.zero;

  @override
  bool get inputHostSourceReviewActive => false;

  @override
  Future<Object?>? inputHostEvaluateJavascript(String source) => null;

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
  void inputHostTurn({required bool forward}) {}

  @override
  HoverLookupModifier get inputHostHoverLookupModifier => modifier;

  @override
  void inputHostTriggerHoverLookup() => triggerHoverLookupCalls++;
}

/// Issue #6274：漫画阅读器（分页 spread / 纵向分页 pagedVertical / 条漫 webtoon）
/// 与同类页面（SRS 卡片 / 内置浏览器 `kSrsCardLookupScript`）鼠标停住再按修饰键就地查词。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();

  const MokuroImage page = MokuroImage(
    url: 'page.png',
    size: MokuroSize(1000, 1414),
    blocks: <MokuroBlock>[],
  );

  String buildDoc({
    MangaReadingMode mode = MangaReadingMode.spread,
    String hoverKey = 'shiftKey',
    String? hoverKeyName,
    bool hostHoverLookup = false,
  }) => mangaWindowDocument(
    const <MokuroImage>[page],
    const <String>['page.png'],
    mode: mode,
    spreadDirection: 'rtl',
    inlineSelectionJs: '',
    readerPreferences: const MangaReaderPreferences(),
    hoverKey: hoverKey,
    hoverKeyName: hoverKeyName,
    hostHoverLookup: hostHoverLookup,
    bubbleZoomOpenMs: 0,
    bubbleZoomCloseMs: 0,
  );

  void runNode(String code) {
    final String node = runtime.requireNode();
    final Directory dir = Directory.systemTemp.createTempSync(
      'manga-stationary-hover-',
    );
    try {
      final File script = File('${dir.path}/test.js')..writeAsStringSync(code);
      final ProcessResult result = Process.runSync(
        node,
        <String>[script.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
    } finally {
      dir.deleteSync(recursive: true);
    }
  }

  String mangaHoverHarness({
    required MangaReadingMode mode,
    String hoverKey = 'shiftKey',
    String? hoverKeyName,
    bool hostHoverLookup = false,
    required String body,
  }) {
    final String doc = buildDoc(
      mode: mode,
      hoverKey: hoverKey,
      hoverKeyName: hoverKeyName,
      hostHoverLookup: hostHoverLookup,
    );
    final MangaScript gestures = MangaScript(doc);
    final String hoverBlock = gestures.statements(
      'shiftHoverX',
      'window.__mangaHoverLookupReady',
    );
    final String barrierHover = gestures.statements(
      'window.__mangaBarrierHoverAt',
    );
    final String applyTranslate = gestures.statements('_applyTranslate');
    final String scrollToSpread = gestures.statements(
      'window.__mangaScrollToSpread',
    );
    final String setZoom = gestures.statements('window.__mangaSetZoom');
    final String panBy = gestures.statements('window.__mangaPanBy');
    final bool isWebtoon = mode != MangaReadingMode.spread;
    return '''
const assert = require('node:assert/strict');
var IS_WEBTOON = $isWebtoon, IS_VERTICAL_PAGED = ${mode == MangaReadingMode.pagedVertical};
var ZOOM = 1, CURRENT = 0, TURN_SERIAL = 0, PAGE_HALF = 0, RESTORE_FRACTION = 0;
var PAGE_ANIM = 'none', SPLIT_ACTIVE = false, MAX_ANIM_DIST = 2, _dragHandoff = null;
var docListeners = {}, winListeners = {}, selects = [];
var window = {
  innerWidth: 800, innerHeight: 1200, scrollY: 0,
  addEventListener(t, f) { (winListeners[t] = winListeners[t] || []).push(f); },
};
var document = {
  activeElement: null,
  addEventListener(t, f) { (docListeners[t] = docListeners[t] || []).push(f); },
  getElementById() { return null; },
  querySelector(sel) {
    if (sel && sel.indexOf('data-spread') >= 0) return { offsetTop: 1200, offsetHeight: 1200 };
    return null;
  },
};
function fireDoc(t, e) { (docListeners[t] || []).forEach((f) => f(e || {})); }
function fireWin(t, e) { (winListeners[t] || []).forEach((f) => f(e || {})); }
function _selectOcrChar(x, y, fromHover) { selects.push([x, y, fromHover]); return true; }
function _retryFailedPagesWhere() {}
function _finishPageAnim() {}
function _flashPageChange() {}
function _resetZoomForNewPage() {}
function _animMs() { return 0; }
function _snapToSpread() {}
function _stopScrollAnim() {}
function _programScrollTo() {}
function _clampZoom(z) { return z; }
function _recenterPan() {}
function _applyCanvas() {}
function _zoomAnchorScrollTo() {}
function _panBy() {}

$barrierHover
$hoverBlock
$applyTranslate
$scrollToSpread
$setZoom
$panBy

function move(x, y, mods) {
  mods = mods || {};
  fireDoc('mousemove', {
    clientX: x, clientY: y,
    shiftKey: !!mods.shiftKey, ctrlKey: !!mods.ctrlKey,
    altKey: !!mods.altKey, metaKey: !!mods.metaKey,
  });
}
function keydown(key, extra) {
  extra = extra || {};
  fireDoc('keydown', {
    key: key,
    repeat: !!extra.repeat,
    isComposing: !!extra.isComposing,
    shiftKey: 'shiftKey' in extra ? extra.shiftKey : key === 'Shift',
    ctrlKey: 'ctrlKey' in extra ? extra.ctrlKey : key === 'Control',
    altKey: 'altKey' in extra ? extra.altKey : key === 'Alt',
    metaKey: 'metaKey' in extra ? extra.metaKey : key === 'Meta',
    target: extra.target || null,
  });
}

$body
''';
  }

  group('漫画 JS 侧：鼠标停住按修饰键就地查词（Node 行为测试）', skip: runtime.skipReason, () {
    test(
      '分页（spread）：停住按 Shift 就地查一次，同位置重复按/连按/微抖不重复查，翻页/缩放/平移后原地查新内容，移出/失焦后不误查',
      () {
        runNode(
          mangaHoverHarness(
            mode: MangaReadingMode.spread,
            body: '''
// 1) 未按 Shift 停在 (120, 200) 不查词，按下 Shift 就地查一次。
move(120, 200);
assert.deepEqual(selects, []);
keydown('Shift');
assert.deepEqual(selects, [[120, 200, true]]);

// 2) repeat / 再次按 Shift / 宿主补查入口 / 4px 内微抖全都不重复查。
keydown('Shift', { repeat: true });
keydown('Shift');
assert.equal(window.__mangaTriggerHoverLookup(), false);
move(122, 201, { shiftKey: true });
assert.equal(selects.length, 1);

// 3) 移到新词位置再按 Shift 查新位置。
move(300, 400);
keydown('Shift');
assert.deepEqual(selects, [[120, 200, true], [300, 400, true]]);

// 4) 翻页 / 缩放 / 平移：鼠标没动，下面换了内容，原地按 Shift 各查一次新内容。
for (const change of [
  () => _applyTranslate(1),
  () => window.__mangaSetZoom(150),
  () => window.__mangaPanBy(0.2, 0),
]) {
  const before = selects.length;
  change();
  keydown('Shift');
  assert.deepEqual(selects.slice(before), [[300, 400, true]]);
  assert.equal(window.__mangaTriggerHoverLookup(), false);
}
selects.length = 2;

// 5) 鼠标离开视口 / 失焦 / 宿主说鼠标已不在本页：位置失效。
for (const invalidate of [
  () => fireDoc('mouseleave'),
  () => fireDoc('mouseout', { relatedTarget: null }),
  () => fireWin('blur'),
]) {
  move(180, 220);
  invalidate();
  keydown('Shift');
  assert.equal(window.__mangaTriggerHoverLookup(), false);
  assert.equal(selects.length, 2);
}

// 6) 宿主入口（Flutter 持焦时）在有效停驻坐标可触发一次。
move(210, 310);
assert.equal(window.__mangaTriggerHoverLookup(), true);
assert.equal(selects.length, 3);
assert.deepEqual(selects[2], [210, 310, true]);
assert.equal(window.__mangaTriggerHoverLookup(), false);

// 7) 弹窗开关一轮：遮罩盖上 = 离开（迟到的 mousemove 不得复活位置）；遮罩转来的查词只推进
//    锚；关窗复位锚、报回位置后同一点要能重查。
window.__fushiHoverPointerLeft();
move(212, 310);
keydown('Shift');
assert.equal(selects.length, 3);
window.__mangaBarrierHoverAt(400, 500);
assert.equal(selects.length, 4);
window.__fushiResetHoverAnchor();
window.__fushiHoverPointerEntered(210, 310);
keydown('Shift');
assert.deepEqual(selects.slice(4), [[210, 310, true]]);
''',
          ),
        );
      },
    );

    test('条漫（webtoon）与纵向分页（pagedVertical）：scroll / 跳页后鼠标不动，原地按 Shift 查新内容', () {
      for (final MangaReadingMode mode in <MangaReadingMode>[
        MangaReadingMode.webtoon,
        MangaReadingMode.pagedVertical,
      ]) {
        runNode(
          mangaHoverHarness(
            mode: mode,
            body: '''
move(150, 250);
keydown('Shift');
assert.deepEqual(selects, [[150, 250, true]]);

// 原生滚动：鼠标没动，查滚过来的内容。
fireWin('scroll');
keydown('Shift');
assert.deepEqual(selects.slice(1), [[150, 250, true]]);

// 程序化跳页同口径。
window.__mangaScrollToSpread(1, 0);
keydown('Shift');
assert.deepEqual(selects.slice(2), [[150, 250, true]]);
keydown('Shift');
assert.equal(selects.length, 3);
''',
          ),
        );
      }
    });

    test('自定义修饰键（Alt / Ctrl）、组合键拒绝、输入框放行、macOS 宿主腿让路', () {
      runNode(
        mangaHoverHarness(
          mode: MangaReadingMode.spread,
          hoverKey: 'altKey',
          hoverKeyName: 'Alt',
          body: '''
move(100, 100);
keydown('Shift');
assert.equal(selects.length, 0);
// 组合键 Ctrl+Alt 不误查
keydown('Alt', { ctrlKey: true, altKey: true });
assert.equal(selects.length, 0);
// 输入框内不误查
keydown('Alt', { target: { nodeType: 1, tagName: 'INPUT', parentElement: null } });
assert.equal(selects.length, 0);
// 纯 Alt 触发
keydown('Alt');
assert.deepEqual(selects, [[100, 100, true]]);
''',
        ),
      );

      runNode(
        mangaHoverHarness(
          mode: MangaReadingMode.spread,
          hostHoverLookup: true,
          body: '''
move(100, 100);
keydown('Shift');
assert.equal(window.__mangaTriggerHoverLookup(), false);
assert.equal(selects.length, 0);
''',
        ),
      );
    });
  });

  group('漫画 Flutter 宿主侧：MangaReaderInputController 修饰键触发', () {
    testWidgets('按当前配置的查词修饰键触发 inputHostTriggerHoverLookup，不消费按键；repeat 不触发', (
      WidgetTester tester,
    ) async {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final _FakeMangaInputHost host = _FakeMangaInputHost(
        registry,
        modifier: HoverLookupModifier.alt,
      );
      final MangaReaderInputController input = MangaReaderInputController(
        host: host,
      );
      addTearDown(input.dispose);
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);

      const KeyDownEvent shiftDown = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.shiftLeft,
        logicalKey: LogicalKeyboardKey.shiftLeft,
        timeStamp: Duration.zero,
      );
      const KeyDownEvent altDown = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.altLeft,
        logicalKey: LogicalKeyboardKey.altLeft,
        timeStamp: Duration(milliseconds: 10),
      );
      const KeyRepeatEvent altRepeat = KeyRepeatEvent(
        physicalKey: PhysicalKeyboardKey.altLeft,
        logicalKey: LogicalKeyboardKey.altLeft,
        timeStamp: Duration(milliseconds: 50),
      );

      expect(input.handleKey(focus, shiftDown), KeyEventResult.ignored);
      expect(host.triggerHoverLookupCalls, 0);

      expect(input.handleKey(focus, altDown), KeyEventResult.ignored);
      expect(host.triggerHoverLookupCalls, 1);

      expect(input.handleKey(focus, altRepeat), KeyEventResult.ignored);
      expect(host.triggerHoverLookupCalls, 1);
    });
  });

  group('漫画宿主侧接线守卫', () {
    test('MangaFushiPage 接齐全平台静止修饰键查词与 macOS 正文 MouseRegion', () {
      final String page = File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        RegExp(
          r'void inputHostTriggerHoverLookup\(\) \{[\s\S]*?'
          r'_barrier\.triggerHostHoverLookup\(\);[\s\S]*?'
          r'window\.__mangaTriggerHoverLookup\(\);',
        ).hasMatch(page),
        isTrue,
        reason:
            '漫画宿主按修饰键时必须按平台与 barrier 态分流：macOS / barrier 走宿主缓存，'
            '其余平台调页内 window.__mangaTriggerHoverLookup()',
      );
      expect(
        RegExp(
          r'hostOwnsWebViewHoverLookup\s*\?\s*MouseRegion\('
          r'[\s\S]{0,180}?opaque:\s*false[\s\S]{0,180}?'
          r'onHover:\s*_handleWebViewHostHover[\s\S]{0,120}?'
          r'onExit:\s*_handleWebViewHostHoverExit[\s\S]{0,120}?'
          r'WebViewHoverPresence\(tracker:\s*_hover,',
        ).hasMatch(page),
        isTrue,
        reason:
            'macOS 漫画正文必须紧包 opaque:false 的 MouseRegion 接管悬停查词；'
            '其余平台报「鼠标在不在 WebView 上」给页内',
      );
    });

    test('鼠标位置与去重锚分开：翻页 / 关弹窗只复位锚，离开遮罩（进弹窗）才清位置', () {
      final String page = File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      for (final RegExp wiring in <RegExp>[
        RegExp(
          r'void _onReaderPageChanged\(\) \{\s*_barrier\.resetHoverAnchor\(\);',
        ),
        RegExp(
          r'void onAllPopupsDismissed\(\) \{[\s\S]*?'
          r'if \(hostOwnsWebViewHoverLookup\) \{\s*'
          r'_barrier\.resetHoverAnchor\(\);\s*\} else \{\s*'
          r'_barrier\.clearHover\(\);\s*'
          r'unawaited\(_evaluateHoverJs\(kResetHoverAnchorJs\)\);',
        ),
        RegExp(
          r'void onDismissBarrierExit\(PointerExitEvent event\) =>\s*'
          r'_barrier\.clearHover\(\);',
        ),
        RegExp(r'if \(hostOwnsWebViewHoverLookup \|\| isDictionaryShown\) \{'),
      ]) {
        expect(wiring.hasMatch(page), isTrue, reason: wiring.pattern);
      }
    });
  });

  group(
    '同类页面（SRS 卡面 / 内置浏览器 kSrsCardLookupScript）',
    skip: runtime.skipReason,
    () {
      test('鼠标停住按 Shift 就地查词、同位置不重复查；滚动 / 关弹窗后原地重查，移出后不误查', () {
        runNode('''
const assert = require('node:assert/strict');
var docListeners = {}, winListeners = {}, selects = [];
var window = {
  __fushiSrsLookup: { tap: true, hover: false, hostHover: false, open: false },
  fushiSelection: { selectText(x, y, max, hover) { selects.push([x, y, hover]); } },
  addEventListener(t, f) { (winListeners[t] = winListeners[t] || []).push(f); },
  getSelection() { return { isCollapsed: true, toString() { return ''; } }; },
  getComputedStyle() { return { cursor: 'auto' }; },
};
var document = {
  activeElement: null,
  body: { tagName: 'BODY', nodeType: 1 },
  documentElement: { tagName: 'HTML', nodeType: 1 },
  addEventListener(t, f) { (docListeners[t] = docListeners[t] || []).push(f); },
  elementFromPoint() {
    return {
      tagName: 'SPAN',
      nodeType: 1,
      parentElement: this.body,
      hasAttribute() { return false; },
      getAttribute() { return null; },
    };
  },
};
function fireDoc(t, e) {
  e = Object.assign({ isTrusted: true }, e || {});
  (docListeners[t] || []).forEach((f) => f(e));
}
function fireWin(t, e) { (winListeners[t] || []).forEach((f) => f(e || {})); }
$kSrsCardLookupScript
fireDoc('mousemove', { clientX: 80, clientY: 90, shiftKey: false });
assert.deepEqual(selects, []);
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.deepEqual(selects, [[80, 90, true]]);
// 同位置重复按不重复查
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.equal(selects.length, 1);
// 滚动：鼠标没动，原地查新内容
fireDoc('scroll', {});
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.deepEqual(selects.slice(1), [[80, 90, true]]);
// 弹窗开关一轮（宿主下发的真门控脚本）：关窗后同一点要能重查
${srsCardLookupGateScript(tap: true, hover: false, hostHover: false, open: true)}
window.__fushiHoverPointerLeft();
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.equal(selects.length, 2);
window.__fushiHoverPointerEntered(80, 90);
${srsCardLookupGateScript(tap: true, hover: false, hostHover: false, open: false)}
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.deepEqual(selects.slice(2), [[80, 90, true]]);
// 关窗自己就要复位锚，不靠「宿主报过离开」顺带清掉
${srsCardLookupGateScript(tap: true, hover: false, hostHover: false, open: true)}
${srsCardLookupGateScript(tap: true, hover: false, hostHover: false, open: false)}
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.deepEqual(selects.slice(3), [[80, 90, true]]);
selects.length = 3;
// 离开后不误查；宿主说离开之后迟到的 mousemove 不得复活位置
fireDoc('mousemove', { clientX: 140, clientY: 90, shiftKey: false });
fireDoc('mouseleave', {});
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.equal(selects.length, 3);
window.__fushiHoverPointerLeft();
fireDoc('mousemove', { clientX: 140, clientY: 90, shiftKey: false });
fireDoc('keydown', { key: 'Shift', shiftKey: true, repeat: false });
assert.equal(selects.length, 3);
''');
      });
    },
  );
}
