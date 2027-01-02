const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

// HBK-AUDIT-021：制卡是词条头里唯一有底的按钮。通用 .inline-action-button 的悬停 / 焦点 / 按下规则会
// 改 background-color，层叠没排好时一交互就丢掉强调色底、只剩强调色上的白十字。这里按层叠规则
// 检查真源 popup.css（vendor 是字节镜像）：每个状态制卡都有自己的强调色底，且特异性高过通用规则。
const CSS = fs.readFileSync(path.join(__dirname, 'vendor', 'popup.css'), 'utf8')
  .replace(/\/\*[\s\S]*?\*\//g, '');

function rules() {
  const out = [];
  const re = /([^{}]+)\{([^{}]*)\}/g;
  let m;
  while ((m = re.exec(CSS))) out.push({ selectors: m[1].split(',').map((s) => s.trim()), body: m[2] });
  return out;
}

// 只够比较本文件这些规则：:where() 计 0，类 / 伪类 / 属性计一档，元素计一档。
function specificity(selector) {
  let s = selector.replace(/:where\((?:[^()]|\([^()]*\))*\)/g, '');
  s = s.replace(/:not\(([^()]*)\)/g, ' $1 ');
  const classes = (s.match(/\.[\w-]+|:(?!:)[\w-]+|\[[^\]]+\]/g) || []).length;
  const elements = (s.replace(/[.:#][\w-]+|\[[^\]]+\]/g, ' ').match(/[a-z][\w-]*/g) || []).length;
  return classes * 100 + elements;
}

const setsBackground = (body) => /(^|;|\s)background(-color)?\s*:/.test(body);
const MINE = '.mine-button:not(.duplicate)';

for (const state of ['hover', 'focus-visible', 'active']) {
  test(`${state}：未制卡的实心底不被通用按钮状态盖掉`, () => {
    const own = [];
    const generic = [];
    for (const r of rules()) {
      if (!setsBackground(r.body)) continue;
      for (const sel of r.selectors) {
        if (!sel.endsWith(':' + state) || /eink/.test(sel)) continue;
        if (sel.startsWith(MINE)) own.push({ sel, body: r.body });
        else if (/(^|\s)\.inline-action-button/.test(sel)) generic.push(sel);
      }
    }
    assert.equal(own.length, 1, '制卡缺这个状态的规则');
    assert.match(own[0].body, /background-color:\s*color-mix\(in srgb, var\(--fushi-mine-fill\)/);
    assert.ok(generic.length >= 1, '没找到通用状态规则：切片锚失效');
    for (const sel of generic) {
      assert.ok(specificity(own[0].sel) > specificity(sel), `${sel} 会盖掉制卡的实心底`);
    }
  });
}

test('只有制卡静息有底：未制卡是强调色，制过之后换成浅底对勾；其他按钮静息无底', () => {
  const resting = (selector) => rules().filter((r) => r.selectors.includes(selector)).map((r) => r.body).join(';');
  assert.match(resting(MINE), /--fushi-mine-fill:\s*var\(--fushi-accent\)/);
  assert.match(resting(MINE), /background-color:\s*var\(--fushi-mine-fill\)/);
  // 别的词条只换色不换规则：底仍出自强调色，悬停 / 焦点 / 按下沿用上面那几条。
  const other = resting('html:not(.eink) .entry-header:not(.is-active) ' + MINE);
  assert.match(other, /--fushi-mine-fill:\s*color-mix\(in srgb, var\(--fushi-accent\)/);
  assert.ok(!setsBackground(other), '直接写底色会压过交互状态');
  assert.match(resting('.inline-action-button'), /background-color:\s*transparent/);
  assert.match(resting('.mine-button.duplicate'), /color:\s*var\(--fushi-done\)/);
  for (const selector of ['.mine-button.duplicate', '.mine-button.latest', '.mine-scheme-button.duplicate']) {
    assert.doesNotMatch(resting(selector), /background-color:\s*var\(--fushi-accent\)/, selector);
  }
});
