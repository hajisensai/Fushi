// BUG-2447 的**行为级**守卫：查词弹窗里词典分组的 `<summary>`（点它展开/折叠）
// 在主键 mousedown 上必须取消默认动作，否则该节点会拿到 DOM 焦点。
//
// 为什么这条值得单测（别把它当「一行 preventDefault」）：节点获焦在 macOS WebKit 上
// 会把承载它的 WKWebView 变成窗口 first responder，而 macOS 侧**没有任何东西能把
// first responder 还回来**（Flutter 引擎的 FlutterMutatorView /
// FlutterPlatformViewController 整层无 firstResponder 代码；`PageFocusOwnership`
// 只动 Flutter 自己的焦点树；Windows 那条兜底是 fork 的 custom_platform_view 在每次
// onPointerDown 里 requestFocus，依赖 WebView2 的无窗口合成，真原生 WKWebView 上不
// 存在）。于是「展开一次词典分组」= 宿主页面快捷键整条失效，且关掉弹窗也回不来。
// `<summary>` 是弹窗里唯一「鼠标点一下就获焦」的元素——按钮与链接在 macOS WebKit 下
// 按平台惯例 `isMouseFocusable` 恒为 false，释义正文与留白根本不可聚焦。
//
// 分层说明：
//   * 本文件加载完整 popup.js，执行 `createGlossarySection`，拿到它**实际挂上去
//     的** mousedown 监听再派发事件，所以测的是出货代码，不是复刻品。
//   * 「取消 mousedown 默认动作确实能阻止节点获焦」是 DOM 规范语义，只有真浏览器
//     的真用户手势能验（合成事件不是 trusted，默认动作本就不跑），不在本层。
//   * `<details>` 的开合是 `click` 的 activation behavior，与 mousedown 的默认动作
//     无关——这正是这条修复不会把展开/折叠一起掐掉的原因。
//
// 运行：node fushi/test/dictionary/popup_summary_mouse_focus_test.js
// 由同名 .dart wrapper 通过 Process.run('node', ...) 驱动（无 node 时 skip）。

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { buildSection, send } = require('./_popup_summary_host.js');
const popupPath = path.resolve(
  __dirname, '..', '..', 'assets', 'popup', 'popup.js');
const popupSrc = fs.readFileSync(popupPath, 'utf8');

function extract(pattern, what) {
  const match = popupSrc.match(pattern);
  assert.ok(match, 'popup.js must define ' + what);
  return match[0];
}

const sectionFn = extract(
  /function createGlossarySection\(dictName, contents, dictIdx, entryIdx, totalDicts\) \{[\s\S]*?\n\}/,
  'createGlossarySection(dictName, contents, dictIdx, entryIdx, totalDicts)',
);

// 派生判据必须独立于被测源码：这两条只用来保证我们抓到的确实是词典分组 <summary>
// 上**唯一**那处 mousedown 监听，抓错了下面的行为断言就成了自证。
// popup.js 里别的 <summary>（汉字卡分区，拍板 6uasoIUvSR）也有自己的 mousedown，
// 所以只在 createGlossarySection 的函数体里数。
const summaryMouseDownSites =
  sectionFn.match(/summary\.addEventListener\('mousedown'/g) || [];
assert.strictEqual(
  summaryMouseDownSites.length, 1,
  'createGlossarySection must register exactly one mousedown listener on the dict <summary>; '
  + 'found ' + summaryMouseDownSites.length);

// 其余 <summary> 的 mousedown 也必须掐掉主键的默认聚焦（同一个 macOS WKWebView 抢焦点
// 问题，BUG-2447）：逐处取监听体，主键 preventDefault 一处不能少。
const allSummaryMouseDownBodies =
  popupSrc.match(/summary\.addEventListener\('mousedown', \(e\) => \{[\s\S]*?\n\s*\}\);/g) || [];
assert.strictEqual(
  allSummaryMouseDownBodies.length,
  (popupSrc.match(/summary\.addEventListener\('mousedown'/g) || []).length,
  'every <summary> mousedown listener must take (e) and be extractable');
for (const body of allSummaryMouseDownBodies) {
  assert.match(
    body, /e\.button === 0\) e\.preventDefault\(\)/,
    '<summary> mousedown must preventDefault the primary button: ' + body);
}

// ---- ① 主键 mousedown 必须取消默认动作（= 不让 <summary> 拿到 DOM 焦点）------
{
  const { summary } = buildSection('三省堂国語辞典', 'かいせつ');
  const event = send(summary, 'mousedown', 0);
  assert.strictEqual(
    event.defaultPrevented, true,
    'primary-button mousedown on the dict <summary> must be default-prevented, '
    + 'otherwise the node takes DOM focus and (on macOS WebKit) hands the window '
    + 'first responder to the WKWebView with no way back — BUG-2447');
}

// ---- ② 非主键不受影响（中键/右键要留给弹窗输入桥的 Mouse<n> 转发）----------
for (const button of [1, 2, 3, 4]) {
  const { summary } = buildSection('三省堂国語辞典', 'かいせつ');
  const event = send(summary, 'mousedown', button);
  assert.strictEqual(
    event.defaultPrevented, false,
    'non-primary mousedown (button ' + button + ') on the dict <summary> must be '
    + 'left alone: it never focuses the node, and the popup input bridge still '
    + 'needs it for Mouse<n> forwarding');
}

// ---- ③ 长按选词典（制卡用）没有被这条修复掐掉 ------------------------------
{
  const { summary, timers } = buildSection('三省堂国語辞典', 'かいせつ');
  send(summary, 'mousedown');
  const armed = timers.filter((t) => !t.cancelled && t.ms === 500);
  assert.strictEqual(
    armed.length, 1,
    'primary-button mousedown must still arm the 500ms long-press timer that '
    + 'selects this dictionary for mining');
  armed[0].fn();
  assert.strictEqual(
    summary.classList.contains('selected'), true,
    'the long-press must still mark the dictionary as selected');
}

// ---- ④ mouseup / mouseleave 仍然撤销长按（回归防线）------------------------
{
  const { summary, timers } = buildSection('三省堂国語辞典', 'かいせつ');
  send(summary, 'mousedown');
  send(summary, 'mouseup');
  assert.strictEqual(
    timers.filter((t) => !t.cancelled).length, 0,
    'mouseup must still cancel the pending long-press timer');
}

console.log('all assertions passed');
