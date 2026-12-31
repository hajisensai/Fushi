// 运行时脚本读开关不许自带缺省值（架构重构 M3，审计 browser-ext-settings-handcopied，复审 PR #4724）。
//
// 开关的缺省值只在 settings-manifest.js 的 toggles 写一次，app 侧与设置页从那里生成 / 取值。
// 运行时脚本若自己判「不是布尔就当 true」，就是把缺省值又抄了一份：改了描述表的 default，
// 设置页和 app 跟着变，网页上的实际行为却不变。
//
// 守卫是正向约束，不枚举坏写法（`!== false`、`?? true`、`|| false`、`'k' in c ? c.k : true` ……
// 写法无穷）：对 toggles 的每个键，扫全部扩展运行时源码（测试、scripts/、描述表自身除外）里
// 对它的**每一处取值**——`x.<key>`、`x?.<key>`、`x['<key>']`，以及经同文件字符串常量别名的
// `x[SETTING_KEY]`（`var SETTING_KEY = '<key>'`）——只放行下面几种：
//   1. 写：`x.<key> = …`（赋值目标）。
//   2. onChanged 变更记录的「有没有变」：`if (changes.<key>)`、`|| !changes.<key>)` 这类出现在
//      条件里的真值判断；读的是变更记录本身，不是开关值。
//   3. 把变更记录改写回存储形状：`{ <key>: changes.<key>.newValue }` 或
//      `patch.<key> = changes.<key>.newValue`，改写后的对象再交给 toggle(saved, key) 取值。
//   4. 已经由 toggle() 规整过的内存态：NORMALIZED_RECEIVERS 里列明的接收者。
//   5. 显式例外 EXCEPTIONS（逐条写理由，且守卫会查例外仍然存在、不留死条目）。
// 其余一律判红：读开关经 FUSHI_SETTINGS_MANIFEST.toggle(saved, key) / toggleDefault(key)。
// 盲区：键名来自循环变量的动态读（options.js 的 `saved[key]`）看不见，那几处在 options.js 里同样走
// SETTINGS_MANIFEST.toggle / settingDefaults。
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

// 去掉 // 与 /* */ 注释（粗粒度：注释里的说明文字可以提到这些写法）。保留换行，行号不漂。
function stripComments(src) {
  return src
    .replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '))
    .replace(/(^|[^:'"\\])\/\/.*$/gm, '$1');
}

function escapeRe(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/// 已由 SETTINGS.toggle 逐键规整过的内存态接收者 → 理由。
const NORMALIZED_RECEIVERS = Object.freeze({
  'st.prefs': 'player-controls.js adoptStored：TOGGLE_PREF_KEYS 逐键 prefs[key] = SETTINGS.toggle(stored, key)',
});

/// 显式例外：`文件|键` → { 行内必含片段, 理由 }。
const EXCEPTIONS = Object.freeze({
  'content.js|subtitlePauseOnLookup': {
    snippets: ["typeof saved.subtitlePauseOnLookup === 'boolean'", '? saved.subtitlePauseOnLookup'],
    reason: '旧键迁移：新键没写过时回落旧键 subtitleHoverPause，两者都没有才取 toggleDefault；'
      + '先判「新键是不是布尔」再读它，读到的必是显式值。',
  },
  'content.js|shiftHoverLookup': {
    snippets: ["typeof saved.shiftHoverLookup === 'boolean'", '= saved.shiftHoverLookup;'],
    reason: 'onChanged 补丁与初读共用一个应用函数：补丁里没带这个键（或不是布尔）时保留当前值'
      + '（初值是 toggleDefault），不是自带缺省。',
  },
  'theme.js|extensionPureBlack': {
    snippets: ['pureBlackFrom(c[PURE_BLACK_KEY], c[PALETTE_KEY])', 'setPureBlack(changes[PURE_BLACK_KEY] === true)',
      'setPureBlack(changes[PURE_BLACK_KEY].newValue === true)'],
    reason: 'theme.js 还在不装 settings-manifest.js 的页面里跑（nested-popup.html，options.html 里也先于'
      + '描述表装入），够不着 toggle()；缺省另带旧调色板迁移 pureBlackFrom（旧「纯黑」预设用户缺省开）。',
  },
});

/// 找出 [code] 里对 [key] 的全部取值位置（含字符串常量别名的下标读）。
function keyReads(code, key, aliases) {
  const index = [`['"]${escapeRe(key)}['"]`, ...aliases].join('|');
  const re = new RegExp(String.raw`(?:\?\.|\.)\s*${escapeRe(key)}\b|\[\s*(?:${index})\s*\]`, 'g');
  const out = [];
  let m;
  while ((m = re.exec(code)) !== null) {
    const before = code.slice(0, m.index);
    // 接收者：紧挨着的标识符链 / 调用 / 下标结尾。`[` 前面不是这些的是数组字面量 / 计算属性名，不是取值。
    if (!/[\w$)\]]\s*$/.test(before)) continue;
    const recv = /([\w$]+(?:\s*(?:\?\.|\.)\s*[\w$]+)*)\s*$/.exec(before);
    out.push({
      start: m.index,
      receiver: recv ? recv[1].replace(/\s+/g, '').replace(/\?\./g, '.') : '',
      beforeReceiver: recv ? before.slice(0, before.length - recv[0].length) : before,
      after: code.slice(m.index + m[0].length),
    });
  }
  return out;
}

function allowedRead(read, key, aliases) {
  const { receiver, beforeReceiver, after } = read;
  // 1. 写。
  if (/^\s*=(?!=)/.test(after)) return true;
  const lastIdent = receiver.split('.').pop();
  // 2. 变更记录的真值判断（条件里）。
  if (lastIdent === 'changes' && /(?:\bif\s*\(|&&|\|\|)\s*!?\s*$/.test(beforeReceiver) &&
      /^\s*(?:\)|&&|\|\|)/.test(after)) {
    return true;
  }
  // 3. 变更记录改写回存储形状（对象字面量属性 / 同键补丁赋值）。
  if (lastIdent === 'changes' && /^\s*\.\s*newValue\b/.test(after)) {
    const sameKey = [`\\b${escapeRe(key)}`, `\\[\\s*['"]${escapeRe(key)}['"]\\s*\\]`,
      ...aliases.map((a) => `\\[\\s*${a}\\s*\\]`)].join('|');
    if (new RegExp(`(?:${sameKey})\\s*(?::|=(?!=))\\s*$`).test(beforeReceiver)) return true;
  }
  // 4. 已规整的内存态。
  if (Object.prototype.hasOwnProperty.call(NORMALIZED_RECEIVERS, receiver)) return true;
  return false;
}

function lineOf(code, offset) {
  return code.slice(0, offset).split('\n').length;
}

function scan(root) {
  const offenders = [];
  const usedExceptions = new Map();
  const files = sourceFiles(root);
  for (const rel of files) {
    const code = stripComments(fs.readFileSync(path.join(root, rel), 'utf8'));
    const lines = code.split('\n');
    for (const key of Object.keys(MANIFEST.toggles)) {
      const aliasRe = new RegExp(String.raw`\b(?:var|let|const)\s+([\w$]+)\s*=\s*['"]${escapeRe(key)}['"]`, 'g');
      const aliases = [...code.matchAll(aliasRe)].map((a) => escapeRe(a[1]));
      for (const read of keyReads(code, key, aliases)) {
        if (allowedRead(read, key, aliases)) continue;
        const ln = lineOf(code, read.start);
        const text = lines[ln - 1].trim();
        const exc = EXCEPTIONS[`${rel}|${key}`];
        const hit = exc && exc.snippets.find((s) => text.includes(s));
        if (hit) {
          usedExceptions.set(`${rel}|${key}|${hit}`, true);
          continue;
        }
        offenders.push(`${rel}:${ln} [${key}] ${text}`);
      }
    }
  }
  return { files, offenders, usedExceptions };
}

test('运行时脚本读开关只经 toggle()（缺省值只在 settings-manifest.js）', () => {
  const { files, offenders } = scan(__dirname);
  assert.ok(files.includes('content.js') && files.includes('vendor/action-popup.js'));
  assert.deepStrictEqual(offenders, [], '改用 FUSHI_SETTINGS_MANIFEST.toggle(saved, key) / toggleDefault(key)');
});

test('例外条目都还用得上（不留死条目）', () => {
  const { usedExceptions } = scan(__dirname);
  for (const [fileKey, exc] of Object.entries(EXCEPTIONS)) {
    for (const snippet of exc.snippets) {
      assert.ok(usedExceptions.has(`${fileKey}|${snippet}`), `${fileKey} 例外「${snippet}」已无命中，删掉该条`);
    }
  }
});

test('守卫自检：各种自带缺省的写法都判红，toggle 改写与条件判断放行', () => {
  const tmp = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'fushi-ext-reads-'));
  try {
    fs.writeFileSync(path.join(tmp, 'content.js'), [
      'const a = c.subtitleOverlayEnabled ?? true;',
      'const b = c.netflixHideNextEpisode || false;',
      "const d = ('playerControls' in c) ? c.playerControls : true;",
      "const e = r['subtitleAutoScroll'] !== false;",
      "var SETTING_KEY = 'netflixSubtitlePanel';",
      'cb(!!(c && c[SETTING_KEY] === true));',
      'const f = changes.subtitleHidden.newValue === true;',
      'const g = c?.studyTrackVideo;',
      '// 放行：',
      'if (changes.subtitleHidden) apply(S.toggle({ subtitleHidden: changes.subtitleHidden.newValue }, "subtitleHidden"));',
      'if (area !== "local" || !changes.touchLookupTap) return;',
      'patch.touchLookupTap = changes.touchLookupTap.newValue;',
      'patch[SETTING_KEY] = changes[SETTING_KEY].newValue;',
      'off.subtitleOverlayEnabled = false;',
      'x = st.prefs.subtitleHidden;',
      "chrome.storage.local.get(['subtitleHidden', SETTING_KEY], cb);",
    ].join('\n'));
    const { offenders } = scan(tmp);
    const lines = new Set(offenders.map((o) => Number(o.split(' ')[0].split(':')[1])));
    assert.deepStrictEqual([...lines].sort((x, y) => x - y), [1, 2, 3, 4, 6, 7, 8]);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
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

test('select / selectDefault：取值表内的字符串优先，存量布尔 true 读成 legacyTrue，其余回落缺省；未知键直接抛', () => {
  for (const [key, spec] of Object.entries(MANIFEST.selects)) {
    assert.strictEqual(MANIFEST.selectDefault(key), spec.default);
    for (const saved of [undefined, {}, { [key]: '' }, { [key]: 3 }, { [key]: false }]) {
      assert.strictEqual(MANIFEST.select(saved, key), spec.default, key);
    }
    assert.strictEqual(MANIFEST.select({ [key]: true }, key), spec.legacyTrue || spec.default, key);
    if (!spec.options) continue;
    assert.ok(spec.options.includes(spec.default), key);
    for (const option of spec.options) assert.strictEqual(MANIFEST.select({ [key]: option }, key), option);
    assert.strictEqual(MANIFEST.select({ [key]: 'bogus' }, key), spec.default);
  }
  assert.strictEqual(MANIFEST.select({ subtitleOverlayBlur: true }, 'subtitleOverlayBlur'), 'both');
  assert.throws(() => MANIFEST.select({}, 'noSuchSelect'), /unknown select/);
});
