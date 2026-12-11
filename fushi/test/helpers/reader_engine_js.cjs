'use strict';
// node 行为测试读阅读器引擎 JS 的唯一入口：`fushi/assets/reader_engine/<name>.js`
// （装配顺序见同目录 manifest.json）。引擎 JS 是真源码文件，测试直接读文件，不再从
// Dart 字符串里按标记切。
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const ENGINE_DIR = path.resolve(__dirname, '../../assets/reader_engine');

/** `<name>.js` 的内容（统一 LF）。 */
function engineFile(name) {
  return fs
    .readFileSync(path.join(ENGINE_DIR, name + '.js'), 'utf8')
    .replace(/\r\n/g, '\n');
}

/** 多个引擎文件按给定顺序首尾相接（各段之间一个换行）。 */
function engineFiles(...names) {
  return names.map(engineFile).join('\n');
}

/**
 * 把 selection.js 整份装进 [sandbox]（`node:vm` 上下文，没建过就建），返回装出来的
 * `window.fushiSelection`。
 *
 * ruby 与「哪些文本算正文」的语义只在 selection.js 写一次（isNonBodyText / isUnrendered /
 * isFurigana / rubyForNode / rubiesIn / rubyTextOf …）。fake DOM 跑手要用这些判据时一律经这里
 * 取生产实现：不按原文切单个方法再求值，也不在测试里另写一份标签列表。selection.js 顶层只碰
 * `window` 与 `Node` 的节点类型常量（各安装器都惰性），[sandbox] 至少给这两个；方法里用到的
 * DOM（`closest` / `querySelector` / `getElementsByTagName` …）由 fake 节点自己提供。
 * 一个上下文只装一次（顶层 `const` 不能重复声明）。
 */
function installFushiSelection(sandbox) {
  if (!vm.isContext(sandbox)) vm.createContext(sandbox);
  // NOSONAR: 在本地 Node 沙箱里执行仓库自身的引擎文件，无用户可控数据（S5334 / S1523 误报）。
  vm.runInContext(engineFile('selection'), sandbox, { // NOSONAR
    filename: path.join(ENGINE_DIR, 'selection.js'),
  });
  return sandbox.window.fushiSelection;
}

/**
 * fake 元素的 `closest(selector)`：只认由裸标签名组成的选择器列表（如 selection.js 的
 * `nonBodyTextSelector` / `rubyAnnotationSelector`、`'ruby'`），沿 parentNode 链按 tagName
 * 匹配（含自身）。别的选择器语法直接抛错，免得 fake DOM 悄悄答错。
 */
function closestByTagList(el, selector) {
  // 选择器项只支持标签名与 `[attr]`（isNonBodyText 的 chrome 判据）；fake 节点用
  // hasAttribute 回答属性。
  const items = selector.split(',').map((t) => t.trim());
  const tags = [];
  const attrs = [];
  for (const it of items) {
    const m = /^\[([\w-]+)\]$/.exec(it);
    if (m) attrs.push(m[1]);
    else if (/^[A-Za-z][A-Za-z0-9-]*$/.test(it)) tags.push(it.toUpperCase());
    else throw new Error('fake closest only supports tag-name / [attr] lists, got: ' + selector);
  }
  for (let n = el; n; n = n.parentNode) {
    if (n.nodeType !== 1) continue;
    if (tags.includes(String(n.tagName).toUpperCase())) return n;
    if (attrs.some((a) => typeof n.hasAttribute === 'function' && n.hasAttribute(a))) return n;
  }
  return null;
}

module.exports = {
  ENGINE_DIR,
  engineFile,
  engineFiles,
  installFushiSelection,
  closestByTagList,
};
