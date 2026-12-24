import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

/// BUG-2711：VN 拆屏判据认「字形墨迹落在内容盒内」，flex 居中却认段落 margin 盒。
/// 长段落拆开后那一截的 margin 盒比内容盒宽，内容被 `max-width: 100%` 钳成满宽，
/// 竖排从右侧贴着 1em 段距往左排——右边空出一大截、最左列压进左边距（用户截图：
/// 左右边距都设 5%，右侧空白明显更宽）。修法是 `renderScreen` 用同一把尺子
/// （墨迹）沿 block 轴把本屏摆正。
///
/// headless Chrome 实测（竖排 38px / 行高 1.65 / 左右 5%，526px 宽视口）：拆屏
/// 修前墨迹左右间距 22.9 / 64.3px，修后 42.8 / 44.4px；未拆的屏与横排修前修后
/// 一致（74.9 / 74.9、上下对称）。这里用伪 DOM 跑生产函数体钉住几何契约。
void main() {
  late String shell;
  late String centerBody;
  late String inkSpanBody;

  setUpAll(() {
    shell = readerEngineModeJs(ReaderViewMode.vn);
    String bodyOf(String signature) {
      final String method = methodBody(
        shell,
        signature,
        lexicon: SourceLexicon.js,
      );
      final int bodyStart = method.indexOf('{');
      expect(bodyStart, isNonNegative, reason: '$signature body missing');
      return method.substring(bodyStart + 1, method.length - 1);
    }

    centerBody = bodyOf('centerScreenInk: function(content)');
    inkSpanBody = bodyOf('blockInkSpan: function(content, vertical)');
  });

  test(
    'BUG-2711: renderScreen centres the ink before the reveal splits text',
    () {
      final String render = methodBody(
        shell,
        'renderScreen: function(index, fullyRevealed, locate)',
        lexicon: SourceLexicon.js,
      );
      final int append = render.indexOf('this.screen.appendChild(content);');
      final int center = render.indexOf('this.centerScreenInk(content);');
      final int reveal = render.indexOf('this.hideCurrentScreenForReveal();');
      expect(append, isNonNegative);
      expect(
        center,
        greaterThan(append),
        reason:
            'centring must measure the content once it is laid out on screen',
      );
      expect(
        reveal,
        greaterThan(center),
        reason:
            'the reveal wraps text in spans; measure the whole screen first',
      );
    },
  );

  test('BUG-2711: ink box is centred on the block axis of the content box', () {
    final Directory temp = Directory.systemTemp.createTempSync(
      'fushi-vn-ink-center-',
    );
    final File payload = File('${temp.path}/payload.json')
      ..writeAsStringSync(
        jsonEncode(<String, String>{
          'body': centerBody,
          'inkSpan': inkSpanBody,
          // 生产里 selection.js 在 mode 之前装好（install.js），墨迹量取经它的
          // renderedTextWalker 判据；这里同样先装真 selection 模块。
          'selection': readerEngineModuleScript('selection'),
        }),
      );
    late final ProcessResult result;
    try {
      result = Process.runSync(
        'node',
        <String>['-e', _inkCenterRunner, payload.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
    } finally {
      temp.deleteSync(recursive: true);
    }
    expect(
      result.exitCode,
      0,
      reason:
          'VN ink centring runner failed:\n'
          'stdout=${result.stdout}\nstderr=${result.stderr}',
    );
    expect(result.stdout.toString().trim(), 'OK');
  });
}

const String _inkCenterRunner = r'''
const fs = require('fs');
const payload = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
const body = payload.body;
const Node = {TEXT_NODE: 3, ELEMENT_NODE: 1};
const NodeFilter = {SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2};
function assert(value, message) {
  if (!value) throw new Error(message);
}

const offsetProps = ['transform', 'margin-left', 'margin-right', 'margin-top', 'margin-bottom'];

// 竖排：屏 0..526，左右 padding 26.3 → 内容盒 26.3..499.7。
function run({vertical, inkRects, hasMedia = false}) {
  const props = {
    transform: 'stale', 'margin-left': 'stale', 'margin-right': 'stale',
    'margin-top': 'stale', 'margin-bottom': 'stale',
  };
  const removed = [];
  const content = {
    style: {
      removeProperty(name) { removed.push(name); delete props[name]; },
      setProperty(name, value) { props[name] = value; },
    },
    querySelector() { return hasMedia ? {} : null; },
  };
  const screen = {
    getBoundingClientRect() {
      return {left: 0, right: 526, top: 0, bottom: 800};
    },
  };
  const paragraph = {nodeType: Node.ELEMENT_NODE, closest() { return null; }};
  const nodes = inkRects.map((rects) => ({
    nodeType: Node.TEXT_NODE, parentElement: paragraph, textContent: '字', rects,
  }));
  const document = {
    createTreeWalker(root, whatToShow, filter) {
      let i = 0;
      return {nextNode() {
        while (i < nodes.length) {
          const node = nodes[i++];
          if (!filter || filter.acceptNode(node) === NodeFilter.FILTER_ACCEPT) return node;
        }
        return null;
      }};
    },
    createRange() {
      let current = null;
      return {
        selectNodeContents(node) { current = node; },
        getClientRects() { return current.rects; },
      };
    },
  };
  const window = {
    getComputedStyle() {
      return {paddingLeft: '26.3px', paddingRight: '26.3px',
              paddingTop: '20px', paddingBottom: '40px'};
    },
  };
  new Function('window', 'document', 'Node', 'NodeFilter', payload.selection)(
    window, document, Node, NodeFilter);
  const inkSpan = new Function('document', 'window', 'content', 'vertical', payload.inkSpan);
  const self = {screen, isVertical() { return vertical; },
    blockInkSpan(content, v) { return inkSpan.call(self, document, window, content, v); }};
  const fn = new Function('document', 'window', 'NodeFilter', 'content', body);
  fn.call(self, document, window, NodeFilter, content);
  return {props, removed, untouched: offsetProps.every((p) => !(p in props))};
}

const col = (left, right) => ({left, right, top: 0, bottom: 700, width: right - left, height: 700});
const row = (top, bottom) => ({left: 30, right: 490, top, bottom, width: 460, height: bottom - top});

// 用户场景：拆屏那一截贴右排（右侧多了 1em 段距），最左列压进左边距。
let r = run({vertical: true, inkRects: [[col(423.7, 461.7)], [col(35.2, 73.2)]]});
const expected = ((26.3 + 499.7) - (35.2 + 461.7)) / 2;
assert(r.props['margin-left'] === expected + 'px' && r.props['margin-right'] === (-expected) + 'px',
  'split vertical screen must shift its ink to the centre, got ' + JSON.stringify(r.props));
// BUG-2751：平移必须是布局（对边等量 margin，和为 0），不能是 transform —— iOS WebKit
// 竖排里带绘制期偏移的盒失效矩形镜像错位，切屏留下旧高亮残条、新列被切半。
assert(!('transform' in r.props), 'the shift must not be a paint-time transform (BUG-2751)');
for (const p of offsetProps) {
  assert(r.removed.includes(p), 'a stale ' + p + ' from the previous screen must be cleared first');
}

// 已经居中（< 1px 偏差）的屏不动。
r = run({vertical: true, inkRects: [[col(74.9, 112.9)], [col(413.1, 451.1)]]});
assert(r.untouched, 'an already-centred screen must stay untouched');

// 横排走 block 轴 = 竖直方向，用 top/bottom padding。
r = run({vertical: false, inkRects: [[row(20, 60)], [row(600, 640)]]});
const expectedY = ((20 + 760) - (20 + 640)) / 2;
assert(r.props['margin-top'] === expectedY + 'px' && r.props['margin-bottom'] === (-expectedY) + 'px',
  'horizontal screen must centre on the vertical axis, got ' + JSON.stringify(r.props));
assert(!('transform' in r.props) && !('margin-left' in r.props), 'horizontal shift stays on the block axis');

// 墨迹比内容盒还宽（不可拆的溢出屏）：保持屏首可见，不动。
r = run({vertical: true, inkRects: [[col(-80, -40)], [col(460, 499)]]});
assert(r.untouched, 'overflowing ink must not be pushed off both edges');

// 含图片/媒体的屏交回 flex 居中（图片晚加载会让偏移过期）。
r = run({vertical: true, hasMedia: true, inkRects: [[col(423.7, 461.7)], [col(35.2, 73.2)]]});
assert(r.untouched, 'screens with media keep the flex centring');

process.stdout.write('OK');
''';
