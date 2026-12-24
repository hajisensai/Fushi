// 查词弹窗 scope 的滚轮绑定覆盖 scope 全部动作（拍板 pr4939-chain）。
//
// 设置页按 scope 开通道：dictionaryPopup scope 开了滚轮，四个动作（上 / 下一个词条、制卡、
// 发音）都能绑滚轮。指针在弹窗矩形之外时滚轮由 LookupDismissBarrier 在 Dart 侧按计划解析
// （四个动作都执行得到）；指针在弹窗上时滚轮只到 popup.js——此前它只认上 / 下一个词条，
// 绑给制卡 / 发音的滚轮在弹窗上滚了毫无反应。现在注入表 __fushiPopupWheelBindings 覆盖
// scope 全部动作，命中经与键盘同一个执行体 fushiPopupRunAction 执行。
//
// 用 Node 真执行 popup.js（vm + 假 DOM，见 _popup_dom_host.js），直接对真 wheel 监听发事件：
//   1. 绑给制卡 / 发音的滚轮在弹窗上执行对应动作，且吞掉这一格（不滚动内容）。
//   2. 动作没执行成（没有可点的按钮）→ 不吞，这一格照常滚动内容。
//   3. 未注入（浏览器扩展）→ 内置默认 Alt+滚轮下 = 下一个词条；制卡 / 发音不绑。
//   4. 裸滚轮永不劫持；修饰键必须全等。
//   5. 键盘监听与滚轮监听共用 fushiPopupRunAction（app 外表面的发音键）。
//
// Run: node fushi/test/pages/popup_wheel_actions_test.js
// (also driven from popup_wheel_actions_test.dart inside `flutter test`).

const assert = require('assert');
const vm = require('vm');
const { loadPopup } = require('./_popup_dom_host.js');

function makeHost(bindings) {
  const sandbox = loadPopup();
  const w = sandbox.window;
  w.innerHeight = 800;
  const calls = { mine: 0, audio: 0, move: [], scroll: 0 };
  let mineResult = true;
  w.scrollBy = () => { calls.scroll += 1; };
  // 覆写按钮入口（fushiPopupRunAction 每次调用时才按名取 window 上的函数）。
  w.fushiPopupMineFirstEntry = () => { calls.mine += 1; return mineResult; };
  w.fushiPopupPlayFirstAudio = () => { calls.audio += 1; return true; };
  w.fushiFocusDictionaryEntryMove = (dir) => { calls.move.push(dir); return 'moved'; };
  if (bindings !== undefined) w.__fushiPopupWheelBindings = bindings;
  const listener = vm.runInContext('__fushiPopupWheelListener', sandbox);
  return {
    w,
    calls,
    setMineResult(v) { mineResult = v; },
    wheel(deltaY, mods) {
      let prevented = false;
      listener(Object.assign({
        deltaY, deltaX: 0, deltaMode: 0,
        ctrlKey: false, altKey: false, shiftKey: false, metaKey: false,
        target: null,
        composedPath() { return []; },
        preventDefault() { prevented = true; },
        stopPropagation() {},
      }, mods || {}));
      return prevented;
    },
  };
}

const userTable = {
  mine: [{ dir: 'down', mods: ['shift'] }],
  next: [],
  prev: [],
  audio: [{ dir: 'up', mods: ['shift'] }],
};

// 1. 制卡 / 发音的滚轮绑定在弹窗上生效，并吞掉这一格。
{
  const h = makeHost(userTable);
  assert.strictEqual(h.wheel(100, { shiftKey: true }), true, 'Shift+滚轮下命中制卡应吞掉这一格');
  assert.strictEqual(h.calls.mine, 1, 'Shift+滚轮下应执行制卡');
  assert.strictEqual(h.calls.scroll, 0, '命中弹窗动作的一格不滚动内容');
  assert.strictEqual(h.wheel(-100, { shiftKey: true }), true);
  assert.strictEqual(h.calls.audio, 1, 'Shift+滚轮上应执行发音');
  assert.deepStrictEqual(h.calls.move, [], '制卡 / 发音不碰词条导航');
}

// 2. 动作没执行成 → 不吞，交还给正常滚动。
{
  const h = makeHost(userTable);
  h.setMineResult(false);
  assert.strictEqual(h.calls.scroll, 0);
  h.wheel(100, { shiftKey: true });
  assert.strictEqual(h.calls.mine, 1);
  assert.strictEqual(h.calls.scroll, 1, '没有可点的制卡按钮时这一格照常滚动');
}

// 3. 未注入（浏览器扩展）：内置默认只有词条导航。
{
  const h = makeHost(undefined);
  assert.strictEqual(h.wheel(100, { altKey: true }), true);
  assert.deepStrictEqual(h.calls.move, ['next'], '默认 Alt+滚轮下 = 下一个词条');
  h.wheel(100, { shiftKey: true });
  assert.strictEqual(h.calls.mine, 0, '默认不给制卡绑滚轮');
}

// 4. 裸滚轮永不劫持；修饰键全等。
{
  const h = makeHost(userTable);
  h.wheel(100);
  h.wheel(100, { shiftKey: true, altKey: true });
  assert.strictEqual(h.calls.mine, 0, '裸滚轮 / 多按一个修饰键都不算 Shift+滚轮');
  assert.strictEqual(h.calls.scroll, 2, '没命中的两格都照常滚动');
}

// 5. 键盘监听经同一个执行体。
{
  const h = makeHost(userTable);
  h.w.__fushiPopupKeyBindings = { mine: [], next: [], prev: [], audio: [{ key: 'p', mods: [] }] };
  let prevented = false;
  h.w.__fushiPopupKeyListener({
    key: 'p', ctrlKey: false, altKey: false, shiftKey: false, metaKey: false,
    isComposing: false, repeat: false,
    target: { tagName: 'DIV', isContentEditable: false },
    preventDefault() { prevented = true; },
    stopPropagation() {},
  });
  assert.strictEqual(h.calls.audio, 1, '键盘发音绑定经 fushiPopupRunAction 执行');
  assert.strictEqual(prevented, true);
}

// 6. popup.js 的动作 id 表与 Dart 登记源同集合（Dart 侧由 popup_wheel_actions_test.dart 比对）。
{
  const sandbox = loadPopup();
  const ids = vm.runInContext('FUSHI_POPUP_ACTIONS', sandbox);
  assert.deepStrictEqual(Array.from(ids).sort(), 
    ['audio', 'bottom', 'dictnext', 'dictprev', 'find', 'mine', 'next', 'prev', 'toc', 'top']);
}

console.log('popup_wheel_actions: all assertions passed');
