// 上下文锁（拍板台 gclRWg-hGa）：宿主推「锁着」时，每个词条的「高级制卡」按钮换成锁形并高亮，
// 用户不开对话框也看得见后面的卡用的是锁住的那一段；解锁换回来。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, 'vendor/popup.js'), 'utf8');
const start = source.indexOf('let sentenceContextLocked = false;');
const end = source.indexOf('// TODO-645 / BUG-358', start);
assert.ok(start > 0 && end > start);

test('锁定状态换图标、高亮与提示，且对已渲染的每颗按钮生效', () => {
  const button = () => {
    const classes = new Set();
    return { classes, classList: { toggle: (name, on) => (on ? classes.add(name) : classes.delete(name)) } };
  };
  const buttons = [button(), button()];
  const window = { advancedMiningEnabled: true, i18nCtx: { advancedMining: '高级制卡', advancedMiningLocked: '高级制卡（已锁定）' } };
  vm.runInContext(source.slice(start, end), vm.createContext({
    window,
    document: { querySelectorAll: () => buttons },
    fushiHasBridge: (name) => name === 'openAdvancedMining',
    setButtonIcon: (b, name) => { b.icon = name; },
    setInlineButtonTip: (b, tip) => { b.tip = tip; },
  }));
  window.setSentenceContextLocked(true);
  for (const b of buttons) {
    assert.equal(b.icon, 'lock');
    assert.equal(b.tip, '高级制卡（已锁定）');
    assert.ok(b.classes.has('is-on'));
  }
  window.setSentenceContextLocked(false);
  for (const b of buttons) {
    assert.equal(b.icon, 'tune');
    assert.equal(b.tip, '高级制卡');
    assert.ok(!b.classes.has('is-on'));
  }
});
