import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';

/// BUG-4042（反馈 SwFjAzjBqq：macOS 查词弹窗最右的「高级制卡」按钮与第三列词典被右缘
/// 裁掉）。宿主把 `#entries-container` 钉在 Flutter 平台视图整宽，没减文档竖向滚动条的
/// 占位 gutter（macOS「始终显示滚动条」/ 接鼠标时的 legacy 滚动条），内容比可见区宽出
/// 一截被裁。Playwright WebKit 探针（15px classic 滚动条）实测：修前 scrollWidth 390 >
/// clientWidth 385、按钮右缘 390；修后 scrollWidth == clientWidth。
///
/// 这里用 node 在假 DOM 上**真执行**宿主注入的脚本（`popupViewportScript`），钉住宽度
/// 算式与「内容变长后滚动条才出现」时的 ResizeObserver 重算。无 node 时 skip。
void main() {
  test(
    'popup viewport script subtracts the scrollbar gutter and recomputes '
    'when the gutter appears later (executes the injected JS via node)',
    () async {
      final String? nodeExe = _resolveNode();
      if (nodeExe == null) {
        markTestSkipped(
          'node not found on PATH; skipping JS behavior execution',
        );
        return;
      }
      final String script = DictionaryPopupWebViewState.popupViewportScript(
        400,
        300,
      );
      final Directory dir = Directory.systemTemp.createTempSync('bug4011_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File scriptFile = File('${dir.path}${Platform.pathSeparator}s.js')
        ..writeAsStringSync(script);
      final File harness = File('${dir.path}${Platform.pathSeparator}h.js')
        ..writeAsStringSync(_harness);

      final ProcessResult result = await Process.run(nodeExe, <String>[
        harness.path,
        scriptFile.path,
      ]);
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout.toString(), contains('all assertions passed'));
    },
  );
}

const String _harness = r'''
const fs = require('fs');
const assert = require('assert');
const src = fs.readFileSync(process.argv[2], 'utf8');

function makeEnv({ innerWidth, clientWidth, rectWidth, zoom, withObserver, withRect = true, fushiSelection }) {
  const observers = [];
  const frames = [];
  const container = { style: {} };
  const rootStyle = { zoom: zoom || '', setProperty() {} };
  const documentElement = {
    style: rootStyle,
    clientWidth,
    _rectWidth: rectWidth,
  };
  if (withRect) {
    documentElement.getBoundingClientRect = () => ({
      width: documentElement._rectWidth !== undefined
          ? documentElement._rectWidth
          : documentElement.clientWidth,
    });
  }
  const window = { innerWidth, relayouts: 0 };
  if (fushiSelection) window.fushiSelection = fushiSelection;
  window.requestAnimationFrame = (cb) => { frames.push(cb); return frames.length; };
  window.__fushiRelayoutPopupColumns = () => { window.relayouts++; };
  if (withObserver) {
    window.ResizeObserver = function (cb) {
      this.cb = cb;
      this.targets = [];
      this.observe = (t) => { this.targets.push(t); };
      observers.push(this);
    };
  }
  const document = {
    documentElement,
    body: {},
    getElementById: (id) => (id === 'entries-container' ? container : null),
  };
  const getComputedStyle = () => ({ paddingLeft: '10px', paddingRight: '10px' });
  const run = new Function('window', 'document', 'getComputedStyle', src);
  return {
    window, document, container, observers, frames,
    inject: () => run(window, document, getComputedStyle),
    flushFrames: () => { frames.splice(0).forEach((cb) => cb()); },
  };
}

// 1. 占位滚动条 15px：可排版宽 = (400 − 15) − 两侧 body 内边距 20。
{
  const e = makeEnv({ innerWidth: 400, clientWidth: 385, rectWidth: 385 });
  e.inject();
  assert.strictEqual(e.container.style.width, '365px');
  assert.strictEqual(e.container.style.maxWidth, '365px');
}
// 2. overlay 滚动条（gutter 0）：与修前同值，不回归。
{
  const e = makeEnv({ innerWidth: 400, clientWidth: 400, rectWidth: 400 });
  e.inject();
  assert.strictEqual(e.container.style.width, '380px');
}
// 3. zoom 1.25：gutter 是视口 px，先减再按 zoom 折回 layout px。
{
  const e = makeEnv({ innerWidth: 400, clientWidth: 385 / 1.25, rectWidth: 385, zoom: '1.25' });
  e.inject();
  assert.strictEqual(e.container.style.width, (385 / 1.25 - 20) + 'px');
}
// 3b. 标准化 CSS zoom = 1.5（Chromium 128+ / Safari 26.4+）：clientWidth 是未乘 zoom 的
//     layout px，getBoundingClientRect().width 才是视觉 px，绝不能把 (innerWidth - clientWidth)
//     当滚动条导致弹窗被压碎。
{
  // 带 15px 占位滚动条：clientWidth = 385 / 1.5，rect.width = 385 → gutter = 15。
  const e = makeEnv({ innerWidth: 400, clientWidth: 385 / 1.5, rectWidth: 385, zoom: '1.5' });
  e.inject();
  assert.strictEqual(e.window.__fushiPopupScrollbarGutter, 15);
  assert.strictEqual(e.container.style.width, (385 / 1.5 - 20) + 'px');
}
{
  // 无滚动条（overlay）：clientWidth = 400 / 1.5，rect.width = 400 → gutter = 0。
  const e = makeEnv({ innerWidth: 400, clientWidth: 400 / 1.5, rectWidth: 400, zoom: '1.5' });
  e.inject();
  assert.strictEqual(e.window.__fushiPopupScrollbarGutter, 0);
  assert.strictEqual(e.container.style.width, (400 / 1.5 - 20) + 'px');
}
// 3c. 标准化 CSS zoom = 2.0：clientWidth = 192.5 / 200，rect.width = 385 / 400，宽度不塌缩。
{
  const withBar = makeEnv({ innerWidth: 400, clientWidth: 385 / 2, rectWidth: 385, zoom: '2' });
  withBar.inject();
  assert.strictEqual(withBar.window.__fushiPopupScrollbarGutter, 15);
  assert.strictEqual(withBar.container.style.width, (385 / 2 - 20) + 'px');

  const noBar = makeEnv({ innerWidth: 400, clientWidth: 400 / 2, rectWidth: 400, zoom: '2' });
  noBar.inject();
  assert.strictEqual(noBar.window.__fushiPopupScrollbarGutter, 0);
  assert.strictEqual(noBar.container.style.width, (400 / 2 - 20) + 'px');
}
// 3d. 无 getBoundingClientRect 或返回 0 时回落 clientWidth；有 fushiSelection.clientRectOf
//     时优先走之（兼容旧 WebKit 除过 zoom 的 getBoundingClientRect）。
{
  const fallback = makeEnv({ innerWidth: 400, clientWidth: 385, withRect: false });
  fallback.inject();
  assert.strictEqual(fallback.container.style.width, '365px');

  const zeroRect = makeEnv({ innerWidth: 400, clientWidth: 385, rectWidth: 0 });
  zeroRect.inject();
  assert.strictEqual(zeroRect.container.style.width, '365px');

  const legacyWebKit = makeEnv({
    innerWidth: 400,
    clientWidth: 385 / 1.5,
    rectWidth: 385 / 1.5,
    zoom: '1.5',
    fushiSelection: {
      clientRectOf: (el) => ({ width: el.getBoundingClientRect().width * 1.5 }),
    },
  });
  legacyWebKit.inject();
  assert.strictEqual(legacyWebKit.window.__fushiPopupScrollbarGutter, 15);
  assert.strictEqual(legacyWebKit.container.style.width, (385 / 1.5 - 20) + 'px');
}
// 4. BUG-1812 iOS innerWidth == 0：取不到 gutter 按 0，仍用 Flutter 宽度。
{
  const e = makeEnv({ innerWidth: 0, clientWidth: 0, rectWidth: 0 });
  e.inject();
  assert.strictEqual(e.container.style.width, '380px');
}
// 5. 滚动条在内容变长后才出现：ResizeObserver 回调里 gutter 变了才重算；
//    重复注入不叠加观察者。
//    重算挪到下一帧：回调投递期间不写布局（写会改被观察的 documentElement 自身尺寸，
//    浏览器抛「ResizeObserver loop completed with undelivered notifications」）。
{
  const e = makeEnv({ innerWidth: 400, clientWidth: 400, rectWidth: 400, withObserver: true });
  e.inject();
  e.inject();
  assert.strictEqual(e.observers.length, 1, 'observer must be installed once');
  assert.deepStrictEqual(e.observers[0].targets, [e.document.documentElement]);
  assert.strictEqual(e.container.style.width, '380px');
  const before = e.window.relayouts;
  e.observers[0].cb();
  assert.strictEqual(e.frames.length, 0, 'no gutter change -> no frame queued');
  assert.strictEqual(e.window.relayouts, before, 'no gutter change -> no relayout');
  e.document.documentElement.clientWidth = 385;
  e.document.documentElement._rectWidth = 385;
  e.observers[0].cb();
  e.observers[0].cb();
  assert.strictEqual(e.container.style.width, '380px',
    'callback must not write layout during ResizeObserver delivery');
  assert.strictEqual(e.window.relayouts, before, 'relayout waits for the next frame');
  assert.strictEqual(e.frames.length, 1, 'repeated callbacks queue a single frame');
  e.flushFrames();
  assert.strictEqual(e.container.style.width, '365px');
  assert.strictEqual(e.window.relayouts, before + 1);
  // 那一帧之前 gutter 又回到已应用的值（别的重算追平）：不重复铺。
  e.document.documentElement.clientWidth = 400;
  e.document.documentElement._rectWidth = 400;
  e.observers[0].cb();
  e.document.documentElement.clientWidth = 385;
  e.document.documentElement._rectWidth = 385;
  e.flushFrames();
  assert.strictEqual(e.window.relayouts, before + 1, 'gutter already applied -> skip');
}
console.log('all assertions passed');
''';

String? _resolveNode() {
  final String exe = Platform.isWindows ? 'node.exe' : 'node';
  final String pathEnv = Platform.environment['PATH'] ?? '';
  final String separator = Platform.isWindows ? ';' : ':';
  for (final String dir in pathEnv.split(separator)) {
    if (dir.isEmpty) continue;
    final File candidate = File('$dir${Platform.pathSeparator}$exe');
    if (candidate.existsSync()) return candidate.path;
  }
  return null;
}
