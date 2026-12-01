// 运行时脚本读开关不许自带缺省值（架构重构 M3，审计 browser-ext-settings-handcopied，复审 PR #4724）。
//
// 开关的缺省值只在 settings-manifest.js 的 toggles 写一次，app 侧与设置页从那里生成 / 取值。
// 运行时脚本如果写 `c.subtitleOverlayEnabled !== false` / `r.netflixHideNextEpisode === false` /
// `typeof v === 'boolean' ? v : true` 这类字面回落，就是把缺省值又抄了一份：改了描述表的 default，
// 设置页和 app 跟着变，网页上的实际行为却不变。这里对 toggles 的每个键扫全部扩展源码
// （测试、scripts/、描述表自身除外），出现字面回落就红；读开关一律经
// FUSHI_SETTINGS_MANIFEST.toggle(saved, key) / toggleDefault(key)。
'use strict';

const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const MANIFEST = require('./settings-manifest.js');

function sourceFiles(dir, rel = '') {
  const out = [];
  for (const entry of fs.readdirSync(path.join(dir, rel), { withFileTypes: true })) {
    const r = rel ? rel + '/' + entry.name : entry.name;
    if (entry.isDirectory()) {
      if (entry.name === 'scripts' || entry.name === 'node_modules') continue;
      out.push(...sourceFiles(dir, r));
    } else if (/\.(js|html)$/.test(entry.name) && !/\.test\.js$/.test(entry.name) &&
        r !== 'settings-manifest.js') {
      out.push(r);
    }
  }
  return out;
}

// 去掉 // 与 /* */ 注释（粗粒度：注释里的说明文字可以提到这些写法）。
function stripComments(src) {
  return src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:'"\\])\/\/.*$/gm, '$1');
}

function literalFallbacks(key) {
  const cmp = String.raw`\s*(?:===|!==|==|!=)\s*(?:true|false)\b`;
  return [
    // c.key !== false / changes.key.newValue === true
    new RegExp(String.raw`\b${key}\b(?:\.newValue)?` + cmp),
    // saved['key'] === true
    new RegExp(String.raw`\[\s*['"]${key}['"]\s*\](?:\.newValue)?` + cmp),
    // typeof saved.key === 'boolean' ? saved.key : true
    new RegExp(String.raw`typeof\s+[\w$.]*\b${key}\b\s*===\s*'boolean'\s*\?[^:;]+:\s*(?:true|false)\b`),
  ];
}

test('运行时脚本读开关不写字面回落（缺省值只在 settings-manifest.js）', () => {
  const offenders = [];
  const files = sourceFiles(__dirname);
  assert.ok(files.includes('content.js') && files.includes('vendor/action-popup.js'));
  for (const rel of files) {
    const lines = stripComments(fs.readFileSync(path.join(__dirname, rel), 'utf8')).split('\n');
    for (const key of Object.keys(MANIFEST.toggles)) {
      const patterns = literalFallbacks(key);
      lines.forEach((line, i) => {
        if (patterns.some((re) => re.test(line))) offenders.push(`${rel}:${i + 1} ${line.trim()}`);
      });
    }
  }
  assert.deepStrictEqual(offenders, [], '改用 FUSHI_SETTINGS_MANIFEST.toggle(saved, key) / toggleDefault(key)');
});

test('toggle / toggleDefault：显式布尔优先，其余回落描述表缺省；未知键直接抛', () => {
  for (const [key, spec] of Object.entries(MANIFEST.toggles)) {
    assert.strictEqual(MANIFEST.toggleDefault(key), spec.default);
    assert.strictEqual(MANIFEST.toggle(undefined, key), spec.default);
    assert.strictEqual(MANIFEST.toggle({}, key), spec.default);
    assert.strictEqual(MANIFEST.toggle({ [key]: 'yes' }, key), spec.default);
    assert.strictEqual(MANIFEST.toggle({ [key]: !spec.default }, key), !spec.default);
  }
  assert.throws(() => MANIFEST.toggle({}, 'noSuchToggle'), /unknown toggle/);
  // 不可枚举：生成器 / Object.keys 只看到 JSON 区块里的四节。
  assert.deepStrictEqual(Object.keys(MANIFEST), ['toggles', 'selects', 'subtitleStyle', 'videoShortcuts']);
});
