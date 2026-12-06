// 宿主事件发送口 `window.fushiBridge` 给 Node 跑手的替身窗口装上（CommonJS）。
//
// 生产里阅读器 / 选词脚本 / 有声书桥一律经 `window.fushiBridge.emit` 回报宿主（G3）；那个对象
// 由 Dart 的 `webViewEventBridgeScript()` 生成。这里装的就是那份 Dart 产物（不带信封的形态），
// 从 `test/js/fixtures/reader_engine_dart.json` 读（`reader_engine_js_fixture_test.dart` 钉住它与
// Dart 一致），所以替身窗口上的 `flutter_inappwebview.callHandler` 替身照旧收到同样的调用，
// 跑手不必各自再写一份发送口。

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const FIXTURE = path.join(__dirname, '..', '..', '..', 'test', 'js', 'fixtures', 'reader_engine_dart.json');

let source = null;

/// 不带信封的发送口脚本（Dart `webViewEventBridgeScript()` 的产物）。
function plainEventBridgeSource() {
  if (source === null) source = JSON.parse(fs.readFileSync(FIXTURE, 'utf8')).plainBridgeInstall;
  return source;
}

/// 在替身窗口 [win] 上装发送口：`emit` 每次现读 `win.flutter_inappwebview`，跑手中途换
/// `callHandler` 替身照样生效。返回 [win]。
function installEventBridge(win) {
  vm.compileFunction(plainEventBridgeSource(), ['window'], { filename: 'webview_event_bridge.js' })(win);
  return win;
}

module.exports = { plainEventBridgeSource, installEventBridge };
