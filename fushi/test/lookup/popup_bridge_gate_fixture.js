// 弹窗 realm 的能力闸门（assets/popup/popup.js 的 fushiHasBridge + window.__fushiPopupBridge）。
// selection.js / dict-media.js / 桌面浮窗宿主 global_lookup_host.js 的桥调用一律经它发出；
// 只装其中一份脚本的 harness 用这里装上**真**闸门，不自造替身（替身会掩盖宿主没声明能力）。
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const popupSource = fs.readFileSync(path.join(__dirname, '../../assets/popup/popup.js'), 'utf8');
const first = 'function fushiHasBridge(';
const last = 'window.__fushiReportJsError = function(';
const start = popupSource.indexOf(first);
const end = popupSource.indexOf(last, start);
if (start < 0 || end < 0) throw new Error('assets/popup/popup.js 缺少能力闸门片段');
const popupBridgeGateSource = popupSource.slice(start, end);

// 在 [window] 上装好 window.__fushiPopupBridge（读 window.__fushiBridgeCaps，转发到
// window.flutter_inappwebview），返回它。
function installPopupBridgeGate(window) {
  vm.runInNewContext(popupBridgeGateSource, { window }); // NOSONAR: 执行仓库自身 popup.js 的固定片段（固定路径读入），无外部输入（S1523 误报）
  return window.__fushiPopupBridge;
}

module.exports = { popupBridgeGateSource, installPopupBridgeGate };
