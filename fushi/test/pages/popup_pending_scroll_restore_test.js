// 弹窗内原地跳转：后退 / 前进回到历史页时的滚动位恢复（`__fushiApplyPendingScrollTop`）。
//
// Dart 在 renderPopup() 之前把该页离开时的 scrollTop 写进 window.__fushiPendingScrollTop；
// 内容分批进 DOM，所以 popup.js 在三处应用它：首发 popupRendered（仍在渲染，够高才滚）、
// 每个尾批切片后（够高才滚）、尾批完成（final，兜底必滚、浏览器自行夹紧）。
//
// 用 Node 真执行 popup.js（vm + 极简假 DOM，见 _popup_dom_host.js），直接驱动这个函数：
//   1. pending = 0 / 负数 → 什么都不动。
//   2. 非 final 且文档还不够高 → 不滚、pending 保留（等下一片）。
//   3. 非 final 且够高 → 滚到位、pending 保留；内容随后瞬时变矮把位置夹低，final 再落回原处并清零
//      （同一份 pending 不会影响下一次渲染）。用户自己滚了则作废。
//   4. final 且不够高 → 照样写 scrollTop（浏览器夹紧）、pending 清零。
//
// Run: node fushi/test/pages/popup_pending_scroll_restore_test.js
// (also driven from popup_pending_scroll_restore_test.dart inside `flutter test`).

const assert = require('assert');
const vm = require('vm');
const { loadPopup } = require('./_popup_dom_host.js');

function makeScroller(scrollHeight, clientHeight) {
  return { scrollHeight, clientHeight, scrollTop: 0 };
}

function run(pending, scroller, isFinal) {
  const sandbox = loadPopup();
  sandbox.document.scrollingElement = scroller;
  sandbox.window.__fushiPendingScrollTop = pending;
  vm.runInContext(`__fushiApplyPendingScrollTop(${isFinal ? 'true' : 'false'})`, sandbox);
  return { scrollTop: scroller.scrollTop, pending: sandbox.window.__fushiPendingScrollTop };
}

// 1. 没有待恢复位：不动。
{
  const r = run(0, makeScroller(2000, 400), true);
  assert.strictEqual(r.scrollTop, 0);
  assert.strictEqual(r.pending, 0);
  const neg = run(-5, makeScroller(2000, 400), true);
  assert.strictEqual(neg.scrollTop, 0);
}

// 2. 非 final、还不够高：不滚，pending 保留给下一片。
{
  const r = run(1200, makeScroller(900, 400), false);
  assert.strictEqual(r.scrollTop, 0, '文档不够高时提前滚会被夹到底、随后又被后续内容顶回去');
  assert.strictEqual(r.pending, 1200, 'pending 必须保留，等下一个切片再试');
}

// 3. 非 final、够高：滚到位，pending 留到 final。
{
  const sandbox = loadPopup();
  const scroller = makeScroller(2000, 400);
  sandbox.document.scrollingElement = scroller;
  sandbox.window.__fushiPendingScrollTop = 1200;
  vm.runInContext('__fushiApplyPendingScrollTop(false)', sandbox);
  assert.strictEqual(scroller.scrollTop, 1200);
  assert.strictEqual(sandbox.window.__fushiPendingScrollTop, 1200, '尾批还在改内容高度，不能就此作数');
  scroller.scrollTop = 1186; // 瀑布流重排瞬时变矮，浏览器把位置夹低
  vm.runInContext('__fushiApplyPendingScrollTop(true)', sandbox);
  assert.strictEqual(scroller.scrollTop, 1200, 'final 落回原处');
  assert.strictEqual(sandbox.window.__fushiPendingScrollTop, 0, 'final 清零：下一次渲染不得再被这份 pending 影响');
}

// 3b. 尾批期间用户自己滚 / 主动跳转：待恢复位作废，final 不拽回去；普通点击不作废。
{
  const sandbox = loadPopup();
  const scroller = makeScroller(2000, 400);
  sandbox.document.scrollingElement = scroller;
  sandbox.window.__fushiPendingScrollTop = 1200;
  vm.runInContext('__fushiApplyPendingScrollTop(false); __fushiYieldReadingAnchor()', sandbox);
  scroller.scrollTop = 300;
  vm.runInContext('__fushiApplyPendingScrollTop(true)', sandbox);
  assert.strictEqual(scroller.scrollTop, 300, '主动跳转 / 手柄滚动作废待恢复位');

  // 监听只在「有待恢复位、尾批还在途」时挂着（BUG-1078：扩展与网页共用 window）。
  const attached = new Map();
  sandbox.window.addEventListener = (type, fn) => attached.set(type, fn);
  sandbox.window.removeEventListener = (type) => attached.delete(type);
  const arm = () => {
    sandbox.window.__fushiPendingScrollTop = 1200;
    vm.runInContext('__fushiApplyPendingScrollTop(false)', sandbox);
  };
  arm();
  assert.deepStrictEqual([...attached.keys()].sort(), ['keydown', 'pointerdown', 'touchmove', 'wheel']);
  attached.get('wheel')({ type: 'wheel' });
  assert.strictEqual(sandbox.window.__fushiPendingScrollTop, 0, '用户滚轮作废待恢复位');
  assert.strictEqual(attached.size, 0, '作废后不留监听');
  arm();
  vm.runInContext('__fushiApplyPendingScrollTop(true)', sandbox);
  assert.strictEqual(attached.size, 0, 'final 后不留监听');

  const isScroll = (event) => {
    sandbox.__event = event;
    return vm.runInContext('__fushiIsUserScrollInput(__event)', sandbox);
  };
  assert.strictEqual(isScroll({ type: 'wheel' }), true);
  assert.strictEqual(isScroll({ type: 'touchmove' }), true);
  assert.strictEqual(isScroll({ type: 'keydown', key: 'PageDown' }), true);
  assert.strictEqual(isScroll({ type: 'keydown', key: 'Escape' }), false);
  assert.strictEqual(isScroll({ type: 'pointerdown', button: 0, target: {} }), false, '点按钮不是滚动');
  assert.strictEqual(isScroll({ type: 'pointerdown', button: 0, target: scroller }), true, '拖滚动条');
}

// 4. final 兜底：不够高也写（浏览器夹紧），并清零。
{
  const r = run(1200, makeScroller(900, 400), true);
  assert.strictEqual(r.scrollTop, 1200, 'final 一律应用（真实浏览器会夹到 scrollHeight-clientHeight）');
  assert.strictEqual(r.pending, 0);
}

// 5. 装载后初值：popup.js 自己把 pending 初始化为 0（热槽跨查词不带脏值）。
{
  const sandbox = loadPopup();
  assert.strictEqual(sandbox.window.__fushiPendingScrollTop, 0);
}

// 6. 新查词会话的归零 `__fushiResetPopupScroll`（popup.js 唯一实现，in-app 热槽与 app 外
//    根 iframe 共用）：归零的是弹窗此刻真正的滚动容器，残留的待恢复位一并清掉。in-app 全量推送
//    随后再写本页的 pending（历史页恢复），所以清 pending 不影响后退 / 前进。
{
  const sandbox = loadPopup();
  const scroller = makeScroller(2000, 400);
  scroller.scrollTop = 900;
  sandbox.document.scrollingElement = scroller;
  sandbox.window.__fushiPendingScrollTop = 300;
  assert.strictEqual(typeof sandbox.window.__fushiResetPopupScroll, 'function');
  vm.runInContext('window.__fushiResetPopupScroll()', sandbox);
  assert.strictEqual(scroller.scrollTop, 0);
  assert.strictEqual(sandbox.window.__fushiPendingScrollTop, 0);
}

// 7. 滚动容器是词条的 overflow 祖先时（浏览器扩展的弹窗宿主）：归零的是它，所在网页一动不动。
{
  const host = {};
  const sandbox = loadPopup({
    globals: {
      getComputedStyle: (n) => ({ overflowY: n === host.el ? 'auto' : 'visible', getPropertyValue: () => '' }),
    },
  });
  const doc = sandbox.document;
  host.el = doc.createElement('div');
  const container = doc.createElement('div');
  container.id = 'entries-container';
  host.el.appendChild(container);
  doc.body.appendChild(host.el);
  host.el.scrollTop = 900;
  doc.scrollingElement = makeScroller(5000, 400);
  doc.scrollingElement.scrollTop = 700;
  const scrolledTo = [];
  sandbox.window.scrollTo = (x, y) => scrolledTo.push([x, y]);
  vm.runInContext('window.__fushiResetPopupScroll()', sandbox);
  assert.strictEqual(host.el.scrollTop, 0);
  assert.strictEqual(doc.scrollingElement.scrollTop, 700, '所在网页不能跟着滚');
  assert.deepStrictEqual(scrolledTo, []);
}

console.log('popup_pending_scroll_restore: all assertions passed');
