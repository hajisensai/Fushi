// 真 popup.js 的 node 宿主：vm + 假 DOM，test/pages 下全部 popup 行为测试共用这一份。
//
// **只此一份**：这套宿主（假元素 + 假 document / window + 装载顺序）曾被逐字复制进十来个
// popup_*_test.js，每份 ~100 行只差几个开关，Sonar 的 `new_duplicated_lines_density` 门
// （限 3%）每碰一份就红；`.sonarcloud.properties` 写明排除只给「改不了的上游」和「被守卫
// 强制的镜像」用，本仓自己的测试代码不在其列。各测试之间真正的差别（窗口注入、额外全局、
// 几何读写日志、要导出的内部函数）都是这里的选项，不再复制宿主。
//
// 假元素按真 DOM 语义做：childNodes 是全部子节点、children 只有元素；textContent 由子树
// 派生、赋值即替换子树；className 与 classList 同一份；appendChild 会把节点从旧父节点摘下；
// querySelector(All) / closest 认一个小选择器子集（标签、#id、.class、[attr]、[attr=v]、
// 后代与 `>` 子代组合、`:scope`、逗号并列），认不出的选择器匹配不到任何节点。
//
// 装载顺序照 popup.html：先 dict-media.js 再 popup.js，两者共享一个全局。只装 popup.js
// 的话，它对 dict-media.js 顶层函数的调用（constructDictCss / rewriteDictLinks /
// rewriteDictionaryMediaPath / runDictScripts …）只是碰巧没走到才不炸。
//
// `vm.runInContext` 就是这份宿主的职责（把真 popup.js 装进假 DOM 里跑），Sonar 的
// javascript:S1523（动态执行代码）对它的命中是设计本身、不是可修的缺陷；本仓走 Automatic
// Analysis，不认 sonar.issue.ignore.*，所以本文件按 tools/music-plugin-sdk/lib/runner.mjs
// 的先例整份写进 `.sonarcloud.properties` 的 sonar.exclusions（理由见那里）。它的其它规则
// 因此也不再被 Sonar 分析，正确性靠 popup 行为测试与单一来源守卫
// popup_dom_host_single_source_guard_test.dart。

const fs = require('fs');
const path = require('path');
const vm = require('vm');

const popupDir = path.resolve(__dirname, '../../assets/popup');
function readScripts(dir) {
  const defPath = path.join(dir, 'definition.js');
  return {
    dictMediaSource: fs.readFileSync(path.join(dir, 'dict-media.js'), 'utf8'),
    popupSource: fs.readFileSync(path.join(dir, 'popup.js'), 'utf8'),
    definitionSource: fs.existsSync(defPath) ? fs.readFileSync(defPath, 'utf8') : null,
  };
}
const appScripts = readScripts(popupDir);

// popup.js 里「渲染完成信号」那一段（_reportPopupHeight 起、masonry 段之前）：只测这段的
// 用例（字体就绪门、内容缩放回报）经 runRenderSignal 把它单独跑在自己的极简沙盒里。
const renderSignalSource = (() => {
  const { popupSource } = appScripts;
  const start = popupSource.indexOf('function _reportPopupHeight()');
  const end = popupSource.indexOf('// ===== N 列 masonry', start);
  if (start < 0 || end <= start) throw new Error('popup render-signal source block must exist');
  // 回报经过与按钮相同的能力检查，连同真实桥派发代码一起装载。
  const bridge = popupSource.indexOf('function fushiHasBridge(');
  const bridgeEnd = popupSource.indexOf('window.__fushiReportJsError = function(', bridge);
  if (bridge < 0 || bridgeEnd <= bridge) throw new Error('popup bridge source block must exist');
  return popupSource.slice(bridge, bridgeEnd) + popupSource.slice(start, end);
})();

const TEXT_NODE = 3;
const ELEMENT_NODE = 1;

function makeTextNode(text) {
  return {
    nodeType: TEXT_NODE,
    nodeName: '#text',
    textContent: String(text),
    get nodeValue() { return this.textContent; },
    set nodeValue(v) { this.textContent = String(v); },
    get data() { return this.textContent; },
    parentNode: null,
    parentElement: null,
    childNodes: [],
    children: [],
    remove() { detach(this); },
    // 同 DOM Text.splitText：原节点留 [0,offset)，新节点接在其后成为兄弟。
    splitText(offset) {
      const tail = makeTextNode(this.textContent.slice(offset));
      this.textContent = this.textContent.slice(0, offset);
      const parent = this.parentNode;
      if (parent) adopt(parent, tail, parent.childNodes.indexOf(this) + 1);
      return tail;
    },
    replaceWith(...nodes) { replaceNode(this, nodes); },
    get nextSibling() { return sibling(this, 1); },
    get previousSibling() { return sibling(this, -1); },
  };
}

function replaceNode(node, nodes) {
  const parent = node.parentNode;
  if (!parent) return;
  let at = parent.childNodes.indexOf(node);
  detach(node);
  for (const n of nodes) {
    const item = typeof n === 'string' ? makeTextNode(n) : n;
    if (item && item.nodeType === 11) {
      for (const c of item.childNodes.slice()) adopt(parent, c, at++);
    } else {
      adopt(parent, item, at++);
    }
  }
}

function detach(node) {
  const parent = node && node.parentNode;
  if (!parent) return;
  const idx = parent.childNodes.indexOf(node);
  if (idx >= 0) parent.childNodes.splice(idx, 1);
  node.parentNode = null;
  node.parentElement = null;
}

function adopt(parent, node, index) {
  detach(node);
  parent.childNodes.splice(index, 0, node);
  node.parentNode = parent;
  node.parentElement = parent.nodeType === ELEMENT_NODE ? parent : null;
}

function makeClassList(owner) {
  return {
    get _set() { return owner._classes; },
    add(...names) { for (const n of names) owner._classes.add(n); },
    remove(...names) { for (const n of names) owner._classes.delete(n); },
    contains(name) { return owner._classes.has(name); },
    toggle(name, force) {
      const shouldHave = force === undefined ? !owner._classes.has(name) : !!force;
      if (shouldHave) owner._classes.add(name); else owner._classes.delete(name);
      return shouldHave;
    },
    get length() { return owner._classes.size; },
    [Symbol.iterator]() { return owner._classes.values(); },
  };
}

// 读未设过的属性得 ''（真 CSSStyleDeclaration 的语义）；setProperty 同时累加进 cssText。
function makeStyle(node, log) {
  const store = { cssText: '' };
  const methods = {
    setProperty(name, value, priority) {
      store[name] = value;
      store.cssText += name + ':' + value + (priority ? ' !' + priority : '') + ';';
    },
    getPropertyValue(name) { return name in store ? store[name] : ''; },
    removeProperty(name) { const old = store[name]; delete store[name]; return old || ''; },
  };
  return new Proxy(store, {
    set(target, prop, value) {
      if (prop === 'width' && log) log.push({ op: 'write:width', el: node });
      target[prop] = value;
      return true;
    },
    get(target, prop) {
      if (prop in target) return target[prop];
      if (prop in methods) return methods[prop];
      return typeof prop === 'symbol' ? undefined : '';
    },
  });
}

// ---------- 选择器子集 ----------

function parseCompound(text) {
  const out = { tag: null, id: null, classes: [], attrs: [], scope: false, unsupported: false };
  const re = /([a-zA-Z][\w-]*)|#([\w-]+)|\.([\w-]+)|\[\s*([\w-]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\]\s]+))\s*)?\]|(:scope)|(\*)|(.)/g;
  let m;
  while ((m = re.exec(text)) !== null) {
    if (m[1]) out.tag = m[1].toUpperCase();
    else if (m[2]) out.id = m[2];
    else if (m[3]) out.classes.push(m[3]);
    else if (m[4]) {
      const value = m[5] !== undefined ? m[5] : (m[6] !== undefined ? m[6] : m[7]);
      out.attrs.push({ name: m[4], value: value });
    } else if (m[8]) out.scope = true;
    else if (m[9]) { /* 通配 */ }
    else out.unsupported = true;
  }
  return out;
}

// 'a > .b c' → [{compound, combinator}]，combinator 是它与**前一段**的关系（' ' / '>'）。
function parseComplex(text) {
  const parts = [];
  const tokens = text.trim().replace(/\s*>\s*/g, ' > ').split(/\s+/);
  let combinator = ' ';
  for (const t of tokens) {
    if (t === '>') { combinator = '>'; continue; }
    parts.push({ compound: parseCompound(t), combinator: combinator });
    combinator = ' ';
  }
  return parts;
}

function matchesCompound(el, c, scopeEl) {
  if (!el || el.nodeType !== ELEMENT_NODE || c.unsupported) return false;
  if (c.scope) return el === scopeEl;
  if (c.tag && el.tagName !== c.tag) return false;
  if (c.id && el.id !== c.id) return false;
  for (const cls of c.classes) if (!el._classes.has(cls)) return false;
  for (const a of c.attrs) {
    const v = el.getAttribute(a.name);
    if (v === null) return false;
    if (a.value !== undefined && v !== a.value) return false;
  }
  return true;
}

function matchesComplex(el, parts, i, scopeEl) {
  if (!matchesCompound(el, parts[i].compound, scopeEl)) return false;
  if (i === 0) return true;
  if (parts[i].combinator === '>') {
    return matchesComplex(el.parentElement, parts, i - 1, scopeEl);
  }
  for (let a = el.parentElement; a; a = a.parentElement) {
    if (matchesComplex(a, parts, i - 1, scopeEl)) return true;
  }
  return false;
}

function matchesSelector(el, selector, scopeEl) {
  return selector.split(',').some((s) => {
    const parts = parseComplex(s);
    return parts.length > 0 && matchesComplex(el, parts, parts.length - 1, scopeEl);
  });
}

function descendants(root, out) {
  for (const c of root.childNodes) {
    if (c.nodeType === ELEMENT_NODE) {
      out.push(c);
      descendants(c, out);
    }
  }
  return out;
}

// ---------- 假元素 ----------

// `log` 记录几何读写顺序：{ op: 'write:width' | 'read:height', el }。
function makeElement(tag, log) {
  const node = {
    nodeType: ELEMENT_NODE,
    tagName: (tag || 'div').toUpperCase(),
    get nodeName() { return this.tagName; },
    id: '',
    title: '',
    _classes: new Set(),
    _innerHTML: '',
    dataset: {},
    attributes: {},
    listeners: {},
    childNodes: [],
    parentNode: null,
    parentElement: null,
    isConnected: true,
    clientWidth: 600,
    _height: 40,
    get className() { return [...this._classes].join(' '); },
    set className(v) { this._classes = new Set(String(v).split(/\s+/).filter(Boolean)); },
    get children() { return this.childNodes.filter((c) => c.nodeType === ELEMENT_NODE); },
    get firstChild() { return this.childNodes[0] || null; },
    get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; },
    get firstElementChild() { return this.children[0] || null; },
    get nextSibling() { return sibling(this, 1); },
    get previousSibling() { return sibling(this, -1); },
    get textContent() { return this.childNodes.map((c) => c.textContent).join(''); },
    set textContent(v) {
      for (const c of this.childNodes.slice()) detach(c);
      // 真 DOM：赋 null / undefined / '' 都只清空，不留空文本节点。
      if (v == null || v === '') return;
      adopt(this, makeTextNode(v), 0);
    },
    get innerText() { return this.textContent; },
    set innerText(v) { this.textContent = v; },
    get innerHTML() { return this._innerHTML; },
    set innerHTML(v) {
      for (const c of this.childNodes.slice()) detach(c);
      this._innerHTML = String(v);
    },
    get offsetHeight() {
      if (log) log.push({ op: 'read:height', el: node });
      return node._height;
    },
    appendChild(child) {
      if (child && child.nodeType === 11) {
        for (const c of child.childNodes.slice()) this.appendChild(c);
        return child;
      }
      adopt(this, child, this.childNodes.length);
      return child;
    },
    insertBefore(child, ref) {
      if (child && child.nodeType === 11) {
        for (const c of child.childNodes.slice()) this.insertBefore(c, ref);
        return child;
      }
      const idx = ref ? this.childNodes.indexOf(ref) : -1;
      adopt(this, child, idx < 0 ? this.childNodes.length : idx);
      return child;
    },
    removeChild(child) { detach(child); return child; },
    append(...nodes) {
      for (const n of nodes) this.appendChild(typeof n === 'string' ? makeTextNode(n) : n);
    },
    prepend(...nodes) {
      const first = this.firstChild;
      for (const n of nodes) this.insertBefore(typeof n === 'string' ? makeTextNode(n) : n, first);
    },
    remove() { detach(this); },
    replaceWith(...nodes) { replaceNode(this, nodes); },
    setAttribute(k, v) { this.attributes[k] = String(v); },
    getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attributes, k) ? this.attributes[k] : null; },
    hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attributes, k); },
    removeAttribute(k) { delete this.attributes[k]; },
    // 同 DOM Element.toggleAttribute：给了 force 按它设 / 删，没给就翻转；返回最终是否存在。
    toggleAttribute(k, force) {
      const want = force === undefined ? !this.hasAttribute(k) : Boolean(force);
      if (want) {
        if (!this.hasAttribute(k)) this.attributes[k] = '';
      } else {
        delete this.attributes[k];
      }
      return want;
    },
    // 记下监听器，测试用 dispatch(el, 'click') 真跑交互。
    addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); },
    removeEventListener(type, fn) {
      const list = this.listeners[type];
      if (list) this.listeners[type] = list.filter((f) => f !== fn);
    },
    getBoundingClientRect() { return { left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 }; },
    matches(sel) { return matchesSelector(this, sel, this); },
    closest(sel) {
      for (let cur = this; cur; cur = cur.parentElement) {
        if (matchesSelector(cur, sel, this)) return cur;
      }
      return null;
    },
    querySelectorAll(sel) { return descendants(this, []).filter((el) => matchesSelector(el, sel, this)); },
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; },
  };
  node.classList = makeClassList(node);
  node.style = makeStyle(node, log);
  return node;
}

function sibling(node, step) {
  const parent = node.parentNode;
  if (!parent) return null;
  return parent.childNodes[parent.childNodes.indexOf(node) + step] || null;
}

function makeFragment(log) {
  const f = makeElement('#document-fragment', log);
  f.nodeType = 11;
  return f;
}

// SHOW_ELEMENT = 1、SHOW_TEXT = 4；filter.acceptNode 回 FILTER_ACCEPT(1) 才算。
function makeTreeWalker(root, whatToShow, filter) {
  const all = [];
  (function walk(n) {
    for (const c of n.childNodes) {
      const show = (c.nodeType === TEXT_NODE && (whatToShow & 4)) ||
        (c.nodeType === ELEMENT_NODE && (whatToShow & 1));
      if (show && (!filter || filter.acceptNode(c) === 1)) all.push(c);
      if (c.nodeType === ELEMENT_NODE) walk(c);
    }
  })(root);
  let i = -1;
  return {
    currentNode: root,
    nextNode() {
      i += 1;
      this.currentNode = all[i] || this.currentNode;
      return all[i] || null;
    },
  };
}

// opts（全部可选）：
//   window    —— 并进假 window（`lookupEntries`、`innerWidth`、`matchMedia` …）
//   globals   —— 并进沙盒顶层全局（`Image`、`requestAnimationFrame`、换掉的 `setTimeout` …）
//   dictColumns —— getComputedStyle 回给 `--dict-columns` 的值（缺省 1）
//   log       —— 几何读写日志数组（见 makeElement）
function makeSandbox(opts) {
  const o = opts || {};
  const log = o.log || null;
  const html = makeElement('html', log);
  const head = makeElement('head', log);
  const body = makeElement('body', log);
  html.appendChild(head);
  html.appendChild(body);
  const documentObj = {
    nodeType: 9,
    documentElement: html,
    head: head,
    body: body,
    _byId: {},
    listeners: {},
    getElementById(id) {
      return this._byId[id] || descendants(html, []).find((el) => el.id === id) || null;
    },
    querySelectorAll(sel) { return html.querySelectorAll(sel); },
    querySelector(sel) { return html.querySelector(sel); },
    createElement(t) { return makeElement(t, log); },
    createDocumentFragment() { return makeFragment(log); },
    createTextNode(text) { return makeTextNode(text); },
    createTreeWalker(root, whatToShow, filter) { return makeTreeWalker(root, whatToShow, filter); },
    addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); },
    removeEventListener(type, fn) {
      const list = this.listeners[type];
      if (list) this.listeners[type] = list.filter((f) => f !== fn);
    },
  };

  const windowObj = Object.assign({
    audioSources: [],
    needsAudio: false,
    lookupEntries: [],
    kanjiResults: [],
    dictionaryStyles: {},
    collapsedDictionaryNames: [],
    // 官网 demo 与「关掉去重」的用户就是这一档；要别的档的用例自己覆写。
    deduplicatePitchAccents: false,
    innerWidth: 1200,
    innerHeight: 800,
    flutter_inappwebview: { callHandler() { return Promise.resolve(false); } },
    getSelection() { return { toString() { return ''; } }; },
    addEventListener() {},
    removeEventListener() {},
    scrollTo() {},
  }, o.window);
  documentObj.defaultView = windowObj;

  const sandbox = Object.assign({
    Node: { TEXT_NODE: TEXT_NODE, ELEMENT_NODE: ELEMENT_NODE },
    NodeFilter: { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3 },
    Date, Math, URL, JSON, RegExp, Set, Map, Object, Array, Number, String, Promise, console,
    performance: { now() { return 0; } },
    setTimeout, clearTimeout,
    DOMParser: class { parseFromString() { return { body: makeElement('body', log), querySelectorAll() { return []; } }; } },
    document: documentObj,
    window: windowObj,
    // effectiveDictColumns() 经它读宿主注入的 --dict-columns。
    getComputedStyle() {
      return {
        getPropertyValue(name) {
          return name === '--dict-columns' ? String(o.dictColumns === undefined ? 1 : o.dictColumns) : '';
        },
      };
    },
  }, o.globals);
  sandbox.globalThis = sandbox;
  return sandbox;
}

// opts 除 makeSandbox 的那些外：
//   assetDir           —— 扩展测试指定 vendor 路径，两份脚本须来自同一目录
//   beforeRun(sandbox) —— 脚本执行前改装沙盒，用于断言「脚本加载那一刻」的挂载行为
//   exports            —— 追加进 `window.__test = { … }` 的源码片段（缺省导出 createPitchSection）
//   prelude            —— popup.js 之后、导出之前执行的源码（预置模块级状态）
function loadPopup(opts) {
  const o = opts || {};
  const { dictMediaSource, popupSource } = o.assetDir ? readScripts(o.assetDir) : appScripts;
  const sandbox = makeSandbox(o);
  if (o.beforeRun) o.beforeRun(sandbox);
  vm.createContext(sandbox);
  vm.runInContext(dictMediaSource, sandbox, { filename: 'dict-media.js' });
  const exported = popupSource + '\n;' + (o.prelude || '') +
    '\n;window.__test = {\n' + (o.exports || 'createPitchSection') + '\n};\n';
  vm.runInContext(exported, sandbox, { filename: 'popup.js' });
  return sandbox;
}

// 只装 dict-media.js（支持传 filePath 测浏览器扩展镜像，或 assetDir 指定目录）。
function loadDictMedia(opts) {
  const o = opts || {};
  const dictMediaSource = o.filePath
    ? fs.readFileSync(o.filePath, 'utf8')
    : (o.assetDir ? fs.readFileSync(path.join(o.assetDir, 'dict-media.js'), 'utf8') : appScripts.dictMediaSource);
  const sandbox = makeSandbox(o);
  if (o.beforeRun) o.beforeRun(sandbox);
  vm.createContext(sandbox);
  const exported = o.exports
    ? dictMediaSource + '\n;window.__test = {\n' + o.exports + '\n};\n'
    : dictMediaSource;
  vm.runInContext(exported, sandbox, { filename: o.filePath || 'dict-media.js' });
  return sandbox;
}

// 照 definition.html 装载顺序：先 dict-media.js 再 definition.js。
function loadDefinition(opts) {
  const o = opts || {};
  const { dictMediaSource, definitionSource } = o.assetDir ? readScripts(o.assetDir) : appScripts;
  if (!definitionSource) throw new Error('definition.js not found in assetDir');
  const sandbox = makeSandbox(o);
  if (o.beforeRun) o.beforeRun(sandbox);
  vm.createContext(sandbox);
  vm.runInContext(dictMediaSource, sandbox, { filename: 'dict-media.js' });
  const exported = o.exports
    ? definitionSource + '\n;' + (o.prelude || '') + '\n;window.__test = {\n' + o.exports + '\n};\n'
    : definitionSource;
  vm.runInContext(exported, sandbox, { filename: 'definition.js' });
  return sandbox;
}

// 在调用方给的极简沙盒里只跑「渲染完成信号」那一段（见 renderSignalSource）。
function runRenderSignal(sandbox) {
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(renderSignalSource, sandbox, { filename: 'popup-render-signal.js' });
  return sandbox;
}

// 真跑记下的监听器；[extra] 并进事件对象（如 `{ skipped: false }`）。
function dispatch(node, type, extra) {
  const event = Object.assign({ type, target: node, currentTarget: node }, extra);
  (node.listeners[type] || []).slice().forEach((fn) => fn(event));
}

// 深度优先收集 className 恰好等于 `cls` 的元素节点（整串相等，不是「含这个 class」）。
function collectByClass(node, cls, acc) {
  const out = acc || [];
  if (!node) return out;
  if (node.nodeType === ELEMENT_NODE && node.className === cls) out.push(node);
  for (const k of node.childNodes || []) collectByClass(k, cls, out);
  return out;
}

function collectText(node) {
  return node ? node.textContent : '';
}

// renderPopup 先同步亮出第一块，其余每个宏任务追加一块；等渲染器自己的完成信号
// （`_renderInProgress`，由收尾的 _firePopupRendered() 清掉），而不是睡固定毫秒——固定的
// 睡眠会在延迟链多一环时悄悄变成伪红。
async function waitForRenderSettled(sb, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (sb.window._renderInProgress) {
    if (Date.now() > deadline) {
      throw new Error('renderPopup did not settle within ' + timeoutMs + 'ms (_renderInProgress still true)');
    }
    await new Promise((resolve) => setTimeout(resolve, 1));
  }
}

module.exports = {
  loadPopup,
  loadDictMedia,
  loadDefinition,
  popupSource: appScripts.popupSource,
  definitionSource: appScripts.definitionSource,
  makeSandbox,
  makeElement,
  makeTextNode,
  collectByClass,
  collectText,
  dispatch,
  waitForRenderSettled,
  runRenderSignal,
};
