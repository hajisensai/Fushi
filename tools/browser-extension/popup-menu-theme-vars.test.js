const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

// 扩展里的菜单（跳转列表 / 目录 / 更多 / 音频源）挂在自己的 shadow 宿主里，继承不到词条容器上的主题
// 变量，靠 applyAudioMenuTheme 按名单抄过去。样式用了名单之外的变量，菜单底色就落空成透明，正文透上来。
const read = (...p) => fs.readFileSync(path.join(__dirname, ...p), 'utf8');

test('菜单样式用到的变量都在抄过去的名单里', () => {
  const css = read('vendor', 'popup.css').replace(/\/\*[\s\S]*?\*\//g, '');
  const js = read('vendor', 'popup.js');
  const copied = new Set([...js.match(/AUDIO_MENU_THEME_VARS = \[([\s\S]*?)\]/)[1].matchAll(/'(--[\w-]+)'/g)].map((m) => m[1]));
  const own = new Set();
  const used = new Map();
  for (const [, selectors, body] of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    // html 打头的规则只在 app 内生效，那里变量天然继承。
    const mine = selectors.split(',').map((s) => s.trim())
      .filter((s) => /^\.(fushi-toc-menu|fushi-audio-menu|fushi-more-menu)/.test(s));
    if (!mine.length) continue;
    for (const [, name] of body.matchAll(/(--[\w-]+)\s*:/g)) own.add(name);
    for (const [, name] of body.matchAll(/var\((--[\w-]+)/g)) used.set(name, mine[0]);
  }
  assert.ok(used.size > 5);
  const missing = [...used].filter(([name]) => !copied.has(name) && !own.has(name));
  assert.deepStrictEqual(missing, []);
});
