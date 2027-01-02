// Issue #6284 行为测试（零依赖 Node，真执行 fushi/assets/popup/popup.js）：
// 覆盖常见多列表格（structured-content、HTML/MDX、{popup-selection-html}）写进 Anki 后的
// 宽度约束与列对齐导出结果：
//   1. structured-content 三列表格（含 thead/tbody/tfoot、colSpan/rowSpan、嵌套内容、词典自有 style）；
//   2. HTML/MDX 表格（含已有 inline style、colspan/rowspan、隐藏列 display:none、嵌套子表）；
//   3. {popup-selection-html} 选中整表或表内片段（裸 thead/tbody、裸 tr、裸 th/td）；
//   4. 弹窗非导出路径保持 CSS 驱动、不内联导出样式。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, '..', '..');
const POPUP_DIR = path.join(REPO_ROOT, 'fushi', 'assets', 'popup');
const dictMediaSrc = fs.readFileSync(path.join(POPUP_DIR, 'dict-media.js'), 'utf8');
const popupSrc = fs.readFileSync(path.join(POPUP_DIR, 'popup.js'), 'utf8');

const VOID_TAGS = new Set(['br', 'hr', 'img', 'input', 'link', 'meta', 'source', 'track', 'col']);

function escapeText(value) {
  return String(value).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function escapeAttr(value) {
  return String(value).replace(/&/g, '&amp;').replace(/"/g, '&quot;');
}

function unescapeHtml(value) {
  return String(value)
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&');
}

function toKebab(prop) {
  return prop.replace(/[A-Z]/g, (m) => `-${m.toLowerCase()}`);
}

function toCamel(prop) {
  return prop.replace(/-([a-z])/g, (_, c) => c.toUpperCase());
}

function parseStyleDeclarations(cssText) {
  const map = new Map();
  for (const part of String(cssText || '').split(';')) {
    const colon = part.indexOf(':');
    if (colon <= 0) continue;
    const name = part.slice(0, colon).trim().toLowerCase();
    const val = part.slice(colon + 1).trim();
    if (name && val) map.set(name, val);
  }
  return map;
}

class MiniNode {
  constructor(nodeType) {
    this.nodeType = nodeType;
    this.parentNode = null;
    this.childNodes = [];
  }

  get parentElement() {
    return this.parentNode && this.parentNode.nodeType === 1 ? this.parentNode : null;
  }

  get firstChild() {
    return this.childNodes[0] || null;
  }

  get children() {
    return this.childNodes.filter((c) => c.nodeType === 1);
  }

  get textContent() {
    return this.childNodes.map((c) => c.textContent).join('');
  }

  set textContent(v) {
    for (const c of this.childNodes.slice()) c.remove();
    if (v != null && v !== '') this.appendChild(new MiniText(String(v)));
  }

  appendChild(child) {
    if (child.nodeType === 11) {
      for (const c of child.childNodes.slice()) this.appendChild(c);
      return child;
    }
    if (child.parentNode) child.remove();
    child.parentNode = this;
    this.childNodes.push(child);
    return child;
  }

  insertBefore(child, ref) {
    if (child.nodeType === 11) {
      for (const c of child.childNodes.slice()) this.insertBefore(c, ref);
      return child;
    }
    if (child.parentNode) child.remove();
    child.parentNode = this;
    const at = ref ? this.childNodes.indexOf(ref) : -1;
    if (at < 0) this.childNodes.push(child);
    else this.childNodes.splice(at, 0, child);
    return child;
  }

  replaceChildren(...nodes) {
    for (const c of this.childNodes.slice()) c.remove();
    for (const n of nodes) this.appendChild(typeof n === 'string' ? new MiniText(n) : n);
  }

  remove() {
    if (!this.parentNode) return;
    const list = this.parentNode.childNodes;
    const at = list.indexOf(this);
    if (at >= 0) list.splice(at, 1);
    this.parentNode = null;
  }

  *descendants() {
    for (const c of this.childNodes) {
      if (c.nodeType === 1) {
        yield c;
        yield* c.descendants();
      }
    }
  }

  querySelectorAll(selector) {
    return [...this.descendants()].filter((el) => el.matches(selector));
  }

  querySelector(selector) {
    return this.querySelectorAll(selector)[0] || null;
  }
}

class MiniText extends MiniNode {
  constructor(value) {
    super(3);
    this.nodeValue = String(value);
  }

  get textContent() {
    return this.nodeValue;
  }

  set textContent(v) {
    this.nodeValue = String(v);
  }

  cloneNode() {
    return new MiniText(this.nodeValue);
  }

  serialize() {
    return escapeText(this.nodeValue);
  }
}

class MiniFragment extends MiniNode {
  constructor() {
    super(11);
  }

  cloneNode(deep) {
    const copy = new MiniFragment();
    if (deep) {
      for (const c of this.childNodes) copy.appendChild(c.cloneNode(true));
    }
    return copy;
  }
}

function parseCompoundSelector(part) {
  const out = { tag: null, classes: [], attrs: [], unsupported: false };
  const re = /([a-zA-Z][\w-]*)|\.([\w-]+)|\[\s*([\w-]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\]\s]+))\s*)?\]|(\*)|(.)/g;
  let m;
  while ((m = re.exec(part)) !== null) {
    if (m[1]) out.tag = m[1].toUpperCase();
    else if (m[2]) out.classes.push(m[2]);
    else if (m[3]) {
      const value = m[4] !== undefined ? m[4] : (m[5] !== undefined ? m[5] : m[6]);
      out.attrs.push({ name: m[3], value });
    } else if (m[7]) {
      // wildcard
    } else {
      out.unsupported = true;
    }
  }
  return out;
}

function matchesCompound(el, compound) {
  if (!el || el.nodeType !== 1 || compound.unsupported) return false;
  if (compound.tag && el.tagName !== compound.tag) return false;
  for (const cls of compound.classes) {
    if (!el.classList.contains(cls)) return false;
  }
  for (const attr of compound.attrs) {
    const val = el.getAttribute(attr.name);
    if (val === null) return false;
    if (attr.value !== undefined && val !== attr.value) return false;
  }
  return true;
}

function matchesComplexSelector(el, text) {
  const tokens = text.trim().replace(/\s*>\s*/g, ' > ').split(/\s+/).filter(Boolean);
  if (!tokens.length) return false;
  const parts = [];
  let combinator = ' ';
  for (const tok of tokens) {
    if (tok === '>') {
      combinator = '>';
      continue;
    }
    parts.push({ compound: parseCompoundSelector(tok), combinator });
    combinator = ' ';
  }
  const check = (node, idx) => {
    if (!matchesCompound(node, parts[idx].compound)) return false;
    if (idx === 0) return true;
    if (parts[idx].combinator === '>') return check(node.parentElement, idx - 1);
    for (let anc = node.parentElement; anc; anc = anc.parentElement) {
      if (check(anc, idx - 1)) return true;
    }
    return false;
  };
  return check(el, parts.length - 1);
}

// 轻量 HTML 片段解析器（专供测试把 HTML 字典释义与导出结果重新解析成树；遇到重复属性时
// 按 HTML5 规范保留首个、忽略后续重复属性，能直接测出重复 style 属性 bug）。
function parseHtmlInto(parent, html) {
  const stack = [parent];
  const tokenRe = /<!--[\s\S]*?-->|<\/([a-zA-Z][\w-]*)\s*>|<([a-zA-Z][\w-]*)((?:\s+[^\s=/>]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*)\s*(\/?)>|([^<]+)/g;
  let match;
  while ((match = tokenRe.exec(html)) !== null) {
    const cur = stack[stack.length - 1];
    if (match[1]) {
      const closing = match[1].toUpperCase();
      for (let i = stack.length - 1; i > 0; i--) {
        if (stack[i].tagName === closing) {
          stack.length = i;
          break;
        }
      }
    } else if (match[2]) {
      const tag = match[2].toLowerCase();
      const el = new MiniElement(tag);
      const rawAttrs = match[3] || '';
      const attrRe = /([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
      let am;
      while ((am = attrRe.exec(rawAttrs)) !== null) {
        const name = am[1].toLowerCase();
        // HTML5 规范：同一元素上的重复属性以首个为准，忽略后续同名属性。
        if (el.hasAttribute(name)) continue;
        const val = am[2] ?? am[3] ?? am[4] ?? '';
        el.setAttribute(name, unescapeHtml(val));
      }
      cur.appendChild(el);
      if (!match[4] && !VOID_TAGS.has(tag)) {
        stack.push(el);
      }
    } else if (match[5]) {
      cur.appendChild(new MiniText(unescapeHtml(match[5])));
    }
  }
}

class MiniElement extends MiniNode {
  constructor(tagName) {
    super(1);
    this.tagName = String(tagName).toUpperCase();
    this._attrs = new Map();
    this._styleText = '';
    this.content = this.tagName === 'TEMPLATE' ? new MiniFragment() : null;
    const owner = this;
    this.classList = {
      add(...names) {
        const set = new Set((owner._attrs.get('class') || '').split(/\s+/).filter(Boolean));
        for (const n of names) if (n) set.add(n);
        if (set.size) owner._attrs.set('class', [...set].join(' '));
      },
      remove(...names) {
        const set = new Set((owner._attrs.get('class') || '').split(/\s+/).filter(Boolean));
        for (const n of names) set.delete(n);
        if (set.size) owner._attrs.set('class', [...set].join(' '));
        else owner._attrs.delete('class');
      },
      contains(name) {
        return (owner._attrs.get('class') || '').split(/\s+/).includes(name);
      },
      [Symbol.iterator]() {
        return (owner._attrs.get('class') || '').split(/\s+/).filter(Boolean).values();
      },
    };
    this.style = new Proxy({}, {
      get(_, prop) {
        if (prop === 'cssText') return owner._styleText;
        if (typeof prop === 'symbol') return undefined;
        return parseStyleDeclarations(owner._styleText).get(toKebab(prop)) || '';
      },
      set(_, prop, value) {
        if (prop === 'cssText') {
          owner._styleText = String(value || '');
          if (owner._styleText) owner._attrs.set('style', owner._styleText);
          else owner._attrs.delete('style');
          return true;
        }
        const map = parseStyleDeclarations(owner._styleText);
        const key = toKebab(String(prop));
        if (value === '' || value == null) map.delete(key);
        else map.set(key, String(value));
        owner._styleText = [...map.entries()].map(([k, v]) => `${k}: ${v};`).join(' ');
        if (owner._styleText) owner._attrs.set('style', owner._styleText);
        else owner._attrs.delete('style');
        return true;
      },
    });
    this.dataset = new Proxy({}, {
      get(_, prop) {
        if (typeof prop === 'symbol') return undefined;
        const val = owner._attrs.get(`data-${toKebab(prop)}`);
        return val === undefined ? undefined : val;
      },
      set(_, prop, value) {
        owner._attrs.set(`data-${toKebab(String(prop))}`, String(value));
        return true;
      },
    });
  }

  get className() {
    return this._attrs.get('class') || '';
  }

  set className(v) {
    const clean = String(v || '').trim();
    if (clean) this._attrs.set('class', clean);
    else this._attrs.delete('class');
  }

  get attributes() {
    return [...this._attrs.entries()].map(([name, value]) => ({ name, value }));
  }

  hasAttribute(name) {
    return this._attrs.has(String(name).toLowerCase());
  }

  getAttribute(name) {
    const key = String(name).toLowerCase();
    return this._attrs.has(key) ? this._attrs.get(key) : null;
  }

  setAttribute(name, value) {
    const key = String(name).toLowerCase();
    const str = String(value);
    this._attrs.set(key, str);
    if (key === 'style') this._styleText = str;
  }

  removeAttribute(name) {
    const key = String(name).toLowerCase();
    this._attrs.delete(key);
    if (key === 'style') this._styleText = '';
  }

  matches(selector) {
    return String(selector).split(',').some((s) => matchesComplexSelector(this, s));
  }

  closest(selector) {
    for (let cur = this; cur && cur.nodeType === 1; cur = cur.parentElement) {
      if (cur.matches(selector)) return cur;
    }
    return null;
  }

  cloneNode(deep) {
    const copy = new MiniElement(this.tagName);
    for (const [k, v] of this._attrs) copy.setAttribute(k, v);
    if (deep) {
      for (const c of this.childNodes) copy.appendChild(c.cloneNode(true));
    }
    return copy;
  }

  get innerHTML() {
    const target = this.tagName === 'TEMPLATE' ? this.content : this;
    return target.childNodes.map((c) => c.serialize()).join('');
  }

  set innerHTML(html) {
    const target = this.tagName === 'TEMPLATE' ? this.content : this;
    for (const c of target.childNodes.slice()) c.remove();
    parseHtmlInto(target, String(html || ''));
  }

  serialize() {
    const tag = this.tagName.toLowerCase();
    const attrs = [...this._attrs.entries()]
      .map(([k, v]) => ` ${k}="${escapeAttr(v)}"`)
      .join('');
    if (VOID_TAGS.has(tag)) return `<${tag}${attrs}>`;
    return `<${tag}${attrs}>${this.innerHTML}</${tag}>`;
  }
}

function createPopupRuntime(entries, dictionaryStyles = {}) {
  const doc = {
    documentElement: new MiniElement('html'),
    head: new MiniElement('head'),
    body: new MiniElement('body'),
    createElement: (tag) => new MiniElement(tag),
    createTextNode: (text) => new MiniText(text),
    createDocumentFragment: () => new MiniFragment(),
    importNode: (node, deep) => node.cloneNode(deep),
    getElementById: () => null,
    querySelector: () => null,
    querySelectorAll: () => [],
    addEventListener: () => {},
  };
  const win = {
    document: doc,
    lookupEntries: entries,
    dictionaryStyles,
    hiddenDictionaryNames: [],
    embedMedia: true,
    flutter_inappwebview: { callHandler: () => Promise.resolve(false) },
    matchMedia: (q) => ({ media: q, matches: false, addListener() {}, removeListener() {} }),
    addEventListener: () => {},
    getSelection: () => null,
  };
  const sandbox = {
    window: win,
    document: doc,
    console: { log() {}, warn() {}, error() {} },
    navigator: { userAgent: 'node' },
    URLSearchParams,
    setTimeout,
    clearTimeout,
    Promise,
    Map,
    Set,
    Array,
    Object,
    String,
    Number,
    Math,
    RegExp,
    JSON,
    Node: { ELEMENT_NODE: 1, TEXT_NODE: 3, DOCUMENT_FRAGMENT_NODE: 11 },
    NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
  };
  win.window = win;
  vm.createContext(sandbox);
  vm.runInContext(
    `${dictMediaSrc}\n${popupSrc}\n;currentDictionaryMedia = new Map();\n` +
      'window.__api = { constructGlossaryHtml, constructSingleGlossaryHtml, renderStructuredContent, serializeSelectionHtml };',
    sandbox,
    { filename: 'popup.js' },
  );
  return { win, doc, api: win.__api };
}

function parseExportedHtml(html) {
  const root = new MiniElement('div');
  root.innerHTML = html;
  return root;
}

function styleMapOf(el) {
  return parseStyleDeclarations(el.getAttribute('style') || '');
}

function structured(content) {
  return JSON.stringify({ type: 'structured-content', content });
}

test('structured-content 三列表格导出：滚动容器、原生 table 布局、thead/tbody/tfoot、colspan/rowspan、嵌套内容与词典自有样式', () => {
  const entry = {
    expression: '書く',
    reading: 'かく',
    frequencies: [],
    pitches: [],
    glossaries: [
      {
        dictionary: '活用辞典',
        definitionTags: '',
        termTags: '',
        content: structured([
          {
            tag: 'table',
            style: { width: '100%' },
            content: [
              {
                tag: 'thead',
                content: [
                  {
                    tag: 'tr',
                    content: [
                      { tag: 'th', colSpan: 2, content: '活用区分' },
                      { tag: 'th', content: '用例・説明' },
                    ],
                  },
                  {
                    tag: 'tr',
                    content: [
                      { tag: 'th', content: '活用形' },
                      { tag: 'th', content: '語尾' },
                      { tag: 'th', style: { textAlign: 'left' }, content: '用例' },
                    ],
                  },
                ],
              },
              {
                tag: 'tbody',
                content: [
                  {
                    tag: 'tr',
                    content: [
                      { tag: 'td', rowSpan: 2, content: '未然形' },
                      { tag: 'td', style: { textAlign: 'center' }, content: 'か' },
                      {
                        tag: 'td',
                        content: [
                          { tag: 'ruby', content: ['書', { tag: 'rt', content: 'か' }] },
                          'かない（',
                          { tag: 'span', style: { fontWeight: 'bold' }, content: '否定' },
                          '）',
                          { tag: 'ul', content: [{ tag: 'li', content: 'somebody/something' }] },
                        ],
                      },
                    ],
                  },
                  {
                    tag: 'tr',
                    content: [
                      { tag: 'td', content: 'こ' },
                      { tag: 'td', content: '書こう（意志）' },
                    ],
                  },
                ],
              },
              {
                tag: 'tfoot',
                content: {
                  tag: 'tr',
                  content: [{ tag: 'td', colSpan: 3, content: '五段活用（カ行）' }],
                },
              },
            ],
          },
        ]),
      },
    ],
  };

  const { api } = createPopupRuntime([entry]);
  const outputs = [
    ['{glossary}', api.constructGlossaryHtml(0)],
    ['{single-glossary}', api.constructSingleGlossaryHtml(0)['活用辞典']],
  ];

  for (const [label, html] of outputs) {
    assert.ok(!/<(?:table|th|td|thead|tbody|tfoot)\b[^>]*\bstyle="[^"]*"[^>]*\bstyle="/i.test(html),
      `${label}: 不得生成重复的 style 属性`);

    const root = parseExportedHtml(html);
    const table = root.querySelector('table');
    assert.ok(table, `${label}: 必须导出 <table>`);

    const container = table.parentElement;
    assert.equal(container.tagName, 'DIV', `${label}: <table> 外层必须是滚动容器 <div>`);
    const containerStyle = styleMapOf(container);
    assert.equal(containerStyle.get('display'), 'block');
    assert.equal(containerStyle.get('max-width'), '100%');
    assert.equal(containerStyle.get('overflow-x'), 'auto');
    assert.equal(containerStyle.get('-webkit-overflow-scrolling'), 'touch');
    assert.equal(containerStyle.get('box-sizing'), 'border-box');
    assert.equal((container.getAttribute('style').match(/display\s*:/gi) || []).length, 1,
      `${label}: 容器不得重复写入 display:block`);

    const tableStyle = styleMapOf(table);
    assert.equal(tableStyle.get('border-collapse'), 'collapse');
    assert.equal(tableStyle.get('table-layout'), 'auto');
    assert.equal(tableStyle.get('max-width'), '100%');
    assert.equal(tableStyle.get('box-sizing'), 'border-box');
    assert.equal(tableStyle.get('width'), '100%', `${label}: 词典自有 table width 必须保留`);
    assert.notEqual(tableStyle.get('display'), 'block', `${label}: <table> 绝不能设 display:block（会导致表头错位）`);

    const thead = table.querySelector('thead');
    const tbody = table.querySelector('tbody');
    const tfoot = table.querySelector('tfoot');
    assert.ok(thead && tbody && tfoot, `${label}: 必须保留 thead/tbody/tfoot 结构`);
    assert.equal(styleMapOf(thead).get('font-weight'), 'bold');
    assert.equal(styleMapOf(tfoot).get('font-weight'), 'bold');

    const ths = table.querySelectorAll('th');
    assert.equal(ths.length, 5);
    assert.equal(ths[0].getAttribute('colspan'), '2', `${label}: th colspan 必须保留`);
    const thStyle = styleMapOf(ths[4]);
    assert.equal(thStyle.get('font-weight'), 'bold');
    assert.equal(thStyle.get('border-style'), 'solid');
    assert.equal(thStyle.get('box-sizing'), 'border-box');
    assert.equal(thStyle.get('overflow-wrap'), 'break-word');
    assert.equal(thStyle.get('text-align'), 'left', `${label}: 词典自有 th text-align 必须保留`);
    assert.equal(thStyle.get('display'), undefined, `${label}: 不得对 th 内联 display（会压掉词典 CSS 隐藏列）`);

    const tds = table.querySelectorAll('td');
    assert.equal(tds[0].getAttribute('rowspan'), '2', `${label}: td rowspan 必须保留`);
    assert.equal(tds[tds.length - 1].getAttribute('colspan'), '3', `${label}: tfoot td colspan 必须保留`);
    const tdCenter = styleMapOf(tds[1]);
    assert.equal(tdCenter.get('text-align'), 'center', `${label}: 词典自有 td text-align 必须保留`);
    assert.equal(tdCenter.get('box-sizing'), 'border-box');
    assert.equal(tdCenter.get('overflow-wrap'), 'break-word');
    assert.equal(tdCenter.get('display'), undefined);

    // 嵌套内容（ruby / span / ul>li）完整保留。
    assert.ok(tds[2].querySelector('ruby rt'), `${label}: 单元格内 ruby 必须保留`);
    assert.ok(tds[2].querySelector('ul li'), `${label}: 单元格内列表必须保留`);

    // structured-content 不残留 gloss-* 类名。
    for (const el of [container, table, thead, tbody, tfoot, ...ths, ...tds]) {
      assert.ok(!/\bgloss-/.test(el.className), `${label}: 不应残留 gloss-* 类名`);
    }
  }
});

test('HTML / MDX 多列表格导出：外包滚动容器、合并单个 style（不覆盖原 width/text-align/display:none）、嵌套子表不套双容器', () => {
  const htmlGlossary =
    '<table class="nlt" style="width:100%;table-layout:fixed">' +
    '<thead><tr>' +
    '<th style="width:20%" colspan="1">見出し</th>' +
    '<th style="width:30%;text-align:center">読み</th>' +
    '<th style="width:50%">解説</th>' +
    '<th style="display:none">隠れ列</th>' +
    '</tr></thead>' +
    '<tbody><tr>' +
    '<td rowspan="2">項目A</td>' +
    '<td style="text-align:right">こうもく</td>' +
    '<td><div class="nested">本文<table><tr><td>内表1</td><td>内表2</td></tr></table></div></td>' +
    '<td style="display:none">999</td>' +
    '</tr><tr>' +
    '<td>よみ2</td><td>解説2</td><td style="display:none">888</td>' +
    '</tr></tbody>' +
    '<tfoot><tr><td colspan="3">注記</td></tr></tfoot>' +
    '</table>';

  const entry = {
    expression: '項目',
    reading: 'こうもく',
    frequencies: [],
    pitches: [],
    glossaries: [
      { dictionary: 'MDX辞典', definitionTags: '', termTags: '', content: htmlGlossary },
    ],
  };

  const { api } = createPopupRuntime([entry]);
  for (const [label, html] of [
    ['{glossary}', api.constructGlossaryHtml(0)],
    ['{single-glossary}', api.constructSingleGlossaryHtml(0)['MDX辞典']],
  ]) {
    // 关键回归：旧正则 applyTableStyles 会产出 <table style="..." style="...">，被 HTML 解析器丢弃第二个 style！
    assert.ok(!/<(?:table|th|td|thead|tbody|tfoot)\b[^>]*\bstyle="[^"]*"[^>]*\bstyle="/i.test(html),
      `${label}: 不得生成重复的 style 属性，实际输出：\n${html}`);

    const root = parseExportedHtml(html);
    const tables = root.querySelectorAll('table');
    assert.equal(tables.length, 2, `${label}: 外表与内表都要保留`);

    const outerTable = tables[0];
    const innerTable = tables[1];

    // 外表必须被横向滚动容器包裹，避免卡片溢出或被 Lapis .main-def overflow:hidden 裁切。
    const outerContainer = outerTable.parentElement;
    assert.equal(outerContainer.tagName, 'DIV', `${label}: HTML 外层 <table> 必须包进滚动容器 <div>`);
    const outerContainerStyle = styleMapOf(outerContainer);
    assert.equal(outerContainerStyle.get('display'), 'block');
    assert.equal(outerContainerStyle.get('max-width'), '100%');
    assert.equal(outerContainerStyle.get('overflow-x'), 'auto');
    assert.equal(outerContainerStyle.get('-webkit-overflow-scrolling'), 'touch');
    assert.equal(outerContainerStyle.get('box-sizing'), 'border-box');

    // 内表不得再套第二层滚动容器，但仍获默认表格样式。
    assert.notEqual(styleMapOf(innerTable.parentElement).get('overflow-x'), 'auto',
      `${label}: 嵌套在 <td> 里的子表不应套第二层横向滚动容器`);
    assert.equal(styleMapOf(innerTable).get('max-width'), '100%');

    // 外表词典原有 inline style 必须合并保留（后写胜出）。
    const outerStyle = styleMapOf(outerTable);
    assert.equal(outerStyle.get('max-width'), '100%');
    assert.equal(outerStyle.get('box-sizing'), 'border-box');
    assert.equal(outerStyle.get('width'), '100%', `${label}: 词典原 width:100% 不能被重复 style 冲掉`);
    assert.equal(outerStyle.get('table-layout'), 'fixed', `${label}: 词典原 table-layout:fixed 必须覆盖默认值`);

    // 保留词典 class（HTML 词典的 styles.css 靠它命中）。
    assert.equal(outerTable.className, 'nlt');

    // 表头与单元格：词典原 width / text-align / display:none 全部保留，隐藏列不会复活导致表头错位。
    const ths = outerTable.querySelectorAll('th');
    assert.equal(styleMapOf(ths[0]).get('width'), '20%');
    assert.equal(styleMapOf(ths[1]).get('width'), '30%');
    assert.equal(styleMapOf(ths[1]).get('text-align'), 'center');
    assert.equal(styleMapOf(ths[3]).get('display'), 'none', `${label}: 隐藏表头列的 display:none 必须保留`);
    assert.equal(styleMapOf(ths[0]).get('box-sizing'), 'border-box');
    assert.equal(styleMapOf(ths[0]).get('overflow-wrap'), 'break-word');

    assertDefaultLookNotInlined(outerContainer, label);
    assert.match(html, /<style>[^<]*\.fushi-dict-table td \{[^<]*border-style:solid/,
      `${label}: 表格默认外观必须随字段附成样式表`);

    const tds = outerTable.querySelectorAll('td');
    assert.equal(tds[0].getAttribute('rowspan'), '2');
    assert.equal(styleMapOf(tds[1]).get('text-align'), 'right');
    assert.equal(styleMapOf(tds[5]).get('display'), 'none');
  }
});

// 边框 / 内边距 / 粗体这些默认外观内联了就会压过词典自己的 CSS（#6394 审查）；级联结果本身由
// fushi/test/anki/popup_table_export_cascade_harness.mjs 在真 Chrome 里核对。
function assertDefaultLookNotInlined(container, label) {
  for (const element of container.querySelectorAll('table,thead,tfoot,th,td')) {
    const style = styleMapOf(element);
    for (const property of ['border-collapse', 'border-style', 'border-width', 'padding', 'vertical-align', 'font-weight']) {
      assert.equal(style.get(property), undefined, `${label}: <${element.tagName}> 不得内联默认 ${property}`);
    }
  }
}

test('{popup-selection-html} 选区含表格或表内裸片段：补齐外层 <table>、滚动容器与单元格样式', () => {
  const { doc, api } = createPopupRuntime([]);

  // 场景 A：选中屏幕上带 .gloss-sc-table-container 的整表（屏幕 DOM 无内联样式）。
  {
    const frag = doc.createDocumentFragment();
    const wrap = doc.createElement('div');
    wrap.innerHTML =
      '<div class="gloss-sc-table-container"><table class="gloss-sc-table">' +
      '<thead class="gloss-sc-thead"><tr><th class="gloss-sc-th">A</th><th class="gloss-sc-th">B</th><th class="gloss-sc-th">C</th></tr></thead>' +
      '<tbody class="gloss-sc-tbody"><tr><td class="gloss-sc-td">1</td><td class="gloss-sc-td">2</td><td class="gloss-sc-td">3</td></tr></tbody>' +
      '</table></div>';
    for (const c of wrap.childNodes.slice()) frag.appendChild(c);

    const html = api.serializeSelectionHtml([{ fragment: frag, dictName: '辞典' }]);
    const parsed = parseExportedHtml(html);
    const table = parsed.querySelector('table');
    assert.ok(table, '选区整表必须保留 <table>');
    const container = table.parentElement;
    assert.equal(styleMapOf(container).get('overflow-x'), 'auto', '屏幕 .gloss-sc-table-container 导出时必须补齐横向滚动护栏');
    assert.equal(styleMapOf(container).get('max-width'), '100%');
    assertDefaultLookNotInlined(container, '{popup-selection-html}');
    assert.match(html, /<style>[^<]*\.fushi-popup-selection \.gloss-sc-td \{[^<]*border-style:solid/);
    assert.equal(styleMapOf(table.querySelector('td')).get('overflow-wrap'), 'break-word');
    // 不应重复套两层滚动容器。
    assert.notEqual(styleMapOf(container.parentElement).get('overflow-x'), 'auto');
  }

  // 场景 B：用户在表格内跨单元格拖选，Range.cloneContents() 只交出裸 <thead>+<tbody>（无 <table>）。
  {
    const frag = doc.createDocumentFragment();
    const tmp = doc.createElement('div');
    tmp.innerHTML =
      '<thead><tr><th>列1</th><th>列2</th><th>列3</th></tr></thead>' +
      '<tbody><tr><td>甲</td><td>乙</td><td>丙</td></tr></tbody>';
    for (const c of tmp.childNodes.slice()) frag.appendChild(c);

    const html = api.serializeSelectionHtml([{ fragment: frag, dictName: '辞典' }]);
    const parsed = parseExportedHtml(html);
    const table = parsed.querySelector('table');
    assert.ok(table, '裸 thead+tbody 必须补回外层 <table>，否则 Anki HTML5 解析器会丢弃全部表格标签');
    assert.ok(table.querySelector('thead') && table.querySelector('tbody'),
      '补回的 <table> 必须把相邻的 thead 与 tbody 收进同一张表，保持列对齐');
    assert.equal(styleMapOf(table.parentElement).get('overflow-x'), 'auto');
    // 弹窗里没有默认边框的表格（HTML/MDX 词典，不带 .gloss-sc-*）进卡也不凭空多出来。
    assertDefaultLookNotInlined(table.parentElement, '{popup-selection-html}');
    assert.ok(!html.includes('<style>'));
  }

  // 场景 C：单行内选中多个单元格，Range.cloneContents() 只交出裸 <td>。
  {
    const frag = doc.createDocumentFragment();
    const tmp = doc.createElement('div');
    tmp.innerHTML = '<td>单元格1</td><td>单元格2</td><td>单元格3</td>';
    for (const c of tmp.childNodes.slice()) frag.appendChild(c);

    const html = api.serializeSelectionHtml([{ fragment: frag, dictName: '辞典' }]);
    const parsed = parseExportedHtml(html);
    const table = parsed.querySelector('table');
    assert.ok(table, '裸 td 必须补回 <table><tr>');
    assert.equal(table.querySelectorAll('tr').length, 1);
    assert.equal(table.querySelectorAll('td').length, 3);
  }
});

test('弹窗非导出路径不变：renderStructuredContent(exporting=false) 不内联表格样式', () => {
  const { doc, api } = createPopupRuntime([]);
  const parent = doc.createElement('div');
  api.renderStructuredContent(
    parent,
    {
      tag: 'table',
      content: [
        { tag: 'thead', content: { tag: 'tr', content: [{ tag: 'th', content: 'H' }] } },
        { tag: 'tbody', content: { tag: 'tr', content: [{ tag: 'td', content: 'C' }] } },
      ],
    },
    null,
    '辞典',
    false,
  );
  const container = parent.children[0];
  assert.equal(container.className, 'gloss-sc-table-container');
  assert.equal(container.getAttribute('style'), null);
  assert.equal(container.querySelector('table').getAttribute('style'), null);
  assert.equal(container.querySelector('th').getAttribute('style'), null);
  assert.equal(container.querySelector('td').getAttribute('style'), null);
});
