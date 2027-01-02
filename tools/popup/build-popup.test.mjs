import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {
  assemblePopupSource,
  buildBlocker,
  checkPopupBundle,
  orderPopupModules,
  readPopupModules,
  splitBlocker,
  splitPopupSource,
} from './build-popup.mjs';

const modules = readPopupModules().map(({ name, source }) => ({ name, source: source.toString('utf8') }));
const assembled = assemblePopupSource().toString('utf8');
const sourceOf = (name) => modules.find((mod) => mod.name === name).source;

test('src 按字节拼装出 fushi/assets/popup/popup.js', () => {
  const result = checkPopupBundle();
  assert.equal(result.ok, true, `popup.js drifted: ${JSON.stringify(result)}`);
});

// 旧 WebKit 的 getBoundingClientRect / Range 框除过 CSS zoom（BUG-4753），与视口、事件坐标、宿主坐标
// 混用就偏。弹窗里量框只有 __fushiClientRect / __fushiClientRangeRect 两个出口；沙箱 frame 的文档自己
// 不带 zoom，里面注入的脚本除外。
test('弹窗只经客户区换算的出口量元素框', () => {
  const sandbox = /const DICT_SANDBOX_HELPER_JS = `[\s\S]*?\n\}\)\(\);`;/;
  assert.match(sourceOf('00-core.js'), sandbox);
  const raw = [];
  for (const { name, source } of modules) {
    const code = source.replace(sandbox, '').split('\n');
    code.forEach((line, i) => {
      if (/^\s*(?:\/\/|\*|\/\*)/.test(line) || !/\.getBoundingClientRect\(/.test(line)) return;
      const fn = code.slice(0, i).reverse().map((l) => /^function (\w+)/.exec(l)).find(Boolean);
      raw.push(`${name}:${fn && fn[1]}`);
    });
  }
  assert.deepEqual(raw, ['00-core.js:__fushiClientRect', '00-core.js:__fushiClientRangeRect']);
});

test('目录 + 内容内搜索、跳转条各归各的模块', () => {
  const core = sourceOf('00-core.js');
  const interactions = sourceOf('70-interactions.js');
  const articleBrowse = sourceOf('75-article-browse.js');
  const toc = sourceOf('90-toc-search.js');
  const jump = sourceOf('95-jump-bar.js');

  assert.ok(interactions.startsWith('// BUG-260: finer mouse-wheel scroll granularity'));
  for (const marker of [
    'const __fushiPopupWheelListener = (e) => {',
    'function __fushiSelectionPlainText(selection) {',
    'function handleGlossaryAnchorClick(event, anchor) {',
    'window.__fushiBindPopupInteractions = function(root) {',
  ]) {
    assert.ok(interactions.includes(marker), `70-interactions.js must contain ${marker}`);
    for (const [name, src] of [
      ['00-core.js', core],
      ['75-article-browse.js', articleBrowse],
      ['90-toc-search.js', toc],
      ['95-jump-bar.js', jump],
    ]) {
      assert.ok(!src.includes(marker), `${marker} must not appear in ${name}`);
    }
  }

  assert.ok(articleBrowse.startsWith('// ── 词典翻阅：整条阅读呈现 + 查词结果里的「翻阅」桥'));
  for (const marker of [
    'window.__fushiSetArticle = function (options) {',
    'window.__fushiArticlePage = function (dir) {',
    'window.__fushiArticleScrollTo = function (id) {',
    'window.__fushiDecorateBrowseBridges = function () {',
  ]) {
    assert.ok(articleBrowse.includes(marker), `75-article-browse.js must contain ${marker}`);
    for (const [name, src] of [
      ['00-core.js', core],
      ['70-interactions.js', interactions],
      ['90-toc-search.js', toc],
      ['95-jump-bar.js', jump],
    ]) {
      assert.ok(!src.includes(marker), `${marker} must not appear in ${name}`);
    }
  }

  assert.match(toc, /^\/\/ =+\n\/\/ 查词弹窗目录 \+ 内容内搜索/);
  for (const marker of ['function __fushiFindOpen(', 'function __fushiTocCloseMenu(', 'window.fushiPopupOpenFind = function']) {
    assert.ok(toc.includes(marker), `90-toc-search.js must contain ${marker}`);
    for (const [name, src] of [
      ['00-core.js', core],
      ['70-interactions.js', interactions],
      ['75-article-browse.js', articleBrowse],
      ['95-jump-bar.js', jump],
    ]) {
      assert.ok(!src.includes(marker), `${marker} belongs to 90-toc-search.js only (found in ${name})`);
    }
  }
  assert.ok(jump.startsWith('// ===== 跳转条'));
  assert.ok(jump.includes('window.fushiPopupJump = function'));
  for (const [name, src] of [
    ['00-core.js', core],
    ['70-interactions.js', interactions],
    ['75-article-browse.js', articleBrowse],
    ['90-toc-search.js', toc],
  ]) {
    assert.ok(!src.includes('window.fushiPopupJump = function'), `window.fushiPopupJump belongs to 95-jump-bar.js only (found in ${name})`);
  }
});

test('每个模块自己就能解析、以换行收尾，且不含裸的 Unicode 非字符', () => {
  for (const { name, source } of modules) {
    // 切点落在函数 / 模板字符串中间时这里就是语法错误。
    assert.doesNotThrow(() => new vm.Script(source, { filename: name }), `${name} must parse on its own`);
    assert.ok(!source.startsWith('\n'), `${name} must not start with a blank line`);
    assert.ok(source.endsWith('\n'), `${name} must end with a newline`);
    assert.doesNotMatch(source, /[\uFDD0-\uFDEF\uFFFE\uFFFF]/, `${name} must not contain raw non-characters`);
  }
});

test('模块清单就是目录：按数字前缀排序，不合命名规则的文件报错', () => {
  assert.deepEqual(orderPopupModules(['90-b.js', '00-a.js']), ['00-a.js', '90-b.js']);
  assert.throws(() => orderPopupModules(['00-a.js', 'helper.js']), /helper\.js/);
  assert.throws(() => orderPopupModules([]));
});

test('--split 把直接改在 popup.js 里的改动搬回所在模块，其余模块不动', () => {
  assert.deepEqual(splitPopupSource(assembled, modules), modules);

  // 每个模块末尾各加一行：拆回去仍在自己的模块里，拼起来等于改后的 popup.js。
  const edited = modules.map(({ name, source }) => ({ name, source: `${source}// edited ${name}\n` }));
  const popup = edited.map((mod) => mod.source).join('');
  assert.deepEqual(splitPopupSource(popup, modules), edited);
});

test('--split 认不出边界或还有冲突标记时报错，不猜', () => {
  for (const name of ['70-interactions.js', '75-article-browse.js', '95-jump-bar.js']) {
    const head = sourceOf(name).split('\n', 1)[0];
    const re = new RegExp(name.replace('.', '\\.'));
    assert.throws(() => splitPopupSource(assembled.replace(head, '// gone'), modules), re);
    assert.throws(() => splitPopupSource(assembled + sourceOf(name), modules), re);
  }
  assert.throws(() => splitPopupSource(`<<<<<<< HEAD\n${assembled}`, modules), /冲突标记/);
});

test('写盘前拦住会丢改动的方向', () => {
  const clean = { headConsistent: true, bundleDirty: false, srcDirty: false, srcUnstaged: false };
  // 正常循环：改 src → 拼装 → 再改 src → 再拼装。
  assert.equal(buildBlocker({ ...clean, srcDirty: true, srcUnstaged: true }), null);
  assert.equal(buildBlocker({ ...clean, srcDirty: true, bundleDirty: true }), null);
  // 照旧习惯直接改 popup.js；拆分前开出的分支合进来之后。
  assert.ok(buildBlocker({ ...clean, bundleDirty: true }));
  assert.ok(buildBlocker({ ...clean, headConsistent: false }));

  assert.equal(splitBlocker({ ...clean, bundleDirty: true }), null);
  assert.equal(splitBlocker({ ...clean, headConsistent: false }), null);
  assert.equal(splitBlocker({ ...clean, headConsistent: false, bundleDirty: true, srcDirty: true }), null);
  assert.ok(splitBlocker({ ...clean, bundleDirty: true, srcDirty: true, srcUnstaged: true }));
  assert.ok(splitBlocker({ ...clean, srcDirty: true }));
});
