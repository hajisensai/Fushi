// 两组词典标题交互测试走同一套完整 popup 脚本，每个用例独立计时和选中状态。
const assert = require('node:assert');
const { loadPopup, dispatch } = require('../pages/_popup_dom_host.js');

function buildSection(dictName, content) {
  const timers = [];
  const context = loadPopup({
    globals: {
      setTimeout(fn, ms) {
        timers.push({ fn, ms });
        return timers.length;
      },
      clearTimeout(id) {
        if (timers[id - 1]) timers[id - 1].cancelled = true;
      },
    },
  });
  const details = context.createGlossarySection(
    dictName, [{ content, glossaryIndex: 0 }], 0, 0, 1);
  const summary = details.querySelector('summary');
  assert.ok(summary, 'createGlossarySection must build a <summary> header');
  return { summary, timers, context };
}

function send(summary, type, button = 0) {
  const event = { defaultPrevented: false };
  dispatch(summary, type, {
    button,
    preventDefault() { event.defaultPrevented = true; },
  });
  return event;
}

module.exports = { buildSection, send };
