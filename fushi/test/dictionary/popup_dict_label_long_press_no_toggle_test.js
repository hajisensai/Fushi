// ZdghRxjVCm 的**行为级**守卫：查词弹窗词典分组 `<summary>` 上，「长按选词典（制卡
// 用）」与「单击展开/折叠」是同一次按下的两种结局，只能二选一。
//
// 根因：`<details>` 的开合是 `<summary>` 上 click 的 activation behavior。鼠标长按
// 500ms 触发选词典后松开，浏览器照样派发 click → 分组被折叠/展开。触屏那条由
// touchend 的 preventDefault 掐掉合成 click，鼠标没有对应的一步。
//
// 本文件加载完整 popup.js，执行 `createGlossarySection`，拿它**实际挂上去的**
// 监听按真实顺序（mousedown → 500ms 计时到点 → mouseup → click）派发事件，断言：
//   ① 长按后的 click 被取消默认动作（= 不开合）；
//   ② 普通单击的 click 不受影响（照常开合）；
//   ③ 长按消费后复位：紧接着的下一次单击照常开合；
//   ④ 键盘 / 手柄长按入口（__fushiDictLongPress）不会让下一次真点击被误吞；
//   ⑤ 触屏长按 touchend 取消默认动作（掐合成 click）——用事件参数，不靠 window.event。
// 「preventDefault 能阻止 <details> 开合」是 DOM 规范语义（activation behavior 被取消），
// 合成事件在这里只验监听决策。
//
// 运行：node fushi/test/dictionary/popup_dict_label_long_press_no_toggle_test.js
// 由同名 .dart wrapper 通过 Process.run('node', ...) 驱动（无 node 时 skip）。

const assert = require('node:assert');
const { buildSection, send } = require('./_popup_summary_host.js');

function fireArmedLongPress(timers) {
  const armed = timers.filter((t) => !t.cancelled && t.ms === 500);
  assert.strictEqual(armed.length, 1, 'press must arm exactly one 500ms long-press timer');
  armed[0].cancelled = true;
  armed[0].fn();
}

// ① 鼠标长按 → 松开后的 click 不得开合分组。
{
  const { summary, timers } = buildSection('大辞林 第四版', 'ほんちょうし');
  send(summary, 'mousedown');
  fireArmedLongPress(timers);
  assert.strictEqual(summary.classList.contains('selected'), true,
    'long-press must select the dictionary for mining');
  send(summary, 'mouseup');
  const event = send(summary, 'click');
  assert.strictEqual(event.defaultPrevented, true,
    'the click that follows a mouse long-press must be default-prevented, otherwise '
    + '<details> also collapses/expands the dictionary (ZdghRxjVCm)');
}

// ② 普通单击照常开合。
{
  const { summary } = buildSection('大辞林 第四版', 'ほんちょうし');
  send(summary, 'mousedown');
  send(summary, 'mouseup');
  const event = send(summary, 'click');
  assert.strictEqual(event.defaultPrevented, false,
    'a plain click must keep toggling the dictionary group');
  assert.strictEqual(summary.classList.contains('selected'), false,
    'a plain click must not select the dictionary');
}

// ③ 长按被消费后复位：下一次单击照常开合。
{
  const { summary, timers } = buildSection('大辞林 第四版', 'ほんちょうし');
  send(summary, 'mousedown');
  fireArmedLongPress(timers);
  send(summary, 'mouseup');
  send(summary, 'click');
  send(summary, 'mousedown');
  send(summary, 'mouseup');
  const event = send(summary, 'click');
  assert.strictEqual(event.defaultPrevented, false,
    'after the long-press click is swallowed, the next plain click must toggle again');
}

// ④ 键盘 / 手柄长按入口不污染下一次真点击。
{
  const { summary, context } = buildSection('大辞林 第四版', 'ほんちょうし');
  assert.strictEqual(context.window.__fushiDictLongPress(summary), true,
    '__fushiDictLongPress must drive the summary toggle');
  assert.strictEqual(summary.classList.contains('selected'), true,
    'keyboard long-press must select the dictionary');
  send(summary, 'mousedown');
  send(summary, 'mouseup');
  const event = send(summary, 'click');
  assert.strictEqual(event.defaultPrevented, false,
    'a keyboard/gamepad long-press has no trailing click; it must not make the next '
    + 'real click get swallowed');
}

// ⑤ 触屏长按：touchend 用事件参数取消默认动作（掐掉合成 click）。
{
  const { summary, timers } = buildSection('大辞林 第四版', 'ほんちょうし');
  send(summary, 'touchstart');
  fireArmedLongPress(timers);
  const end = send(summary, 'touchend', 0);
  assert.strictEqual(end.defaultPrevented, true,
    'touchend after a touch long-press must be default-prevented via its own event');
  const event = send(summary, 'click');
  assert.strictEqual(event.defaultPrevented, true,
    'a synthesized click that still arrives after a touch long-press must not toggle');
}

// ⑥ 触屏短按照常开合。
{
  const { summary } = buildSection('大辞林 第四版', 'ほんちょうし');
  send(summary, 'touchstart');
  const end = send(summary, 'touchend', 0);
  assert.strictEqual(end.defaultPrevented, false, 'a short tap must not be prevented');
  assert.strictEqual(send(summary, 'click').defaultPrevented, false,
    'a short tap must keep toggling the dictionary group');
}

console.log('all assertions passed');
