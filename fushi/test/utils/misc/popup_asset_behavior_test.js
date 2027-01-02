const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const dictMediaPath = path.resolve(__dirname, '../../../assets/popup/dict-media.js');
const popupPath = path.resolve(__dirname, '../../../assets/popup/popup.js');
const popupCssPath = path.resolve(__dirname, '../../../assets/popup/popup.css');
const selectionPath = path.resolve(__dirname, '../../../assets/popup/selection.js');

class FakeClassList {
  constructor(element) {
    this.element = element;
    this.values = new Set();
  }

  // BUG-1064: className and classList must stay ONE set, as in a real DOM.
  // el() assigns `className` directly, so a later classList.add() used to
  // rewrite className from the (still empty) Set and DROP the original classes
  // — e.g. the hint bubble created as `inline-hint` became just `visible` on
  // fade-in, and any querySelector('.inline-hint') then missed it. Absorbing
  // className before every mutation keeps both views in sync.
  _absorb() {
    for (const name of (this.element.className || '').split(/\s+/)) {
      if (name) this.values.add(name);
    }
  }

  add(...names) {
    this._absorb();
    for (const name of names) {
      this.values.add(name);
    }
    this.element.className = [...this.values].join(' ');
  }

  contains(name) {
    this._absorb();
    return this.values.has(name);
  }

  remove(name) {
    this._absorb();
    this.values.delete(name);
    this.element.className = [...this.values].join(' ');
  }

  // Standard DOMTokenList.toggle(name, force?): force===true adds, force===false
  // removes, omitted flips. popup.js setMineState toggles 'open-anki-hidden' on
  // the open-anki button via the two-arg force form (TODO-1360).
  toggle(name, force) {
    const shouldHave = force === undefined ? !this.values.has(name) : !!force;
    if (shouldHave) {
      this.add(name);
    } else {
      this.remove(name);
    }
    return shouldHave;
  }
}

class FakeStyle {
  constructor() {
    this.priorities = new Map();
  }

  setProperty(name, value, priority = '') {
    this[name] = String(value);
    this.priorities.set(name, String(priority));
  }

  getPropertyValue(name) {
    return typeof this[name] === 'string' ? this[name] : '';
  }

  removeProperty(name) {
    const old = this.getPropertyValue(name);
    delete this[name];
    this.priorities.delete(name);
    return old;
  }

  getPropertyPriority(name) {
    return this.priorities.get(name) ?? '';
  }
}

class FakeElement {
  constructor(tagName) {
    this.tagName = tagName.toUpperCase();
    this.nodeType = 1;
    this.children = [];
    // 显式 push 进来的非元素节点（见文件里 createTextNode 那处）。
    this._extraNodes = [];
    this.dataset = {};
    this.style = new FakeStyle();
    this.attributes = {};
    this.className = '';
    this.classList = new FakeClassList(this);
    this.listeners = {};
    this.parentElement = null;
    this.parentNode = null;
    this.textContent = '';
    this.src = '';
    this.alt = '';
    // Pre-declared so el()'s `key in element` check routes these as real
    // properties (a callable handler / boolean), not stringified attributes.
    this.onclick = null;
    this.onpointerdown = null;
    this.ontouchstart = null;
    this.disabled = false;
  }

  // 照真 DOM：读 = 自身文字 + 子元素文字；写 = 换掉全部子节点（制卡方案按钮每次重画
  // 「+名字」都先写 textContent 再挂名字块，BUG-6360）。
  get textContent() {
    return this._ownText + this.children.map((child) => child.textContent ?? '').join('');
  }

  set textContent(value) {
    this.children = [];
    this._extraNodes = [];
    this._ownText = String(value);
  }

  get innerHTML() {
    if (this.children.length === 0) {
      return this.textContent;
    }
    return this.children.map((child) => child.innerHTML ?? child.textContent ?? '').join('');
  }

  set innerHTML(value) {
    // 真 DOM 里清空内容会把旧子节点摘出文档（renderPopup 换词时的 `container.innerHTML
    // = ''`）；BUG-3652 续的 reportMineFailure 靠 isConnected 识别这一刻。
    for (const child of this.children) {
      child._detached = true;
      child.parentElement = null;
      child.parentNode = null;
    }
    this.children = [];
    this._extraNodes = [];
    this.textContent = String(value);
  }

  // BUG-3652 续：真 DOM 的 Node.isConnected。本桩里没挂进 document 的独立元素（测试
  // 直接 createEntryHeader 出来的那棵）按「已渲染在页面上」算——那正是这些测试要模拟的
  // 状态；只有被 remove() / 祖先 innerHTML 清空摘掉的节点才是 false。
  get isConnected() {
    for (let node = this; node; node = node.parentNode) {
      if (node._detached) return false;
    }
    return true;
  }

  /// 真 DOM 里 `<a>言語</a>` 的 childNodes 是**一个文本节点**；本桩的 textContent
  /// 是直接赋值、不建文本节点，直接返回 children 会是空数组，于是
  /// linkVisibleBaseText（BUG-2456，取基字跳过振假名）一个字也收不到、query 为空、
  /// onLinkClick 根本不发。没有任何子节点时就地包一个文本节点还原真形状。
  get childNodes() {
    if (this.children.length || this._extraNodes.length) {
      return [...this.children, ...this._extraNodes];
    }
    const text = this.textContent;
    return text ? [{ nodeType: 3, textContent: text }] : [];
  }

  appendChild(child) {
    this.children.push(child);
    child.parentElement = this;
    child.parentNode = this;
    return child;
  }

  // 「调整句子音频」面板把波形 / 试听按钮插在动作行之前（openCrossAppAudioPanel）。
  insertBefore(child, reference) {
    const at = reference ? this.children.indexOf(reference) : -1;
    if (at < 0) return this.appendChild(child);
    this.children.splice(at, 0, child);
    child.parentElement = this;
    child.parentNode = this;
    return child;
  }

  append(...children) {
    for (const child of children) {
      // 真 DOM 的 append 接受字符串（建文本节点）；注音 <ruby> 的读音片段就是这么塞的。
      if (typeof child === 'string') {
        const text = new FakeElement('#text');
        text.textContent = child;
        this.appendChild(text);
        continue;
      }
      this.appendChild(child);
    }
  }

  // BUG-1064: the in-page mined-card action panel detaches itself on close and
  // focuses its default action, so the stand-in needs both.
  remove() {
    const parent = this.parentElement;
    if (!parent) return;
    const at = parent.children.indexOf(this);
    if (at >= 0) parent.children.splice(at, 1);
    this._detached = true;
    this.parentElement = null;
    this.parentNode = null;
  }

  blur() {}

  focus() {
    this.focused = true;
  }

  setAttribute(name, value) {
    this.attributes[name] = String(value);
  }

  hasAttribute(name) {
    return Object.prototype.hasOwnProperty.call(this.attributes, name);
  }

  // BUG-1666: rewriteExportedGlossaryAnchors 走导出制卡路径，读/删锚点的 href。
  // 真 DOM 上 getAttribute 缺属性时返回 null（不是 undefined），照此实现。
  getAttribute(name) {
    return Object.prototype.hasOwnProperty.call(this.attributes, name)
      ? this.attributes[name]
      : null;
  }

  removeAttribute(name) {
    delete this.attributes[name];
  }

  // BUG-2627：`fushiPopupMineEntryByIndex` 用的是真 DOM 的 `el.click()`（而不是直接
  // 调 onclick）——生产代码借它复用按钮自己的全部制卡/查重/覆写逻辑。真 DOM 上
  // disabled 的按钮点了不派发 activation，照此实现。
  click() {
    if (this.disabled) {
      return undefined;
    }
    return typeof this.onclick === 'function' ? this.onclick() : undefined;
  }

  addEventListener(type, handler) {
    if (!this.listeners[type]) {
      this.listeners[type] = [];
    }
    this.listeners[type].push(handler);
  }

  dispatchEvent(event) {
    for (const handler of this.listeners[event.type] ?? []) {
      handler(event);
    }
  }

  remove() {
    if (!this.parentElement) {
      return;
    }
    const parent = this.parentElement;
    const siblings = parent.children;
    const index = siblings.indexOf(this);
    if (index >= 0) {
      siblings.splice(index, 1);
    }
    this._detached = true;
    this.parentElement = null;
    this.parentNode = null;
  }

  getBoundingClientRect() {
    // TODO-859: tests inject _rect to model a real rendered image's pixel box so
    // the image hit-test (pointHitsRenderedImagePixels) can be exercised.
    return this._rect ?? {left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0};
  }

  querySelector(selector) {
    // Minimal selector support exercised by TODO-859 image hit-test: 'tag',
    // '.class', or 'tag.class' (e.g. 'img.gloss-image' / 'canvas').
    const parsed = selector.match(/^([a-zA-Z]+)?(?:\.([\w-]+))?$/);
    if (!parsed || (!parsed[1] && !parsed[2])) {
      return null;
    }
    const wantTag = parsed[1] ? parsed[1].toUpperCase() : null;
    const wantClass = parsed[2] || null;
    const matches = (el) =>
      (wantTag === null || el.tagName === wantTag) &&
      (wantClass === null || (!!el.classList && el.classList.contains(wantClass)));
    const visit = (el) => {
      for (const child of el.children ?? []) {
        if (matches(child)) {
          return child;
        }
        const found = visit(child);
        if (found) {
          return found;
        }
      }
      return null;
    };
    return visit(this);
  }

  // BUG-1666: 与 querySelector 同一套最小选择器语法，另加「属性存在」判据，
  // 因为 rewriteExportedGlossaryAnchors 用的是 'a[href]'。真 DOM 返回 NodeList，
  // 生产代码只对它 .forEach，所以这里返回数组即可。
  querySelectorAll(selector) {
    // 选择器列表（`.mine-button, .mine-scheme-button`，拍板台 b1JDe8McbS）：各段并集，按 DOM 序。
    if (selector.includes(',')) {
      const groups = selector.split(',').map((part) => new Set(this.querySelectorAll(part.trim())));
      const union = [];
      const walk = (el) => {
        for (const child of el.children ?? []) {
          if (groups.some((group) => group.has(child))) union.push(child);
          walk(child);
        }
      };
      walk(this);
      return union;
    }
    // BUG-2627：`fushiPopupMineEntryByIndex` 按 `:scope > .entry` 取**直接子节点**的
    // DOM 序——那正是「调整上下文」按钮记下 entryIndex 时用的同一套索引。深度遍历
    // 会把嵌套节点也算进来，索引就和生产不同源了，故单独一条直接子节点分支。
    const scoped = selector.match(/^:scope\s*>\s*(.+)$/);
    if (scoped) {
      const inner = scoped[1].trim();
      const p = inner.match(/^([a-zA-Z]+)?(?:\.([\w-]+))?$/);
      if (!p || (!p[1] && !p[2])) {
        return [];
      }
      const tag = p[1] ? p[1].toUpperCase() : null;
      const cls = p[2] || null;
      return (this.children ?? []).filter(
        (el) =>
          (tag === null || el.tagName === tag) &&
          (cls === null || (!!el.classList && el.classList.contains(cls))));
    }
    const parsed = selector.match(/^([a-zA-Z]+)?(?:\.([\w-]+))?(?:\[([\w-]+)\])?$/);
    if (!parsed || (!parsed[1] && !parsed[2] && !parsed[3])) {
      return [];
    }
    const wantTag = parsed[1] ? parsed[1].toUpperCase() : null;
    const wantClass = parsed[2] || null;
    const wantAttr = parsed[3] || null;
    const matches = (el) =>
      (wantTag === null || el.tagName === wantTag) &&
      (wantClass === null || (!!el.classList && el.classList.contains(wantClass))) &&
      (wantAttr === null ||
        (typeof el.hasAttribute === 'function' && el.hasAttribute(wantAttr)));
    const found = [];
    const visit = (el) => {
      for (const child of el.children ?? []) {
        if (matches(child)) {
          found.push(child);
        }
        visit(child);
      }
    };
    visit(this);
    return found;
  }

  closest(selector) {
    // 逗号列表；每段是「祖先 后代」的简单 `tag.class.class` 序列。
    const parts = selector.split(',').map((s) => s.trim().split(/\s+/));
    if (parts.some((p) => p.some((s) => !/^[a-z]*(\.[\w-]+)*$/.test(s)))) {
      return null;
    }
    const hit = (el, s) => {
      const [tag, ...classes] = s.split('.');
      return (!tag || el.tagName === tag.toUpperCase()) && classes.every((c) => el.classList?.contains(c));
    };
    const matches = (el, p) => {
      if (!hit(el, p[p.length - 1])) return false;
      let i = p.length - 2;
      for (let up = el.parentElement; up && i >= 0; up = up.parentElement) if (hit(up, p[i])) i--;
      return i < 0;
    };
    let element = this;
    while (element) {
      if (parts.some((p) => matches(element, p))) {
        return element;
      }
      element = element.parentElement;
    }
    return null;
  }
}

function createPopupContext() {
  const listeners = {};
  const timers = new Map();
  let nextTimerId = 1;

  const textNode = {
    nodeType: 3,
    textContent: '辞書名',
    parentElement: new FakeElement('span'),
  };
  textNode.parentElement.classList.add('dict-name');
  textNode.parentElement._extraNodes.push(textNode);
  let caretStartContainer = textNode;

  const selection = {
    text: '',
    removeAllRanges() {
      this.text = '';
    },
    addRange(range) {
      this.text = range.node.textContent.slice(range.start, range.end);
    },
    toString() {
      return this.text;
    },
    get isCollapsed() {
      return this.text === '';
    },
  };

  const document = {
    body: new FakeElement('body'),
    // BUG-1064: the in-page action panel marks <html> while it is open (popup.css
    // gives the document a minimum height so the app-external window grows enough
    // to show it), so the stand-in document needs a real documentElement.
    documentElement: new FakeElement('html'),
    createElement(tagName) {
      return new FakeElement(tagName);
    },
    createTextNode(text) {
      return {
        nodeType: 3,
        textContent: String(text),
        parentElement: null,
        parentNode: null,
      };
    },
    createRange() {
      return {
        node: null,
        start: 0,
        end: 0,
        setStart(node, offset) {
          this.node = node;
          this.start = offset;
        },
        setEnd(node, offset) {
          this.node = node;
          this.end = offset;
        },
      };
    },
    caretRangeFromPoint() {
      return {
        startContainer: caretStartContainer,
        startOffset: 0,
      };
    },
    addEventListener(type, handler) {
      if (!listeners[type]) {
        listeners[type] = [];
      }
      listeners[type].push(handler);
    },
    // BUG-1064: the action panel installs a capture-phase Esc handler and removes
    // it on close; without a real removeEventListener the panel would leak one
    // handler per open in the harness (and mask a real leak in the product).
    removeEventListener(type, handler) {
      const bucket = listeners[type];
      if (!bucket) return;
      const at = bucket.indexOf(handler);
      if (at >= 0) bucket.splice(at, 1);
    },
    querySelector(selector) {
      if (!selector.startsWith('.')) {
        return null;
      }
      const className = selector.slice(1);
      const visit = (element) => {
        if (
          element.classList?.contains(className) ||
          element.className.split(/\s+/).includes(className)
        ) {
          return element;
        }
        for (const child of element.children ?? []) {
          const found = visit(child);
          if (found) {
            return found;
          }
        }
        return null;
      };
      return visit(this.body);
    },
  };

  const context = {
    console,
    document,
    event: null,
    Image: class {
      addEventListener() {}
      set src(value) {
        this._src = value;
      }
    },
    // ELEMENT_NODE 不能少：linkVisibleBaseText（BUG-2456）用
    // `node.nodeType !== Node.ELEMENT_NODE` 提前 return，缺常量时 `1 !== undefined`
    // 恒成立 → 遍历首行就退出、**静默返回空串**（不抛错），表现为「点交叉引用
    // 不发 onLinkClick」这种看不出因果的红。
    Node: {TEXT_NODE: 3, ELEMENT_NODE: 1},
    // BUG-1064: the in-page hint bubble (showInlineHint) fades in on the next
    // frame; without a rAF stand-in the hint path would throw ReferenceError.
    // Runs the callback synchronously — tests assert on the resulting DOM, not
    // on frame timing.
    requestAnimationFrame: (callback) => {
      callback(0);
      return 1;
    },
    window: {
      devicePixelRatio: 1,
      innerWidth: 360,
      innerHeight: 640,
      // 制卡提交标识（beginMineSubmission）取自它；真实 WebView 都有。
      crypto: {
        getRandomValues(bytes) {
          for (let i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256);
          return bytes;
        },
      },
      getSelection() {
        return selection;
      },
      flutter_inappwebview: {
        callHandler() {
          return Promise.resolve(true);
        },
      },
    },
    getComputedStyle() {
      return {fontSize: '15px'};
    },
    setTimeout(callback, delay) {
      const id = nextTimerId++;
      timers.set(id, {callback, delay, cleared: false});
      return id;
    },
    clearTimeout(id) {
      const timer = timers.get(id);
      if (timer) {
        timer.cleared = true;
      }
    },
  };
  context.globalThis = context;
  context.window.window = context.window;
  context.__listeners = listeners;
  context.__timers = timers;
  context.__textTarget = textNode.parentElement;
  context.__setCaretStartContainer = (node) => {
    caretStartContainer = node;
  };
  return context;
}

function loadPopup(configureContext) {
  const context = createPopupContext();
  configureContext?.(context);
  vm.runInNewContext(fs.readFileSync(dictMediaPath, 'utf8'), context, {
    filename: dictMediaPath,
  });
  vm.runInNewContext(fs.readFileSync(popupPath, 'utf8'), context, {
    filename: popupPath,
  });
  return context;
}

function testRealmReuseCancelsStaleMasonryPresentation() {
  const queuedFrames = [];
  const cancelledFrames = [];
  const bridgeCalls = [];
  let observerDisconnects = 0;
  const context = loadPopup((value) => {
    value.requestAnimationFrame = (callback) => {
      queuedFrames.push(callback);
      return queuedFrames.length;
    };
    value.cancelAnimationFrame = (id) => cancelledFrames.push(id);
    value.ResizeObserver = class {
      observe() {}
      disconnect() { observerDisconnects += 1; }
    };
    value.document.getElementById = () => null;
    value.window.flutter_inappwebview.callHandler = (handler, ...args) => {
      bridgeCalls.push({handler, args});
      return Promise.resolve(true);
    };
  });

  context.window.fushiRelayoutDictionaries();
  assert.equal(queuedFrames.length, 1,
    'masonry relayout queues one presentation callback');
  const staleMasonry = queuedFrames[0];
  const generationBeforeReuse = context.window._renderGeneration;
  context.window.__fushiPrepareRealmForReuse();
  assert.ok(context.window._renderGeneration > generationBeforeReuse,
    'realm reuse retires callbacks from the previous logical card');
  assert.deepEqual(cancelledFrames, [1],
    'realm reuse cancels the pending masonry frame');
  assert.equal(observerDisconnects, 1,
    'realm reuse disconnects the previous card ResizeObserver');

  // A browser may still deliver a callback that was already dequeued when it
  // was cancelled. Its captured generation must suppress both layout and the
  // popupRendered height signal, otherwise the host can reveal the replacement
  // child before its own content/geometry is ready.
  staleMasonry(0);
  assert.equal(
    bridgeCalls.filter((call) => call.handler === 'popupRendered').length,
    0,
    'stale masonry callback cannot publish popupRendered for the rebound realm',
  );
}

testRealmReuseCancelsStaleMasonryPresentation();

function testEmSizedWideImagesUseHorizontalScrollWrapper() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      path: 'img/wide.png',
      width: 100,
      height: 10,
      sizeUnits: 'em',
    },
    'test-dict',
    false,
  );

  assert.equal(node.className, 'gloss-image-scroll');
  assert.equal(node.children[0].className, 'gloss-image-link');
  assert.equal(node.children[0].style.maxWidth, 'none');
  assert.equal(node.children[0].children[0].style.width, '100em');
  assert.equal(node.children[0].children[0].style.maxWidth, 'none');
}

// TODO-350: Sanseido (三省堂国語辞典) marks pitch accent as a small inline SVG
// embedded in the term_bank structured content — `{tag:'img', width:0.5,
// height:1.0, sizeUnits:'em', path:'sankoku8/svg-accent/アクセント.svg'}` — NOT as
// Yomitan pitch term_meta. createDefinitionImage routes every em-sized image
// through the gloss-image-scroll wrapper (added in 290b42feb for very wide em
// images like 100em×10em). The wrapper must stay inline so the 0.5em accent mark
// stays on the same line as the kana it annotates; a block wrapper bumped it onto
// its own line and detached the accent from the reading ("音調显示有问题",
// hoshi-android renders it inline because upstream Yomitan has no scroll wrapper).
// The inline-block + overflow-x:auto fix (in popup.css) lets layout decide whether
// scrolling is needed from real geometry, so wide images still scroll while the
// narrow accent mark collapses to its content width and stays inline.
function testSanseidoEmAccentImageStaysInlineAndPointsAtDictionaryMedia() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      tag: 'img',
      width: 0.5,
      height: 1.0,
      sizeUnits: 'em',
      appearance: 'auto',
      background: false,
      collapsible: false,
      collapsed: false,
      path: 'sankoku8/svg-accent/アクセント.svg',
    },
    '三省堂国語辞典　第八版',
    false,
  );

  // The em path still wraps for the wide-image scroll case…
  assert.equal(node.className, 'gloss-image-scroll');
  const link = node.children[0];
  assert.equal(link.className, 'gloss-image-link');
  const container = link.children[0];
  // …but the accent mark keeps its own 0.5em width (not stretched to a block row).
  assert.equal(container.style.width, '0.5em');
  // SVG aspect ratio is preserved (height 1.0 / width 0.5 = 200%).
  assert.equal(container.children[0].style.paddingTop, '200%');
  // The accent SVG resolves to the dictionary media scheme with its CJK path
  // percent-encoded (regression for the embedded-SVG accent never loading).
  const img = container.children[3];
  assert.equal(img.className, 'gloss-image');
  assert.equal(
    img.src,
    'image://?dictionary=%E4%B8%89%E7%9C%81%E5%A0%82%E5%9B%BD%E8%AA%9E%E8%BE%9E' +
      '%E5%85%B8%E3%80%80%E7%AC%AC%E5%85%AB%E7%89%88&path=sankoku8%2Fsvg-accent' +
      '%2F%E3%82%A2%E3%82%AF%E3%82%BB%E3%83%B3%E3%83%88.svg',
  );
}

// CSS guard: the gloss-image-scroll wrapper must be inline-block so an em-sized
// accent mark stays in the kana's inline flow. A bare div (display:block) detaches
// the Sanseido pitch accent from its reading (TODO-350).
function testGlossImageScrollWrapperIsInline() {
  const css = fs.readFileSync(popupCssPath, 'utf8');
  const ruleMatch = css.match(/\.gloss-image-scroll\s*\{([^}]*)\}/);
  assert.ok(ruleMatch, '.gloss-image-scroll rule must exist in popup.css');
  const body = ruleMatch[1];
  assert.ok(
    /display\s*:\s*inline-block\s*;/.test(body),
    '.gloss-image-scroll must be inline-block so small em images stay inline; got: ' +
      body.trim(),
  );
  assert.ok(
    /overflow-x\s*:\s*auto\s*;/.test(body),
    '.gloss-image-scroll must keep overflow-x:auto for wide em images',
  );
}

function testLargeRasterImagesMarkedAsEmUseNaturalWidthAfterLoad() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      path: 'img/d93ed9600ba7717bd75cd68f5d35760c.png',
      width: 100,
      height: 10,
      sizeUnits: 'em',
    },
    'test-dict',
    false,
  );

  assert.equal(node.className, 'gloss-image-scroll');

  const link = node.children[0];
  const container = link.children[0];
  const sizer = container.children[0];
  const img = container.children[3];

  img.naturalWidth = 230;
  img.naturalHeight = 246;
  img.listeners.load[0]();

  assert.equal(container.style.width, '230px');
  assert.equal(link.dataset.sizeUnits, undefined);
  assert.equal(sizer.style.paddingTop, `${(246 / 230) * 100}%`);
}

function testExplicitContentImageDimensionsDefaultToPixelUnits() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      path: 'img/wide-default-units.png',
      width: 100,
      height: 10,
    },
    'test-dict',
    false,
  );

  assert.equal(node.className, 'gloss-image-link');
  assert.equal(node.dataset.sizeUnits, undefined);
  assert.equal(node.children[0].style.width, '100px');
}

// BUG-803: Meikyo's structured-content CSS assigns `width: 15em !important`
// and `margin-inline-end: 2em` to a dimensionless SVG gaiji container. The
// renderer identifies that image as an inline glyph, so both layout dimensions
// must stay renderer-owned or the following antonym link is pushed right.
function testDimensionlessGaijiSvgLocksItsInlineMetrics() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      tag: 'img',
      path: 'gaiji/対義語.svg',
      background: false,
      collapsed: false,
      collapsible: false,
      data: {
        img: '',
        gaiji: '',
        class: 'gaiji',
        alt: '［対義語］',
        src: 'gaiji/対義語.svg',
      },
    },
    '明鏡国語辞典 第三版',
    false,
  );

  const container = node.children[0];
  assert.equal(container.style.width, 'auto');
  assert.equal(
    container.style.getPropertyPriority('width'),
    'important',
    'inline gaiji width must outrank dictionary CSS such as width:15em!important',
  );
  assert.equal(
    container.style['margin-inline-end'],
    '0',
    'inline gaiji must neutralize dictionary spacing such as margin-inline-end:2em',
  );
  assert.equal(
    container.style.getPropertyPriority('margin-inline-end'),
    'important',
    'inline gaiji spacing must remain renderer-owned',
  );
}

function testPixelImagesWithBadDeclaredAspectUseNaturalWidthAfterLoad() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      path: 'img/d93ed9600ba7717bd75cd68f5d35760c.png',
      width: 100,
      height: 10,
    },
    'test-dict',
    false,
  );
  const container = node.children[0];
  const sizer = container.children[0];
  const img = container.children[3];

  img.naturalWidth = 230;
  img.naturalHeight = 246;
  img.listeners.load[0]();

  assert.equal(container.style.width, '230px');
  assert.equal(sizer.style.paddingTop, `${(246 / 230) * 100}%`);
}

function testTappingDefinitionImageOpensLightbox() {
  const context = loadPopup();
  const node = context.createDefinitionImage(
    {
      path: 'img/d93ed9600ba7717bd75cd68f5d35760c.png',
      width: 100,
      height: 10,
      data: {alt: 'test image'},
    },
    'test-dict',
    false,
  );
  context.document.body.appendChild(node);

  node.dispatchEvent({
    type: 'click',
    preventDefault() {
      this.defaultPrevented = true;
    },
    stopPropagation() {
      this.propagationStopped = true;
    },
  });

  const lightbox = context.document.body.children.find(
    (child) => child.className === 'dict-image-lightbox',
  );

  assert.ok(lightbox, 'image lightbox was not opened');
  assert.equal(lightbox.children[0].tagName, 'IMG');
  assert.equal(lightbox.children[0].src, 'image://?dictionary=test-dict&path=img%2Fd93ed9600ba7717bd75cd68f5d35760c.png');
  assert.equal(lightbox.children[0].alt, 'test image');

  lightbox.dispatchEvent({type: 'click'});
  assert.equal(
    context.document.body.children.some(
      (child) => child.className === 'dict-image-lightbox',
    ),
    false,
  );
}

// ── TODO-859 方案1: document-level tap routing on the parent popup ──────────
// The popup's document 'click' handler decides, for every tap that is NOT on a
// button/audio/summary, whether to (a) select a word, (b) keep the layer, or
// (c) ask Flutter to close descendant popups (tapOutside). Before TODO-859 the
// handler used a BLACKLIST (.entry-header / .entry-tags / .glossary-group /
// .category-section) so taps in entry-card whitespace OUTSIDE those selectors
// were a dead zone: neither selecting nor closing — the user reported tapping
// the dictionary body did not close the child popup.
// 方案1 replaces it with a POSITIVE predicate: a tap anywhere inside a card root
// (.entry / .kanji-card) keeps the layer; only a tap on pure popup background
// fires tapOutside.

function fireDocumentClick(
    context, target, clientX = 50, clientY = 50, {hasChild = false} = {}) {
  const handler = context.__listeners.click[0];
  // TODO-869：宿主据 `index < entries.length - 1` 注入 window.__hasChildPopup。
  context.window.__hasChildPopup = hasChild;
  let tapOutsideCalls = 0;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'tapOutside') {
      tapOutsideCalls += 1;
    }
    return Promise.resolve(true);
  };
  let selectCalls = 0;
  context.window.fushiSelection = {
    selectText() {
      selectCalls += 1;
    },
  };
  // A real mousedown lands at the same spot first (no drag), matching production.
  const mousedown = context.__listeners.mousedown[0];
  mousedown({clientX, clientY});
  handler({target, clientX, clientY});
  return {tapOutsideCalls, selectCalls};
}

// Build: body > .entry (card root) > .glossary-content (definition text body).
function buildEntryCardDom(context) {
  const entry = new FakeElement('div');
  entry.classList.add('entry');
  const glossary = new FakeElement('div');
  glossary.classList.add('glossary-content');
  // A bare gap node inside .entry but outside .glossary-content / known selectors:
  // this is the old dead zone (li margin / category-body padding / the
  // single-content wrapper that carries no class).
  const cardGap = new FakeElement('div');
  context.document.body.appendChild(entry);
  entry.appendChild(glossary);
  entry.appendChild(cardGap);
  return {entry, glossary, cardGap};
}

function testExtensionPopupHandlesNestedLookupBeforeHostPageBubbling() {
  const context = loadPopup((value) => {
    value.chrome = { runtime: { id: 'extension-test' } };
  });
  assert.equal(context.__listeners.click, undefined,
    'extension lookup must not wait for document bubbling behind player listeners');
  const root = new FakeElement('shadow-root');
  root.host = new FakeElement('div');
  context.window.__fushiRoot = root;
  context.window.__fushiBindPopupInteractions(root);
  context.window.__fushiBindPopupInteractions(root);
  assert.equal(root.listeners.click.length, 1, 'rebinding must not duplicate lookups');
  const {glossary} = buildEntryCardDom(context);
  root.appendChild(glossary);
  const selected = [];
  const bridgeCalls = [];
  context.window.fushiSelection = { selectText: (...args) => selected.push(args) };
  context.window.flutter_inappwebview.callHandler = (...args) => {
    bridgeCalls.push(args);
    return Promise.resolve(null);
  };
  let hostPlayerClicks = 0;
  context.document.addEventListener('click', () => { hostPlayerClicks++; });
  function bubble(type, target, extra = {}) {
    const event = {
      target, clientX: 50, clientY: 50, ...extra,
      composedPath: () => [target, glossary, root, root.host, context.document],
      stopPropagation() { this.stopped = true; },
      preventDefault() { this.prevented = true; },
    };
    for (const handler of root.listeners[type]) handler(event);
    if (!event.stopped) {
      for (const handler of context.__listeners[type] || []) handler(event);
    }
    return event;
  }
  bubble('mousedown', glossary);
  bubble('click', glossary);
  assert.deepEqual(selected, [[50, 50, 400]], 'definition click still selects a nested word');
  bubble('mousemove', glossary, { shiftKey: true });
  assert.equal(selected.length, 2, 'Shift lookup must also remain inside the popup');
  const anchor = new FakeElement('a');
  anchor.setAttribute('href', 'entry://計画');
  anchor.textContent = '計画';
  anchor.closest = function(selector) {
    if (selector === 'a[href]') return this;
    return FakeElement.prototype.closest.call(this, selector);
  };
  glossary.appendChild(anchor);
  const linkEvent = bubble('click', anchor);
  assert.ok(linkEvent.prevented, 'dictionary reference must not navigate the page');
  assert.equal(bridgeCalls[0][0], 'onLinkClick');
  assert.equal(bridgeCalls[0][1], '計画');
  assert.equal(hostPlayerClicks, 0, 'nested lookup must not resume the host player');
  assert.ok(!bridgeCalls.some(([name]) => name === 'tapOutside'),
    'nested text and cross-reference clicks must not dismiss the popup');
  const reopened = new FakeElement('shadow-root');
  reopened.host = new FakeElement('div');
  context.window.__fushiRoot = reopened;
  context.window.__fushiBindPopupInteractions(reopened);
  assert.equal(reopened.listeners.click.length, 1,
    'a recreated popup root must receive fresh delegated handlers');
  let stopped = false;
  reopened.listeners.click[0]({
    target: glossary, clientX: 50, clientY: 50,
    composedPath: () => [glossary, reopened, reopened.host, context.document],
    stopPropagation() { stopped = true; },
  });
  assert.ok(stopped);
  assert.equal(selected.length, 3, 'nested selection still works after reopening');
}

testExtensionPopupHandlesNestedLookupBeforeHostPageBubbling();

function testExtensionBindsRootCreatedBeforePopupScript() {
  const root = new FakeElement('shadow-root');
  root.host = new FakeElement('div');
  const context = loadPopup((value) => {
    value.chrome = { runtime: { id: 'extension-test' } };
    value.window.__fushiRoot = root;
  });
  assert.equal(root.listeners.click.length, 1,
    'side panel creates its root before loading the shared popup script');
  assert.equal(context.__listeners.click, undefined);
  context.window.__fushiBindPopupInteractions(root);
  assert.equal(root.listeners.click.length, 1);
}

testExtensionBindsRootCreatedBeforePopupScript();

// (1) Tapping the definition TEXT body still routes to word selection.
function testTapOnGlossaryTextSelectsWord() {
  const context = loadPopup();
  const {glossary} = buildEntryCardDom(context);
  const result = fireDocumentClick(context, glossary);
  assert.equal(result.selectCalls, 1, 'tapping .glossary-content text must select a word');
  assert.equal(result.tapOutsideCalls, 0, 'selecting a word must not close descendants');
}

// (2) Tapping entry-card WHITESPACE (the old dead zone) keeps the layer: it must
// NOT fire tapOutside (方案1 preserves the layer when inside a card root).
function testTapOnEntryCardWhitespaceKeepsLayer() {
  const context = loadPopup();
  const {cardGap} = buildEntryCardDom(context);
  const result = fireDocumentClick(context, cardGap);
  assert.equal(result.tapOutsideCalls, 0,
    'tapping entry-card whitespace must NOT fire tapOutside (no dead zone, layer kept)');
  assert.equal(result.selectCalls, 0,
    'card whitespace is not text: no selection, just a no-op that keeps the layer');
}

// (3) Tapping PURE popup background (outside every card root) fires tapOutside
// so Flutter closes the descendant child popups (方案1 close path).
function testTapOnPopupBackgroundFiresTapOutside() {
  const context = loadPopup();
  buildEntryCardDom(context);
  const background = new FakeElement('div');
  context.document.body.appendChild(background);
  const result = fireDocumentClick(context, background);
  assert.equal(result.tapOutsideCalls, 1,
    'tapping pure popup background must fire tapOutside to close child popups');
  assert.equal(result.selectCalls, 0, 'background is not text: no selection');
}

// (4) Tapping inside a kanji card also keeps the layer. In production a
// .kanji-card is always wrapped by .kanji-card-section (buildKanjiCards), so the
// DOM here mirrors that: body > .kanji-card-section > .kanji-card > kanjiGap.
function testTapInsideKanjiCardKeepsLayer() {
  const context = loadPopup();
  const section = new FakeElement('div');
  section.classList.add('kanji-card-section');
  const kanjiCard = new FakeElement('div');
  kanjiCard.classList.add('kanji-card');
  const kanjiGap = new FakeElement('div');
  context.document.body.appendChild(section);
  section.appendChild(kanjiCard);
  kanjiCard.appendChild(kanjiGap);
  const result = fireDocumentClick(context, kanjiGap);
  assert.equal(result.tapOutsideCalls, 0,
    'tapping inside a .kanji-card must NOT fire tapOutside (layer kept)');
}

// (5) TODO-859 NON-author follow-up: the kanji card ROOT is .kanji-card-section
// (buildKanjiCards), not .kanji-card (a child). Multi-kanji results have a 4px
// gap between cards plus the section's own top/bottom margin. Those whitespace
// pixels live inside .kanji-card-section but OUTSIDE every .kanji-card, so a
// .kanji-card-only predicate misses them -> tapOutside fires -> the dead zone
// reappears for kanji cards. The fix keys the predicate off .kanji-card-section.
// DOM: body > .kanji-card-section > [.kanji-card, sectionGap]. sectionGap is a
// direct child of the section (card-to-card gap / section margin), NOT under
// any .kanji-card.
function testTapInKanjiSectionGapKeepsLayer() {
  const context = loadPopup();
  const section = new FakeElement('div');
  section.classList.add('kanji-card-section');
  const kanjiCard = new FakeElement('div');
  kanjiCard.classList.add('kanji-card');
  // sectionGap sits between cards / in the section margin: inside the section
  // root but outside any .kanji-card. This is the whitespace the old predicate
  // dropped through.
  const sectionGap = new FakeElement('div');
  context.document.body.appendChild(section);
  section.appendChild(kanjiCard);
  section.appendChild(sectionGap);
  const result = fireDocumentClick(context, sectionGap);
  assert.equal(result.tapOutsideCalls, 0,
    'tapping the kanji-card-section gap/margin must NOT fire tapOutside (layer kept)');
}

// (6) Kanji card BODY text (readings / stats values / meanings) is lookup text
// with the same semantics as .glossary-content: tapping it must select a word
// (fushiSelection.selectText → textSelected), not drop into the card-root
// branch that only keeps the layer. DOM mirrors createKanjiReadingRow and
// buildKanjiCards: body > .kanji-card-section > .kanji-card > .kanji-card-row >
// .kanji-card-value, and .kanji-card > .kanji-card-meanings.
function buildKanjiCardBody(context) {
  const section = new FakeElement('div');
  section.classList.add('kanji-card-section');
  const kanjiCard = new FakeElement('div');
  kanjiCard.classList.add('kanji-card');
  const row = new FakeElement('div');
  row.classList.add('kanji-card-row');
  const label = new FakeElement('span');
  label.classList.add('kanji-card-label');
  const value = new FakeElement('span');
  value.classList.add('kanji-card-value');
  const meanings = new FakeElement('div');
  meanings.classList.add('kanji-card-meanings');
  context.document.body.appendChild(section);
  section.appendChild(kanjiCard);
  kanjiCard.appendChild(row);
  row.appendChild(label);
  row.appendChild(value);
  kanjiCard.appendChild(meanings);
  return {label, value, meanings};
}

function testTapOnKanjiCardValueSelectsWord() {
  const context = loadPopup();
  const {value, meanings, label} = buildKanjiCardBody(context);
  for (const node of [value, meanings]) {
    const result = fireDocumentClick(context, node);
    assert.equal(result.selectCalls, 1,
      'tapping kanji card reading/meaning text must call selectText (tap-to-lookup)');
    assert.equal(result.tapOutsideCalls, 0,
      'kanji card body text is inside the card: no tapOutside');
  }
  // The label column ("On", "Kun", ...) is UI chrome, not lookup text.
  const labelResult = fireDocumentClick(context, label);
  assert.equal(labelResult.selectCalls, 0,
    'kanji card label column must not select text');
  assert.equal(labelResult.tapOutsideCalls, 0,
    'kanji card label is still inside the card root: layer kept');
}

function testTapOnKanjiCardValueWithChildFiresTapOutside() {
  const context = loadPopup();
  const {value} = buildKanjiCardBody(context);
  const result = fireDocumentClick(context, value, 50, 50, {hasChild: true});
  assert.equal(result.tapOutsideCalls, 1,
    'with a child popup, tapping kanji card text closes descendants first');
  assert.equal(result.selectCalls, 0,
    'with a child popup, kanji card text must not also select a word');
}

// ── TODO-869：父弹窗有子弹窗时，点卡片本体也得发 tapOutside 关后代层 ───────────
// TODO-859 让点卡片本体留白保留本层（叶子层正确）。但父层有子弹窗时，点卡片区
// （占父弹窗绝大面积）裸 return 关不掉子窗 = 真 bug。宿主据 index<len-1 注入
// window.__hasChildPopup，popup.js 据此在卡片分支也发 tapOutside（仅有子层时）。

// (869-1) 有子弹窗时点 .entry 卡片留白 → 发 tapOutside（关后代）、不选词。
function testEntryWhitespaceWithChildFiresTapOutside() {
  const context = loadPopup();
  const {cardGap} = buildEntryCardDom(context);
  const result = fireDocumentClick(context, cardGap, 50, 50, {hasChild: true});
  assert.equal(result.tapOutsideCalls, 1,
    'parent layer with a child popup: tapping entry-card whitespace must fire tapOutside');
  assert.equal(result.selectCalls, 0,
    'tapping card whitespace must not select a word');
}

// (869-2) 无子弹窗（叶子层）点 .entry 留白 → 不发 tapOutside（859 镜像不回归）。
function testEntryWhitespaceWithoutChildKeepsLayer() {
  const context = loadPopup();
  const {cardGap} = buildEntryCardDom(context);
  const result = fireDocumentClick(context, cardGap, 50, 50, {hasChild: false});
  assert.equal(result.tapOutsideCalls, 0,
    'leaf layer (no child): tapping entry-card whitespace must NOT fire tapOutside (859 kept)');
}

// (869-3) 有子弹窗时点 .kanji-card-section 留白 → 发 tapOutside（kanji 同构）。
function testKanjiSectionWhitespaceWithChildFiresTapOutside() {
  const context = loadPopup();
  const section = new FakeElement('div');
  section.classList.add('kanji-card-section');
  const sectionGap = new FakeElement('div');
  context.document.body.appendChild(section);
  section.appendChild(sectionGap);
  const result = fireDocumentClick(context, sectionGap, 50, 50, {hasChild: true});
  assert.equal(result.tapOutsideCalls, 1,
    'parent layer with a child popup: tapping kanji-section whitespace must fire tapOutside');
}

// (869-4) 无子弹窗时点 .kanji-card-section 留白 → 不发 tapOutside（859 镜像）。
function testKanjiSectionWhitespaceWithoutChildKeepsLayer() {
  const context = loadPopup();
  const section = new FakeElement('div');
  section.classList.add('kanji-card-section');
  const sectionGap = new FakeElement('div');
  context.document.body.appendChild(section);
  section.appendChild(sectionGap);
  const result = fireDocumentClick(context, sectionGap, 50, 50, {hasChild: false});
  assert.equal(result.tapOutsideCalls, 0,
    'leaf layer (no child): tapping kanji-section whitespace must NOT fire tapOutside (859 kept)');
}

// (869-5) 有子弹窗时点 .glossary-content 文字本体（用户说的「词典部分」）必须发
// tapOutside 关后代层，而不是选词——否则点父窗正文子窗永远关不掉（TODO-869 收尾，
// 原始用户症状）。叶子层（hasChild=false，见 testTapOnGlossaryTextSelectsWord）仍选词。
function testGlossaryTextWithChildClosesDescendants() {
  const context = loadPopup();
  const {glossary} = buildEntryCardDom(context);
  const result = fireDocumentClick(context, glossary, 50, 50, {hasChild: true});
  assert.equal(result.tapOutsideCalls, 1,
    'parent layer with a child popup: tapping glossary text must fire tapOutside (close child)');
  assert.equal(result.selectCalls, 0,
    'with a child popup open, tapping the parent glossary text closes the child, not select');
}

// (869-6) 纯背景 body：有/无子弹窗都发 tapOutside（背景分支不受门控影响）。
function testBackgroundFiresTapOutsideRegardlessOfChild() {
  for (const hasChild of [true, false]) {
    const context = loadPopup();
    buildEntryCardDom(context);
    const background = new FakeElement('div');
    context.document.body.appendChild(background);
    const result = fireDocumentClick(context, background, 50, 50, {hasChild});
    assert.equal(result.tapOutsideCalls, 1,
      `tapping pure background must fire tapOutside (hasChild=${hasChild})`);
  }
}

// ── TODO-1189：点收藏 ☆ 永不触发文档 dismiss（词条头那一行的按钮一律早退）─────────
// .audio-button / .mine-button 早退守卫一直有，但 .favorite-button 漏了：父卡片
// （hasChild=true）点收藏 ☆ 会落到 .entry 卡片分支 → 发 tapOutside →
// dismissDescendantsOf(parent) 误关子弹窗（app 内 bug）；app 外覆盖窗里同理会连累
// 整栈。守卫把 .favorite-button 与 audio/mine 同列，点收藏永远 return（不发
// tapOutside、不选词），无论本层是否有子弹窗。现在守卫按「词条头里的按钮」一条覆盖整行。

// 把 target 放进一个 .entry 卡片根内（父层有子弹窗的最坏情形），点收藏按钮本身。
function buildFavoriteButtonInEntry(context) {
  const entry = new FakeElement('div');
  entry.classList.add('entry');
  const header = new FakeElement('div');
  header.classList.add('entry-header');
  const favBtn = new FakeElement('button');
  favBtn.classList.add('favorite-button');
  context.document.body.appendChild(entry);
  entry.appendChild(header);
  header.appendChild(favBtn);
  return {entry, favBtn};
}

// (1189-1) 有子弹窗时点 .favorite-button → 不发 tapOutside、不选词（守卫早退）。
// 若守卫漏了 .favorite-button，收藏按钮在 .entry 内会走卡片分支发 tapOutside，
// 关掉子弹窗——本断言就会红。
function testFavoriteButtonWithChildDoesNotDismiss() {
  const context = loadPopup();
  const {favBtn} = buildFavoriteButtonInEntry(context);
  const result = fireDocumentClick(context, favBtn, 50, 50, {hasChild: true});
  assert.equal(result.tapOutsideCalls, 0,
    'clicking the favorite ☆ must NOT fire tapOutside (guard early-return), even with a child popup open');
  assert.equal(result.selectCalls, 0,
    'clicking the favorite ☆ must NOT select a word');
}

// (1189-2) 无子弹窗（叶子层）点 .favorite-button → 同样早退，不选词/不 dismiss。
function testFavoriteButtonWithoutChildDoesNotDismiss() {
  const context = loadPopup();
  const {favBtn} = buildFavoriteButtonInEntry(context);
  const result = fireDocumentClick(context, favBtn, 50, 50, {hasChild: false});
  assert.equal(result.tapOutsideCalls, 0,
    'leaf layer: clicking the favorite ☆ must NOT fire tapOutside');
  assert.equal(result.selectCalls, 0,
    'leaf layer: clicking the favorite ☆ must NOT select a word');
}

// (1189-3) 回归护栏：audio/mine 早退仍生效（同一条守卫），点它们也不 dismiss。
function testAudioAndMineButtonsStillGuarded() {
  for (const cls of ['audio-button', 'mine-button']) {
    const context = loadPopup();
    const entry = new FakeElement('div');
    entry.classList.add('entry');
    const header = new FakeElement('div');
    header.classList.add('entry-header');
    const btn = new FakeElement('button');
    btn.classList.add(cls);
    context.document.body.appendChild(entry);
    entry.appendChild(header);
    header.appendChild(btn);
    const result = fireDocumentClick(context, btn, 50, 50, {hasChild: true});
    assert.equal(result.tapOutsideCalls, 0,
      `clicking .${cls} must NOT fire tapOutside (guard intact)`);
    assert.equal(result.selectCalls, 0,
      `clicking .${cls} must NOT select a word`);
  }
}

// ── TODO-859 症状B: image lightbox hit-box narrowed to real image pixels ────
// The .gloss-image-link click listener opens the fullscreen lightbox. Its box is
// widened by .gloss-image-container min-width:min(100%,200px) and horizontally
// overflows adjacent text, so a tap on neighbouring text used to flash the black
// lightbox overlay. pointHitsRenderedImagePixels narrows the hit to the rendered
// img.gloss-image rect: a tap on the image pixels opens the lightbox, a tap in
// the container whitespace (outside the pixel rect) does NOT.
function buildPreviewImageNode(context) {
  const node = context.createDefinitionImage(
    {
      path: 'img/d93ed9600ba7717bd75cd68f5d35760c.png',
      width: 100,
      height: 10,
      data: {alt: 'test image'},
    },
    'test-dict',
    false,
  );
  context.document.body.appendChild(node);
  const img = node.querySelector('img.gloss-image');
  assert.ok(img, 'a rendered gloss-image must exist for the hit-test');
  img._rect = {left: 0, top: 0, right: 40, bottom: 40, width: 40, height: 40};
  return node;
}

function dispatchImageClick(node, clientX, clientY) {
  const event = {
    type: 'click',
    clientX,
    clientY,
    preventDefault() {
      this.defaultPrevented = true;
    },
    stopPropagation() {
      this.propagationStopped = true;
    },
  };
  node.dispatchEvent(event);
  return event;
}

function testTapOnImagePixelsOpensLightbox() {
  const context = loadPopup();
  const node = buildPreviewImageNode(context);
  dispatchImageClick(node, 20, 20);
  const lightbox = context.document.body.children.find(
    (child) => child.className === 'dict-image-lightbox',
  );
  assert.ok(lightbox, 'tapping the image pixels must open the lightbox');
}

function testTapInImageContainerWhitespaceDoesNotOpenLightbox() {
  const context = loadPopup();
  const node = buildPreviewImageNode(context);
  // Point (150,20) is in the widened container overflow, beyond the image rect.
  const event = dispatchImageClick(node, 150, 20);
  const lightbox = context.document.body.children.find(
    (child) => child.className === 'dict-image-lightbox',
  );
  assert.equal(lightbox, undefined,
    'tapping the widened container whitespace (outside image pixels) must NOT open the lightbox');
  assert.notEqual(event.defaultPrevented, true,
    'a whitespace tap must not preventDefault: the event keeps bubbling to the tap router');
  assert.notEqual(event.propagationStopped, true,
    'a whitespace tap must not stopPropagation: it falls through to the document handler');
}

function testLongPressTimerSurvivesEarlyTouchEnd() {
  const context = loadPopup();
  const touchStart = context.__listeners.touchstart[0];
  const touchEnd = context.__listeners.touchend[0];

  touchStart({
    touches: [{clientX: 10, clientY: 10}],
    target: context.__textTarget,
  });
  touchEnd({});

  const timer = [...context.__timers.values()].find(
    (entry) => entry.delay === 400,
  );
  assert.ok(timer, 'long press timer was not scheduled');
  assert.equal(timer.cleared, false);
  timer.callback();
  assert.equal(context.window.getSelection().toString(), '辞書名');
}

function testRepeatedTouchStartDoesNotCancelPendingLongPress() {
  const context = loadPopup();
  const touchStart = context.__listeners.touchstart[0];

  touchStart({
    touches: [{clientX: 10, clientY: 10}],
    target: context.__textTarget,
  });
  const firstTimer = [...context.__timers.values()].find(
    (entry) => entry.delay === 400,
  );
  assert.ok(firstTimer, 'first long press timer was not scheduled');

  touchStart({
    touches: [{clientX: 11, clientY: 10}],
    target: context.__textTarget,
  });

  assert.equal(firstTimer.cleared, false);
  firstTimer.callback();
  assert.equal(context.window.getSelection().toString(), '辞書名');
}

function testLongPressFallsBackFromElementToTextNode() {
  const context = loadPopup();
  const touchStart = context.__listeners.touchstart[0];
  context.__setCaretStartContainer(context.__textTarget);

  touchStart({
    touches: [{clientX: 10, clientY: 10}],
    target: context.__textTarget,
  });

  const timer = [...context.__timers.values()].find(
    (entry) => entry.delay === 400,
  );
  assert.ok(timer, 'long press timer was not scheduled');
  timer.callback();
  assert.equal(context.window.getSelection().toString(), '辞書名');
}

function testFrequencyAndPitchSectionsDoNotRenderCrowdedTitles() {
  const context = loadPopup();

  const freq = context.createFrequencySection([
    {dictionary: 'freq-dict', frequencies: [{value: '1'}]},
  ]);
  const pitch = context.createPitchSection([
    {dictionary: 'pitch-dict', pitchPositions: [0]},
  ], 'かな');

  assert.ok(freq, 'frequency section was not rendered');
  assert.ok(pitch, 'pitch section was not rendered');
  assert.equal(freq.children.some((child) => child.className === 'category-title'), false);
  assert.equal(pitch.children.some((child) => child.className === 'category-title'), false);
}

function testStructuredContentTablesUseHorizontalScrollContainer() {
  const context = loadPopup();
  const parent = context.document.createElement('div');

  context.renderStructuredContent(parent, {
    tag: 'table',
    content: [
      {
        tag: 'tr',
        content: [
          {tag: 'td', content: 'left'},
          {tag: 'td', content: 'right'},
        ],
      },
    ],
  }, null, 'test-dict', false);

  assert.equal(parent.children.length, 1);
  assert.equal(parent.children[0].className, 'gloss-sc-table-container');
  assert.equal(parent.children[0].children[0].tagName, 'TABLE');
  assert.equal(parent.children[0].children[0].className, 'gloss-sc-table');
}

// BUG-057: wty-ja-en non-lemma "alt-of" glossaries arrive as an array of
// [term, [tag, ...]] pairs. The generic array path used to flatten each pair
// into bare adjacent text nodes with no spacing, rendering as mojibake
// ("时Hyōgai时alt-of时alternative时kanji"). renderStructuredContent must instead
// emit one structured list item per pair (term + its tag chips).
function testFormOfGlossaryArrayRendersSeparatedTermAndTags() {
  const context = loadPopup();
  const parent = context.document.createElement('div');

  context.renderStructuredContent(
    parent,
    [
      ['时', ['Hyōgai']],
      ['时', ['alt-of']],
      ['时', ['alternative']],
      ['时', ['kanji']],
    ],
    null,
    'wty-ja-en',
    false,
  );

  assert.equal(parent.children.length, 1, 'expected a single wrapping list');
  const list = parent.children[0];
  assert.equal(list.className, 'form-of-list');
  assert.equal(list.children.length, 4, 'expected one item per term/tag pair');

  const first = list.children[0];
  const term = first.children[0];
  assert.equal(term.className, 'form-of-term');
  assert.equal(term.textContent, '时');

  const tagRow = first.children[1];
  assert.ok(
    tagRow.className.split(/\s+/).includes('glossary-tags'),
    'tags should render in a glossary-tags row',
  );
  assert.equal(tagRow.children[0].className, 'glossary-tag');
  assert.equal(tagRow.children[0].textContent, 'Hyōgai');

  // The remaining pairs keep their own term + tag, not a flattened run.
  assert.equal(list.children[1].children[1].children[0].textContent, 'alt-of');
  assert.equal(list.children[3].children[1].children[0].textContent, 'kanji');
}

function testSelectionHighlightReturnsBoundsForPopupPositioning() {
  const source = fs.readFileSync(selectionPath, 'utf8');

  assert.ok(
    source.includes('if (!this.selection?.ranges.length) return null;'),
    'highlightSelection should return null when no ranges exist',
  );
  assert.ok(
    source.includes('bounds.left'),
    'highlightSelection should aggregate range bounds',
  );
  assert.ok(
    source.includes('width: bounds.right - bounds.left'),
    'highlightSelection should return a width from aggregated bounds',
  );
  assert.ok(
    source.includes('height: bounds.bottom - bounds.top'),
    'highlightSelection should return a height from aggregated bounds',
  );
}

async function testMineEntryDoesNotReuseAudioFromPreviousExpression() {
  const context = loadPopup();
  const resolved = [];
  const mined = [];
  context.window.audioSources = ['https://audio.example/?term={term}'];
  context.window.needsAudio = true;
  context.window.lookupEntries = [
    {
      expression: '猫',
      reading: 'ねこ',
      glossaries: [
        {
          dictionary: 'dict',
          content: {tag: 'span', content: 'cat'},
          definitionTags: '',
          termTags: '',
        },
      ],
    },
  ];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'resolveWordAudio') {
      resolved.push(payload);
      return Promise.resolve(`audio://${payload.expression}`);
    }
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve(true);
    }
    return Promise.resolve(true);
  };

  await context.mineEntry('猫', 'ねこ', [], [], [], '猫', 0, '猫');
  context.window.lookupEntries = [
    {
      expression: '犬',
      reading: 'いぬ',
      glossaries: [
        {
          dictionary: 'dict',
          content: {tag: 'span', content: 'dog'},
          definitionTags: '',
          termTags: '',
        },
      ],
    },
  ];
  await context.mineEntry('犬', 'いぬ', [], [], [], '犬', 0, '犬');

  assert.deepEqual(
    resolved.map((entry) => entry.expression),
    ['猫', '犬'],
    'a new expression at the same popup index must resolve its own audio',
  );
  assert.deepEqual(
    mined.map((entry) => entry.audio),
    ['audio://猫', 'audio://犬'],
  );
}

// TODO-766: mining must do a FRESH audio resolve even when the playback cache
// already holds this exact word. A remote host signs the audio URL with a
// short-lived token (5 min); the playback path resolves+plays immediately (token
// fresh) and CACHES the URL. If mining later reuses that cached URL the token
// has expired and Anki downloads a 404 → empty [sound:]. So buildMinePayload must
// re-call resolveWordAudio (re-signing a new token) rather than returning the
// cached playback URL. Reverting the fix (mining reuses the cache) makes the
// second resolveWordAudio call disappear → this test turns red.
async function testMiningResolvesFreshAudioEvenWhenCacheHoldsSameWord() {
  const context = loadPopup();
  const resolved = [];
  const mined = [];
  let signCounter = 0;
  context.window.audioSources = ['https://audio.example/?term={term}'];
  context.window.needsAudio = true;
  context.window.lookupEntries = [
    {
      expression: '猫',
      reading: 'ねこ',
      glossaries: [
        {
          dictionary: 'dict',
          content: {tag: 'span', content: 'cat'},
          definitionTags: '',
          termTags: '',
        },
      ],
    },
  ];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'resolveWordAudio') {
      resolved.push(payload);
      // Each resolve hands back a DISTINCT token-signed URL, mimicking the host.
      signCounter += 1;
      return Promise.resolve(`audio://${payload.expression}?token=${signCounter}`);
    }
    if (name === 'playWordAudio') {
      return Promise.resolve(true);
    }
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve(true);
    }
    return Promise.resolve(true);
  };

  // 1) Play the word — this resolves+caches the playback URL (token #1).
  const playedUrl = await context.resolveCachedAudioUrl(
    context.wordAudioRequestOf({ expression: '猫', reading: 'ねこ' }), 0);
  assert.equal(playedUrl, 'audio://猫?token=1',
    'playback resolves and caches the first token-signed URL');
  assert.equal(resolved.length, 1, 'playback issued exactly one resolve');

  // 2) Mine the SAME word — must NOT reuse the cached token-1 URL; it must do a
  //    fresh resolve (token #2) so Anki gets a non-expired URL.
  await context.mineEntry('猫', 'ねこ', [], [], [], '猫', 0, '猫');

  assert.equal(resolved.length, 2,
    'mining the same word must trigger a SECOND fresh resolveWordAudio (no cache reuse)');
  assert.equal(mined.length, 1, 'exactly one mine occurred');
  assert.equal(mined[0].audio, 'audio://猫?token=2',
    'the mined card carries the freshly-signed URL, not the stale cached one');
}

// 反馈 WJFhjUGaTn：词头带替换写法（`quite a/the something`）时 TTS 兜底要念查词命中的
// 原文，所以 ♪ 单击、「选择音频源」菜单与制卡取音频三条路都要把 matched 交给宿主；
// 同一下标同一词头换了命中原文时不能复用播放缓存（TTS 念的字不同）。
// BUG-5946：三条路的请求都由 wordAudioRequestOf(entry) 构造，词条的词典一并上送（系统
// 语音按它的语言念）；换了词典同样不能复用播放缓存。
async function testWordAudioBridgesCarryMatchedSource() {
  const context = loadPopup();
  const resolved = [];
  const listed = [];
  const mined = [];
  context.window.audioSources = ['https://audio.example/?term={term}'];
  context.window.needsAudio = true;
  context.window.lookupEntries = [
    {
      expression: 'quite a/the something',
      reading: '',
      matched: 'quite some',
      glossaries: [
        {
          dictionary: 'dict',
          content: {tag: 'span', content: 'a large amount'},
          definitionTags: '',
          termTags: '',
        },
      ],
    },
  ];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'resolveWordAudio') {
      resolved.push(payload);
      return Promise.resolve(`audio://${payload.matched}#${resolved.length}`);
    }
    if (name === 'listWordAudioSources') {
      listed.push(payload);
      return Promise.resolve([]);
    }
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve(true);
    }
    return Promise.resolve(true);
  };

  const headword = 'quite a/the something';
  const entry = context.window.lookupEntries[0];
  const request = context.wordAudioRequestOf(entry);
  const first = await context.resolveCachedAudioUrl(request, 0);
  assert.equal(resolved.length, 1);
  assert.equal(resolved[0].expression, headword);
  assert.equal(resolved[0].reading, headword);
  assert.equal(resolved[0].matched, 'quite some',
    'the play path must hand the matched source text to the host');
  assert.equal(resolved[0].dictionary, 'dict',
    'the play path must hand the entry dictionary to the host (BUG-5946)');
  assert.equal(first, 'audio://quite some#1');

  assert.equal(
    await context.resolveCachedAudioUrl(context.wordAudioRequestOf(entry), 0),
    first,
    'same entry context reuses the playback cache');
  assert.equal(resolved.length, 1);

  await context.resolveCachedAudioUrl(
    context.wordAudioRequestOf({ ...entry, matched: 'quite the' }), 0);
  assert.equal(resolved.length, 2,
    'a different matched source at the same index must resolve again');
  assert.equal(resolved[1].matched, 'quite the');

  await context.resolveCachedAudioUrl(context.wordAudioRequestOf({
    ...entry, glossaries: [{ ...entry.glossaries[0], dictionary: 'other' }],
  }), 0);
  assert.equal(resolved.length, 3,
    'a different entry dictionary at the same index must resolve again');

  await context.fetchAudioSourceChoices(request);
  assert.equal(listed.length, 1);
  assert.equal(listed[0].matched, 'quite some',
    'the audio-source menu must hand the matched source text to the host');
  assert.equal(listed[0].dictionary, 'dict');

  await context.mineEntry(headword, '', [], [], [], 'quite some', 0, '');
  assert.equal(resolved.length, 4, 'mining does a fresh resolve');
  assert.equal(resolved[3].matched, 'quite some',
    'the mining audio resolve must hand the matched source text to the host');
  assert.equal(resolved[3].dictionary, 'dict');
  assert.equal(mined.length, 1);
  assert.equal(mined[0].audio, 'audio://quite some#4');
}

// ── TODO-084/087: mine button state is DETECTED AT LOOKUP TIME ─────────────
// Builds an entry header, finds its mine button, and drives the duplicateCheck
// handler. The button's 已制卡 ✓ / 可制卡 + state is the real Anki status
// detected when the popup renders the word (the initial duplicateCheck), NOT a
// purely-visual always-clickable indicator. Re-looking-up the word rebuilds the
// DOM and re-detects (TODO-084); a click on a ✓ re-verifies as an edge-case
// fallback for same-popup external deletion (TODO-087).

function buildMineHeader(context) {
  // reading === expression skips buildFuriganaEl (the fake DOM cannot append the
  // bare text nodes that furigana rendering produces); the mine button is built
  // either way and that is all these tests exercise.
  const entry = {
    expression: '刀',
    reading: '刀',
    matched: '刀',
    frequencies: [],
    pitches: [],
    rules: [],
  };
  const header = context.createEntryHeader(entry, 0);
  const hasClass = (node, name) =>
    (node.className || '').split(/\s+/).includes(name) ||
    (node.classList && node.classList.contains(name));
  const findMine = (node) => {
    if (hasClass(node, 'mine-button')) return node;
    for (const child of node.children ?? []) {
      const found = findMine(child);
      if (found) return found;
    }
    return null;
  };
  const mineButton = findMine(header);
  assert.ok(mineButton, 'mine button was not created');
  return mineButton;
}

async function flush() {
  // Drain microtasks (the visibility scheduler + in-flight
  // duplicateCheck/overwriteTargetNoteId/mineEntry promises).
  for (let i = 0; i < 6; i++) {
    await Promise.resolve();
  }
}

// BUG-1972: desktop mouse/pen selection must be captured before clicking the
// mine button clears the live browser Selection. Mobile already had a
// touchstart snapshot; Pointer Events are the missing cross-input boundary.
async function testMineButtonCapturesSelectedDefinitionOnPointerDown() {
  const context = loadPopup();
  const mined = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve({ankiConnect: true, noteId: 1972});
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush();

  const selectedDefinition = '生命を維持するために食物を取る。';
  context.window.getSelection().text = selectedDefinition;
  mineButton.onpointerdown();
  // Model the focus/click transition that clears the live desktop selection.
  context.window.getSelection().removeAllRanges();
  await mineButton.onclick();
  await flush();

  assert.equal(mined.length, 1, 'clicking + mines exactly one card');
  assert.equal(
    mined[0].popupSelectionText,
    selectedDefinition,
    'the selected definition survives focus loss and reaches SelectionText',
  );
}

testMineButtonCapturesSelectedDefinitionOnPointerDown().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// BUG-1833 follow-up: a real browser exposes IntersectionObserver. Initial
// favorite/duplicate decoration must stay off the synchronous card-render path,
// repeated words must share one backend call, and a superseding render must make
// an already-started result stale.
async function testEntryStateChecksAreVisibleLazyDedupedAndEpochGated() {
  const observers = [];
  class FakeIntersectionObserver {
    constructor(callback, options) {
      this.callback = callback;
      this.options = options;
      this.targets = new Set();
      this.disconnected = false;
      observers.push(this);
    }

    observe(target) {
      this.targets.add(target);
    }

    unobserve(target) {
      this.targets.delete(target);
    }

    disconnect() {
      this.disconnected = true;
      this.targets.clear();
    }

    reveal(target) {
      this.callback([{target, isIntersecting: true}]);
    }
  }

  const context = loadPopup((value) => {
    value.IntersectionObserver = FakeIntersectionObserver;
  });
  let fetches = 0;
  const applied = [];
  const first = {};
  const second = {};
  const fetchState = () => {
    fetches += 1;
    return Promise.resolve(true);
  };

  context.scheduleEntryStateCheck(
    first, 'duplicate\u0000刀\u0000刀', fetchState,
    (value) => applied.push(['first', value]));
  context.scheduleEntryStateCheck(
    second, 'duplicate\u0000刀\u0000刀', fetchState,
    (value) => applied.push(['second', value]));

  assert.equal(fetches, 0, 'off-viewport headers must not call the backend');
  assert.equal(observers.length, 1, 'one observer serves the whole render');
  assert.equal(observers[0].options.rootMargin, '240px 0px');

  observers[0].reveal(first);
  observers[0].reveal(second);
  await flush();
  assert.equal(fetches, 1, 'same word entering together reuses one in-flight promise');
  assert.deepEqual(applied, [['first', true], ['second', true]]);

  // A real user can click before the observer's first delivery. The click must
  // force/join the lazy duplicate probe and route an existing card through the
  // existing-card action, never through a speculative new mine from the "+"
  // placeholder.
  let earlyActionCalls = 0;
  let earlyMineCalls = 0;
  context.window.__fushiMinedCardActionNative = true;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'minedCardAction') {
      earlyActionCalls += 1;
      return Promise.resolve({ankiConnect: false, noteId: null});
    }
    if (name === 'mineEntry') {
      earlyMineCalls += 1;
      return Promise.resolve({ankiConnect: false, noteId: null});
    }
    if (name === 'resolveWordAudio') return Promise.resolve(null);
    return Promise.resolve(true);
  };
  const earlyMineButton = buildMineHeader(context);
  assert.equal(earlyMineButton.textContent, '+',
    'before observer delivery the button is only a temporary placeholder');
  await earlyMineButton.onclick();
  await flush();
  assert.equal(earlyActionCalls, 1,
    'click-before-observer joins the state probe and opens existing-card handling');
  assert.equal(earlyMineCalls, 0,
    'click-before-observer must not create a duplicate from placeholder state');

  let resolveStale;
  const stale = {};
  context.scheduleEntryStateCheck(
    stale, 'duplicate\u0000犬\u0000犬',
    () => new Promise((resolve) => { resolveStale = resolve; }),
    () => applied.push(['stale', true]));
  observers[0].reveal(stale);
  context.resetEntryStateChecks();
  resolveStale(true);
  await flush();
  assert.equal(observers[0].disconnected, true,
    'a new render disconnects never-visible jobs from the old DOM');
  assert.ok(!applied.some(([name]) => name === 'stale'),
    'an old in-flight result cannot repaint a newer render');
}

testEntryStateChecksAreVisibleLazyDedupedAndEpochGated().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// LOOKUP-TIME DETECTION (primary mechanism): when the popup renders a word the
// initial duplicateCheck queries Anki and sets the ACCURATE button state.
// Card present -> 已制卡 ✓ + data-mined='1'. Card absent -> 可制卡 + + no
// data-mined. The ✓ is a real detected state, not decoration.
async function testLookupTimeDetectionSetsAccurateStateForExistingCard() {
  const context = loadPopup();
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(true); // card in Anki
    return Promise.resolve(true);
  };
  const mineButton = buildMineHeader(context);
  await flush(); // initial lookup-time duplicateCheck resolves
  assert.equal(mineButton.textContent, '✓', 'existing card detected at lookup time shows 已制卡 ✓');
  assert.equal(mineButton.dataset.mined, '1', 'lookup-time detection records a real mined state');
  assert.ok(mineButton.classList.contains('duplicate'), '✓ carries the duplicate class');
}

async function testLookupTimeDetectionSetsMineableStateForAbsentCard() {
  const context = loadPopup();
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(false); // not in Anki
    return Promise.resolve(true);
  };
  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.textContent, '+', 'absent card detected at lookup time shows 可制卡 +');
  assert.notEqual(mineButton.dataset.mined, '1', 'an absent card is not a mined state');
}

// TODO-084 (primary): re-looking-up the word after deleting its card in Anki
// rebuilds the DOM (a fresh createEntryHeader) and re-detects at lookup time, so
// the new button shows 可制卡 + and can re-mine. Simulated by building a second
// header after the card was deleted.
async function testRelookupAfterDeletionDetectsMineableAndReMines() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const mined = [];
  let cardExists = true; // first lookup: card is in Anki
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') {
      mined.push(payload);
      cardExists = true;
      return Promise.resolve(true);
    }
    return Promise.resolve(true);
  };

  // First lookup detects the existing card.
  const firstButton = buildMineHeader(context);
  await flush();
  assert.equal(firstButton.dataset.mined, '1', 'first lookup detects the card -> 已制卡');

  // User deletes the card in Anki, then RE-LOOKS-UP the word (new header).
  cardExists = false;
  const secondButton = buildMineHeader(context);
  await flush();
  assert.notEqual(secondButton.dataset.mined, '1', 're-lookup detects deletion -> 可制卡');
  assert.equal(secondButton.textContent, '+', 're-lookup button is mineable again');

  // Clicking it re-mines the (now absent) card.
  await secondButton.onclick();
  await flush();
  assert.equal(mined.length, 1, 're-looked-up word can be mined again after deletion');
}

// TODO-087 (edge-case fallback): same popup, card deleted in Anki WITHOUT a
// re-lookup. The button still shows 已制卡 ✓ (stale). Clicking it re-verifies
// against Anki, finds the card gone, and re-mines.
async function testMineButtonReMinesAfterCardDeletedWithoutReopening() {
  const context = loadPopup();
  // BUG-1064：这一组用例模拟的是 app 内宿主——它自己接了 minedCardAction 并弹 Flutter
  // 居中对话框，所以 popup.js 把点击原样交出去。不声明这个标志的宿主（app 外裸
  // WebView2 窗口 / 浏览器扩展）只会把 minedCardAction 解析成 null，popup.js 改为在
  // 自己的 WebView 里画页内面板（见 testAppExternal* 用例）。
  context.window.__fushiMinedCardActionNative = true;
  context.window.allowDupes = false;
  const mined = [];
  let cardExists = true; // card already in Anki at lookup time
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') {
      mined.push(payload);
      cardExists = true; // mining recreates the card
      return Promise.resolve(true); // isAnkiConnect -> synchronous re-check
    }
    return Promise.resolve(true);
  };

  const actions = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') {
      mined.push(payload);
      cardExists = true;
      return Promise.resolve(true);
    }
    // TODO-1007/1008: clicking a mined ✓ now routes to the host action sheet,
    // which (when the card was deleted in Anki) re-mines via its mineNew path.
    if (name === 'minedCardAction') {
      actions.push(payload);
      cardExists = true; // host re-mined the now-absent card
      return Promise.resolve({ ankiConnect: false, noteId: null });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush(); // lookup-time detection -> 已制卡 ✓
  assert.equal(mineButton.dataset.mined, '1', 'lookup-time detection marks the existing card as mined');
  assert.equal(typeof mineButton.onclick, 'function', 'onclick must be a real handler');

  // User deletes the card in Anki, popup still open, NO re-lookup / re-open.
  cardExists = false;

  // Clicking the stale ✓ hands off to the host action sheet (which re-mines the
  // now-absent card on the host side); the popup must invoke it, never silently
  // do nothing (TODO-1007 root cause).
  await mineButton.onclick();
  await flush();
  assert.equal(actions.length, 1, 'clicking a mined ✓ invokes the host action sheet');
  assert.equal(mineButton.textContent, '✓', 'after the host action the state is 已制卡 ✓');
  assert.equal(mineButton.disabled, false, 'button stays clickable, never a dead lock');
}

// TODO-087 fallback, no-deletion case: clicking a 已制卡 ✓ whose card is still
// genuinely in Anki (dupes off) must re-verify and add NOTHING.
async function testMineButtonDoesNotDuplicateWhenCardStillExists() {
  const context = loadPopup();
  // BUG-1064：模拟 app 内宿主（自带原生 minedCardAction 对话框）。
  context.window.__fushiMinedCardActionNative = true;
  context.window.allowDupes = false;
  const mined = [];
  let cardExists = true; // card really is still in Anki
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve(true);
    }
    return Promise.resolve(true);
  };

  const actions = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') { mined.push(payload); return Promise.resolve(true); }
    // The card still exists: the host shows the action sheet; the user cancels,
    // so nothing is added or overwritten (echoes the unchanged mined state).
    if (name === 'minedCardAction') {
      actions.push(payload);
      return Promise.resolve({ ankiConnect: false, noteId: null });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush(); // initial lookup-time detection paints 已制卡 ✓
  assert.equal(mineButton.textContent, '✓', 'lookup-time detection shows 已制卡 ✓ for an existing card');
  assert.equal(mineButton.dataset.mined, '1', 'mined state is recorded');

  await mineButton.onclick();
  await flush();
  assert.equal(actions.length, 1, 'clicking ✓ surfaces the host action sheet');
  assert.equal(mined.length, 0, 'cancelling the action sheet must not duplicate the card');
  assert.equal(mineButton.textContent, '✓', 'indicator stays 已制卡 ✓');
  assert.equal(mineButton.disabled, false, 'button is still clickable, never locked');
}

// TODO-448: a failed or uncertain mineEntry result must not schedule a delayed
// duplicateCheck that later flips the button to ✓. That was the visible "first
// failed, then succeeded" experience when addNote reached Anki but the response
// connection was lost.
async function testFailedMineDoesNotRefreshIntoSuccessAfterDuplicateCheck() {
  const context = loadPopup();
  context.window.allowDupes = false;
  let duplicateChecks = 0;
  let cardExists = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') {
      duplicateChecks += 1;
      return Promise.resolve(cardExists);
    }
    if (name === 'mineEntry') {
      cardExists = true;
      return Promise.resolve({ ankiConnect: false, noteId: null });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.textContent, '+', 'initial state is mineable');
  assert.equal(duplicateChecks, 1, 'initial lookup-time duplicateCheck ran');

  await mineButton.onclick();
  await flush();

  assert.equal(duplicateChecks, 1,
    'failed/uncertain mine results must not run a delayed duplicateCheck');
  assert.equal(mineButton.textContent, '+',
    'a failed/uncertain mine must not later paint itself as success');

  // BUG-1908：原先这里断言的是 `context.__timers.size === 0`，把「一个 pending
  // 定时器都没有」当成「没有延迟刷新」的代理。那个代理太宽——失败时**就地提示**
  // （showInlineHint，BUG-1064 为「app 外没有 Flutter toast 可用」建的页内车道）
  // 本身就带一个 1.8s 自渐隐定时器，与 TODO-448 要防的「延迟 duplicateCheck 把按钮
  // 翻成 ✓」毫无关系。
  //
  // 换成**更强**的直接断言：把所有挂起的定时器全跑一遍，再看有没有人偷偷刷新/翻转。
  // 数定时器只能证明「没人排队」，跑完定时器能证明「排了队也不会翻」。
  for (const timer of [...context.__timers.values()]) {
    if (!timer.cleared) timer.callback();
  }
  await flush();
  assert.equal(duplicateChecks, 1,
    'no timer may run a delayed duplicateCheck after a failed mine');
  assert.equal(mineButton.textContent, '+',
    'no timer may repaint a failed mine as success');
}

// ── TODO-270 D: tri-state mine button (overwrite the latest mined card) ─────
// After a successful mine that returns a real note id (AnkiConnect only) the
// button becomes a GREEN "latest editable" ✓↩: clicking it overwrites THAT note
// (updateEntry) instead of re-mining. Mining a different word supersedes it back
// to a plain ✓ (only the most-recently-mined card stays editable). AnkiDroid
// returns no id -> never enters the third state (graceful degrade).

function buildMineHeaderFor(context, expression) {
  // reading === expression skips buildFuriganaEl (the fake DOM cannot append the
  // bare text nodes furigana rendering produces). The mine button — all these
  // tests exercise — is built either way, and the entry key still differs per
  // expression so supersession across distinct words is exercised correctly.
  const entry = {
    expression,
    reading: expression,
    matched: expression,
    frequencies: [],
    pitches: [],
    rules: [],
  };
  const header = context.createEntryHeader(entry, 0);
  const hasClass = (node, name) =>
    (node.className || '').split(/\s+/).includes(name) ||
    (node.classList && node.classList.contains(name));
  const findMine = (node) => {
    if (hasClass(node, 'mine-button')) return node;
    for (const child of node.children ?? []) {
      const found = findMine(child);
      if (found) return found;
    }
    return null;
  };
  const mineButton = findMine(header);
  assert.ok(mineButton, 'mine button was not created');
  return mineButton;
}

// Mining a word whose backend returns a note id makes the button the editable
// latest (green ✓↩); clicking it again calls updateEntry with that note id and
// the new fields — NOT a second mineEntry.
async function testLatestMinedCardCanBeOverwrittenInPlace() {
  const context = loadPopup();
  context.window.allowDupes = true;
  const mined = [];
  const updated = [];
  let cardExists = false; // mineable at lookup; the fresh mine creates it
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') {
      mined.push(payload);
      cardExists = true;
      // Structured reply with a real note handle (decision pr5240a: the id
      // only means something inside the collection that issued it).
      return Promise.resolve({ ankiConnect: true, noteId: 555, noteCollection: 'com.ichi2.anki' });
    }
    if (name === 'updateEntry') {
      updated.push(payload);
      return Promise.resolve({
        ankiConnect: true,
        noteId: payload.noteId,
        noteCollection: payload.noteCollection,
      });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeaderFor(context, '猫');
  await flush(); // lookup-time detection (mineable +)

  // First click mines and the note id makes it the editable latest.
  await mineButton.onclick();
  await flush();
  assert.equal(mined.length, 1, 'first click mines a new card');
  assert.equal(mineButton.dataset.latest, '1', 'a mined card with a note id is the editable latest');
  // TODO-1338: ↩(U+21A9) 后追加 VS15(U+FE0E) 强制文本呈现，杜绝制卡后 emoji 回退乱码。
  assert.equal(mineButton.textContent, '✓↩︎', 'latest editable shows the ✓ + undo glyph (↩ + VS15)');
  assert.ok(mineButton.classList.contains('latest'), 'latest carries the .latest class');

  // Second click OVERWRITES the same note instead of mining again.
  await mineButton.onclick();
  await flush();
  assert.equal(mined.length, 1, 'overwriting must NOT create a second card');
  assert.equal(updated.length, 1, 'clicking the green ✓↩ calls updateEntry');
  assert.equal(updated[0].noteId, 555, 'updateEntry targets the latest note id');
  assert.equal(
    updated[0].noteCollection,
    'com.ichi2.anki',
    'updateEntry sends the whole handle back so the host can refuse a stale collection',
  );
  assert.ok(updated[0].fields && updated[0].fields.expression === '猫',
    'updateEntry carries the freshly-built fields');
  assert.equal(mineButton.dataset.latest, '1', 'a successful update stays the editable latest');
  assert.equal(mineButton.disabled, false, 'button never sticks disabled');
}

// Mining a SECOND word supersedes the first: the first word is no longer the
// latest, so clicking its (now stale) button does NOT call updateEntry — it
// falls back to the ordinary mined path.
async function testMiningNextCardDowngradesPreviousFromEditable() {
  const context = loadPopup();
  // BUG-1064：模拟 app 内宿主（自带原生 minedCardAction 对话框）。
  context.window.__fushiMinedCardActionNative = true;
  context.window.allowDupes = true;
  const mined = [];
  const updated = [];
  const actions = [];
  // Mineable at lookup; once mined, the word is detected as present in Anki.
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') {
      return Promise.resolve(mined.includes(payload.expression));
    }
    if (name === 'mineEntry') {
      mined.push(payload.expression);
      return Promise.resolve({ ankiConnect: true, noteId: mined.length });
    }
    if (name === 'updateEntry') {
      updated.push(payload.noteId);
      return Promise.resolve({ ankiConnect: true, noteId: payload.noteId });
    }
    if (name === 'minedCardAction') {
      actions.push(payload.expression);
      return Promise.resolve({ ankiConnect: false, noteId: null });
    }
    return Promise.resolve(true);
  };

  // Mine word A -> it is the editable latest.
  const buttonA = buildMineHeaderFor(context, '猫');
  await flush();
  await buttonA.onclick();
  await flush();
  assert.equal(buttonA.dataset.latest, '1', 'A is editable right after mining');

  // Mine word B (a different popup entry) -> B becomes the latest, superseding A.
  const buttonB = buildMineHeaderFor(context, '犬');
  await flush();
  await buttonB.onclick();
  await flush();
  assert.equal(buttonB.dataset.latest, '1', 'B is now the editable latest');

  // Clicking A's stale button must NOT overwrite in place (A is no longer the
  // editable latest) — it routes to the host action sheet instead (TODO-1007).
  await buttonA.onclick();
  await flush();
  assert.equal(updated.length, 0,
    'a superseded earlier card must not be overwritten in place via updateEntry');
  assert.ok(actions.includes('猫'),
    'a superseded earlier mined ✓ click goes to the host action sheet');
}

// AnkiDroid graceful degrade: a mine that returns no note id (bare true / no id)
// never becomes the editable latest — it stays an ordinary ✓.
async function testNoNoteIdNeverBecomesEditableLatest() {
  const context = loadPopup();
  // BUG-1064：模拟 app 内宿主（自带原生 minedCardAction 对话框）。
  context.window.__fushiMinedCardActionNative = true;
  context.window.allowDupes = true;
  const updated = [];
  const actions = [];
  let cardExists = false; // mineable at lookup; AnkiDroid mine has no id
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') { cardExists = true; return Promise.resolve(true); } // AnkiDroid: bare bool, no id
    if (name === 'updateEntry') { updated.push(1); return Promise.resolve(true); }
    if (name === 'minedCardAction') { actions.push(1); return Promise.resolve({ ankiConnect: false, noteId: null }); }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeaderFor(context, '本');
  await flush();
  await mineButton.onclick(); // fresh mine (no id) -> ordinary ✓, never ✓↩
  await flush();
  assert.notEqual(mineButton.dataset.latest, '1',
    'no note id -> never the editable latest (AnkiDroid degrade)');
  assert.equal(mineButton.textContent, '✓', 'shows an ordinary ✓, not the ✓↩ glyph');

  // Clicking the (now mined, no-id) button routes to the host action sheet, NOT
  // an in-place updateEntry (no editable-latest note id to overwrite directly).
  await mineButton.onclick();
  await flush();
  assert.equal(updated.length, 0, 'without a note id, clicks never call updateEntry');
  assert.equal(actions.length, 1, 'an ordinary mined ✓ click goes to the host action sheet');
}

// ── TODO-614: overwrite-scope = all promotes an EARLIER card to ✓↩ ─────────
// "现在只能覆写最近制的卡，我想给再之前的也能覆写。" With overwriteScope=all the
// host's overwriteTargetNoteId handler returns a real note id for an already-mined
// word the user never touched this session. The lookup-time render must promote
// that button to the green ✓↩ (editable latest) so clicking it overwrites the
// earlier card in place — WITHOUT the user having mined it in this popup session.
async function testOverwriteScopeAllPromotesEarlierCardToEditable() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const updated = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(true); // card in Anki
    // scope=all: the host reaches into Anki and hands back the earlier card's id.
    // 回包是整个句柄（拍板台 pr5240a）：note id 连同它所在的收藏。
    if (name === 'overwriteTargetNoteId') {
      return Promise.resolve({ noteId: 777, noteCollection: 'ankiconnect:localhost:8765/User 1' });
    }
    if (name === 'updateEntry') {
      updated.push(payload);
      return Promise.resolve({ ankiConnect: true, noteId: payload.noteId });
    }
    return Promise.resolve(true);
  };

  // The word was NEVER mined in this session — only the host's scope=all lookup
  // makes it editable.
  const mineButton = buildMineHeaderFor(context, '昨日');
  await flush(); // lookup-time duplicateCheck + overwriteTargetNoteId resolve

  assert.equal(mineButton.dataset.mined, '1', 'an existing card is detected as mined');
  assert.equal(mineButton.dataset.latest, '1',
    'scope=all promotes an earlier (never-this-session) card to the editable latest');
  assert.equal(mineButton.textContent, '✓↩︎',
    'a promoted earlier card shows the ✓ + undo glyph (TODO-1338: ↩ + VS15)');

  // Clicking it overwrites the earlier note in place (updateEntry, NOT a re-mine).
  await mineButton.onclick();
  await flush();
  assert.equal(updated.length, 1, 'clicking ✓↩ overwrites the earlier card via updateEntry');
  assert.equal(updated[0].noteId, 777, 'updateEntry targets the earlier card note id');
  assert.equal(updated[0].noteCollection, 'ankiconnect:localhost:8765/User 1',
    'the collection the host issued travels back with the id');
}

// scope=latest (default) / AnkiDroid (no id): overwriteTargetNoteId returns null,
// so an earlier card stays an ordinary ✓ — the old two-state behaviour is intact
// (Never break userspace). A click just re-verifies, never an in-place overwrite.
async function testOverwriteScopeLatestKeepsEarlierCardOrdinary() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const updated = [];
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null); // latest scope
    if (name === 'updateEntry') { updated.push(1); return Promise.resolve(true); }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeaderFor(context, '今日');
  await flush();

  assert.equal(mineButton.dataset.mined, '1', 'the existing card is still detected as mined');
  assert.notEqual(mineButton.dataset.latest, '1',
    'scope=latest must not promote an earlier card (old behaviour preserved)');
  assert.equal(mineButton.textContent, '✓', 'an earlier card stays an ordinary ✓');
}

// ── TODO-094 S5: kanji dictionary card ─────────────────────────────────────
// A single-character lookup carries per-character kanji-dictionary results
// (onyomi / kunyomi / radical / strokes / meanings) on window.kanjiResults,
// injected alongside window.lookupEntries by dictionary_popup_webview.dart.
// buildKanjiCards() renders a card per character; an empty / missing array
// renders nothing (so multi-char / kana / latin lookups are untouched).
//
// SCOPE NOTE: these tests exercise ONLY the render logic for a GIVEN kanji
// payload — they do NOT assert the FFI actually returns kanji. On-device,
// queryKanji is still empty until the fushidicts native libs are rebuilt with
// the S3 kanji exports across all 5 platforms; until then this card never
// appears on a real lookup. End-to-end is therefore pending that rebuild +
// device verification; this S5 work makes the render pipeline ready + testable.

function findByClass(node, className) {
  if (!node) return null;
  const has = (node.className || '').split(/\s+/).includes(className) ||
    (node.classList && node.classList.contains(className));
  if (has) return node;
  for (const child of node.children ?? []) {
    const found = findByClass(child, className);
    if (found) return found;
  }
  return null;
}

function collectText(node) {
  if (!node) return '';
  if (node.children && node.children.length) {
    return node.children.map(collectText).join('');
  }
  return node.textContent || '';
}

{
  const ctx = loadPopup();
  ctx.window.__fushiLookupLanguage = 'ja';
  ctx.window.__fushiDictionaryLanguages = { A: 'zh' };
  assert.equal(ctx.miningSourceLanguage('A', { A: '' }), '');
  ctx.window.__fushiSourceLanguages = { A: 'es-MX', B: 'es', C: 'ja' };
  assert.equal(ctx.miningSourceLanguage('', { A: '', B: '' }), 'es');
  assert.equal(ctx.miningSourceLanguage('', { A: '', C: '' }), '');
  assert.equal(ctx.miningSourceLanguage('C', { A: '', C: '' }), 'ja');
  assert.equal(ctx.miningSourceLanguage('missing', { A: '' }), '');
}

function sampleKanji() {
  return {
    character: '水',
    onyomi: 'スイ',
    kunyomi: 'みず',
    radical: '水',
    strokes: 4,
    meanings: ['water', 'liquid'],
    dictName: 'KANJIDIC',
  };
}

async function testKanjiStrokes() {
  const ctx = loadPopup();
  const body = ctx.document.createElement('div');
  body.prepend = item => body.appendChild(item);
  ctx.document.createElementNS = (_, tag) => ctx.document.createElement(tag);
  ctx.window.i18nKanjiStrokes = 'Stroke order';
  ctx.window.flutter_inappwebview.callHandler = async (name, arg) => {
    assert.equal(name, 'kanjiStrokes');
    if (arg.character === '外') return null;
    return { paths: ['M0 0L1 1'], numbers: [[2, 3, 1]], size: 109 };
  };
  await ctx.appendKanjiStrokes(body, '外');
  assert(!findByClass(body, 'kanji-stroke-order'));
  await ctx.appendKanjiStrokes(body, '水');
  const strokes = findByClass(body, 'kanji-stroke-order');
  assert(strokes);
  assert.equal(strokes.children[1].children[0].getAttribute('d'), 'M0 0L1 1');
  assert.equal(strokes.children[1].children[1].textContent, '1');
  assert(strokes.children[2].textContent.includes('KanjiVG'));
}
testKanjiStrokes().catch(error => { console.error(error); process.exitCode = 1; });

function testKanjiCardRendersAllFields() {
  const context = loadPopup();
  context.window.kanjiResults = [sampleKanji()];

  const section = context.buildKanjiCards();
  assert.ok(section, 'kanji section should render for a non-empty payload');
  // 拍板台 6uasoIUvSR：根是可折叠的 <details>，沿用词典卡皮肤（glossary-group）。
  assert.equal(section.className, 'kanji-card-section glossary-group');
  assert.equal(section.tagName, 'DETAILS');

  const card = findByClass(section, 'kanji-card');
  assert.ok(card, 'a kanji card should be produced');

  const charEl = findByClass(card, 'kanji-card-char');
  assert.ok(charEl, 'the big character should render');
  assert.equal(charEl.textContent, '水');

  const meanings = findByClass(card, 'kanji-card-meanings');
  assert.ok(meanings, 'meanings should render');
  assert.equal(meanings.textContent, 'water, liquid');

  // On / Kun / Radical / Strokes rows: assert the values are present somewhere
  // in the card text (label text is an English fallback; value is what matters).
  const cardText = collectText(card);
  assert.ok(cardText.includes('スイ'), 'onyomi value must be rendered');
  assert.ok(cardText.includes('みず'), 'kunyomi value must be rendered');
  assert.ok(cardText.includes('水'), 'radical value must be rendered');
  assert.ok(cardText.includes('4'), 'stroke count must be rendered');
  assert.ok(cardText.includes('KANJIDIC'), 'source dict name must be rendered');
}

function testKanjiCardEmptyPayloadRendersNothing() {
  const context = loadPopup();

  context.window.kanjiResults = [];
  assert.equal(context.buildKanjiCards(), null,
    'an empty kanji array must render no card (multi-char / kana / latin lookups)');

  delete context.window.kanjiResults;
  assert.equal(context.buildKanjiCards(), null,
    'a missing kanji array must render no card');
}

function testKanjiCardOmitsAbsentFields() {
  const context = loadPopup();
  // A kanji dictionary that only carries meanings (no readings / radical /
  // strokes) must not emit empty reading rows or a 0-stroke row.
  context.window.kanjiResults = [{
    character: '々',
    onyomi: '',
    kunyomi: '',
    radical: '',
    strokes: 0,
    meanings: ['repetition mark'],
    dictName: 'KanjiDict',
  }];

  const section = context.buildKanjiCards();
  const card = findByClass(section, 'kanji-card');
  assert.ok(card, 'card still renders when only meanings are present');
  assert.equal(findByClass(card, 'kanji-card-meanings').textContent, 'repetition mark');
  // No reading rows for empty on/kun, no row for 0 strokes.
  assert.equal(card.children.some((c) => c.className === 'kanji-card-row'), false,
    'absent readings/radical/strokes must not produce empty rows');
}

function stubRenderPopupRuntime(context, container) {
  // renderPopup touches a few DOM/runtime members the shared fake DOM does not
  // implement; stub exactly what its kanji-only / no-results branches reach.
  context.document.getElementById = (id) =>
    id === 'entries-container' ? container : null;
  context.document.querySelectorAll = () => [];
  context.document.body.scrollHeight = 0;
  context.performance = { now: () => 0 };
  // applyCustomCSS appends <style> nodes via document.querySelectorAll; it is
  // not under test here, so neutralize it on the vm-global the script calls.
  context.applyCustomCSS = () => {};
}

function testRenderPopupShowsKanjiCardWithNoTermEntries() {
  const context = loadPopup();
  // A kanji-only result (character only in a kanji dictionary, no term headword)
  // must still render the kanji card instead of "No results".
  const container = new FakeElement('div');
  stubRenderPopupRuntime(context, container);

  context.window.lookupEntries = [];
  context.window.kanjiResults = [sampleKanji()];

  context.window.renderPopup();

  assert.ok(findByClass(container, 'kanji-card'),
    'a kanji-only lookup must render the kanji card');
  assert.equal(findByClass(container, 'no-results'), null,
    'a kanji-only lookup must NOT fall through to the no-results state');
}

function testRenderPopupNoKanjiNoEntriesShowsNoResults() {
  const context = loadPopup();
  const container = new FakeElement('div');
  stubRenderPopupRuntime(context, container);

  context.window.lookupEntries = [];
  context.window.kanjiResults = [];
  const generationBefore = context.window._renderGeneration;

  context.window.renderPopup();

  assert.ok(context.window._renderGeneration > generationBefore,
    'no-results render must retire deferred dictionary tasks from the old card');
  // No kanji + no entries keeps the original no-results behaviour: the
  // container's innerHTML is set to the no-results placeholder markup.
  assert.ok((container.textContent || '').includes('No results') ||
    (container.textContent || '').includes('no-results'),
    'empty everything must still show the no-results placeholder');
}

// BUG-1885: conjugation descriptions live outside #entries-container. A fresh
// lookup therefore has to retire that detail surface explicitly before it
// rebuilds the result DOM, including the no-results/early-return branches.
function testConjugationDescriptionUsesPopupCardAndClosesOnNextLookup() {
  const context = loadPopup();
  const container = new FakeElement('div');

  // 说明面从静态 `.overlay` 改成 popup.js 现建的 `.grammar-tooltip`
  // （`-title` / `-body` 两个子节点，收起入口统一成 hideGrammarTooltip）。
  // 这里预置好节点：ensureGrammarTooltip 走 querySelector 命中就直接返回，
  // 不需要假 DOM 支持 el()/iconSvg()/getBoundingClientRect()。
  //
  // 本用例只钉「下一轮查词必须把上一轮的说明面退掉」这一条——它是
  // grammar-tooltip-single-surface.test.js 那 17 条**没有**覆盖的一半
  // （那边测 hover/钉住/收起/zoom，不驱动 renderPopup）。
  const tooltip = new FakeElement('div');
  tooltip.classList.add('grammar-tooltip');
  tooltip.classList.add('is-pinned');
  tooltip.style.display = 'block';
  const title = new FakeElement('div');
  title.classList.add('grammar-tooltip-title');
  title.textContent = '-ている';
  const body = new FakeElement('div');
  body.classList.add('grammar-tooltip-body');
  body.textContent = 'Indicates an action in progress.';
  tooltip.append(title, body);
  context.document.body.append(tooltip);

  stubRenderPopupRuntime(context, container);
  context.window.lookupEntries = [];
  context.window.kanjiResults = [];
  context.window.renderPopup();

  assert.equal(tooltip.style.display, 'none',
    'a new lookup closes the previous conjugation detail surface');
  assert.equal(tooltip.classList.contains('is-pinned'), false,
    'a new lookup also drops the pinned state, not just visibility');
  assert.equal(title.textContent, '',
    'a closed detail surface cannot retain the previous conjugation title');
  assert.equal(body.textContent, '',
    'a closed detail surface cannot retain the previous grammar text');

  const css = fs.readFileSync(popupCssPath, 'utf8');
  const rule = css.match(/\.grammar-tooltip\s*\{([^}]*)\}/);
  assert.ok(rule, '.grammar-tooltip rule must exist');
  assert.ok(/background\s*:\s*var\(--surface-container-high\)\s*;/.test(rule[1]),
    'conjugation detail uses an opaque themed surface (BUG-2037)');
  assert.ok(/border-radius\s*:\s*8px\s*;/.test(rule[1]),
    'conjugation detail keeps the shared popup radius');
  assert.ok(!/width\s*:\s*100%\s*;/.test(rule[1]),
    'conjugation detail is an anchored tooltip, not a full-width bottom sheet');
}

testEmSizedWideImagesUseHorizontalScrollWrapper();
testSanseidoEmAccentImageStaysInlineAndPointsAtDictionaryMedia();
testGlossImageScrollWrapperIsInline();
testLargeRasterImagesMarkedAsEmUseNaturalWidthAfterLoad();
testExplicitContentImageDimensionsDefaultToPixelUnits();
testDimensionlessGaijiSvgLocksItsInlineMetrics();
testPixelImagesWithBadDeclaredAspectUseNaturalWidthAfterLoad();
testTappingDefinitionImageOpensLightbox();
testTapOnGlossaryTextSelectsWord();
testTapOnEntryCardWhitespaceKeepsLayer();
testTapOnPopupBackgroundFiresTapOutside();
testTapInsideKanjiCardKeepsLayer();
testTapInKanjiSectionGapKeepsLayer();
testTapOnKanjiCardValueSelectsWord();
testTapOnKanjiCardValueWithChildFiresTapOutside();
testEntryWhitespaceWithChildFiresTapOutside();
testEntryWhitespaceWithoutChildKeepsLayer();
testKanjiSectionWhitespaceWithChildFiresTapOutside();
testKanjiSectionWhitespaceWithoutChildKeepsLayer();
testGlossaryTextWithChildClosesDescendants();
testBackgroundFiresTapOutsideRegardlessOfChild();
testFavoriteButtonWithChildDoesNotDismiss();
testFavoriteButtonWithoutChildDoesNotDismiss();
testAudioAndMineButtonsStillGuarded();
testTapOnImagePixelsOpensLightbox();
testTapInImageContainerWhitespaceDoesNotOpenLightbox();
testFrequencyAndPitchSectionsDoNotRenderCrowdedTitles();
testStructuredContentTablesUseHorizontalScrollContainer();
testFormOfGlossaryArrayRendersSeparatedTermAndTags();
testKanjiCardRendersAllFields();
testKanjiCardEmptyPayloadRendersNothing();
testKanjiCardOmitsAbsentFields();
testRenderPopupShowsKanjiCardWithNoTermEntries();
testRenderPopupNoKanjiNoEntriesShowsNoResults();
testConjugationDescriptionUsesPopupCardAndClosesOnNextLookup();
testSelectionHighlightReturnsBoundsForPopupPositioning();
// TODO: testLongPress* tests access document.__listeners.touchstart but popup.js
// registers touchstart on per-entry summary elements. Rewrite tests to create a
// dictionary entry, then fire touchstart on the summary element's own listener.
// testLongPressTimerSurvivesEarlyTouchEnd();
// testRepeatedTouchStartDoesNotCancelPendingLongPress();
// testLongPressFallsBackFromElementToTextNode();

testMineEntryDoesNotReuseAudioFromPreviousExpression().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testMiningResolvesFreshAudioEvenWhenCacheHoldsSameWord().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testWordAudioBridgesCarryMatchedSource().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testLookupTimeDetectionSetsAccurateStateForExistingCard().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testLookupTimeDetectionSetsMineableStateForAbsentCard().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testRelookupAfterDeletionDetectsMineableAndReMines().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testMineButtonReMinesAfterCardDeletedWithoutReopening().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testMineButtonDoesNotDuplicateWhenCardStillExists().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testFailedMineDoesNotRefreshIntoSuccessAfterDuplicateCheck().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testLatestMinedCardCanBeOverwrittenInPlace().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testMiningNextCardDowngradesPreviousFromEditable().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testNoNoteIdNeverBecomesEditableLatest().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testOverwriteScopeAllPromotesEarlierCardToEditable().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testOverwriteScopeLatestKeepsEarlierCardOrdinary().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// TODO-1007/1008: clicking ✓ on a card that exists but is NOT this session's
// editable latest must hand the full payload to the host `minedCardAction`
// handler (action sheet: overwrite / add duplicate / view+open), NOT silently
// return. The host echoes the post-action {ankiConnect, noteId}; the button then
// re-detects mined state. Root-cause fix for "clicking ✓ did nothing".
async function testClickingMinedCheckInvokesHostActionSheet() {
  const context = loadPopup();
  // BUG-1064：模拟 app 内宿主（自带原生 minedCardAction 对话框）。
  context.window.__fushiMinedCardActionNative = true;
  context.window.allowDupes = false;
  const actionCalls = [];
  let duplicateChecks = 0;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') {
      duplicateChecks++;
      return Promise.resolve(true); // card is in Anki
    }
    // scope=latest / AnkiDroid: no editable-latest promotion.
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'minedCardAction') {
      actionCalls.push(payload);
      // Host applied "overwrite" and returns the chosen note id.
      return Promise.resolve({ ankiConnect: true, noteId: 4242 });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeaderFor(context, '辞書');
  await flush(); // lookup-time duplicateCheck → mined ✓ (ordinary, not latest)

  assert.equal(mineButton.dataset.mined, '1', 'existing card detected as mined');
  assert.notEqual(mineButton.dataset.latest, '1',
    'an ordinary existing card is not the editable latest');
  assert.equal(mineButton.textContent, '✓', 'ordinary mined shows plain ✓');

  await mineButton.onclick();
  await flush();

  assert.equal(actionCalls.length, 1,
    'clicking ✓ must invoke the host minedCardAction (not a silent return)');
  // The full mine payload (expression/reading) is forwarded so the host can find
  // matching notes and overwrite/add with the freshly-built fields.
  assert.equal(actionCalls[0].expression, '辞書',
    'the mine payload (expression) is handed to the host');
  // After the action, the host-returned note id promotes it to editable latest.
  assert.equal(mineButton.dataset.mined, '1', 'still mined after the action');
}

testClickingMinedCheckInvokesHostActionSheet().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// BUG-1064 —— app 外表面（Windows 裸 WebView2 剪贴板面板 / 瞬态查词窗、浏览器扩展）：
// 这些宿主没有 Flutter 层可以呈现「卡片已在 Anki 中」对话框，它们的 minedCardAction
// 只会立刻拿到 null。旧代码把这个 null 当作「宿主已处理」，于是点已制卡的 ✓ 什么都
// 不发生（用户报「app 外重复制卡点击没反应」，而主页同一操作正常）。现在 popup.js 在
// 自己的 WebView 里画同一套选择，数据走 findMinedMatches，动作复用 updateEntry /
// mineEntry。以下四条钉死这条车道。
//
// 这些用例故意不设置 window.__fushiMinedCardActionNative（= app 外宿主）。

// 面板里按可见文字找按钮（i18n 未注入时 popup.js 用中文兜底文案）。
function findPanelButton(context, label) {
  const panel = context.document.querySelector('.mined-action-panel');
  assert.ok(panel, 'the in-page action panel was not rendered');
  const visit = (node) => {
    if (node.tagName === 'BUTTON' && node.textContent === label) return node;
    for (const child of node.children ?? []) {
      const found = visit(child);
      if (found) return found;
    }
    return null;
  };
  const button = visit(panel);
  assert.ok(button, `panel button not found: ${label}`);
  return button;
}

function stubAppExternalHost(context, {matches, calls, openOutcome = 'opened'}) {
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    // BUG-2051：↗ 现在在 app 内外走同一根桥（原生侧已把它列入 DEFERRED），宿主回
    // 三态结局名；null 专指「这个宿主根本没接这根桥」（浏览器扩展的 shim）。
    if (name === 'openInAnki') {
      calls.openInAnki.push(payload);
      return Promise.resolve(openOutcome);
    }
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    // The app-external native layer resolves this one with an immediate null —
    // exactly the degradation this bug is about.
    if (name === 'minedCardAction') {
      calls.minedCardAction.push(payload);
      return Promise.resolve(null);
    }
    if (name === 'findMinedMatches') {
      calls.findMinedMatches.push(payload);
      return Promise.resolve(matches);
    }
    if (name === 'mineEntry') {
      calls.mineEntry.push(payload);
      return Promise.resolve({ ankiConnect: true, noteId: 111 });
    }
    if (name === 'updateEntry') {
      calls.updateEntry.push(payload);
      return Promise.resolve({ ankiConnect: true, noteId: payload.noteId });
    }
    if (name === 'openMinedNote') {
      calls.openMinedNote.push(payload);
      return Promise.resolve(true);
    }
    return Promise.resolve(true);
  };
}

function newCalls() {
  return {
    minedCardAction: [], findMinedMatches: [], mineEntry: [],
    updateEntry: [], openMinedNote: [], openInAnki: [],
  };
}

async function testAppExternalMinedClickShowsInPagePanelAndCanAddDuplicate() {
  const context = loadPopup();
  context.window.allowDupes = true;
  const calls = newCalls();
  stubAppExternalHost(context, {
    matches: [{ noteId: 9001, preview: '刀 — 既存カード' }],
    calls,
  });

  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '1', 'lookup-time detection marks it mined');

  const click = mineButton.onclick();
  await flush();

  assert.equal(calls.minedCardAction.length, 0,
    'an app-external host must NOT be handed minedCardAction (it only ever replies null)');
  assert.equal(calls.findMinedMatches.length, 1,
    'the panel asks the host for the existing cards');
  assert.ok(context.document.querySelector('.mined-action-panel'),
    'clicking a mined ✓ outside the app must show the in-page action panel, never nothing');

  findPanelButton(context, '新增为重复卡').onclick();
  await click;
  await flush();

  assert.equal(calls.mineEntry.length, 1, '「新增为重复卡」 mines a new card');
  // 反馈 _3tWQR6J2G / BUG-2605 同口径：用户明确选了「新增为重复卡」，请求必须带单次放行标记，
  // 否则后端按全局 allowDupes（默认关）判重复拒掉。
  assert.equal(calls.mineEntry[0].allowDuplicate, 'true',
    'an explicit duplicate add carries allowDuplicate');
  assert.equal(context.document.querySelector('.mined-action-panel'), null,
    'the panel closes after the action');
  assert.equal(mineButton.disabled, false, 'the button is never left disabled');
}

// 反馈 _3tWQR6J2G：浏览器扩展里「卡片已在 Anki 中」面板底板透明，下面词条的字与面板上
// 的字叠在一起。扩展的主题变量与 data-theme 落在 shadow root 内的 #entries-container 上，
// 面板挂在 shadow root 本身时继承不到，background 的 var() 落空成透明。面板必须挂进容器。
async function testExtensionMinedPanelMountsInsideThemedContainer() {
  const context = loadPopup();
  context.window.allowDupes = true;
  const calls = newCalls();
  stubAppExternalHost(context, {
    matches: [{ noteId: 9001, preview: '刀 — 既存カード' }],
    calls,
  });
  const shadow = context.document.createElement('div');
  const container = context.document.createElement('div');
  container.id = 'entries-container';
  shadow.appendChild(container);
  shadow.getElementById = (id) => (id === 'entries-container' ? container : null);
  context.window.__fushiRoot = shadow;

  const mineButton = buildMineHeader(context);
  await flush();
  const click = mineButton.onclick();
  await flush();

  const isBackdrop = (node) => !!node.classList?.contains('mined-action-backdrop');
  const backdrop = container.children.find(isBackdrop);
  assert.ok(backdrop,
    'the mined-card panel must mount inside #entries-container so it inherits the popup theme');
  assert.equal(shadow.children.filter(isBackdrop).length, 0,
    'never as a bare shadow-root child (no theme variables there → transparent panel)');

  const findButton = (node, label) => {
    if (node.tagName === 'BUTTON' && node.textContent === label) return node;
    for (const child of node.children ?? []) {
      const found = findButton(child, label);
      if (found) return found;
    }
    return null;
  };
  const add = findButton(backdrop, '新增为重复卡');
  assert.ok(add, 'panel button not found');
  add.onclick();
  await click;
  await flush();
  assert.equal(calls.mineEntry.length, 1);
  assert.equal(container.children.filter(isBackdrop).length, 0, 'the panel closes');
}

testExtensionMinedPanelMountsInsideThemedContainer().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

async function testAppExternalPanelOverwriteUsesUpdateEntry() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const calls = newCalls();
  stubAppExternalHost(context, {
    matches: [{ noteId: 9002, preview: '刀 — 古いカード' }],
    calls,
  });

  const mineButton = buildMineHeader(context);
  await flush();
  const click = mineButton.onclick();
  await flush();

  findPanelButton(context, '覆写这张卡').onclick();
  await click;
  await flush();

  assert.equal(calls.updateEntry.length, 1, '「覆写这张卡」 overwrites in place');
  assert.equal(calls.updateEntry[0].noteId, 9002, 'the chosen note id is overwritten');
  assert.equal(calls.mineEntry.length, 0, 'overwriting must not also create a card');
}

// 拍板 b3m0LAqu-p：已有卡一行可以把主释义换成另一本词典的释义，换完能撤销；面板不关，
// 不走覆写 / 新增两条写路径。
async function testAppExternalPanelSwapsMainDefinition() {
  const context = loadPopup();
  context.window.lookupEntries = [{
    expression: '辞書', reading: 'じしょ', matched: '辞書', rules: [],
    frequencies: [], pitches: [],
    glossaries: [
      { dictionary: '甲辞典', content: '"甲の語釈"', definitionTags: '', termTags: '' },
      { dictionary: '乙辞典', content: '"乙の語釈"', definitionTags: '', termTags: '' },
    ],
  }];
  const calls = newCalls();
  stubAppExternalHost(context, {
    matches: [
      { noteId: 9002, noteCollection: 'c', preview: '旧', canSwapMainDefinition: true },
      { noteId: 9003, noteCollection: 'c', preview: '別' },
    ],
    calls,
  });
  const swaps = [];
  const base = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name !== 'swapMainDefinition') return base(name, payload);
    swaps.push(payload);
    return Promise.resolve(payload.undo
      ? { ok: true, message: '已恢复', canUndo: false }
      : { ok: true, message: '已换', canUndo: true });
  };

  const mineButton = buildMineHeader(context);
  await flush();
  const click = mineButton.onclick();
  await flush();

  const panel = context.document.querySelector('.mined-action-panel');
  const all = (node, cls, out = []) => {
    if (node.classList?.contains(cls)) out.push(node);
    for (const child of node.children ?? []) all(child, cls, out);
    return out;
  };
  assert.equal(all(panel, 'mined-definition-toggle').length, 1,
    'only the card whose backend can do it offers the swap');
  findPanelButton(context, '换主释义').onclick();
  assert.deepStrictEqual(
    all(panel, 'mined-definition-choice').map((node) => node.textContent), ['甲辞典', '乙辞典']);
  await findPanelButton(context, '乙辞典').onclick();
  await flush();

  assert.equal(swaps.length, 1);
  assert.equal(swaps[0].noteId, 9002);
  assert.equal(swaps[0].dictionary, '乙辞典');
  assert.ok(swaps[0].fields.singleGlossaries.includes('乙の語釈'));
  assert.equal(all(panel, 'mined-definition-status')[0].textContent, '已换');
  assert.ok(context.document.querySelector('.mined-action-panel'), 'the panel stays open');

  await findPanelButton(context, '撤销').onclick();
  await flush();
  assert.equal(swaps[1].undo, true);
  assert.equal(swaps[1].fields, undefined);
  assert.equal(all(panel, 'mined-definition-undo')[0].style.display, 'none');

  findPanelButton(context, '取消').onclick();
  await click;
  assert.equal(calls.updateEntry.length + calls.mineEntry.length, 0);
}

testAppExternalPanelSwapsMainDefinition().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// 反馈 NRFGJuBBVY：✓ 上的提示只写宿主做得到的事；刚覆写过的卡在面板里能撤销。
async function testMinedHintFollowsHostAndOverwriteCanBeUndone() {
  for (const [reply, hint] of [
    [true, '右键或长按：覆写 / 查看已有卡片'],
    [{ duplicate: true, manageable: true }, '右键或长按：覆写 / 查看已有卡片'],
    [{ duplicate: true, manageable: false }, '右键或长按：新增为重复卡'],
  ]) {
    const context = loadPopup();
    const calls = newCalls();
    stubAppExternalHost(context, {
      matches: [
        { noteId: 9002, noteCollection: 'c', preview: '旧', canUndoOverwrite: true },
        { noteId: 9003, noteCollection: 'c', preview: '別' },
      ],
      calls,
    });
    const undone = [];
    const base = context.window.flutter_inappwebview.callHandler;
    context.window.flutter_inappwebview.callHandler = (name, payload) => {
      if (name === 'duplicateCheck') return Promise.resolve(reply);
      if (name !== 'undoUpdateEntry') return base(name, payload);
      undone.push(payload);
      return Promise.resolve({ ok: true, message: '已恢复', canUndo: false });
    };
    const mineButton = buildMineHeader(context);
    await flush();
    assert.equal(mineButton.dataset.mined, '1');
    assert.equal(context.minedManageHint(), hint);

    const click = mineButton.onclick();
    await flush();
    const panel = context.document.querySelector('.mined-action-panel');
    const all = (node, cls, out = []) => {
      if (node.classList?.contains(cls)) out.push(node);
      for (const child of node.children ?? []) all(child, cls, out);
      return out;
    };
    const buttons = all(panel, 'mined-overwrite-undo');
    assert.equal(buttons.length, 1, 'only the card that was just overwritten offers the undo');
    await buttons[0].onclick();
    await flush();
    assert.deepStrictEqual({ ...undone[0] }, { noteId: 9002, noteCollection: 'c' });
    assert.equal(all(panel, 'mined-definition-status')[0].textContent, '已恢复');
    assert.equal(buttons[0].style.display, 'none');
    findPanelButton(context, '取消').onclick();
    await click;
    assert.equal(calls.updateEntry.length + calls.mineEntry.length, 0);
  }
}

testMinedHintFollowsHostAndOverwriteCanBeUndone().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

async function testAppExternalPanelCancelWritesNothing() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const calls = newCalls();
  stubAppExternalHost(context, {
    matches: [{ noteId: 9003, preview: '刀' }],
    calls,
  });

  const mineButton = buildMineHeader(context);
  await flush();
  const click = mineButton.onclick();
  await flush();

  findPanelButton(context, '取消').onclick();
  await click;
  await flush();

  assert.equal(calls.mineEntry.length, 0, 'cancel must not create a card');
  assert.equal(calls.updateEntry.length, 0, 'cancel must not overwrite a card');
  assert.equal(mineButton.dataset.mined, '1', 'the card is still mined after cancelling');
  assert.equal(context.document.querySelector('.mined-action-panel'), null,
    'cancel closes the panel');
}

// 探测时显示已制卡，但反查发现 Anki 里其实已经没有这张卡（别处删了）→ 不弹面板，
// 直接按新卡重制。与 app 内 runAnkiMinedCardAction 的 matches.isEmpty → mineNew 同语义。
async function testAppExternalMinedClickReminesWhenCardIsGone() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const calls = newCalls();
  stubAppExternalHost(context, { matches: [], calls });

  const mineButton = buildMineHeader(context);
  await flush();
  await mineButton.onclick();
  await flush();

  assert.equal(context.document.querySelector('.mined-action-panel'), null,
    'no panel when there is nothing to choose between');
  assert.equal(calls.mineEntry.length, 1, 'a vanished card is re-mined, not silently ignored');
}

// 反馈 _3tWQR6J2G：浏览器扩展的 shim 列不出命中卡（findMinedMatches 回 null）。此前 null
// 被当成「卡已不在」直接重制 → 后端判重复拒掉，用户只看到「已存在」、没有任何选择。现在：
// 卡仍在（duplicateCheck 真）就照样弹面板问（只剩「新增为重复卡 / 取消」），选了新增带
// allowDuplicate；卡真不在了才重制。
async function testExtensionHostWithoutMatchListStillAsksBeforeDuplicate() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const calls = newCalls();
  stubAppExternalHost(context, { matches: null, calls });

  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '1');
  const click = mineButton.onclick();
  // 多一次 duplicateCheck 再核：多排几轮微任务。
  await flush();
  await flush();

  assert.ok(context.document.querySelector('.mined-action-panel'),
    'a host that cannot list matches must still ask instead of silently re-mining');
  assert.equal(calls.mineEntry.length, 0, 'nothing is mined before the user decides');
  findPanelButton(context, '新增为重复卡').onclick();
  await click;
  await flush();
  assert.equal(calls.mineEntry.length, 1);
  assert.equal(calls.mineEntry[0].allowDuplicate, 'true');
}

async function testExtensionHostWithoutMatchListCancelWritesNothing() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const calls = newCalls();
  stubAppExternalHost(context, { matches: null, calls });

  const mineButton = buildMineHeader(context);
  await flush();
  const click = mineButton.onclick();
  // 多一次 duplicateCheck 再核：多排几轮微任务。
  await flush();
  await flush();
  findPanelButton(context, '取消').onclick();
  await click;
  await flush();
  assert.equal(calls.mineEntry.length, 0, 'cancel must not create a card');
  assert.equal(mineButton.dataset.mined, '1');
}

async function testExtensionHostWithoutMatchListReminesWhenCardIsGone() {
  const context = loadPopup();
  context.window.allowDupes = false;
  const calls = newCalls();
  stubAppExternalHost(context, { matches: null, calls });
  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '1');
  // 查词后卡在 Anki 里被删了：点 ✓ 时再核为假 → 不弹面板，按新卡重制（不带重复标记）。
  const original = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) =>
    (name === 'duplicateCheck' ? Promise.resolve(false) : original(name, payload));
  await mineButton.onclick();
  await flush();
  assert.equal(context.document.querySelector('.mined-action-panel'), null);
  assert.equal(calls.mineEntry.length, 1);
  assert.equal(calls.mineEntry[0].allowDuplicate, undefined,
    'a plain re-mine must not carry the duplicate override');
}

testExtensionHostWithoutMatchListStillAsksBeforeDuplicate().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testExtensionHostWithoutMatchListCancelWritesNothing().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testExtensionHostWithoutMatchListReminesWhenCardIsGone().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testAppExternalMinedClickShowsInPagePanelAndCanAddDuplicate().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testAppExternalPanelOverwriteUsesUpdateEntry().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testAppExternalPanelCancelWritesNothing().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testAppExternalMinedClickReminesWhenCardIsGone().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// 反馈 E0sdqm4h-F / PR #2980 审查：「允许重复」开着时单击已制卡 ✓ 直接再制一张——判据在
// 宿主（app 内 runAnkiMinedCardAction / app 外 findMinedMatches 回 {mineNew:true} / 扩展经
// /api/duplicate 的 allowDuplicates），popup.js 不读任何本地 allowDupes。右键 / 长按（「管理」
// 手势）带 openChooser:true，永远弹选择单，覆写指定旧卡 / 查看不因允许重复而消失。
function stubDupesAwareExternalHost(context, calls, allowDupes) {
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'openInAnki') return Promise.resolve('opened');
    if (name === 'findMinedMatches') {
      calls.findMinedMatches.push(payload);
      if (allowDupes && payload.openChooser !== true) {
        return Promise.resolve({ mineNew: true });
      }
      return Promise.resolve([{ noteId: 9001, preview: '刀 — 既存カード' }]);
    }
    if (name === 'mineEntry') {
      calls.mineEntry.push(payload);
      return Promise.resolve({ ankiConnect: true, noteId: 222 });
    }
    if (name === 'updateEntry') {
      calls.updateEntry.push(payload);
      return Promise.resolve({ ankiConnect: true, noteId: payload.noteId });
    }
    return Promise.resolve(true);
  };
}

async function testAppExternalAllowDupesTapMinesDirectlyWithoutPanel() {
  const context = loadPopup();
  const calls = newCalls();
  stubDupesAwareExternalHost(context, calls, true);
  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '1');

  await mineButton.onclick();
  await flush();

  assert.equal(calls.findMinedMatches.length, 1);
  assert.equal(calls.findMinedMatches[0].openChooser, false,
    'a plain tap tells the host it is NOT the manage gesture');
  assert.equal(context.document.querySelector('.mined-action-panel'), null,
    'allow-duplicates on: a tap must not open the overwrite / add chooser');
  assert.equal(calls.mineEntry.length, 1, 'the tap mines a new card directly');
  assert.equal(calls.mineEntry[0].allowDuplicate, 'true',
    'the direct add carries the duplicate override, same as the in-app mineNew');
}

async function testAppExternalManageGestureAlwaysOpensChooser() {
  const context = loadPopup();
  const calls = newCalls();
  stubDupesAwareExternalHost(context, calls, true);
  const mineButton = buildMineHeader(context);
  await flush();
  // 反馈 3UHYaFPP8g / BUG-842: the hint is the DOM-drawn .fushi-btn-tip (via
  // setInlineButtonTip), never the native `title` — on the off-screen WebView2
  // the native tooltip is positioned in unscaled coordinates and lands over the
  // previous entry.
  assert.ok(!mineButton.title, 'a mined ✓ must not use the native title tooltip');
  assert.ok(!mineButton.hasAttribute('title'), 'a mined ✓ must not carry a title attribute');
  assert.ok(mineButton.dataset.fushiTip, 'a mined ✓ advertises the manage gesture in its DOM tooltip');
  assert.equal(mineButton.getAttribute('aria-label'), mineButton.dataset.fushiTip,
    'the manage hint stays accessible via aria-label');

  let prevented = false;
  mineButton.dispatchEvent({
    type: 'contextmenu',
    pointerType: 'mouse',
    preventDefault() { prevented = true; },
    stopPropagation() {},
  });
  await flush();
  await flush();

  assert.equal(prevented, true, 'right-click on a mined ✓ replaces the native menu');
  assert.equal(calls.findMinedMatches.length, 1);
  assert.equal(calls.findMinedMatches[0].openChooser, true);
  assert.ok(context.document.querySelector('.mined-action-panel'),
    'even with allow-duplicates on, the manage gesture opens the chooser');
  assert.equal(calls.mineEntry.length, 0, 'nothing is mined before the user decides');

  findPanelButton(context, '覆写这张卡').onclick();
  await flush();
  await flush();
  assert.equal(calls.updateEntry.length, 1, 'overwrite of a specific old card stays reachable');
  assert.equal(calls.updateEntry[0].noteId, 9001);
}

async function testManageGestureIgnoredOnUnminedButton() {
  const context = loadPopup();
  const calls = newCalls();
  stubDupesAwareExternalHost(context, calls, true);
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'findMinedMatches') calls.findMinedMatches.push(payload);
    return Promise.resolve(null);
  };
  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '');
  let prevented = false;
  mineButton.dispatchEvent({
    type: 'contextmenu',
    pointerType: 'mouse',
    preventDefault() { prevented = true; },
    stopPropagation() {},
  });
  await flush();
  // 没制过卡的「＋」次级手势归长按菜单（牌组 / 方案 / 高级制卡）；覆写 / 新增菜单不出来。
  assert.equal(prevented, true, 'the "+" menu owns the secondary gesture');
  assert.equal(calls.findMinedMatches.length, 0);
}

async function testNativeLanePassesOpenChooserIntent() {
  const context = loadPopup();
  context.window.__fushiMinedCardActionNative = true;
  const intents = [];
  context.window.flutter_inappwebview.callHandler = (name, payload, extra) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'minedCardAction') {
      intents.push(extra);
      return Promise.resolve({ ankiConnect: false, noteId: null });
    }
    return Promise.resolve(true);
  };
  const mineButton = buildMineHeader(context);
  await flush();
  await mineButton.onclick();
  await flush();
  mineButton.dispatchEvent({
    type: 'keydown',
    key: 'ContextMenu',
    preventDefault() {},
    stopPropagation() {},
  });
  await flush();
  await flush();
  assert.equal(intents.length, 2);
  assert.deepEqual(JSON.parse(JSON.stringify(intents[0])), { openChooser: false },
    'a tap hands the host openChooser:false (allow-duplicates may add directly)');
  assert.deepEqual(JSON.parse(JSON.stringify(intents[1])), { openChooser: true },
    'the menu key hands the host openChooser:true (always the chooser)');
}

// 反馈 3UHYaFPP8g：✓ / ♪ 的「长按」以前只认 touch / pen，桌面鼠标按住不放什么都不发生，
// 可提示写的是「右键或长按」。现在长按 / 右键 / 菜单键共用 bindPopupSecondaryActionTriggers，
// 鼠标主键按住同样打开次级菜单。
function pointerEvent(type, extra) {
  return Object.assign({
    type,
    pointerType: 'mouse',
    button: 0,
    clientX: 10,
    clientY: 10,
    preventDefault() {},
    stopPropagation() {},
  }, extra || {});
}

function pendingLongPressTimers(context) {
  return [...context.__timers.values()].filter(
    (timer) => !timer.cleared && timer.delay === 450);
}

function fireLongPressTimer(context) {
  const timers = pendingLongPressTimers(context);
  assert.equal(timers.length, 1, 'exactly one long-press timer is armed');
  timers[0].cleared = true;
  timers[0].callback();
}

async function testMouseLongPressOnMinedButtonOpensChooser() {
  const context = loadPopup();
  const calls = newCalls();
  stubDupesAwareExternalHost(context, calls, true);
  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '1');

  mineButton.dispatchEvent(pointerEvent('pointerdown'));
  fireLongPressTimer(context);
  await flush();
  await flush();

  assert.equal(calls.findMinedMatches.length, 1,
    'a mouse long-press on a mined ✓ is the manage gesture');
  assert.equal(calls.findMinedMatches[0].openChooser, true);
  assert.ok(context.document.querySelector('.mined-action-panel'),
    'the mouse long-press opens the overwrite / view chooser');

  // 松手后内核补发的 click 不能再当单击制一张。
  mineButton.dispatchEvent(pointerEvent('pointerup'));
  await mineButton.onclick({ type: 'click', detail: 1 });
  await flush();
  assert.equal(calls.findMinedMatches.length, 1, 'the follow-up click is swallowed');
  assert.equal(calls.mineEntry.length, 0, 'nothing is mined by the release');
}

async function testMouseLongPressArmingRules() {
  const context = loadPopup();
  const calls = newCalls();
  stubDupesAwareExternalHost(context, calls, true);
  const mineButton = buildMineHeader(context);
  await flush();

  // 右键按下不武装长按（右键走 contextmenu）。
  mineButton.dispatchEvent(pointerEvent('pointerdown', { button: 2 }));
  assert.equal(pendingLongPressTimers(context).length, 0, 'right button does not arm');

  // 鼠标主键按住后拖出容差 = 框选 / 拖动，不是长按。
  mineButton.dispatchEvent(pointerEvent('pointerdown'));
  assert.equal(pendingLongPressTimers(context).length, 1, 'primary mouse button arms');
  mineButton.dispatchEvent(pointerEvent('pointermove', { clientX: 40 }));
  assert.equal(pendingLongPressTimers(context).length, 0, 'moving past tolerance cancels');

  // 按住不到时长就松手 = 普通单击。
  mineButton.dispatchEvent(pointerEvent('pointerdown'));
  mineButton.dispatchEvent(pointerEvent('pointerup'));
  assert.equal(pendingLongPressTimers(context).length, 0, 'an early release cancels');
  await flush();
  assert.equal(calls.findMinedMatches.length, 0, 'no manage gesture fired');
}

async function testMouseLongPressOnUnminedButtonOwnsMineMenu() {
  const context = loadPopup();
  const asked = [];
  context.window.flutter_inappwebview.callHandler = (name) => {
    asked.push(name);
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'miningDecks') return Promise.resolve({ decks: [], current: null });
    return Promise.resolve(null);
  };
  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.dataset.mined, '');
  mineButton.dispatchEvent(pointerEvent('pointerdown'));
  assert.equal(pendingLongPressTimers(context).length, 1,
    'a "+" offers its own menu (deck / scheme / advanced)');
  fireLongPressTimer(context);
  await flush();
  assert.ok(asked.includes('miningDecks'), 'the "+" menu asks for decks');
  assert.ok(!asked.includes('findMinedMatches'), 'and never the overwrite chooser');
  mineButton.dispatchEvent(pointerEvent('pointerup'));

  // 问回来什么都没有：次级手势不再拦，长按不武装。
  mineButton.dispatchEvent(pointerEvent('pointerdown'));
  assert.equal(pendingLongPressTimers(context).length, 0,
    'nothing to offer, so a long-press never arms');
}

async function testMouseLongPressOnAudioButtonOpensSourceMenu() {
  const context = loadPopup();
  const opened = [];
  context.openAudioSourceMenu = (button, request, options) => {
    opened.push({ expression: request.expression, focusFirst: options.focusFirst });
  };
  const button = context.createAudioButton({ expression: '刀', reading: '刀' }, 0);

  button.dispatchEvent(pointerEvent('pointerdown'));
  fireLongPressTimer(context);
  assert.deepEqual(JSON.parse(JSON.stringify(opened)),
    [{ expression: '刀', focusFirst: false }],
    'a mouse long-press on ♪ opens the source menu');
  assert.equal(button.dataset.fushiSuppressClick, '1',
    'the follow-up click must not also play the default source');
  await button.onclick({ type: 'click', detail: 1 });
  assert.equal(button.dataset.fushiSuppressClick, undefined, 'the swallow is one-shot');

  // 右键与菜单键仍走同一入口。
  button.dispatchEvent(pointerEvent('pointerdown', { button: 2 }));
  button.dispatchEvent(pointerEvent('contextmenu'));
  button.dispatchEvent({
    type: 'keydown', key: 'F10', shiftKey: true,
    preventDefault() {}, stopPropagation() {},
  });
  assert.deepEqual(opened.map((o) => o.focusFirst), [false, false, true]);
}

// 这几条在旧实现上会卡在「等用户在面板里选」——一个永不 settle 的 promise 不会报错，
// 进程照样 0 退出。所以记账：退出时还没跑完的一律判红（不让挂起冒充通过）。
const pendingAllowDupesTests = new Set();
process.on('exit', () => {
  if (pendingAllowDupesTests.size === 0) return;
  console.error('allow-duplicates tests never finished:', [...pendingAllowDupesTests]);
  process.exitCode = 1;
});
for (const t of [
  testAppExternalAllowDupesTapMinesDirectlyWithoutPanel,
  testAppExternalManageGestureAlwaysOpensChooser,
  testManageGestureIgnoredOnUnminedButton,
  testNativeLanePassesOpenChooserIntent,
  testMouseLongPressOnMinedButtonOpensChooser,
  testMouseLongPressArmingRules,
  testMouseLongPressOnUnminedButtonOwnsMineMenu,
  testMouseLongPressOnAudioButtonOpensSourceMenu,
]) {
  pendingAllowDupesTests.add(t.name);
  t().then(() => pendingAllowDupesTests.delete(t.name)).catch((error) => {
    pendingAllowDupesTests.delete(t.name);
    console.error(error);
    process.exitCode = 1;
  });
}

// BUG-2051 ↗「在 Anki 中打开卡片」——app 内外**同一根桥、同一条判据**。
//
// 旧实现按宿主能力分两条：app 内交给 openInAnki，app 外自己先 findMinedMatches 反查
// note id 再 openMinedNote 打开。那条反查按第一字段**名**查，而画 ✓ 的查重是 Anki 内建
// 的第一字段 checksum（跨全部笔记类型）——同一个卡组混装两种笔记类型时两者答案相反：
// ✓ 说已制卡、↗ 说「没有找到已制的卡片」。页内那条整条删掉，判据只留一条。

function buildOpenAnkiButton(context) {
  const entry = {
    expression: '刀',
    reading: '刀',
    matched: '刀',
    frequencies: [],
    pitches: [],
    rules: [],
  };
  const header = context.createEntryHeader(entry, 0);
  const hasClass = (node, name) =>
    (node.className || '').split(/\s+/).includes(name) ||
    (node.classList && node.classList.contains(name));
  const visit = (node) => {
    if (hasClass(node, 'open-anki-button')) return node;
    for (const child of node.children ?? []) {
      const found = visit(child);
      if (found) return found;
    }
    return null;
  };
  const button = visit(header);
  assert.ok(button, 'open-in-Anki button was not created');
  return button;
}

async function clickOpenAnki(context, calls, openOutcome) {
  stubAppExternalHost(context, { matches: [{ noteId: 7001, preview: '刀' }], calls, openOutcome });
  const button = buildOpenAnkiButton(context);
  await flush();
  await button.onclick();
  await flush();
  return button;
}

// app 外表面（裸 WebView2 / galgame 浮窗）：不得再自己反查，必须交给宿主。
async function testAppExternalOpenInAnkiGoesToTheHostBridge() {
  const context = loadPopup();
  const calls = newCalls();
  const button = await clickOpenAnki(context, calls, 'opened');

  assert.equal(calls.openInAnki.length, 1,
    'the app-external ↗ must go through the host bridge, not an in-page lookup');
  assert.equal(calls.openInAnki[0].expression, '刀', 'the bridge is handed the word');
  assert.equal(calls.findMinedMatches.length, 0,
    'the by-field-name lookup is gone — it could not see a cross-note-type duplicate');
  assert.equal(calls.openMinedNote.length, 0, 'no note id is resolved any more');
  assert.equal(context.document.querySelector('.mined-action-panel'), null,
    'multiple cards are listed by Anki browser itself, not by an in-page panel');
  assert.equal(context.document.querySelector('.inline-hint'), null,
    'a successful open says nothing');
  assert.equal(button.disabled, false, 'the button is never left disabled');
}

// 「Anki 可达、但这个词现在一张卡都没有」必须与「打不开 Anki」说不同的话。
async function testOpenInAnkiNoMatchHintsInsteadOfSilence() {
  const context = loadPopup();
  const calls = newCalls();
  await clickOpenAnki(context, calls, 'noMatch');

  const hint = context.document.querySelector('.inline-hint');
  assert.ok(hint, 'a vanished card must say so, never fail silently');
  assert.equal(hint.textContent, '没有找到已制的卡片。');
}

async function testOpenInAnkiFailureSaysSo() {
  const context = loadPopup();
  const calls = newCalls();
  await clickOpenAnki(context, calls, 'failed');

  const hint = context.document.querySelector('.inline-hint');
  assert.ok(hint, 'an unreachable Anki must say so');
  assert.equal(hint.textContent, '无法在 Anki 中打开这张卡片。');
}

// null = 这个宿主没接这根桥（浏览器扩展的 bridge-shim 默认分支）。仍要提示，
// 绝不能退回「点了没反应」——那正是 BUG-1064 的原始症状。
async function testOpenInAnkiUnwiredHostStillHints() {
  const context = loadPopup();
  const calls = newCalls();
  await clickOpenAnki(context, calls, null);

  const hint = context.document.querySelector('.inline-hint');
  assert.ok(hint, 'an unwired host must not degrade to a dead button');
  assert.equal(hint.textContent, '无法在 Anki 中打开这张卡片。');
}

// app 内宿主走的是同一条路——没有第二条车道可以漂移。
async function testInAppOpenInAnkiUsesTheSameLane() {
  const context = loadPopup();
  context.window.__fushiMinedCardActionNative = true;
  const calls = newCalls();
  await clickOpenAnki(context, calls, 'opened');

  assert.equal(calls.openInAnki.length, 1,
    'the in-app host is handed the same bridge call');
  assert.equal(calls.findMinedMatches.length, 0,
    'neither lane runs an in-page orchestration any more');
}

testAppExternalOpenInAnkiGoesToTheHostBridge().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testOpenInAnkiNoMatchHintsInsteadOfSilence().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testOpenInAnkiFailureSaysSo().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testOpenInAnkiUnwiredHostStillHints().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testInAppOpenInAnkiUsesTheSameLane().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// ---------------------------------------------------------------------------
// BUG-1908：制卡失败必须**就地**说出来，且按钮态不许硬猜。
//
// galgame 浮窗是独立的 native WebView2 窗口，宿主的 Flutter toast 画在主 app 窗口
// 的 Overlay 上——游戏全屏时主窗在后台，那些 toast 一个也看不见。浮窗内唯一可见的
// 反馈通道是 showInlineHint（BUG-1064 为「app 外没有 Flutter toast 可用」而建）。
// ---------------------------------------------------------------------------

function inlineHintText(context) {
  const hint = context.document.querySelector('.inline-hint');
  return hint ? (hint.textContent || '') : null;
}

// 覆写（✓↩）失败：以前 result.message 被直接丢掉、并照画一个「成功」的绿勾。宿主
// （gal_hook_text_overlay_controller）**专门为覆写失败算好了**本地化文案，扔掉后那段
// Dart 在覆写路上成了没有消费者的死代码。
// 按钮态本身仍是 ✓：这条路进来时卡已经在 Anki 里，覆写成不成功它都还在；失败只是把
// 「最新可改」降级回普通 ✓。
async function testOverwriteFailureSaysWhyAndKeepsTheCard() {
  const context = loadPopup();
  context.window.allowDupes = true;
  let cardExists = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(cardExists);
    if (name === 'mineEntry') {
      cardExists = true;
      return Promise.resolve({ ankiConnect: true, noteId: 555 });
    }
    if (name === 'updateEntry') {
      // 覆写失败：宿主带回已本地化的原因（describeMineOutcome(overwrite: true)）。
      return Promise.resolve({
        ankiConnect: false,
        noteId: null,
        message: '字段映射对不上，Anki 拒绝了这张卡',
      });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeaderFor(context, '猫');
  await flush();
  await mineButton.onclick(); // 新制 → 成为「最新可改」✓↩
  await flush();
  assert.equal(mineButton.dataset.latest, '1', '前置条件：这张是最新可改');

  await mineButton.onclick(); // 覆写，失败
  await flush();

  assert.equal(inlineHintText(context), '字段映射对不上，Anki 拒绝了这张卡',
    '覆写失败必须就地说出宿主给的原因，不能把 message 丢掉');
  assert.equal(mineButton.dataset.mined, '1',
    '覆写失败原卡仍在 Anki 里，按钮不能退回可制卡 +');
  assert.notEqual(mineButton.dataset.latest, '1',
    '失败没有回带 note id → 从「最新可改」降级回普通 ✓');
  assert.equal(mineButton.textContent, '✓', '降级后是普通 ✓');
  assert.equal(mineButton.disabled, false, '按钮永不卡死');
}

// duplicate 走的正是 ankiConnect:false（error_log_service 的 MineResult.duplicate
// 分支 success:false）。此时 Anki 里**确定**有这张卡，以前被硬写成 +，↗「在 Anki 中
// 打开」还跟着藏起来——用户被告知「已存在」却没有任何入口。
// 修法不是回查 Anki（TODO-448 禁止），而是宿主把这个确定事实放进同一条 reply。
async function testDuplicateFailureShowsCheckmarkWithoutReQueryingAnki() {
  const context = loadPopup();
  context.window.allowDupes = false;
  let duplicateChecks = 0;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') {
      duplicateChecks += 1;
      return Promise.resolve(false); // 查词时没查到（探测与真相不一致）
    }
    if (name === 'mineEntry') {
      return Promise.resolve({
        ankiConnect: false,
        noteId: null,
        message: '卡片已存在',
        duplicate: true,
      });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush();
  assert.equal(mineButton.textContent, '+', '前置条件：查词时判为可制卡');
  assert.equal(duplicateChecks, 1, '只有查词那一次探测');

  await mineButton.onclick();
  await flush();

  assert.equal(duplicateChecks, 1,
    'TODO-448：失败后绝不回查 Anki（「先失败后成功」那次投诉的根因）');
  assert.equal(inlineHintText(context), '卡片已存在', '必须就地说出原因');
  assert.equal(mineButton.dataset.mined, '1',
    'duplicate = 卡确定在 Anki 里，不能画成可制卡 +');
  assert.equal(mineButton.textContent, '✓', '真实状态是已制卡 ✓');
}

// 反面：不带 duplicate 位的普通失败仍然停在 +（TODO-448 的「不确定就别翻」）。
// 这条与上一条成对，防止把 duplicate 的修法过度泛化成「失败就画 ✓」。
async function testNonDuplicateFailureStaysMineableAndStillSaysWhy() {
  const context = loadPopup();
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'mineEntry') {
      return Promise.resolve({
        ankiConnect: false,
        noteId: null,
        message: '还没选牌组',
      });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush();
  await mineButton.onclick();
  await flush();

  assert.equal(inlineHintText(context), '还没选牌组', '普通失败同样要说原因');
  assert.notEqual(mineButton.dataset.mined, '1',
    '没有 duplicate 位 = 状态不确定，必须停在可制卡 +，不许翻成 ✓');
  assert.equal(mineButton.textContent, '+', '不确定就停在 +');
}

// 桥自身 reject（Dart handler 抛 / JS 组包出错）以前只有 console.error —— 对用户
// 完全静默，与「点了没反应」无法区分（BUG-077 只修了「不卡死」，没修「说出来」）。
async function testBridgeRejectionIsNeverSilent() {
  const context = loadPopup();
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'mineEntry') return Promise.reject(new Error('bridge down'));
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush();
  await mineButton.onclick();
  await flush();

  const hint = inlineHintText(context);
  assert.ok(hint && hint.length > 0,
    '桥 reject 必须有可见提示，不能只写 console.error');
  assert.equal(mineButton.textContent, '+', '状态不可知 → 退回可点的 + 让用户重试');
  assert.equal(mineButton.disabled, false, 'BUG-077：永不卡死');
}

testOverwriteFailureSaysWhyAndKeepsTheCard().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testDuplicateFailureShowsCheckmarkWithoutReQueryingAnki().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testNonDuplicateFailureStaysMineableAndStillSaysWhy().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

testBridgeRejectionIsNeverSilent().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// BUG-3652：弹窗发起的制卡失败，宿主不再另弹 Flutter toast，按钮旁这条提示是唯一的
// 说法，而原因可能是一整句（「所有字段都是空的……」）。短提示仍是 1.8s，长句按字数
// 延长、封顶 6s——停 1.8s 的长句根本读不完。
async function testLongMineFailureReasonStaysLongEnoughToRead() {
  const context = loadPopup();
  const reason = '这张卡的所有字段都是空的，通常是所选笔记类型还没有配置字段映射。'
    + '请在 Anki 设置里给它的字段配置映射。';
  const delays = [];
  const realSetTimeout = context.setTimeout;
  context.setTimeout = (fn, ms) => {
    delays.push(ms);
    return realSetTimeout(() => {}, 0);
  };
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'mineEntry') {
      return Promise.resolve({ ankiConnect: false, noteId: null, message: reason });
    }
    return Promise.resolve(true);
  };

  const mineButton = buildMineHeader(context);
  await flush();
  await mineButton.onclick();
  await flush();

  assert.equal(inlineHintText(context), reason, '原因原样显示在按钮旁');
  assert.ok(delays.includes(context.inlineHintDurationMs(reason)),
    '提示的停留时长取自 inlineHintDurationMs');
  assert.ok(context.inlineHintDurationMs(reason) >= 4000,
    `长句至少停 4s，实际 ${context.inlineHintDurationMs(reason)}ms`);
  assert.equal(context.inlineHintDurationMs('制卡失败'), 1800, '短提示时长不变');
  assert.equal(context.inlineHintDurationMs('x'.repeat(500)), 6000, '封顶 6s');
}

testLongMineFailureReasonStaysLongEnoughToRead().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

// ---------------------------------------------------------------------------
// BUG-3652 续：制卡失败的原因恰好说一次（reportMineFailure）。
//
// 宿主（MineFailureNotice）负责「弹窗还在不在屏上」；popup.js 负责「还是不是发起的那一次」
// ——发起制卡的按钮在回包到达前被重渲染摘掉（换词 / 原地跳转 / 热槽复用），提示无处
// 可画，交回宿主 toast。宿主已 toast（hostReported）时弹窗闭嘴。
// ---------------------------------------------------------------------------

// 记下 mineFailureUnseen 的调用；mineEntry 的回包由 [settle] 控制何时到达。
function mineFailureHarness(context, reply) {
  const unseen = [];
  let settle = null;
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name, args) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'mineFailureUnseen') {
      unseen.push(JSON.parse(JSON.stringify(args)));
      return Promise.resolve(null);
    }
    if (name === 'mineEntry') {
      return new Promise((resolve) => { settle = () => resolve(reply); });
    }
    return Promise.resolve(null);
  };
  return { unseen, release: () => settle() };
}

function mountedMineButton(context) {
  const mineButton = buildMineHeader(context);
  let root = mineButton;
  while (root.parentNode) root = root.parentNode;
  const container = context.document.createElement('div');
  container.appendChild(root);
  return { mineButton, container };
}

async function testMineFailureSaidInlineWhileButtonStillOnPage() {
  const context = loadPopup();
  const reason = '没有选择卡组。';
  const h = mineFailureHarness(context, { ankiConnect: false, noteId: null, message: reason });
  const { mineButton } = mountedMineButton(context);
  await flush();
  const click = mineButton.onclick();
  await flush();
  h.release();
  await click;
  await flush();
  assert.equal(inlineHintText(context), reason, '弹窗还是那一次：原因就地说');
  assert.equal(h.unseen.length, 0, '就地说了就不许再交回宿主 toast（双报）');
}

async function testMineFailureHandedBackWhenButtonReplaced() {
  const context = loadPopup();
  const reason = '这张卡的所有字段都是空的。';
  const h = mineFailureHarness(context,
    { ankiConnect: false, noteId: null, message: reason, duplicate: true });
  const { mineButton, container } = mountedMineButton(context);
  await flush();
  const click = mineButton.onclick();
  await flush();
  // 回包到达前同一个弹窗换了词：renderPopup 清空 #entries-container。
  container.innerHTML = '';
  assert.equal(mineButton.isConnected, false, '桩必须如实报告按钮已离开页面');
  h.release();
  await click;
  await flush();
  assert.equal(inlineHintText(context), null, '不能把提示锚到已不在页面上的按钮');
  assert.equal(h.unseen.length, 1, '必须交回宿主 toast，且恰好一次');
  assert.equal(h.unseen[0].message, reason);
  assert.equal(h.unseen[0].duplicate, true, '重复卡的语义随回执带回（宿主据此选 toast 状态）');
}

async function testMineFailureSilentWhenHostAlreadyReported() {
  const context = loadPopup();
  const h = mineFailureHarness(context,
    { ankiConnect: false, noteId: null, hostReported: true });
  const { mineButton } = mountedMineButton(context);
  await flush();
  const click = mineButton.onclick();
  await flush();
  h.release();
  await click;
  await flush();
  assert.equal(inlineHintText(context), null,
    '宿主已 toast（弹窗当时不在屏上）：弹窗不得再说通用的「制卡失败」');
  assert.equal(h.unseen.length, 0, '也不得再让宿主 toast 第二次');
  assert.equal(mineButton.textContent, '+', '按钮态仍按失败处理');
}

Promise.all([
  testMineFailureSaidInlineWhileButtonStillOnPage(),
  testMineFailureHandedBackWhenButtonReplaced(),
  testMineFailureSilentWhenHostAlreadyReported(),
]).then(() => console.log('mine failure exactly-once tests passed'))
  .catch((error) => { console.error(error); process.exitCode = 1; });

// 点「+」后马上按 Esc / 查下一个词：查重还没回来页面就换了词。送出去的必须还是原来那个词的
// 释义与选区，宿主那头的登记（mineSubmission）从点下到结束首尾齐全、标识一致。
async function testMineFreezesEntryWhenLookupChangesDuringDuplicateCheck() {
  const context = loadPopup();
  const calls = [];
  let answerDuplicate = null;
  context.window.allowDupes = false;
  context.window.flutter_inappwebview.callHandler = (name, args) => {
    if (name === 'mineSubmission' || name === 'mineEntry') {
      calls.push([name, JSON.parse(JSON.stringify(args))]);
    }
    if (name === 'duplicateCheck') {
      return answerDuplicate === 'armed'
        ? new Promise((resolve) => { answerDuplicate = resolve; })
        : Promise.resolve(false);
    }
    if (name === 'mineEntry') return Promise.resolve({ ankiConnect: true, noteId: 1 });
    return Promise.resolve(null);
  };
  const entryOf = (word, meaning) => ({
    expression: word, reading: word, matched: word, frequencies: [], pitches: [], rules: [],
    glossaries: [{ dictionary: 'd', content: JSON.stringify(meaning), definitionTags: '', termTags: '' }],
  });
  context.window.lookupEntries = [entryOf('猫', '最初の意味')];
  // 查重一直没回：点下那一刻按钮还不知道卡在不在，得等它。
  answerDuplicate = 'armed';
  const { mineButton, container } = mountedMineButton(context);
  await flush();
  const click = mineButton.onclick();
  await flush();
  assert.equal(calls[0][0], 'mineSubmission');
  assert.equal(calls[0][1].phase, 'begin', '点下就登记，先于查重');
  assert.match(calls[0][1].id, /^[0-9a-f]{32}$/, '标识是随机数，不是自增号');
  assert.equal(calls.length, 1, '查重没回来之前不能说「确定制卡」');

  container.innerHTML = '';
  context.window.lookupEntries = [entryOf('犬', '後の意味')];
  answerDuplicate(false);
  await click;
  await flush();

  const mined = calls.find(([name]) => name === 'mineEntry');
  assert.ok(mined, '换了词也不能把卡悄悄丢掉');
  const payload = JSON.stringify(mined[1]);
  assert.ok(payload.includes('最初の意味'), '释义是点下时那个词的');
  assert.ok(!payload.includes('後の意味'), '不能混进后来那个词的释义');
  assert.equal(mined[1].__fushiConfirmId, calls[0][1].id);
  assert.deepEqual(calls.filter(([name]) => name === 'mineSubmission').map(([, a]) => a.phase),
    ['begin', 'commit', 'end']);
}

testMineFreezesEntryWhenLookupChangesDuringDuplicateCheck()
  .then(() => console.log('mine freeze tests passed'))
  .catch((error) => { console.error(error); process.exitCode = 1; });

async function testQueuedMineStateTracksQueueWithoutAnkiRefresh() {
  const context = loadPopup();
  let queued = false;
  let mines = 0;
  let duplicates = 0;
  context.window.fushiIsEntryQueued = () => queued;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') { duplicates++; return Promise.resolve(false); }
    if (name === 'mineEntry') {
      mines++;
      queued = true;
      return Promise.resolve({ queued: true, ankiConnect: false });
    }
    return Promise.resolve(null);
  };
  const button = buildMineHeaderFor(context, '猫');
  await flush();
  const before = duplicates;
  await button.onclick();
  await flush();
  assert.equal(button.dataset.queued, '1');
  assert.equal(button.textContent, '✓');
  assert.ok(button.classList.contains('duplicate'), 'queued mark must hide the CSS plus');
  assert.notEqual(button.dataset.mined, '1', 'queued is not an Anki card');
  assert.equal(button.dataset.fushiTip, '已加入制卡队列');
  assert.ok(!button.title, 'queued hint is the DOM tooltip, not the native title');
  assert.equal(duplicates, before, 'queue success must not probe Anki');
  await button.onclick();
  assert.equal(mines, 1, 'repeated click must not enqueue again');
  const reopened = buildMineHeaderFor(context, '猫');
  await flush();
  assert.equal(reopened.dataset.queued, '1', 'reopened popup reads the real queue');
  queued = false;
  await button.onclick();
  assert.equal(mines, 2, 'removing the item permits a new enqueue');
}

async function testQueueFailureKeepsPlusAndAllowsRetry() {
  const context = loadPopup();
  let calls = 0;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'mineEntry') { calls++; return Promise.resolve({ queued: false, ankiConnect: false }); }
    return Promise.resolve(false);
  };
  const button = buildMineHeaderFor(context, '猫');
  await flush();
  await button.onclick();
  assert.equal(button.textContent, '+');
  assert.notEqual(button.dataset.queued, '1');
  await button.onclick();
  assert.equal(calls, 2);
}

// 拍板 EuOLprw_dV：截屏识字「制卡时框选截图」页点了「×」，宿主回 cancelled——用户自己
// 放弃了这张卡，不是失败：按钮放回可点的「+」，不说「制卡失败」，也不回查 Anki。
async function testCancelledMineRestoresPlusSilently() {
  const context = loadPopup();
  let mines = 0;
  let duplicates = 0;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') { duplicates++; return Promise.resolve(false); }
    if (name === 'mineEntry') {
      mines++;
      return Promise.resolve({ ankiConnect: false, noteId: null, cancelled: true });
    }
    if (name === 'mineFailureUnseen') throw new Error('cancel must not be reported as a failure');
    return Promise.resolve(null);
  };
  const button = buildMineHeaderFor(context, '猫');
  await flush();
  const before = duplicates;
  await button.onclick();
  await flush();
  assert.equal(button.textContent, '+', 'cancelled mine goes back to a clickable +');
  assert.notEqual(button.dataset.mined, '1');
  assert.notEqual(button.dataset.queued, '1');
  assert.equal(inlineHintText(context), null, 'cancel is not a failure: no inline hint');
  assert.equal(duplicates, before, 'cancel must not probe Anki');
  await button.onclick();
  assert.equal(mines, 2, 'the user can click + again right away');
}

Promise.all([
  testQueuedMineStateTracksQueueWithoutAnkiRefresh(),
  testQueueFailureKeepsPlusAndAllowsRetry(),
  testCancelledMineRestoresPlusSilently(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

// BUG-3492：app 内（在线视频后台制卡）没有宿主队列，「已加入」只是本弹窗的一个标记。
// 以前它一旦置上就永不撤销：同一个弹窗里再点 ✓、或从「高级制卡」回点（同一个 onclick）
// 一律直接 return——没反应、不覆盖、不提示，只有关掉弹窗重新查词才能覆盖。
function appQueuedHarness(context) {
  const state = { inAnki: false, mines: 0, actions: 0, queueCalls: [], queueReply: null };
  context.window.__fushiMinedCardActionNative = true;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(state.inAnki);
    if (name === 'mineEntry') {
      state.mines++;
      return Promise.resolve({ queued: true, ankiConnect: false });
    }
    if (name === 'minedCardAction') {
      state.actions++;
      return Promise.resolve({ ankiConnect: true, noteId: null, message: '' });
    }
    if (name === 'queueOverwrite') {
      state.queueCalls.push(payload);
      return Promise.resolve(state.queueReply);
    }
    return Promise.resolve(null);
  };
  return state;
}

async function testAppQueuedMarkAnswersClicksAndYieldsToOverwriteOnceLanded() {
  const context = loadPopup();
  context.window.i18nMineStillQueued = 'STILL_QUEUED';
  const state = appQueuedHarness(context);
  const button = buildMineHeaderFor(context, '離婚');
  await flush();
  await button.onclick();
  await flush();
  assert.equal(button.dataset.queued, '1', '后台制卡回 queued → 标「已加入」');
  assert.equal(state.mines, 1);

  // 还没落地：不重复入队、不弹操作单，但要就地说一声（以前是静默 return）。
  await button.onclick();
  await flush();
  assert.equal(state.mines, 1, '没落地时再点不得再制一张');
  assert.equal(state.actions, 0);
  assert.equal(inlineHintText(context), 'STILL_QUEUED', '没落地也必须有可见反馈');
  assert.equal(button.disabled, false, 'BUG-077：永不卡死');
  assert.equal(state.queueCalls.length, 1, '没落地时把覆盖交给宿主排队');
  assert.equal(state.queueCalls[0].expression, '離婚', '排队请求带着完整制卡 payload');

  // 落地了：同一个弹窗里点 ✓ 必须走已制卡的正常路径（覆盖 / 新增的操作单）。
  state.inAnki = true;
  await button.onclick();
  await flush();
  assert.equal(state.actions, 1, '落地后同一弹窗点 ✓ 必须交给宿主覆盖');
  assert.equal(state.mines, 1, '不得绕过操作单直接再制一张');
  assert.notEqual(button.dataset.queued, '1', '卡已在 Anki → 「已加入」标记作废');
  assert.equal(button.dataset.mined, '1');
}

async function testHostRefreshAfterBackgroundLandingClearsAppQueuedMark() {
  const context = loadPopup();
  const state = appQueuedHarness(context);
  const button = mountMineHeaderFor(context, '離縁');
  await flush();
  await button.onclick();
  await flush();
  assert.equal(button.dataset.queued, '1');

  // 宿主（视频页后台落卡）落地后经 MinedStateSignal 回头刷这个词。
  state.inAnki = true;
  const refreshed = await context.window.fushiRefreshMineStates({
    expression: '離縁',
  });
  await flush();
  assert.equal(refreshed, 1);
  assert.notEqual(button.dataset.queued, '1', '刷新拿到真 ✓ 后「已加入」必须撤掉');
  assert.equal(button.dataset.mined, '1');
  await button.onclick();
  await flush();
  assert.equal(state.actions, 1, '刷新之后点 ✓ 直接走覆盖');
}

// 所有者拍板的方案 B：宿主收下排队（视频页在线视频）→ 说宿主给的那句，不说「还没写进」。
async function testAcceptedQueuedOverwriteShowsHostMessage() {
  const context = loadPopup();
  context.window.i18nMineStillQueued = 'STILL_QUEUED';
  const state = appQueuedHarness(context);
  state.queueReply = { accepted: true, message: 'QUEUED_OK' };
  const button = buildMineHeaderFor(context, '離別');
  await flush();
  await button.onclick();
  await flush();
  await button.onclick();
  await flush();
  assert.equal(state.queueCalls.length, 1);
  assert.equal(inlineHintText(context), 'QUEUED_OK');
  assert.equal(state.mines, 1, '排队覆盖不得另制一张新卡');
  assert.equal(button.dataset.queued, '1', '还没落地：仍显示「已加入」');
}

// 赛跑窗口：弹窗回问 Anki 时卡还没落地，覆盖请求到宿主前那次后台写入落地了。宿主回
// settled:'landed' → 同一次点击直接落到已制卡的正常覆盖路径，不能说「还在写入」、
// 也不能让用户再点一次。
async function testSettledLandedReplyFallsThroughToOverwrite() {
  const context = loadPopup();
  context.window.i18nMineStillQueued = 'STILL_QUEUED';
  const state = appQueuedHarness(context);
  state.queueReply = { accepted: false, settled: 'landed' };
  // 落地就发生在弹窗回问之后、宿主收到请求之前：此后 Anki 里确实有这张卡。
  const base = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'queueOverwrite') state.inAnki = true;
    return base(name, payload);
  };
  const button = buildMineHeaderFor(context, '離散');
  await flush();
  await button.onclick();
  await flush();
  await button.onclick();
  await flush();
  assert.equal(state.queueCalls.length, 1);
  assert.equal(state.actions, 1, '已落地：同一次点击交给宿主覆盖');
  assert.equal(state.mines, 1, '不得另制一张');
  assert.notEqual(inlineHintText(context), 'STILL_QUEUED', '已落地不能说还在写入');
  assert.equal(button.dataset.queued, '', '「已加入」标记已撤');
  assert.equal(button.dataset.mined, '1');
}

// 赛跑窗口：那次后台写入失败了。宿主回 settled:'failed' + 原因 → 撤掉「已加入」、按钮回
// 「+」、说宿主给的原因；下一次点击按新卡制作，不再走排队。
async function testSettledFailedReplyClearsQueuedMark() {
  const context = loadPopup();
  context.window.i18nMineStillQueued = 'STILL_QUEUED';
  const state = appQueuedHarness(context);
  state.queueReply = { accepted: false, settled: 'failed', message: 'NOT_SAVED' };
  const button = buildMineHeaderFor(context, '離島');
  await flush();
  await button.onclick();
  await flush();
  await button.onclick();
  await flush();
  assert.equal(inlineHintText(context), 'NOT_SAVED');
  assert.equal(button.dataset.queued, '', '写入失败：「已加入」必须撤掉');
  assert.equal(button.textContent, '+');
  assert.equal(state.actions, 0);
  assert.equal(state.mines, 1);
  await button.onclick();
  await flush();
  assert.equal(state.mines, 2, '失败后再点按新卡制作');
  assert.equal(state.queueCalls.length, 1, '不再走排队');
}

Promise.all([
  testAcceptedQueuedOverwriteShowsHostMessage(),
  testSettledLandedReplyFallsThroughToOverwrite(),
  testSettledFailedReplyClearsQueuedMark(),
  testAppQueuedMarkAnswersClicksAndYieldsToOverwriteOnceLanded(),
  testHostRefreshAfterBackgroundLandingClearsAppQueuedMark(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

// review-gal-overlay-mine-fail：gal 查词制卡采样完就回 queued（按钮「已加入」），写卡在
// 宿主后台完成。结局以前只走主窗 toast——游戏全屏时看不见（回退 BUG-1908），「已加入」
// 也永远撤不掉。宿主现在落地时推 window.fushiSettleQueuedMine(settlement)。
// mountMineHeaderFor 把按钮挂在 window.__fushiRoot（shadow-root 车道）下，提示也画在那里。
function mountedHintText(context) {
  const root = context.window.__fushiRoot;
  const hint = root?.querySelector('.inline-hint') ||
    context.document.querySelector('.inline-hint');
  return hint ? (hint.textContent || '') : null;
}

async function testHostSettledFailureClearsQueuedMarkInPlace() {
  const context = loadPopup();
  const state = appQueuedHarness(context);
  const button = mountMineHeaderFor(context, '離陸');
  await flush();
  await button.onclick();
  await flush();
  assert.equal(button.dataset.queued, '1');
  const probesBefore = state.mines;
  const claimed = await context.window.fushiSettleQueuedMine({
    expression: '離陸',
    reading: '',
    outcome: 'failed',
    message: 'ANKI_DOWN',
  });
  await flush();
  assert.equal(claimed, 1, '排过队的那颗按钮认领结局');
  assert.equal(mountedHintText(context), 'ANKI_DOWN', '失败原因必须在查词卡上就地说');
  assert.equal(button.dataset.queued, '', '「已加入」必须撤掉');
  assert.equal(button.textContent, '+', '写卡失败：回可点的 +');
  assert.equal(state.mines, probesBefore);
  await button.onclick();
  await flush();
  assert.equal(state.mines, 2, '失败后再点按新卡制作，不再走排队');
  assert.equal(state.queueCalls.length, 0);
}

async function testHostSettledLandingPaintsLatestEditableCheck() {
  const context = loadPopup();
  const state = appQueuedHarness(context);
  const button = mountMineHeaderFor(context, '離脱');
  await flush();
  await button.onclick();
  await flush();
  state.inAnki = true;
  const claimed = await context.window.fushiSettleQueuedMine({
    expression: '離脱',
    reading: '',
    outcome: 'landed',
    noteId: 42,
  });
  await flush();
  assert.equal(claimed, 1);
  assert.equal(button.dataset.queued, '', '落地：「已加入」撤掉');
  assert.equal(button.dataset.mined, '1', '落地：重问 Anki 后画 ✓');
  assert.equal(button.dataset.latest, '1', '带回真 note id 的卡是「最新可改」✓↩');
  assert.equal(mountedHintText(context), null, '成功不说话');
}

async function testHostSettledDuplicatePaintsCheckWithoutProbe() {
  const context = loadPopup();
  const state = appQueuedHarness(context);
  let probes = 0;
  const base = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') probes++;
    return base(name, payload);
  };
  const button = mountMineHeaderFor(context, '離農');
  await flush();
  await button.onclick();
  await flush();
  const before = probes;
  await context.window.fushiSettleQueuedMine({
    expression: '離農',
    outcome: 'duplicate',
    message: 'DUP',
  });
  await flush();
  assert.equal(probes, before, '失败 / 重复按宿主给的事实画，不回查（TODO-448）');
  assert.equal(button.dataset.mined, '1', '重复 = 卡确实在 Anki 里');
  assert.equal(mountedHintText(context), 'DUP');
  assert.equal(state.mines, 1);
}

async function testHostSettledFailureIgnoresButtonsThatDidNotQueue() {
  const context = loadPopup();
  appQueuedHarness(context);
  const button = mountMineHeaderFor(context, '離任');
  await flush();
  const claimed = await context.window.fushiSettleQueuedMine({
    expression: '離任',
    outcome: 'failed',
    message: 'NOT_MINE',
  });
  await flush();
  assert.equal(claimed, 0, '没排过队的按钮不认领');
  assert.equal(mountedHintText(context), null, '不在没排队的按钮旁说别人的失败');
  assert.equal(button.textContent, '+');
  assert.equal(await context.window.fushiSettleQueuedMine({ outcome: 'failed' }), 0);
}

// 结局推送与 queued 回包是宿主两条各自异步的出口：写卡失败得够快时结局先到，那一刻
// 还没有按钮排过队。凭 token 暂存、回包一到当场兑现，按钮不得挂着「已加入」。
async function testHostSettlementArrivingBeforeQueuedReplyIsHonoured() {
  const context = loadPopup();
  const state = appQueuedHarness(context);
  const base = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = async (name, payload) => {
    if (name !== 'mineEntry') return base(name, payload);
    state.mines++;
    const early = await context.window.fushiSettleQueuedMine({
      expression: '離島',
      reading: '',
      outcome: 'failed',
      message: 'EARLY_FAIL',
      token: 7,
    });
    assert.equal(early, 0, '回包未到：没有按钮能认领，只暂存');
    return { queued: true, ankiConnect: false, queuedToken: 7 };
  };
  const button = mountMineHeaderFor(context, '離島');
  await flush();
  await button.onclick();
  await flush();
  assert.equal(button.dataset.queued, '', '先到的失败结局当场兑现，不挂「已加入」');
  assert.equal(button.textContent, '+');
  assert.equal(mountedHintText(context), 'EARLY_FAIL', '失败原因照样就地说');
}

// 同一个词排过两次队：旧那次的结局（token 不同）不得撤掉新那次的「已加入」。
async function testHostSettlementWithOtherTokenDoesNotClaim() {
  const context = loadPopup();
  const state = appQueuedHarness(context);
  const base = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name !== 'mineEntry') return base(name, payload);
    state.mines++;
    return Promise.resolve({ queued: true, ankiConnect: false, queuedToken: 2 });
  };
  const button = mountMineHeaderFor(context, '離脚');
  await flush();
  await button.onclick();
  await flush();
  assert.equal(button.dataset.queued, '1');
  const stale = await context.window.fushiSettleQueuedMine({
    expression: '離脚',
    outcome: 'failed',
    message: 'OLD_FAIL',
    token: 1,
  });
  await flush();
  assert.equal(stale, 0, '别的那次排队的结局不认领');
  assert.equal(button.dataset.queued, '1', '本次「已加入」依然属实');
  assert.equal(mountedHintText(context), null);
  const own = await context.window.fushiSettleQueuedMine({
    expression: '離脚',
    outcome: 'failed',
    message: 'OWN_FAIL',
    token: 2,
  });
  await flush();
  assert.equal(own, 1);
  assert.equal(button.dataset.queued, '');
  assert.equal(mountedHintText(context), 'OWN_FAIL');
}

// 后台写卡失败、宿主还留着那张卡的画面与句音（retryable）：卡上的 + 就是「重试」——
// 走 retryQueuedMine（宿主原样重写，与主窗 toast 的重试共用一次性入口），不重新制卡
// （那会重抓已经换掉的游戏画面）。全屏游戏里这是唯一看得见的重试入口。
function retryHarness(context, expression, retryReply) {
  const state = appQueuedHarness(context);
  state.retryCalls = [];
  const base = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'retryQueuedMine') {
      state.retryCalls.push(payload);
      return Promise.resolve(retryReply);
    }
    if (name !== 'mineEntry') return base(name, payload);
    state.mines++;
    return Promise.resolve({ queued: true, ankiConnect: false, queuedToken: 9 });
  };
  return state;
}

async function testRetryableFailureTurnsPlusIntoRetry() {
  const context = loadPopup();
  context.window.i18nMineRetryHint = 'RETRY_HINT';
  const state = retryHarness(context, '離宮', { accepted: true });
  const button = mountMineHeaderFor(context, '離宮');
  await flush();
  await button.onclick();
  await flush();
  assert.equal(state.mines, 1);
  const claimed = await context.window.fushiSettleQueuedMine({
    expression: '離宮', outcome: 'failed', message: 'ANKI_DOWN', token: 9, retryable: true,
  });
  await flush();
  assert.equal(claimed, 1);
  assert.equal(mountedHintText(context), 'ANKI_DOWN RETRY_HINT', '原因后面说可以点 + 重试');
  assert.equal(button.dataset.queued, '');
  assert.equal(button.textContent, '+');
  await button.onclick();
  await flush();
  assert.equal(state.mines, 1, '重试不得重新制卡（会重抓已换掉的画面）');
  assert.equal(state.retryCalls.length, 1);
  assert.equal(state.retryCalls[0], 9, '凭 token 请宿主原样重写');
  assert.equal(button.dataset.queued, '1', '重写在路上：画回「已加入」');
  const landed = await context.window.fushiSettleQueuedMine({
    expression: '離宮', outcome: 'landed', noteId: 5, token: 9,
  });
  await flush();
  assert.equal(landed, 1, '重写的结局凭同一 token 认领');
  assert.equal(button.dataset.queued, '');
}

async function testRejectedRetrySaysSoInPlace() {
  const context = loadPopup();
  context.window.i18nMineRetryUnavailable = 'RETRY_GONE';
  const state = retryHarness(context, '離散', { accepted: false });
  const button = mountMineHeaderFor(context, '離散');
  await flush();
  await button.onclick();
  await flush();
  await context.window.fushiSettleQueuedMine({
    expression: '離散', outcome: 'failed', message: 'X', token: 9, retryable: true,
  });
  await flush();
  await button.onclick();
  await flush();
  assert.equal(state.retryCalls.length, 1);
  assert.equal(mountedHintText(context), 'RETRY_GONE', '入口已失效（toast 上已点过）要就地说明');
  assert.equal(button.dataset.queued, '', '不能挂着「已加入」');
  assert.equal(button.textContent, '+');
  await button.onclick();
  await flush();
  assert.equal(state.mines, 2, '入口失效后再点按新卡制作');
}

async function testToastRetryRequeuesTheCardButton() {
  const context = loadPopup();
  const state = retryHarness(context, '離縁', { accepted: true });
  const button = mountMineHeaderFor(context, '離縁');
  await flush();
  await button.onclick();
  await flush();
  await context.window.fushiSettleQueuedMine({
    expression: '離縁', outcome: 'failed', message: 'X', token: 9, retryable: true,
  });
  await flush();
  assert.equal(button.dataset.queued, '');
  // 主窗 toast 上点了重试：宿主推 requeued，卡上的按钮跟着画回「已加入」。
  const requeued = await context.window.fushiSettleQueuedMine({
    expression: '離縁', outcome: 'requeued', token: 9,
  });
  await flush();
  assert.equal(requeued, 1);
  assert.equal(button.dataset.queued, '1');
  await button.onclick();
  await flush();
  assert.equal(state.retryCalls.length, 0, '已在重写：+ 不再是重试入口');
  assert.equal(state.mines, 1);
}

// 不带 retryable 的失败（素材已不在）：+ 照旧按新卡制作。
async function testNonRetryableFailureMinesAnew() {
  const context = loadPopup();
  context.window.i18nMineRetryHint = 'RETRY_HINT';
  const state = retryHarness(context, '離床', { accepted: true });
  const button = mountMineHeaderFor(context, '離床');
  await flush();
  await button.onclick();
  await flush();
  await context.window.fushiSettleQueuedMine({
    expression: '離床', outcome: 'failed', message: 'ONLY_REASON', token: 9,
  });
  await flush();
  assert.equal(mountedHintText(context), 'ONLY_REASON');
  await button.onclick();
  await flush();
  assert.equal(state.retryCalls.length, 0);
  assert.equal(state.mines, 2);
}

Promise.all([
  testRetryableFailureTurnsPlusIntoRetry(),
  testRejectedRetrySaysSoInPlace(),
  testToastRetryRequeuesTheCardButton(),
  testNonRetryableFailureMinesAnew(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

Promise.all([
  testHostSettledFailureClearsQueuedMarkInPlace(),
  testHostSettledLandingPaintsLatestEditableCheck(),
  testHostSettledDuplicatePaintsCheckWithoutProbe(),
  testHostSettledFailureIgnoresButtonsThatDidNotQueue(),
  testHostSettlementArrivingBeforeQueuedReplyIsHonoured(),
  testHostSettlementWithOtherTokenDoesNotClaim(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

// 宿主主动刷新已渲染的「已制卡 ✓ / 可制卡 +」（window.fushiRefreshMineStates）。
//
// 为什么需要这条入口：查词时探测出的 ✓ 画完就不再动。AnkiMobile 后端上「卡真的进库
// 了」比 mineEntry 返回晚好几秒（x-callback 的 x-success 回跳，Dart 侧
// AnkiMobileMinedLedger），所以制卡后紧跟着那次 refreshFromAnki 必然问在落账之前、
// 拿到 false —— 用户报「iOS 添加完卡片并没有出现打勾，要重新点一次词才出现」。落账
// 那一侧（Dart: MinedStateSignal）拿到真值后回头调本入口，✓ 才画得对。
//
// 刷新从 __fushiRootNode() 往下找按钮，而 harness 的 document 是最小实现、没有
// querySelectorAll。走 BUG-688 的 shadow-root 车道：把 header 挂进一个真 FakeElement
// 交给 window.__fushiRoot，与扩展里弹窗活在 shadow root 的形态一致。
function mountMineHeaderFor(context, expression) {
  let root = context.window.__fushiRoot;
  if (!root) {
    root = context.document.createElement('div');
    context.window.__fushiRoot = root;
  }
  const entry = {
    expression,
    reading: expression,
    matched: expression,
    frequencies: [],
    pitches: [],
    rules: [],
  };
  const header = context.createEntryHeader(entry, 0);
  root.appendChild(header);
  const hasClass = (node, name) =>
    (node.className || '').split(/\s+/).includes(name) ||
    (node.classList && node.classList.contains(name));
  const findMine = (node) => {
    if (hasClass(node, 'mine-button')) return node;
    for (const child of node.children ?? []) {
      const found = findMine(child);
      if (found) return found;
    }
    return null;
  };
  const mineButton = findMine(header);
  assert.ok(mineButton, 'mine button was not created');
  return mineButton;
}

async function testHostRefreshPaintsMinedStateAfterLateLedgerWrite() {
  const context = loadPopup();
  // 账本：AnkiMobile 还没回跳，所以制卡刚返回时它仍然说「没有这张卡」。
  let mined = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') return Promise.resolve(mined);
    if (name === 'mineEntry') {
      return Promise.resolve({ ankiConnect: true, noteId: null });
    }
    return Promise.resolve(null);
  };

  const button = mountMineHeaderFor(context, '刀');
  await flush();
  assert.equal(button.textContent, '+', 'lookup-time state is 可制卡');

  await button.onclick();
  await flush();
  assert.equal(
    button.textContent,
    '+',
    'mineEntry 返回时账本还没落账，此刻画 ✓ 就是说谎',
  );

  // x-success 回跳 → 账本落账 → 宿主回头刷这个词。
  mined = true;
  const refreshed = await context.window.fushiRefreshMineStates({
    expression: '刀',
  });
  await flush();
  assert.equal(refreshed, 1, '宿主刷新必须命中那颗按钮');
  assert.equal(button.textContent, '✓', '落账后 ✓ 立刻亮，不必重新查词');
  assert.equal(button.dataset.mined, '1');
  assert.ok(button.classList.contains('duplicate'));

  // 指名别的词不得连坐（一次落账只该动那一个词条）。
  const other = await context.window.fushiRefreshMineStates({
    expression: '剣',
  });
  assert.equal(other, 0, '别的词头不该被这次刷新带走');
}

async function testHostRefreshWithoutTargetOnlyRepaintsProbedButtons() {
  const context = loadPopup();
  let mined = true;
  let duplicateCalls = 0;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') {
      duplicateCalls++;
      return Promise.resolve(mined);
    }
    return Promise.resolve(null);
  };

  const button = mountMineHeaderFor(context, '刀');
  // 还没 flush：初始探测在途，这颗按钮还没有过真值。
  assert.equal(
    await context.window.fushiRefreshMineStates(),
    0,
    '范围未知的刷新不得把没探测过的按钮拖去发桥（BUG-1833 的懒探测）',
  );

  await flush();
  assert.equal(button.textContent, '✓');

  // 用户切到 Anki 里删掉这张卡再切回前台：复核必须把 ✓ 降回 +。能回读 Anki 的后端
  // （AnkiConnect / AnkiDroid）每次都真问，所以这一跳就是「删掉后自动纠正」。
  mined = false;
  const before = duplicateCalls;
  assert.equal(
    await context.window.fushiRefreshMineStates(),
    1,
    '探测过的按钮要跟着切回前台复核',
  );
  await flush();
  assert.equal(duplicateCalls, before + 1, '复核恰好重问一次');
  assert.equal(button.textContent, '+', 'Anki 里已经没有这张卡了，✓ 必须收回');
  assert.notEqual(button.dataset.mined, '1');
}

async function testHostRefreshKeepsMinedStateWhenBridgeThrows() {
  const context = loadPopup();
  let fail = false;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'duplicateCheck') {
      if (fail) return Promise.reject(new Error('bridge gone'));
      return Promise.resolve(true);
    }
    return Promise.resolve(null);
  };

  const button = mountMineHeaderFor(context, '刀');
  await flush();
  assert.equal(button.textContent, '✓');

  // 刷新失败绝不把 ✓ 抹回 +：那会诱导用户再制一张重复卡，比不刷新更糟。
  fail = true;
  const errors = [];
  const realError = context.console.error;
  context.console.error = (...args) => errors.push(args);
  try {
    await context.window.fushiRefreshMineStates({ expression: '刀' });
  } finally {
    context.console.error = realError;
  }
  await flush();
  assert.equal(button.textContent, '✓', '桥挂了要保持现状，不得抹掉 ✓');
  assert.equal(button.dataset.mined, '1');
  // 按内容断言而不是数总条数：本文件的用例是并行跑的，console 是共享对象，
  // 数量断言会被别的用例（例如制卡失败那条）打进来的日志搅黄。
  assert.ok(
    errors.some((a) => String(a[0]).includes('refreshMineState failed')),
    '刷新失败要留下诊断日志，不许静默',
  );
}

Promise.all([
  testHostRefreshPaintsMinedStateAfterLateLedgerWrite(),
  testHostRefreshWithoutTargetOnlyRepaintsProbedButtons(),
  testHostRefreshKeepsMinedStateWhenBridgeThrows(),
]).catch((error) => { console.error(error); process.exitCode = 1; });


// -- BUG-2627: "confirm mining" round-trip from the sentence-context dialog ----
//
// 「确认制卡」不是一句本地调用：宿主 Dart 侧没有「制卡指定词条」的直接入口
// （mineEntry 契约要求 JS 先构造 payload），所以它是一次「Dart →
// `window.fushiPopupMineEntryByIndex(idx)` → 点第 idx 个词条的 .mine-button」的往返。
// 这个函数此前**全仓没有任何一条断言它真的点到了按钮**：三条 `return false`
// （容器里一个 .entry 都没有 / entries[idx] 越界 / 该词条没有 .mine-button 或按钮
// disabled）在 Dart 侧又被整个丢弃，于是「弹窗栈在回点之前被关掉」这类竞态长成同一个
// 无声症状——对话框关了、卡没制出来、一句提示都没有（用户报「视频调整上下文制卡不行」）。
//
// 索引必须与「调整上下文」按钮记 entryIndex 时同源（`:scope > .entry` 的直接子节点
// DOM 序），否则用户在第 2+ 个词条上确认会去点第一个词条（BUG-1326 的形态）。
function mountEntriesWith(context, expressions) {
  const root = context.document.createElement('div');
  context.window.__fushiRoot = root;
  const container = context.document.createElement('div');
  root.appendChild(container);
  const mineButtons = [];
  const hasClass = (node, name) =>
    (node.className || '').split(/\s+/).includes(name) ||
    (node.classList && node.classList.contains(name));
  const findMine = (node) => {
    if (hasClass(node, 'mine-button')) return node;
    for (const child of node.children ?? []) {
      const found = findMine(child);
      if (found) return found;
    }
    return null;
  };
  expressions.forEach((expression, index) => {
    const entry = context.document.createElement('div');
    entry.className = 'entry';
    entry.classList.add('entry');
    const header = context.createEntryHeader(
      {
        expression,
        reading: expression,
        matched: expression,
        frequencies: [],
        pitches: [],
        rules: [],
      },
      index,
    );
    entry.appendChild(header);
    container.appendChild(entry);
    const mineButton = findMine(entry);
    assert.ok(mineButton, `mine button missing for ${expression}`);
    mineButtons.push(mineButton);
  });
  return mineButtons;
}

function stubMineBridge(context, mined) {
  context.window.allowDupes = true;
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve({ ankiConnect: true, noteId: 7 });
    }
    return Promise.resolve(null);
  };
}

async function testConfirmMiningClicksTheRequestedEntry() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  mountEntriesWith(context, ['辞書', '事典']);
  await flush();

  // 第 2 个词条（idx=1）——用户在哪个词条上点的「调整上下文」，确认就必须回点哪个。
  assert.equal(await context.window.fushiPopupMineEntryByIndex(1), true,
    'clicking an existing entry must report success');
  // 回点返回的 promise 只在 mineEntry **落地后**才 resolve——Dart 侧据它关对话框、
  // 撤弹窗保护；若它在 onclick 跑完之前就回 true，保护撤了往返还在路上（BUG-2627
  // 审查）。这里不 flush 就断言，钉的正是这个时序。
  assert.equal(mined.length, 1,
    'the promise must not resolve before mineEntry landed');
  await flush();

  assert.equal(mined.length, 1, 'exactly one card is mined');
  assert.equal(mined[0].expression, '事典',
    'confirm must mine the entry the dialog was opened from, not the first one');
}

async function testOldConfirmationCannotResetNewDraft() {
  const context = loadPopup();
  stubMineBridge(context, []);
  mountEntriesWith(context, ['辞書']);
  await flush();
  let resets = 0;
  context.window.resetSelectedDictionariesForEntry = () => resets++;
  const original = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) =>
    name === 'mineEntry' ? Promise.resolve({ankiConnect: true, staleConfirmation: true})
      : original(name, payload);
  assert.equal(await context.window.fushiPopupMineEntryByIndex(0, null, 'mine', 'old'), true);
  assert.equal(resets, 0);
}

async function testConcurrentAdvancedMineRequests() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const buttons = mountEntriesWith(context, ['辞書', '事典', '通常']);
  await flush();
  const first = context.window.fushiPopupMineEntryByIndex(0, null, 'mine', 'first');
  assert.equal(context.window.fushiPopupMineEntryByIndex(0, null, 'mine', 'repeat'), false);
  const second = context.window.fushiPopupMineEntryByIndex(1, {omitAudio: true}, 'mine', 'second');
  await Promise.all([first, second, buttons[2].onclick()]);
  assert.equal(mined.length, 3);
  const byWord = Object.fromEntries(mined.map(p => [p.expression, p]));
  assert.equal(byWord['辞書'].__fushiConfirmId, 'first');
  assert.equal(byWord['辞書'].miningOverrides, undefined);
  assert.equal(byWord['事典'].__fushiConfirmId, 'second');
  assert.deepEqual(JSON.parse(byWord['事典'].miningOverrides), {omitAudio: true});
  assert.match(byWord['通常'].__fushiConfirmId, /^[0-9a-f]{32}$/,
    '直接点「+」带的是自己那一笔的提交标识，不会串到别的确认上');
  assert.equal(byWord['通常'].miningOverrides, undefined);
}

async function testConfirmMiningReportsMissingEntry() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  mountEntriesWith(context, ['辞書']);
  await flush();

  assert.equal(context.window.fushiPopupMineEntryByIndex(3), false,
    'an out-of-range entry index must report failure, not silently do nothing');
  await flush();
  assert.equal(mined.length, 0, 'nothing is mined when the entry is not there');
}

async function testConfirmMiningReportsEmptyPopup() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  // 弹窗栈在回点之前被关掉 → 热槽被还原成空种子，容器里一个 .entry 都没有。
  // 这就是 BUG-2627 用户看到的那一幕，它必须回 false 让宿主说得出话。
  context.window.__fushiRoot = context.document.createElement('div');
  await flush();

  assert.equal(context.window.fushiPopupMineEntryByIndex(0), false,
    'a dismissed popup must report failure so the host can tell the user');
  assert.equal(mined.length, 0);
}

async function testConfirmMiningReportsDisabledButton() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const buttons = mountEntriesWith(context, ['辞書']);
  await flush();
  // 上一次点击还在飞（单飞守卫把按钮 disable 住）。
  buttons[0].disabled = true;

  assert.equal(context.window.fushiPopupMineEntryByIndex(0), false,
    'a disabled mine button must report failure instead of a no-op click');
  await flush();
  assert.equal(mined.length, 0);
}

Promise.all([
  testConfirmMiningClicksTheRequestedEntry(),
  testConcurrentAdvancedMineRequests(),
  testOldConfirmationCannotResetNewDraft(),
  testConfirmMiningReportsMissingEntry(),
  testConfirmMiningReportsEmptyPopup(),
  testConfirmMiningReportsDisabledButton(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

// BUG-3210：SelectionText 串字段。选区只在「+」的 pointerdown/touchstart 快照，
// 而「调整上下文」确认回点（fushiPopupMineEntryByIndex）与快捷键/手柄制卡
// （fushiPopupMineFirstEntry）都不经那颗按钮的 pointerdown——它们沿用的是**上一次**
// 点「+」时的快照，热槽 WebView 跨查词不重载，于是上一个词释义里选中的文字被写进
// 这张卡（用户的「自体」卡 SelectionText 成了另一个词的释义）。
function findByClassName(node, name) {
  const hasClass = (n) =>
    (n.className || '').split(/\s+/).includes(name) ||
    (n.classList && n.classList.contains(name));
  if (hasClass(node)) return node;
  for (const child of node.children ?? []) {
    const found = findByClassName(child, name);
    if (found) return found;
  }
  return null;
}

// 「高级制卡」钮：词条头上带 ctx-adjust-button 样式类的不止它（「目录」钮 toc-button 也带，
// 且每个词条头都有），按「是 ctx-adjust-button 但不是目录钮」认。
function findAdvancedMiningButton(node) {
  const isIt = (n) => {
    const classes = (n.className || '').split(/\s+/);
    const has = (c) => classes.includes(c) || (n.classList && n.classList.contains(c));
    return has('ctx-adjust-button') && !has('toc-button');
  };
  if (isIt(node)) return node;
  for (const child of node.children ?? []) {
    const found = findAdvancedMiningButton(child);
    if (found) return found;
  }
  return null;
}

async function testNewLookupDropsPreviousSelectionSnapshot() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const [oldButton] = mountEntriesWith(context, ['抜かす']);
  await flush();
  // 上一个词：用户在释义里选了一段再点「+」。
  context.window.getSelection().text = '② 好ましくないことばを口に出す。こく。';
  oldButton.onpointerdown();
  context.window.getSelection().removeAllRanges();
  await oldButton.onclick();
  await flush();
  assert.equal(mined.length, 1);

  // 换词重渲染（同一个热槽 WebView），这次什么都没选。
  const container = new FakeElement('div');
  stubRenderPopupRuntime(context, container);
  context.window.lookupEntries = [];
  context.window.kanjiResults = [];
  context.window.renderPopup();
  mountEntriesWith(context, ['自体']);
  await flush();

  assert.equal(await context.window.fushiPopupMineEntryByIndex(0), true);
  await flush();
  assert.equal(mined.length, 2);
  assert.equal(mined[1].expression, '自体');
  assert.equal(mined[1].popupSelectionText, '',
    'a new lookup must not inherit the selected definition of the previous word');
}

async function testAdjustContextButtonSnapshotsSelectionForConfirm() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  context.window.advancedMiningEnabled = true;
  mountEntriesWith(context, ['自体']);
  await flush();
  const adjust = findAdvancedMiningButton(context.window.__fushiRoot);
  assert.ok(adjust, 'advanced-mining button must render when the host wired it');

  const selected = 'それ自身。そのもの。';
  context.window.getSelection().text = selected;
  adjust.onpointerdown();
  // 原生对话框弹出 / document click 处理器会把 WebView 里的活选区清掉。
  context.window.getSelection().removeAllRanges();

  assert.equal(await context.window.fushiPopupMineEntryByIndex(0), true);
  await flush();
  assert.equal(mined.length, 1);
  assert.equal(mined[0].popupSelectionText, selected,
    'confirm from the advanced-mining dialog must carry the selection made before opening it');
}

// 「高级制卡」入口：app 内由 window.advancedMiningEnabled 门控（所有表面，不再只限句子草稿
// 表面），点它把 {entryIndex, matched, expression, reading, wordAudio} **对象**（BUG-1326：不 stringify）交给
// openAdvancedMining；entryIndex 是点的那个词条的 DOM 序。浏览器扩展没有这个宿主，仍走
// 它自己的 openSentenceContextModal；制卡模块关掉（「+」不渲染）时入口也不渲染。
async function testAdvancedMiningButtonOpensHostDialog() {
  const context = loadPopup();
  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    calls.push([name, payload]);
    if (name === 'duplicateCheck') return Promise.resolve(false);
    return Promise.resolve(null);
  };
  context.window.advancedMiningEnabled = true;
  context.window.i18nCtx = { advancedMining: 'Advanced mining', adjust: 'Adjust context' };
  mountEntriesWith(context, ['辞書', '事典']);
  await flush();
  const entries = context.window.__fushiRoot.children[0].children;
  const second = findAdvancedMiningButton(entries[1]);
  assert.ok(second, 'every entry header renders the advanced-mining button');
  second.onclick();
  const opened = calls.filter(([name]) => name === 'openAdvancedMining');
  assert.equal(opened.length, 1, 'one click opens the host dialog exactly once');
  assert.equal(typeof opened[0][1], 'object', 'payload is an object, never a JSON string');
  assert.deepEqual(
    JSON.parse(JSON.stringify(opened[0][1])),
    {
      entryIndex: 1, matched: '事典', expression: '事典', reading: '事典',
      // 对话框单词音频分区的请求：同一个 wordAudioRequestOf 构造（BUG-5946）。
      wordAudio: { expression: '事典', reading: '事典', matched: '事典', dictionary: '' },
      slot: 'mine',
    });
  assert.equal(calls.some(([name]) => name === 'openSentenceContextModal'), false,
    'the in-app surface has a single entry point');
}

// 反馈 riEwJuzcZl：「点按先打开高级制卡」的方案按钮。点它只开对话框（带自己的槽位），确认后按槽位
// 回点才真正制卡、覆盖项是方案的；没有高级制卡宿主（浏览器扩展）时照常直接制卡。
async function testSchemeButtonOpensAdvancedMiningThenMinesItself() {
  const overrides = {omitAudio: true};
  const load = (advanced) => {
    const context = loadPopup();
    const calls = [];
    context.window.__fushiHeaderButtons = {
      order: [], hidden: [],
      schemes: {'scheme:quiet': {label: 'Quiet', overrides, openAdvanced: true}},
    };
    context.window.flutter_inappwebview.callHandler = (name, payload) => {
      calls.push([name, payload]);
      if (name === 'duplicateCheck') return Promise.resolve(false);
      if (name === 'mineEntry') return Promise.resolve({ankiConnect: true, noteId: 9});
      return Promise.resolve(null);
    };
    if (advanced) context.window.advancedMiningEnabled = true;
    mountEntriesWith(context, ['辞書', '事典']);
    return { context, calls };
  };
  const named = (calls, name) => calls.filter(([n]) => n === name);

  const { context, calls } = load(true);
  await flush();
  const entry = context.window.__fushiRoot.children[0].children[1];
  await findByClassDeep(entry, 'mine-scheme-button').onclick();
  await flush();
  assert.equal(named(calls, 'mineEntry').length, 0, 'the click only opens the dialog');
  assert.equal(named(calls, 'openAdvancedMining').length, 1);
  assert.equal(named(calls, 'openAdvancedMining')[0][1].slot, 'scheme:quiet');
  assert.equal(named(calls, 'openAdvancedMining')[0][1].entryIndex, 1);

  assert.equal(await context.window.fushiPopupMineEntryByIndex(1, null, 'scheme:quiet'), true);
  await flush();
  assert.equal(named(calls, 'openAdvancedMining').length, 1, 'the confirm does not reopen it');
  assert.equal(named(calls, 'mineEntry').length, 1);
  assert.deepStrictEqual(
    JSON.parse(named(calls, 'mineEntry')[0][1].miningOverrides), overrides);

  const plain = load(false);
  await flush();
  const first = plain.context.window.__fushiRoot.children[0].children[0];
  await findByClassDeep(first, 'mine-scheme-button').onclick();
  await flush();
  assert.equal(named(plain.calls, 'mineEntry').length, 1, 'no dialog host: mines directly');
}

async function testAdvancedMiningIncludePayloadForCustomHost() {
  const context = loadPopup();
  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    calls.push([name, payload]);
    if (name === 'duplicateCheck') return Promise.resolve(false);
    return Promise.resolve(null);
  };
  context.window.advancedMiningEnabled = true;
  context.window.advancedMiningIncludePayload = true;
  context.window.i18nCtx = { advancedMining: 'Advanced mining', adjust: 'Adjust context' };
  mountEntriesWith(context, ['辞書', '事典']);
  await flush();
  const entries = context.window.__fushiRoot.children[0].children;
  const second = findByClassName(entries[1], 'ctx-adjust-button');
  assert.ok(second, 'advanced-mining button renders when includePayload is true');
  second.onclick();
  await flush();
  await flush();
  const opened = calls.filter(([name]) => name === 'openAdvancedMining');
  assert.equal(opened.length, 1, 'includePayload mode sends openAdvancedMining once');
  assert.equal(opened[0][1].entryIndex, 1);
  assert.equal(opened[0][1].expression, '事典');
  assert.equal(opened[0][1].fields && opened[0][1].fields.expression, '事典',
    'includePayload mode attaches built mine fields payload');
  assert.equal(second.disabled, false, 'button unlocks after sending payload');
}

async function testAdvancedMiningButtonGating() {
  // 没注入任何能力 → 不渲染。
  const bare = loadPopup();
  stubMineBridge(bare, []);
  mountEntriesWith(bare, ['自体']);
  await flush();
  assert.equal(findAdvancedMiningButton(bare.window.__fushiRoot), null,
    'no host capability → no button');

  // 制卡模块关掉：「+」不渲染，回点无从谈起 → 入口也不渲染。
  const miningOff = loadPopup();
  stubMineBridge(miningOff, []);
  miningOff.window.advancedMiningEnabled = true;
  miningOff.window.__fushiMiningEnabled = false;
  // mountEntriesWith 断言每个词条都有「+」，这里「+」本就不该有，直接建词条头。
  const offHeader = miningOff.createEntryHeader({
    expression: '自体', reading: '自体', matched: '自体',
    frequencies: [], pitches: [], rules: [],
  }, 0);
  await flush();
  assert.equal(findByClassName(offHeader, 'mine-button'), null);
  assert.equal(findAdvancedMiningButton(offHeader), null,
    'card creation off → no advanced-mining entry');

  // 浏览器扩展：只有它自己的「调整上下文」能力 → 仍走 openSentenceContextModal。
  const ext = loadPopup();
  const calls = [];
  ext.window.flutter_inappwebview.callHandler = (name, payload) => {
    calls.push([name, payload]);
    if (name === 'duplicateCheck') return Promise.resolve(false);
    return Promise.resolve(null);
  };
  ext.window.sentenceContextPreviewEnabled = true;
  mountEntriesWith(ext, ['自体']);
  await flush();
  const button = findAdvancedMiningButton(ext.window.__fushiRoot);
  assert.ok(button, 'extension keeps its adjust-context entry');
  button.onclick();
  assert.deepEqual(
    calls.filter(([name]) => name === 'openSentenceContextModal')
      .map(([, payload]) => JSON.parse(JSON.stringify(payload))),
    [{ entryIndex: 0, matched: '自体' }]);
  assert.equal(calls.some(([name]) => name === 'openAdvancedMining'), false);
}

async function testShortcutMineUsesLiveSelection() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const [button] = mountEntriesWith(context, ['自体']);
  await flush();
  // 早先一次点「+」留下的旧快照。
  context.window.getSelection().text = '旧い選択';
  button.onpointerdown();
  context.window.getSelection().removeAllRanges();

  // 快捷键 / 手柄制卡：不经 pointerdown，必须按此刻的选区。
  assert.equal(await context.window.fushiPopupMineFirstEntry(), true);
  await flush();
  assert.equal(mined.length, 1);
  assert.equal(mined[0].popupSelectionText, '',
    'shortcut mining with nothing selected must not reuse a stale snapshot');

}

async function testShortcutMineCapturesLiveSelection() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  mountEntriesWith(context, ['自体']);
  await flush();
  context.window.getSelection().text = '今の選択';
  assert.equal(await context.window.fushiPopupMineFirstEntry(), true);
  await flush();
  assert.equal(mined.length, 1);
  assert.equal(mined[0].popupSelectionText, '今の選択',
    'shortcut mining must carry what is selected right now');
}

// 快捷键 / 手柄制卡跟随当前词条：Alt+滚轮 / 十字键把 .entry-current 移到第 3 个词条后
// 按 Ctrl+Enter / X，制的必须是第 3 个词条（旧实现永远点全文第一颗「+」）。
function entryNodes(context) {
  return context.window.__fushiRoot.children[0].children;
}

async function testShortcutMineFollowsFocusedEntry() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  mountEntriesWith(context, ['辞書', '事典', '事項']);
  await flush();

  // 还没移动过：第一个词条。
  assert.equal(await context.window.fushiPopupMineFirstEntry(), true);
  await flush();
  assert.equal(mined[0].expression, '辞書');

  entryNodes(context)[2].classList.add('entry-current');
  assert.equal(await context.window.fushiPopupMineFirstEntry(), true);
  await flush();
  assert.equal(mined.length, 2);
  assert.equal(mined[1].expression, '事項',
    'shortcut mining must create the card for the focused entry');
}

async function testShortcutMineNeverFallsBackFromFocusedEntry() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const buttons = mountEntriesWith(context, ['辞書', '事典']);
  await flush();
  const focused = entryNodes(context)[1];
  focused.classList.add('entry-current');
  buttons[1].remove();
  assert.equal(await context.window.fushiPopupMineFirstEntry(), false,
    'a focused entry without a + must not mine a different entry');
  await flush();
  assert.equal(mined.length, 0);
}

async function testShortcutAudioFollowsFocusedEntry() {
  const context = loadPopup();
  stubMineBridge(context, []);
  context.window.audioSources = ['https://audio.example/?term={term}'];
  mountEntriesWith(context, ['辞書', '事典']);
  await flush();
  const played = [];
  const entries = entryNodes(context);
  for (let i = 0; i < entries.length; i++) {
    const audio = findByClassName(entries[i], 'audio-button');
    assert.ok(audio, `audio button missing for entry ${i}`);
    audio.onclick = () => { played.push(i); };
  }
  entries[1].classList.add('entry-current');
  assert.equal(await context.window.fushiPopupPlayFirstAudio(), true);
  assert.deepEqual(played, [1], 'audio shortcut must play the focused entry');
}

// 「＋」的快捷键提示：宿主注入整句才显示；没注入（浏览器扩展）/ 空串 = 不提示。
async function testMineButtonShowsShortcutHint() {
  const hinted = loadPopup();
  stubMineBridge(hinted, []);
  hinted.window.i18nMineShortcutHint = 'Create card (Ctrl+Enter)';
  const [button] = mountEntriesWith(hinted, ['辞書']);
  assert.equal(button.dataset.fushiTip, 'Create card (Ctrl+Enter)',
    'the + carries the hint before the lazy duplicate probe answers');
  await flush();
  assert.equal(button.dataset.fushiTip, 'Create card (Ctrl+Enter)');
  assert.equal(button.getAttribute('aria-label'), 'Create card (Ctrl+Enter)');

  for (const value of [undefined, '']) {
    const bare = loadPopup();
    stubMineBridge(bare, []);
    if (value !== undefined) bare.window.i18nMineShortcutHint = value;
    const [plain] = mountEntriesWith(bare, ['辞書']);
    await flush();
    assert.equal(plain.dataset.fushiTip, undefined,
      'no injected hint → no tooltip on the +');
  }
}

// 拍板台 rf--UcsGta-overlay：覆盖窗的「高级制卡」转交主窗后，主窗按词条身份在自己的结果里
// 找回 DOM 序（不沿用覆盖窗下标）。钉住：三档匹配（表记+读音+命中 → 表记+读音 → 表记）、
// 被过滤掉没有 DOM 的词条跳过、尾批还在画时回 -2、找不到回 -1。
async function testEntryDomIndexForHandoff() {
  const context = loadPopup();
  context.window._renderInProgress = false;
  context.window.lookupEntries = [
    { expression: '辞書', reading: 'じしょ', matched: '辞書' },
    { expression: '事典', reading: 'じてん', matched: '事典' },
    { expression: '事典', reading: 'ことてん', matched: '事典' },
    { expression: '自体', reading: 'じたい', matched: '自体' },
  ];
  // 第 0 条被隐藏词典过滤掉（没有 DOM），后面的 DOM 序因此前移一位。
  context.window._entryDomIndex = [-1, 0, 1, 2];
  const find = context.window.fushiPopupEntryDomIndexFor;
  assert.equal(find('事典', 'ことてん', '事典'), 1, 'exact identity wins over the first same-expression entry');
  assert.equal(find('事典', 'じてん', '事'), 0, 'expression + reading when the matched span differs');
  // HBK-AUDIT-005：带了读音就必须表记 + 读音都对上，同表记异读音不是同一个词条。
  assert.equal(find('自体', 'ちがう', ''), -1, 'a different reading is a different entry, never the expression-only fallback');
  assert.equal(find('自体', '', ''), 2, 'expression alone only when the handoff carries no reading');
  assert.equal(find('辞書', 'じしょ', '辞書'), -1, 'an entry without DOM is never targeted');
  assert.equal(find('無い', '', ''), -1, 'unknown entry → -1, never a guessed index');
  context.window._renderInProgress = true;
  assert.equal(find('自体', 'じたい', '自体'), -2, 'tail still rendering → ask again later');

  // 覆盖窗选的是 生（なま），主窗结果已完整加载、只剩 生（せい）：不得回后者的下标。
  context.window._renderInProgress = false;
  context.window.lookupEntries = [
    { expression: '生', reading: 'せい', matched: '生' },
  ];
  context.window._entryDomIndex = [0];
  assert.equal(find('生', 'なま', '生'), -1, 'nama handoff must not land on sei');
  assert.equal(find('生', 'せい', '生'), 0, 'same reading still resolves');
  // なま 那条被隐藏词典过滤掉（无 DOM），只剩 せい 有 DOM：同样找不到，不落到 せい。
  context.window.lookupEntries = [
    { expression: '生', reading: 'なま', matched: '生' },
    { expression: '生', reading: 'せい', matched: '生' },
  ];
  context.window._entryDomIndex = [-1, 0];
  assert.equal(find('生', 'なま', '生'), -1, 'hidden nama entry is not replaced by visible sei');
}

Promise.all([
  testShortcutMineFollowsFocusedEntry(),
  testShortcutMineNeverFallsBackFromFocusedEntry(),
  testShortcutAudioFollowsFocusedEntry(),
  testMineButtonShowsShortcutHint(),
  testNewLookupDropsPreviousSelectionSnapshot(),
  testAdjustContextButtonSnapshotsSelectionForConfirm(),
  testAdvancedMiningButtonOpensHostDialog(),
  testAdvancedMiningButtonGating(),
  testSchemeButtonOpensAdvancedMiningThenMinesItself(),
  testEntryDomIndexForHandoff(),
  testShortcutMineUsesLiveSelection(),
  testShortcutMineCapturesLiveSelection(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

// ── 收藏夹一键制卡：fushiPopupBuildMinePayloadFor ─────────────────────────────
// 批量制卡要的是「与手动点 + 逐字段相同的 payload」，但不能点按钮、不能走 mineEntry
// 桥（落卡由 Dart 批量流程自己做）。这里钉住：选中的词条下标、payload 与该词条一致、
// 被隐藏词典过滤空的词条不被选中、全程零 mineEntry 桥调用、没有词条时回 null。
function favoriteBatchEntries() {
  const gloss = (dictionary, text) => ({
    dictionary,
    content: {tag: 'span', content: text},
    definitionTags: '',
    termTags: '',
  });
  return [
    {
      expression: '生', reading: 'せい', matched: '生',
      frequencies: [], pitches: [], rules: [],
      glossaries: [],
    },
    {
      expression: '生', reading: 'なま', matched: '生',
      frequencies: [], pitches: [], rules: [],
      glossaries: [gloss('dict', 'raw')],
    },
    {
      expression: '生きる', reading: 'いきる', matched: '生',
      frequencies: [], pitches: [], rules: [],
      glossaries: [gloss('dict', 'to live')],
    },
  ];
}

async function testFavoriteBatchPayloadPicksExactHeadword() {
  const context = loadPopup();
  const mined = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'mineEntry') mined.push(payload);
    return Promise.resolve(null);
  };
  context.window.lookupEntries = favoriteBatchEntries();

  const exact = await context.window.fushiPopupBuildMinePayloadFor('生きる', 'いきる');
  assert.equal(exact.entryIndex, 2, 'expression + reading match wins');
  assert.equal(exact.expression, '生きる');
  assert.equal(exact.reading, 'いきる');
  assert.ok(exact.glossary.includes('to live'),
    'glossary is built from the picked entry');
  assert.ok(!exact.glossary.includes('raw'),
    'glossary must not leak another entry');

  const byReading = await context.window.fushiPopupBuildMinePayloadFor('生', 'なま');
  assert.equal(byReading.entryIndex, 1);

  // 读音对不上 → 退到「仅表记相同」，且跳过没有释义的第 0 条（宿主按词典选择
  // 过滤后可能留下的空词条；过滤本身在 Dart 侧，popup.js 不做）。
  const expressionOnly = await context.window.fushiPopupBuildMinePayloadFor('生', 'しょう');
  assert.equal(expressionOnly.entryIndex, 1,
    'an entry without any glossary must not be picked');

  // 完全不相干 → 第一条**有可见释义**的词条。
  const fallback = await context.window.fushiPopupBuildMinePayloadFor('無関係', '');
  assert.equal(fallback.entryIndex, 1);

  assert.equal(mined.length, 0, 'building a payload must never cross the mineEntry bridge');
}

async function testFavoriteBatchPayloadWithoutEntriesIsNull() {
  const context = loadPopup();
  context.window.lookupEntries = [];
  assert.equal(await context.window.fushiPopupBuildMinePayloadFor('猫', 'ねこ'), null);
  context.window.lookupEntries = undefined;
  assert.equal(await context.window.fushiPopupBuildMinePayloadFor('猫', 'ねこ'), null);
}

Promise.all([
  testFavoriteBatchPayloadPicksExactHeadword(),
  testFavoriteBatchPayloadWithoutEntriesIsNull(),
]).catch((error) => { console.error(error); process.exitCode = 1; });

// 状态标记只画 ↗ 图标（用户 10-28：不要「新卡」文字），宿主下发的状态文案记在
// data-srs-label 上（同时进提示 / aria-label）。
function srsLabelOf(badge) {
  return badge.dataset?.srsLabel || '';
}

// ── Fushi 复习（SRS）词状态标记：createSrsStatusBadge ─────────────────────────────
// 宿主注入 __fushiSrsEnabled=false（复习模块关）时既不渲染标记、也不发 srsTermStatus
// 桥（零开销）；开着时按宿主回包（文案由宿主本地化）画标记，点它把 cardId/noteId 交给
// srsOpenCard；SRS 里没有这个词（回 null）时标记保持隐藏。与 Anki 的 ✓ 互不影响。
function srsEntry() {
  return {
    expression: '刀', reading: '刀', matched: '刀',
    frequencies: [], pitches: [], rules: [],
  };
}

function findByClassDeep(node, name) {
  const has = (n) => (n.className || '').split(/\s+/).includes(name) ||
    (n.classList && n.classList.contains(name));
  if (has(node)) return node;
  for (const child of node.children ?? []) {
    const found = findByClassDeep(child, name);
    if (found) return found;
  }
  return null;
}

async function testSrsBadgeAbsentAndSilentWhenModuleOff() {
  const context = loadPopup();
  context.window.__fushiSrsEnabled = false;
  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name) => {
    calls.push(name);
    return Promise.resolve(name === 'duplicateCheck' ? false : null);
  };
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  assert.equal(findByClassDeep(header, 'srs-status-badge'), null,
    'module off: no SRS badge is rendered');
  assert.ok(!calls.includes('srsTermStatus'),
    'module off: the srsTermStatus bridge is never called');
}

async function testSrsBadgeShowsHostLabelAndOpensCard() {
  const context = loadPopup();
  context.window.__fushiSrsEnabled = true;
  const opened = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    if (name === 'srsTermStatus') {
      return Promise.resolve({
        queue: 'review', dueLabel: '复习中 · 3天后', suspended: false,
        cardId: 'c1', noteId: 'n1', cardCount: 1, tooltip: 'Open',
      });
    }
    if (name === 'srsOpenCard') {
      opened.push(payload);
      return Promise.resolve(true);
    }
    return Promise.resolve(null);
  };
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  const badge = findByClassDeep(header, 'srs-status-badge');
  assert.ok(badge, 'module on: SRS badge exists');
  assert.ok(!badge.classList.contains('srs-status-hidden'), 'status known -> visible');
  assert.ok(badge.classList.contains('srs-status-review'), 'queue drives the color class');
  assert.equal(srsLabelOf(badge), '复习中 · 3天后', 'host-localized label is kept verbatim');
  assert.equal(badge.dataset.icon, 'openInAnki', 'badge paints the ↗ icon, not text');
  assert.ok(!String(badge.innerHTML).includes('复习中'), 'status text is not painted on the button');
  assert.equal(badge.dataset.fushiTip, '复习中 · 3天后 · Open', 'status + action go to the tip');
  const mine = findByClassDeep(header, 'mine-button');
  assert.equal(mine.textContent, '✓', 'Anki ✓ still painted independently');
  await badge.onclick({ stopPropagation() {} });
  await flush();
  assert.deepEqual(JSON.parse(JSON.stringify(opened)), [{ cardId: 'c1', noteId: 'n1' }]);
}

async function testSrsBadgeHiddenWhenWordNotInSrs() {
  const context = loadPopup();
  context.window.__fushiSrsEnabled = true;
  context.window.flutter_inappwebview.callHandler = (name) =>
    Promise.resolve(name === 'duplicateCheck' ? false : null);
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  const badge = findByClassDeep(header, 'srs-status-badge');
  assert.ok(badge.classList.contains('srs-status-hidden'),
    'no SRS card -> badge stays hidden');
  assert.equal(srsLabelOf(badge), '');
}

// 制卡目标 = Fushi 复习（宿主注入 __fushiSrsMiningTarget=true）：「在 Anki 中打开」↗
// 此时经 SrsMiningAnkiRepository.openWordInAnki 打开的就是复习状态标记打开的同一张笔记，
// 两颗按钮去同一个地方 → 只留状态标记。制卡目标 = Anki 时两者去处不同，↗ 照旧渲染。
async function testOpenAnkiButtonMergedIntoSrsBadgeWhenTargetIsSrs() {
  for (const [target, expectOpenAnki] of [[true, false], [false, true], [undefined, true]]) {
    const context = loadPopup();
    context.window.__fushiSrsEnabled = true;
    context.window.__fushiSrsMiningTarget = target;
    context.window.flutter_inappwebview.callHandler = (name) => {
      if (name === 'duplicateCheck') return Promise.resolve(true);
      if (name === 'srsTermStatus') {
        return Promise.resolve({
          queue: 'new', dueLabel: '新卡', suspended: false,
          cardId: 'c1', noteId: 'n1', cardCount: 1, tooltip: 'Open',
        });
      }
      return Promise.resolve(null);
    };
    const header = context.createEntryHeader(srsEntry(), 0);
    await flush();
    assert.ok(findByClassDeep(header, 'srs-status-badge'),
      `target=${target}: SRS badge is the open-card entry`);
    // 10-29：↗ 永远在 DOM 里（徽标没状态时兜底）；目标 = 复习时带 open-anki-srs-owned，
    // 由 CSS 在徽标可见时藏掉，避免两颗 ↗ 并排。
    const openAnki = findByClassDeep(header, 'open-anki-button');
    assert.ok(openAnki, `target=${target}: open-in-Anki button always rendered`);
    assert.equal(openAnki.classList.contains('open-anki-srs-owned'), !expectOpenAnki,
      `target=${target}: srs-owned marker iff the badge owns the entry`);
  }
  // 复习模块关着（没有状态标记）时，即使宿主说目标是复习，↗ 也不能跟着消失。
  const context = loadPopup();
  context.window.__fushiSrsEnabled = false;
  context.window.__fushiSrsMiningTarget = true;
  context.window.flutter_inappwebview.callHandler = (name) =>
    Promise.resolve(name === 'duplicateCheck' ? true : null);
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  assert.ok(findByClassDeep(header, 'open-anki-button'),
    'no SRS badge -> open-in-Anki button stays');
}

// BUG-4720（反馈 CGtu-HjN15）：制卡目标 = Fushi 复习时徽标接管了 ↗ 的位置，可点开的却
// 不是 ↗ 那条笔记——徽标按状态回包的 noteId（「最需要复习那张卡」的笔记，且是取状态那一刻
// 的快照）走 srsOpenCard，↗ 按词走 openInAnki（SrsMiningAnkiRepository.openWordInAnki，
// 最新那条笔记）。哪颗可见取决于状态取回没有，同一个词有几条笔记时制完卡当下和重开弹窗
// 跳到不同的笔记。徽标接管时必须与 ↗ 走同一根桥、同一份参数，回包里的 noteId 不参与。
async function testSrsOwnedBadgeOpensSameNoteAsOpenAnkiButton() {
  const context = loadPopup();
  context.window.__fushiSrsEnabled = true;
  context.window.__fushiSrsMiningTarget = true;
  const opened = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(true);
    if (name === 'srsTermStatus') {
      return Promise.resolve({
        queue: 'review', dueLabel: '复习中', suspended: false,
        cardId: 'urgent-card', noteId: 'older-note', cardCount: 2, tooltip: 'Open',
      });
    }
    if (name === 'srsOpenCard' || name === 'openInAnki') {
      opened.push({ name, payload: JSON.parse(JSON.stringify(payload)) });
      return Promise.resolve(name === 'openInAnki' ? 'opened' : true);
    }
    return Promise.resolve(null);
  };
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  const badge = findByClassDeep(header, 'srs-status-badge');
  const openAnki = findByClassDeep(header, 'open-anki-button');
  assert.ok(!badge.classList.contains('srs-status-hidden'), 'status known -> badge visible');
  await badge.onclick({ stopPropagation() {} });
  await openAnki.onclick();
  await flush();
  assert.deepEqual(opened, [
    { name: 'openInAnki', payload: { expression: '刀', reading: '刀' } },
    { name: 'openInAnki', payload: { expression: '刀', reading: '刀' } },
  ], 'SRS-owned badge and ↗ open the word through one bridge with one criterion');
}

Promise.all([
  testSrsBadgeAbsentAndSilentWhenModuleOff(),
  testSrsBadgeShowsHostLabelAndOpensCard(),
  testSrsBadgeHiddenWhenWordNotInSrs(),
  testOpenAnkiButtonMergedIntoSrsBadgeWhenTargetIsSrs(),
  testSrsOwnedBadgeOpensSameNoteAsOpenAnkiButton(),
]).then(() => console.log('SRS badge tests passed'))
  .catch((error) => { console.error(error); process.exitCode = 1; });

// ── srs_followup K：复习词状态按可见批次合并成一次 srsTermStatusBatch ────────────
// 约束（HBK-AUDIT-016）：只合并本轮进入可见 / 预取范围的词条，隐藏词条不发；同 key
// 在途去重、epoch / 元素版本检查、单条刷新与老宿主（没有批量桥）逐条回退都保留。
function makeSrsObserverPopup() {
  const observers = [];
  class FakeIntersectionObserver {
    constructor(callback, options) {
      this.callback = callback;
      this.options = options;
      this.targets = new Set();
      observers.push(this);
    }
    observe(target) { this.targets.add(target); }
    unobserve(target) { this.targets.delete(target); }
    disconnect() { this.targets.clear(); }
    // 一次回调交付多个目标 = 真实浏览器里一屏词条同时进入视口。
    revealAll(targets) {
      this.callback(targets.map((target) => ({ target, isIntersecting: true })));
    }
  }
  const context = loadPopup((value) => {
    value.IntersectionObserver = FakeIntersectionObserver;
  });
  context.window.__fushiSrsEnabled = true;
  return { context, observers };
}

function srsWord(expression, reading) {
  return { expression, reading, matched: expression, frequencies: [], pitches: [], rules: [] };
}

function srsStatusFor(term) {
  return {
    queue: 'review', dueLabel: `${term.expression}/${term.reading}`, suspended: false,
    cardId: `c-${term.expression}-${term.reading}`, noteId: 'n', cardCount: 1, tooltip: 't',
  };
}

async function testSrsVisibleBatchIsOneRoundTripAndSkipsHiddenEntries() {
  const { context, observers } = makeSrsObserverPopup();
  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    calls.push({ name, payload: JSON.parse(JSON.stringify(payload ?? null)) });
    if (name === 'srsTermStatusBatch') {
      return Promise.resolve({
        // 「雨」不在复习库 → null。
        statuses: payload.terms.map((t) => (t.expression === '雨' ? null : srsStatusFor(t))),
      });
    }
    if (name === 'srsTermStatus') return Promise.resolve(srsStatusFor(payload));
    return Promise.resolve(name === 'duplicateCheck' ? false : null);
  };
  // 6 个可见词条（含同词形异读「上手」两条、重复的「雪」一条）+ 3 个从未进入视口的。
  const visibleWords = [
    srsWord('雪', 'ゆき'), srsWord('上手', 'じょうず'), srsWord('上手', 'うわて'),
    srsWord('雨', 'あめ'), srsWord('雪', 'ゆき'), srsWord('猫', 'ねこ'),
  ];
  const hiddenWords = [srsWord('犬', 'いぬ'), srsWord('鳥', 'とり'), srsWord('魚', 'さかな')];
  const visible = visibleWords.map((w, i) => context.createEntryHeader(w, i));
  const hidden = hiddenWords.map((w, i) => context.createEntryHeader(w, 10 + i));
  await flush();
  assert.equal(calls.filter((c) => c.name.startsWith('srsTermStatus')).length, 0,
    'nothing is fetched before the observer reports visibility');

  const badges = visible.map((h) => findByClassDeep(h, 'srs-status-badge'));
  observers[0].revealAll(badges);
  await flush();

  const srsCalls = calls.filter((c) => c.name.startsWith('srsTermStatus'));
  assert.equal(srsCalls.length, 1, 'one visible batch = exactly one bridge round trip');
  assert.equal(srsCalls[0].name, 'srsTermStatusBatch');
  assert.deepEqual(srsCalls[0].payload.terms, [
    { expression: '雪', reading: 'ゆき' },
    { expression: '上手', reading: 'じょうず' },
    { expression: '上手', reading: 'うわて' },
    { expression: '雨', reading: 'あめ' },
    { expression: '猫', reading: 'ねこ' },
  ], 'deduped by expression+reading; same-form/different-reading kept apart');
  for (const w of hiddenWords) {
    assert.ok(!srsCalls[0].payload.terms.some((t) => t.expression === w.expression),
      `hidden entry ${w.expression} is not pulled into the batch`);
  }
  assert.equal(srsLabelOf(badges[0]), '雪/ゆき');
  assert.equal(srsLabelOf(badges[1]), '上手/じょうず');
  assert.equal(srsLabelOf(badges[2]), '上手/うわて', 'reading-keyed reply lands on its own header');
  assert.ok(badges[3].classList.contains('srs-status-hidden'), 'null status stays hidden');
  assert.equal(srsLabelOf(badges[4]), '雪/ゆき', 'duplicate header joins the in-flight request');
  assert.equal(srsLabelOf(badges[5]), '猫/ねこ');
  for (const h of hidden) {
    assert.ok(findByClassDeep(h, 'srs-status-badge').classList.contains('srs-status-hidden'));
  }
  console.log(`SRS visible batch: ${visibleWords.length} headers -> ` +
    `${srsCalls.length} round trip (was ${srsCalls[0].payload.terms.length} single calls)`);

  // 之后滚进视口的词条是下一批，照样一次。
  observers[0].revealAll(hidden.map((h) => findByClassDeep(h, 'srs-status-badge')));
  await flush();
  const after = calls.filter((c) => c.name.startsWith('srsTermStatus'));
  assert.equal(after.length, 2);
  assert.equal(after[1].payload.terms.length, 3);
}

async function testSrsBatchStaleReplyCannotRepaint() {
  const { context, observers } = makeSrsObserverPopup();
  const pending = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'srsTermStatusBatch') {
      return new Promise((resolve) => pending.push(() => resolve({
        statuses: payload.terms.map(srsStatusFor),
      })));
    }
    if (name === 'srsTermStatus') {
      return Promise.resolve({ ...srsStatusFor(payload), dueLabel: 'fresh' });
    }
    return Promise.resolve(name === 'duplicateCheck' ? false : null);
  };
  const headers = [srsWord('雪', 'ゆき'), srsWord('猫', 'ねこ')].map((w, i) =>
    context.createEntryHeader(w, i));
  const badges = headers.map((h) => findByClassDeep(h, 'srs-status-badge'));
  observers[0].revealAll(badges);
  await flush();
  assert.equal(pending.length, 1);
  // 元素版本：批次在途时单条刷新了第一个标记 → 旧批次结果不得覆盖它。
  await badges[0].__fushiRefreshSrsStatus();
  assert.equal(srsLabelOf(badges[0]), 'fresh', 'single refresh goes out immediately');
  pending[0]();
  await flush();
  assert.equal(srsLabelOf(badges[0]), 'fresh', 'stale batch reply cannot overwrite a refreshed badge');
  assert.equal(srsLabelOf(badges[1]), '猫/ねこ');

  // epoch：重新渲染后上一轮在途批次的回包不再落地。
  const next = [srsWord('犬', 'いぬ'), srsWord('鳥', 'とり')].map((w, i) =>
    context.createEntryHeader(w, i));
  const nextBadges = next.map((h) => findByClassDeep(h, 'srs-status-badge'));
  observers[0].revealAll(nextBadges);
  await flush();
  context.resetEntryStateChecks();
  pending[1]();
  await flush();
  assert.ok(nextBadges.every((b) => srsLabelOf(b) === ''),
    'a batch from the previous render cannot paint');
}

async function testSrsBatchFallsBackToSinglesOnOldHost() {
  const { context, observers } = makeSrsObserverPopup();
  const names = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    names.push(name);
    // 老宿主：没有批量桥（回 null）。
    if (name === 'srsTermStatus') return Promise.resolve(srsStatusFor(payload));
    return Promise.resolve(name === 'duplicateCheck' ? false : null);
  };
  const words = [srsWord('雪', 'ゆき'), srsWord('猫', 'ねこ'), srsWord('犬', 'いぬ')];
  const badges = words.map((w, i) =>
    findByClassDeep(context.createEntryHeader(w, i), 'srs-status-badge'));
  observers[0].revealAll(badges);
  await flush();
  await flush();
  assert.deepEqual(badges.map((b) => srsLabelOf(b)), ['雪/ゆき', '猫/ねこ', '犬/いぬ']);
  assert.equal(names.filter((n) => n === 'srsTermStatusBatch').length, 1);
  assert.equal(names.filter((n) => n === 'srsTermStatus').length, 3);
  // 同一轮渲染里不再试批量。
  const more = [srsWord('鳥', 'とり'), srsWord('魚', 'さかな')].map((w, i) =>
    findByClassDeep(context.createEntryHeader(w, 5 + i), 'srs-status-badge'));
  observers[0].revealAll(more);
  await flush();
  await flush();
  assert.equal(names.filter((n) => n === 'srsTermStatusBatch').length, 1,
    'after a failed batch the render keeps using single calls');
  assert.deepEqual(more.map((b) => srsLabelOf(b)), ['鳥/とり', '魚/さかな']);
}

async function testSrsSingleVisibleEntryUsesSingleCallAndBatchesAreCapped() {
  const { context, observers } = makeSrsObserverPopup();
  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    calls.push({ name, n: payload && payload.terms ? payload.terms.length : 1 });
    if (name === 'srsTermStatusBatch') {
      return Promise.resolve({ statuses: payload.terms.map(srsStatusFor) });
    }
    if (name === 'srsTermStatus') return Promise.resolve(srsStatusFor(payload));
    return Promise.resolve(name === 'duplicateCheck' ? false : null);
  };
  const one = findByClassDeep(context.createEntryHeader(srsWord('雪', 'ゆき'), 0), 'srs-status-badge');
  observers[0].revealAll([one]);
  await flush();
  assert.deepEqual(calls.filter((c) => c.name.startsWith('srs')).map((c) => c.name),
    ['srsTermStatus'], 'a lone visible entry needs no batch envelope');
  calls.length = 0;
  const many = [];
  for (let i = 0; i < 40; i++) {
    many.push(findByClassDeep(
      context.createEntryHeader(srsWord(`語${i}`, `ご${i}`), 1 + i), 'srs-status-badge'));
  }
  observers[0].revealAll(many);
  await flush();
  const batches = calls.filter((c) => c.name === 'srsTermStatusBatch');
  assert.deepEqual(batches.map((c) => c.n), [32, 8], 'batches are capped at 32 terms');
  assert.ok(many.every((b) => srsLabelOf(b) !== ''));
}

(async () => {
  await testSrsVisibleBatchIsOneRoundTripAndSkipsHiddenEntries();
  await testSrsBatchStaleReplyCannotRepaint();
  await testSrsBatchFallsBackToSinglesOnOldHost();
  await testSrsSingleVisibleEntryUsesSingleCallAndBatchesAreCapped();
  console.log('SRS visible-batch tests passed');
})().catch((error) => { console.error(error); process.exitCode = 1; });

// BUG-3889：拖选词头文字时，松手补发的 click 落在 .expression 上。词头点击处理器原先
// 不看选区，直接 onLinkClick 原地重查同一个词 → renderPopup 重建 DOM → 选区丢失，
// Ctrl+C / 右键复制读到空串。结束一次拖选的 click 不是「点词头」。
function testHeadwordClickEndingDragSelectionKeepsSelection() {
  const context = loadPopup((ctx) => {
    ctx.Element = FakeElement;
  });
  const bridgeCalls = [];
  context.window.flutter_inappwebview.callHandler = (...args) => {
    bridgeCalls.push(args);
    return Promise.resolve(true);
  };
  const header = context.createEntryHeader({
    expression: 'you',
    reading: 'you',
    matched: 'you',
    frequencies: [],
    pitches: [],
    rules: [],
  }, 0);
  const expression = findByClassDeep(header, 'expression');
  assert.ok(expression, 'headword .expression was not created');
  const click = () => expression.dispatchEvent({
    type: 'click',
    target: expression,
    preventDefault() {},
    stopPropagation() {},
  });

  context.window.getSelection().text = 'you';
  click();
  assert.equal(bridgeCalls.filter(([name]) => name === 'onLinkClick').length, 0,
    'a click that ends a drag selection must not re-look-up the headword');
  assert.equal(context.window.getSelection().toString(), 'you',
    'the dragged selection must survive for Ctrl+C');

  context.window.getSelection().removeAllRanges();
  click();
  const links = bridgeCalls.filter(([name]) => name === 'onLinkClick');
  assert.equal(links.length, 1, 'a plain headword tap still looks the word up');
  assert.equal(links[0][1], 'you');

  // 键盘 / 焦点导航激活（click.detail === 0）不是拖选收尾：别处残留的选区不能吞掉它。
  const selection = context.window.getSelection();
  selection.text = 'leftover';
  expression.dispatchEvent({
    type: 'click',
    target: expression,
    currentTarget: expression,
    detail: 0,
    preventDefault() {},
    stopPropagation() {},
  });
  assert.equal(bridgeCalls.filter(([name]) => name === 'onLinkClick').length, 2,
    'a keyboard activation must look the headword up despite a leftover selection');

  // 指针点击，但选区在弹窗别处、没碰到词头：照常查词。
  selection.containsNode = (node) => node !== expression;
  expression.dispatchEvent({
    type: 'click',
    target: expression,
    currentTarget: expression,
    detail: 1,
    preventDefault() {},
    stopPropagation() {},
  });
  assert.equal(bridgeCalls.filter(([name]) => name === 'onLinkClick').length, 3,
    'a selection elsewhere in the popup must not swallow a headword click');

  // 选区碰到词头的指针点击仍是拖选收尾。
  selection.containsNode = (node) => node === expression;
  expression.dispatchEvent({
    type: 'click',
    target: expression,
    currentTarget: expression,
    detail: 1,
    preventDefault() {},
    stopPropagation() {},
  });
  assert.equal(bridgeCalls.filter(([name]) => name === 'onLinkClick').length, 3,
    'a drag selection over the headword still survives its closing click');
  delete selection.containsNode;
  selection.removeAllRanges();
}

testHeadwordClickEndingDragSelectionKeepsSelection();
console.log('headword drag-selection tests passed');

// 拍板 design-cross-app-audio-trim-ui：应用外查词卡的「调整句子音频」面板。
// 区间几何（拖哪端只动哪端、整体平移保长度、不短于最短时长）与写进 payload 的覆盖项
// （相对自动截句的偏移；没动 = 不带覆盖项），以及入口探测只在宿主声明有跨应用语音时才发。
async function testCrossAppAudioPanelGeometryAndProbe() {
  const context = loadPopup();
  const plain = (value) => JSON.parse(JSON.stringify(value));
  const clamp = context.crossAppAudioClampRange;

  assert.deepStrictEqual(plain(clamp({startMs: 1950, endMs: 2000}, 5000, 100, 'start')),
    {startMs: 1900, endMs: 2000}, 'dragging the start past the end keeps the minimum clip');
  assert.deepStrictEqual(plain(clamp({startMs: 1000, endMs: 1020}, 5000, 100, 'end')),
    {startMs: 1000, endMs: 1100}, 'dragging the end before the start keeps the minimum clip');
  assert.deepStrictEqual(plain(clamp({startMs: -300, endMs: 700}, 5000, 100, 'move')),
    {startMs: 0, endMs: 1000}, 'moving the whole clip keeps its length inside the snapshot');
  assert.deepStrictEqual(plain(clamp({startMs: 4500, endMs: 5500}, 5000, 100, 'move')),
    {startMs: 4000, endMs: 5000});
  assert.deepStrictEqual(plain(clamp({startMs: 200, endMs: 9000}, 5000, 100, 'end')),
    {startMs: 200, endMs: 5000});

  const overrides = context.crossAppAudioOverrides;
  const base = {startMs: 1000, endMs: 2000};
  assert.equal(overrides(base, {startMs: 1000, endMs: 2000}), null,
    'an untouched range must mine exactly like the one-click +');
  assert.deepStrictEqual(plain(overrides(base, {startMs: 600, endMs: 2000})),
    {audioStartDeltaMs: -400});
  assert.deepStrictEqual(plain(overrides(base, {startMs: 1250, endMs: 2400})),
    {audioStartDeltaMs: 250, audioEndDeltaMs: 400});

  assert.equal(fs.readFileSync(popupPath, 'utf8').includes('__fushiPendingMineOverrides'), false,
    'HBK-AUDIT-211: trim overrides travel with their own mine request, never through a page global');

  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name) => {
    calls.push(name);
    return Promise.resolve(true);
  };
  assert.equal(await context.crossAppAudioAvailable(), false,
    'hosts that never declared cross-app audio must not be probed');
  assert.deepStrictEqual(calls, []);
  context.window.__fushiCrossAppAudioHost = true;
  assert.equal(await context.crossAppAudioAvailable(), true);
  assert.equal(await context.crossAppAudioAvailable(), true);
  assert.deepStrictEqual(calls, ['crossAppAudioAvailable'],
    'one probe per render, shared by every entry button');
  context.__fushiResetCrossAppAudioProbe();
  context.window.flutter_inappwebview.callHandler = (name) => {
    calls.push(name);
    return Promise.reject(new Error('bridge gone'));
  };
  assert.equal(await context.crossAppAudioAvailable(), false,
    'a failing probe hides the entry instead of throwing');
}

function deferred() {
  let resolve;
  const promise = new Promise((r) => { resolve = r; });
  return {promise, resolve};
}

const CROSS_APP_PREVIEW = {
  totalMs: 5000,
  startMs: 1000,
  endMs: 2000,
  minClipMs: 100,
  peaks: [0.2, 0.6, 0.4],
  audio: 'data:audio/wav;base64,AAAA',
};

// 打开第 idx 个词条的「调整句子音频」面板并等编辑器建好，回各控件。
async function openCrossAppAudioPanelForTest(context, idx) {
  // 替身 DOM 没有布局：波形画布量出 0 宽，drawCrossAppAudioWave 直接跳过绘制。
  const createElement = context.document.createElement;
  context.document.createElement = (tagName) => {
    const element = createElement.call(context.document, tagName);
    if (String(tagName).toLowerCase() === 'canvas') {
      element.clientWidth = 0;
      element.clientHeight = 0;
    }
    return element;
  };
  context.openCrossAppAudioPanel(idx);
  await flush();
  const host = context.window.__fushiRoot || context.document.body;
  const panel = findByClass(host, 'crossapp-audio-panel');
  assert.ok(panel, 'cross-app audio panel must mount');
  const controls = {
    panel,
    play: findByClass(panel, 'crossapp-audio-play'),
    mine: findByClass(panel, 'crossapp-audio-mine'),
    startHandle: findByClass(panel, 'start'),
    endHandle: findByClass(panel, 'end'),
    cancel: findByClass(panel, 'mined-action-actions').children
      .find((child) => child.className === 'mined-action-btn ghost'),
  };
  assert.ok(controls.play && controls.mine && controls.startHandle && controls.endHandle,
    'the editor must be built from the preview');
  return controls;
}

function pressKey(target, key, extra = {}) {
  target.dispatchEvent({
    type: 'keydown',
    key,
    ...extra,
    preventDefault() {},
    stopPropagation() {},
  });
}

// HBK-AUDIT-211（#4137）：裁剪偏移只属于确认它的那一笔制卡。以前面板把偏移写进页面全局
// 再回点「+」，裁剪制卡还在等取音时，另一个词条的普通「+」组包也读到同一份偏移——两张卡
// 都带了裁剪。这里让裁剪那笔卡在取音上，期间点别的词条的「+」。
async function testCrossAppDraftTargetsSelectedScheme() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const bridge = context.window.flutter_inappwebview.callHandler;
  context.window.flutter_inappwebview.callHandler = (name, payload) =>
    name === 'crossAppAudioPreview' ? Promise.resolve(CROSS_APP_PREVIEW) : bridge(name, payload);
  context.window.__fushiPreMineSentenceEdit = true;
  // Android 查词窗 / Linux：键盘给不了卡片，句子仍由宿主弹框改。
  context.fushiHasBridge = (name) => name !== 'cardTextInput';
  context.window.__fushiHeaderButtons = {
    order: ['mine', 'scheme:second'], hidden: [],
    schemes: {'scheme:second': {label: 'Second', overrides: {deckName: 'Second'}}},
  };
  mountEntriesWith(context, ['猫']);
  await flush();
  const controls = await openCrossAppAudioPanelForTest(context, 0);
  const edit = findByClass(controls.panel, 'crossapp-edit-text');
  edit.onclick();
  const targets = controls.panel.children.find(child => child.children.some(c => c.textContent === 'Second'));
  targets.children.find(c => c.textContent === 'Second').onclick();
  pressKey(controls.startHandle, 'ArrowLeft', {shiftKey: true});
  assert.equal(mined.length, 0);
  await controls.mine.onclick();
  await flush();
  assert.equal(mined.length, 1);
  assert.deepStrictEqual(JSON.parse(mined[0].miningOverrides),
    {deckName: 'Second', editSentence: true, audioStartDeltaMs: -500});
}

// 拍板 7kbmnugTRi-window：宿主能把键盘交给查词卡时，句子就在面板里改，不再让宿主弹框
// （那会把 Fushi 主窗口带到前台）；改句子和调音频落在同一笔制卡里。
async function testSentenceEditedInsideTheCard() {
  const context = loadPopup();
  const mined = [];
  stubMineBridge(context, mined);
  const bridge = context.window.flutter_inappwebview.callHandler;
  const calls = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'crossAppAudioPreview') return Promise.resolve(CROSS_APP_PREVIEW);
    if (name === 'cardTextInput') {
      calls.push(payload);
      return Promise.resolve(payload ? {sentence: '吾輩は猫である', focused: true} : null);
    }
    if (name === 'mineEntry') calls.push('mine');
    return bridge(name, payload);
  };
  context.window.__fushiPreMineSentenceEdit = true;
  mountEntriesWith(context, ['猫']);
  await flush();

  // ① 从「调整句子音频」进来，面板里打开句子编辑：借键盘、填好原句。
  const controls = await openCrossAppAudioPanelForTest(context, 0);
  const field = findByClass(controls.panel, 'crossapp-sentence-field');
  assert.ok(field, 'the sentence is edited inside the card');
  assert.deepStrictEqual(calls, [], 'the keyboard is not borrowed until the user edits');
  findByClass(controls.panel, 'crossapp-edit-text').onclick();
  await flush();
  assert.deepStrictEqual(calls, [true]);
  assert.equal(field.value, '吾輩は猫である');

  // ② 改空了不许制卡；改好再调音频，两样都带上。
  const type = (text) => {
    field.value = text;
    field.dispatchEvent({type: 'input'});
  };
  type('  ');
  assert.equal(controls.mine.disabled, true, 'a blank sentence cannot be mined');
  await controls.mine.onclick();
  assert.equal(mined.length, 0);
  type('吾輩は猫である。名前はまだ無い。');
  assert.equal(controls.mine.disabled, false);
  pressKey(controls.startHandle, 'ArrowLeft', {shiftKey: true});
  await controls.mine.onclick();
  await flush();
  assert.equal(mined.length, 1);
  assert.deepStrictEqual(JSON.parse(mined[0].miningOverrides),
    {audioStartDeltaMs: -500, editedSentence: '吾輩は猫である。名前はまだ無い。'});
  assert.deepStrictEqual(calls, [true, false, 'mine'],
    'the keyboard goes back before the card is mined');

  // ③ 组词中的 Esc 归输入法；普通 Esc 只收面板并还键盘。
  calls.length = 0;
  context.openCrossAppAudioPanel(0, true, false);
  await flush();
  const host = context.window.__fushiRoot || context.document.body;
  const escape = (extra) => {
    for (const handler of Array.from(context.__listeners.keydown)) {
      handler({type: 'keydown', key: 'Escape', preventDefault() {}, stopPropagation() {}, ...extra});
    }
  };
  escape({isComposing: true});
  assert.ok(findByClass(host, 'crossapp-audio-panel'), 'an IME Escape keeps the editor open');
  escape({});
  assert.equal(findByClass(host, 'crossapp-audio-panel'), null);
  await flush();
  assert.deepStrictEqual(calls, [true, false]);

  // ④ 换词重渲：没关的面板跟着收掉、键盘还回去。
  calls.length = 0;
  context.openCrossAppAudioPanel(0, true, false);
  await flush();
  context.__fushiDismissCrossAppPanel();
  assert.equal(findByClass(host, 'crossapp-audio-panel'), null);
  await flush();
  assert.deepStrictEqual(calls, [true, false]);
}

async function testCrossAppAudioTrimOffsetStaysWithItsOwnRequest() {
  const context = loadPopup();
  context.window.audioSources = ['https://audio.example/?term={term}'];
  context.window.needsAudio = true;
  const slowAudio = deferred();
  const mined = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'crossAppAudioPreview') return Promise.resolve(CROSS_APP_PREVIEW);
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'resolveWordAudio') {
      return payload.expression === '猫'
        ? slowAudio.promise
        : Promise.resolve(`audio://${payload.expression}`);
    }
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve({ankiConnect: true, noteId: mined.length});
    }
    return Promise.resolve(null);
  };
  const mineButtons = mountEntriesWith(context, ['猫', '犬']);
  await flush();

  const panel = await openCrossAppAudioPanelForTest(context, 0);
  // Shift + ← 把起点往前挪 500ms。
  pressKey(panel.startHandle, 'ArrowLeft', {shiftKey: true});
  const trimmed = panel.mine.onclick();
  await flush();
  assert.equal(mined.length, 0, 'the trimmed request is still waiting for its word audio');

  // 裁剪那笔还卡在取音上时，用户点另一个词条的普通「+」。
  await mineButtons[1].onclick();
  await flush();
  slowAudio.resolve('audio://猫');
  await trimmed;
  await flush();

  const byExpression = new Map(mined.map((p) => [p.expression, p]));
  assert.equal(mined.length, 2, 'both cards are mined');
  assert.equal(byExpression.get('犬').miningOverrides, undefined,
    'a plain + on another entry must not inherit the trim offset');
  assert.deepStrictEqual(JSON.parse(byExpression.get('猫').miningOverrides),
    {audioStartDeltaMs: -500}, 'the trimmed card carries exactly the confirmed offset');

  // 之后同一词条再点一次普通「+」也不能沾上那次的偏移。
  mineButtons[0].dataset.mined = '';
  await mineButtons[0].onclick();
  await flush();
  assert.equal(mined[mined.length - 1].miningOverrides, undefined,
    'a later plain + on the trimmed entry mines without overrides');
}

// HBK-AUDIT-212（#4137）：试听要等解码。以前播放对象在解码完成后才登记，解码期间换了范围
// 再点试听会排进第二个 BufferSource，两段一起响，「停止」只停得掉后一个。试听请求必须在
// 等待前登记、可被停止 / 换范围 / 关面板取消，解码回来时核对自己仍是当前请求。
async function testCrossAppAudioPreviewSupersedesPendingDecode() {
  const starts = [];
  const decodes = [];
  class FakeAudioContext {
    constructor() {
      this.state = 'running';
      this.currentTime = 0;
      this.destination = {};
    }
    decodeAudioData() {
      const d = deferred();
      decodes.push(d);
      return d.promise;
    }
    createBufferSource() {
      const node = {
        stopped: false,
        connect() {},
        start(when, offset, duration) {
          starts.push({node, offset, duration});
        },
        stop() {
          node.stopped = true;
        },
      };
      return node;
    }
    createGain() {
      return {gain: {value: 1}, connect() {}};
    }
    resume() {
      return Promise.resolve();
    }
    close() {}
  }
  const configure = (context) => {
    // 面板播放时逐帧推播放头；同步回调的 rAF 替身会无限递归，这里只登记不回调。
    context.requestAnimationFrame = () => 1;
    context.cancelAnimationFrame = () => {};
    context.atob = (s) => Buffer.from(s, 'base64').toString('binary');
    context.window.AudioContext = FakeAudioContext;
    context.window.flutter_inappwebview.callHandler = (name) =>
      Promise.resolve(name === 'crossAppAudioPreview' ? CROSS_APP_PREVIEW : null);
  };

  // ① 解码中换了范围再点试听：只播新范围一段。
  let context = loadPopup(configure);
  let panel = await openCrossAppAudioPanelForTest(context, 0);
  panel.play.onclick();
  await flush();
  pressKey(panel.endHandle, 'ArrowRight', {shiftKey: true});
  panel.play.onclick();
  await flush();
  assert.equal(decodes.length, 1, 'the snapshot is decoded once and shared');
  decodes[0].resolve({duration: 5});
  await flush();
  assert.equal(starts.length, 1,
    'a preview superseded while decoding must never start its own BufferSource');
  assert.equal(starts[0].offset, 1);
  assert.equal(starts[0].duration, 1.5, 'only the range chosen last is auditioned');
  // 「停止」停的正是在响的那一段。
  panel.play.onclick();
  assert.equal(starts[0].node.stopped, true, 'stop reaches the only playing source');

  // ② 解码中只换范围（没再点试听）：旧范围那次试听作废，不出声。
  starts.length = 0;
  decodes.length = 0;
  context = loadPopup(configure);
  panel = await openCrossAppAudioPanelForTest(context, 0);
  panel.play.onclick();
  await flush();
  pressKey(panel.startHandle, 'ArrowLeft');
  decodes[0].resolve({duration: 5});
  await flush();
  assert.equal(starts.length, 0, 'changing the range cancels a preview that is still decoding');

  // ③ 解码中关面板：不出声。
  decodes.length = 0;
  context = loadPopup(configure);
  panel = await openCrossAppAudioPanelForTest(context, 0);
  panel.play.onclick();
  await flush();
  panel.cancel.onclick();
  decodes[0].resolve({duration: 5});
  await flush();
  assert.equal(starts.length, 0, 'closing the panel cancels a preview that is still decoding');
}

// 拍板 Z0DtSVYC7A（方案 b）：查的词本来没有句子语音时，面板里「不带句子音频制卡」按次跳过——
// 这一笔带 omitAudio，宿主不截录环；不必等试听数据（读取中就能点），也不沾到之后的普通「+」。
async function testCrossAppAudioSkipSentenceAudioForThisCard() {
  const context = loadPopup();
  const preview = deferred();
  const mined = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'crossAppAudioPreview') return preview.promise;
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'mineEntry') {
      mined.push(payload);
      return Promise.resolve({ankiConnect: true, noteId: mined.length});
    }
    return Promise.resolve(null);
  };
  assert.equal(JSON.stringify(context.crossAppAudioSkipOverrides()), JSON.stringify({omitAudio: true}));
  const mineButtons = mountEntriesWith(context, ['猫', '犬']);
  await flush();

  // ① 试听数据还在读：跳过按钮已经在，点了直接制卡、关面板。
  context.openCrossAppAudioPanel(1);
  await flush();
  const host = context.window.__fushiRoot || context.document.body;
  let panel = findByClass(host, 'crossapp-audio-panel');
  const skip = findByClass(panel, 'crossapp-audio-skip');
  assert.ok(skip, 'the skip button is available before the preview loads');
  assert.equal(findByClass(panel, 'crossapp-audio-mine'), null,
    'the trim editor is not built yet');
  await skip.onclick();
  await flush();
  assert.equal(findByClass(host, 'crossapp-audio-panel'), null, 'skipping closes the panel');
  assert.equal(mined.length, 1);
  assert.equal(mined[0].expression, '犬');
  assert.deepStrictEqual(JSON.parse(mined[0].miningOverrides), {omitAudio: true},
    'the skipped card asks the host to omit the sentence audio');
  preview.resolve(CROSS_APP_PREVIEW);
  await flush();

  // ② 编辑器建好后照样能跳过（拖过的起止不带上）。
  const controls = await openCrossAppAudioPanelForTest(context, 0);
  pressKey(controls.startHandle, 'ArrowLeft', {shiftKey: true});
  panel = controls.panel;
  await findByClass(panel, 'crossapp-audio-skip').onclick();
  await flush();
  assert.equal(mined.length, 2);
  assert.deepStrictEqual(JSON.parse(mined[1].miningOverrides), {omitAudio: true},
    'skip ignores the dragged range: no audio at all');

  // ③ 之后的普通「+」照常带句子音频（跳过只管那一笔）。
  mineButtons[0].dataset.mined = '';
  await mineButtons[0].onclick();
  await flush();
  assert.equal(mined[mined.length - 1].miningOverrides, undefined,
    'a later plain + is not affected by an earlier skip');
}

testCrossAppAudioPanelGeometryAndProbe()
  .then(testCrossAppDraftTargetsSelectedScheme)
  .then(testSentenceEditedInsideTheCard)
  .then(testCrossAppAudioTrimOffsetStaysWithItsOwnRequest)
  .then(testCrossAppAudioPreviewSupersedesPendingDecode)
  .then(testCrossAppAudioSkipSentenceAudioForThisCard)
  .then(testAdvancedMiningIncludePayloadForCustomHost)
  .then(
  () => console.log('cross-app audio panel tests passed'),
  (error) => {
    console.error(error);
    process.exitCode = 1;
  },
);

// ── 拍板台 b1JDe8McbS：词条头按钮按用户排布 + 额外制卡按钮（制卡方案） ──────────────

function headerButtonsOf(header) {
  const container = findByClassDeep(header, 'header-buttons');
  assert.ok(container, 'header-buttons container exists');
  return container.children;
}

function slotClassesOf(header) {
  const known = ['favorite-button', 'srs-status-badge', 'mine-button', 'open-anki-button',
    'mine-scheme-button', 'ctx-adjust-button'];
  // 「目录」/「搜索」钮每个词条头都有、⋯ / 关闭是宿主控件，都不是这里要验的槽位。
  return Array.from(headerButtonsOf(header)).filter((node) =>
    !['toc-button', 'head-control'].some((c) => node.classList && node.classList.contains(c))).map((node) =>
    known.find((name) => (node.className || '').split(/\s+/).includes(name) ||
      (node.classList && node.classList.contains(name))) || '?');
}

async function testHeaderButtonsDefaultOrderUnchangedWithoutConfig() {
  const context = loadPopup();
  context.window.flutter_inappwebview.callHandler = (name) =>
    Promise.resolve(name === 'duplicateCheck' ? false : null);
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  assert.deepStrictEqual(slotClassesOf(header),
    ['favorite-button', 'srs-status-badge', 'open-anki-button', 'mine-button'],
    'no injected config -> registration order, with the mine button always last');
  const buttons = Array.from(headerButtonsOf(header));
  const shown = buttons.filter((b) => b.classList.contains('favorite-button') ||
    b.classList.contains('mine-button') || b.classList.contains('head-control'));
  assert.deepStrictEqual(buttons.filter((b) => !b.classList.contains('is-in-more')), shown,
    'without config only favorite, mine and the ⋯ control sit in the row; the rest wait in ⋯');
}

async function testHeaderButtonsFollowUserOrderAndHidden() {
  const context = loadPopup();
  context.window.advancedMiningEnabled = true;
  context.window.__fushiHeaderButtons = {
    order: ['advanced', 'openAnki', 'mine', 'favorite', 'unknown-slot'],
    hidden: ['favorite'],
    schemes: {},
  };
  context.window.flutter_inappwebview.callHandler = (name) =>
    Promise.resolve(name === 'duplicateCheck' ? false : null);
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  assert.deepStrictEqual(slotClassesOf(header),
    ['ctx-adjust-button', 'open-anki-button', 'favorite-button', 'srs-status-badge', 'mine-button'],
    'slots follow the configured order with mine fixed last; unknown slots are ignored');
  const favorite = findByClassDeep(header, 'favorite-button');
  assert.ok(favorite.classList.contains('fushi-user-hidden'),
    'a hidden slot stays in the DOM, only marked hidden');
  assert.ok(!findByClassDeep(header, 'mine-button').classList.contains('fushi-user-hidden'));
}

async function testMiningSchemeButtonIsItsOwnMineButton() {
  const context = loadPopup();
  const mined = [];
  const updated = [];
  const dupAsked = [];
  // 「这种卡」制过没有：按 duplicateCheck 带不带 overrides 分开记（宿主 isDuplicateFor）。
  const exists = {plain: false, scheme: false};
  context.window.__fushiMinedCardActionNative = true;
  const kana = {fieldTemplates: {Expression: '{reading}'}, deck: 'Kana'};
  context.window.__fushiHeaderButtons = {
    order: ['favorite', 'mine', 'scheme:kana', 'openAnki'],
    hidden: [],
    schemes: {'scheme:kana': {label: '假名', overrides: kana}},
  };
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    const kind = payload && payload.overrides ? 'scheme' : 'plain';
    if (name === 'duplicateCheck') {
      dupAsked.push(kind);
      return Promise.resolve(exists[kind]);
    }
    if (name === 'overwriteTargetNoteId') return Promise.resolve(null);
    if (name === 'mineEntry') {
      mined.push(payload);
      exists[payload.miningOverrides ? 'scheme' : 'plain'] = true;
      return Promise.resolve({ankiConnect: true, noteId: 700 + mined.length});
    }
    if (name === 'updateEntry') {
      updated.push(payload);
      return Promise.resolve({ankiConnect: true, noteId: payload.noteId});
    }
    return Promise.resolve(null);
  };
  const header = context.createEntryHeader(
    {expression: '猫', reading: 'ねこ', matched: '猫', frequencies: [], pitches: [], rules: []}, 0);
  await flush();
  assert.deepStrictEqual(slotClassesOf(header),
    ['favorite-button', 'mine-scheme-button', 'open-anki-button', 'srs-status-badge',
      'mine-button']);
  const scheme = findByClassDeep(header, 'mine-scheme-button');
  const mine = findByClassDeep(header, 'mine-button');
  assert.equal(scheme.textContent, '+假名', 'the scheme button shows its label');

  // ① 方案按钮自己查重（带 overrides），自己制卡（这一次带方案的覆盖项）。
  await scheme.onclick();
  await flush();
  assert.ok(dupAsked.includes('scheme'), 'the scheme button asks about its own kind of card');
  assert.equal(mined.length, 1);
  assert.deepStrictEqual(JSON.parse(mined[0].miningOverrides), kana,
    'the scheme overrides ride along this one request');
  assert.equal(scheme.disabled, false, 'scheme button never sticks disabled');
  assert.equal(scheme.dataset.mined, '1', 'the scheme button paints its own ✓');
  assert.ok(scheme.textContent.startsWith('✓'), 'mined glyph sits before the label');
  assert.equal(mine.dataset.mined, '', 'the plain + is a different card: still +');
  assert.equal(mine.dataset.latest, '', 'the plain + is not the latest editable card');

  // ② 方案按钮刚制的那张是它自己的「最新可改」：再点就原地覆写它（带方案覆盖项）。
  assert.equal(scheme.dataset.latest, '1');
  await scheme.onclick();
  await flush();
  assert.equal(updated.length, 1, 'the scheme latest card is overwritten in place');
  assert.deepStrictEqual(JSON.parse(updated[0].fields.miningOverrides), kana);

  // ③ 一键「+」照常制它自己的卡，不带方案覆盖项。
  await mine.onclick();
  await flush();
  assert.equal(mined.length, 2, 'the plain + mines its own card');
  assert.equal(mined[1].miningOverrides, undefined, 'a plain + carries no scheme overrides');
  assert.equal(mine.dataset.mined, '1');
}

// 方案按钮的提示（拍板台 pr5389b）：名字 + 分行写牌组 / 笔记类型 / …；牌组由宿主按当前落点
// 现答；读屏把各行当补充说明。没有 details（用户关了详情）就只有名字。触屏长按把提示钉住、
// 不制卡，点别处才收；已制卡（✓）的长按仍是管理菜单。
async function testMiningSchemeButtonTipShowsWhatItDoes() {
  const context = loadPopup();
  context.window.__fushiHeaderButtons = {
    order: [], hidden: [],
    schemes: {
      'scheme:audio': {
        label: 'Audio video',
        details: {
          deckLabel: 'Deck', deck: {value: '', note: 'Same as settings'}, separator: ', ',
          rows: [{label: 'Card type', value: 'Audio card'}],
        },
        overrides: {cardType: 'audio'},
      },
      'scheme:plain': {label: 'Plain', overrides: {}},
    },
  };
  let deck = 'A › B';
  let mined = 0;
  context.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'mineEntry') mined++;
    return Promise.resolve(name === 'duplicateCheck' ? false
      : name === 'miningSchemeDecks'
        ? {'scheme:audio': {value: deck, note: 'Same as settings'}} : null);
  };
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  const schemes = [];
  (function walk(node) {
    for (const child of node.children || []) {
      if (child.classList && child.classList.contains('mine-scheme-button')) schemes.push(child);
      walk(child);
    }
  })(header);
  assert.equal(schemes.length, 2);
  const [audio, plain] = schemes;
  assert.equal(audio.dataset.fushiTip, 'Audio video');
  assert.deepStrictEqual(JSON.parse(JSON.stringify(audio.__fushiTipDetails())), {
    title: 'Audio video',
    rows: [
      {label: 'Deck', value: 'A › B', note: 'Same as settings', deck: true},
      {label: 'Card type', value: 'Audio card'},
    ],
  }, 'the deck line is always there and comes from the host');
  assert.equal(audio.getAttribute('aria-label'), 'Audio video', 'the accessible name stays the label');
  assert.equal(plain.dataset.fushiTip, 'Plain', 'no details: the tip is just the name');
  assert.ok(!plain.getAttribute('aria-description'));
  assert.ok(!plain.__fushiTipDetails);

  const fire = (node, type, pointerType) => node.dispatchEvent(pointerEvent(type, {pointerType}));
  const pinned = () => vm.runInContext('__fushiBtnTipPinned', context);
  fire(audio, 'pointerdown', 'mouse');
  assert.equal(pendingLongPressTimers(context).length, 0, 'a held mouse button still just mines');
  // 触屏长按：钉住提示，补发的 click 不制卡；顶栏切了牌组，提示里跟着改。
  deck = 'C';
  fire(audio, 'pointerdown', 'touch');
  fireLongPressTimer(context);
  await flush();
  assert.equal(pinned(), true);
  assert.equal(audio.__fushiTipDetails().rows[0].value, 'C');
  fire(audio, 'pointerleave', 'touch');
  assert.equal(pinned(), true, 'lifting the finger keeps the tip');
  await audio.onclick({ type: 'click', detail: 1 });
  assert.equal(mined, 0, 'the press that opened the tip does not mine');
  // 再点一下按钮：收起提示并制卡。
  fire(audio, 'pointerdown', 'touch');
  assert.equal(pinned(), false);
  fire(audio, 'pointerup', 'touch');
  await audio.onclick();
  await flush();
  assert.equal(mined, 1);
  // 没有详情的按钮触屏长按不拦。
  fire(plain, 'pointerdown', 'touch');
  assert.equal(pendingLongPressTimers(context).length, 0);
}

async function testMiningSchemeButtonNotBlockedByQueuedPlainCard() {
  const context = loadPopup();
  const mined = [];
  context.window.__fushiHeaderButtons = {
    order: [], hidden: [],
    schemes: {'scheme:sentence': {label: '句子', overrides: {deck: 'Sentences'}}},
  };
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'duplicateCheck') return Promise.resolve(false);
    if (name === 'mineEntry') {
      mined.push(payload);
      // 一键「+」那张进后台写入（queued），方案卡照常落地。
      return Promise.resolve(payload.miningOverrides
        ? {ankiConnect: true, noteId: 9}
        : {ankiConnect: false, queued: true, queuedToken: 1});
    }
    return Promise.resolve(null);
  };
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  const mine = findByClassDeep(header, 'mine-button');
  const scheme = findByClassDeep(header, 'mine-scheme-button');
  await mine.onclick();
  await flush();
  assert.equal(mine.dataset.queued, '1', 'the plain card is queued');
  await scheme.onclick();
  await flush();
  assert.equal(mined.length, 2, 'a queued plain card does not block another kind of card');
  assert.deepStrictEqual(JSON.parse(mined[1].miningOverrides), {deck: 'Sentences'});
}

async function testMiningSchemeButtonsFollowTheirTier() {
  const context = loadPopup();
  const schemes = {};
  for (const id of ['a', 'b', 'c']) {
    schemes[`scheme:${id}`] = {label: id.toUpperCase(), overrides: {deck: id}};
  }
  context.window.__fushiHeaderButtons = {
    order: ['scheme:a', 'scheme:b', 'scheme:c'], pinned: ['scheme:a'], hidden: ['scheme:b'], schemes,
  };
  context.window.flutter_inappwebview.callHandler = (name) =>
    Promise.resolve(name === 'duplicateCheck' ? false : null);
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  const tier = (n) => n.classList.contains('fushi-user-hidden') ? 'hidden'
    : n.classList.contains('is-in-more') ? 'more' : 'pinned';
  assert.deepStrictEqual(Array.from(headerButtonsOf(header))
    .filter((n) => n.classList.contains('mine-scheme-button')).map((n) => [n.textContent, tier(n)]),
    [['+A', 'pinned'], ['+B', 'hidden'], ['+C', 'more']]);
}

async function testMiningSchemeButtonsAbsentWhenMiningModuleOff() {
  const context = loadPopup();
  context.window.__fushiMiningEnabled = false;
  context.window.__fushiHeaderButtons = {
    order: [], hidden: [],
    schemes: {'scheme:kana': {label: '假名', overrides: {}}},
  };
  context.window.flutter_inappwebview.callHandler = () => Promise.resolve(null);
  const header = context.createEntryHeader(srsEntry(), 0);
  await flush();
  assert.equal(findByClassDeep(header, 'mine-scheme-button'), null,
    'mining module off -> no scheme buttons either');
}

// 同一个 WebView 可在回调变更后继续使用。清单要在派发时再读一次，
// 避免渲染时已排队的探测、旧按钮和新的宿主能力串台。
async function testBridgeCapsSwitchWithinOneRealm() {
  const context = loadPopup();
  const win = context.window;
  const calls = [];
  win.flutter_inappwebview.callHandler = async (name) => {
    calls.push(name);
    return name === 'favoriteEntry';
  };
  const build = () => context.createEntryHeader(srsEntry(), 0);

  // 清单缺省时只保留原本的功能开关。
  assert.deepStrictEqual(slotClassesOf(build()),
    ['favorite-button', 'srs-status-badge', 'open-anki-button', 'mine-button']);
  await flush();
  assert.ok(calls.includes('duplicateCheck') && calls.includes('favoriteCheck'));
  calls.length = 0;

  win.audioSources = [{}];
  win.sentenceDraftEnabled = true;
  win.advancedMiningEnabled = true;
  win.__fushiCrossAppAudioHost = true;
  win.__fushiBridgeCaps = {favoriteEntry: true, favoriteCheck: true};
  const favoriteOnly = build();
  assert.deepStrictEqual(slotClassesOf(favoriteOnly), ['favorite-button']);
  const favorite = findByClassDeep(favoriteOnly, 'favorite-button');
  await flush();
  assert.deepStrictEqual(calls, ['favoriteCheck']);
  await favorite.onclick();
  assert.equal(favorite.classList.contains('favorited'), true);

  // false、未列出、非布尔值和原型链上的 true 都不能启用一个按钮。
  calls.length = 0;
  win.__fushiBridgeCaps = Object.assign(Object.create({mineEntry: true}),
    {favoriteEntry: false, resolveWordAudio: 'true', srsTermStatus: 1});
  await favorite.onclick();
  const preview = build();
  assert.deepStrictEqual(slotClassesOf(preview), []);
  assert.ok(findByClassDeep(preview, 'expression'), 'preview keeps its headword');
  win.__fushiReportJsError('test', 'message');
  await flush();
  assert.deepStrictEqual(calls, []);
  // 握手由原生桥截获；业务表全空也必须握手，不能把空回包当作成功。
  assert.equal(await context.fushiLockBridge(), false);
  assert.deepStrictEqual(calls, ['_fushiLockBridge']);
  calls.length = 0;

  win.__fushiBridgeCaps = {mineEntry: true, duplicateCheck: true,
    openSentenceContextModal: true, crossAppAudioAvailable: true};
  win.sentenceContextPreviewEnabled = true;
  const mineOnly = build();
  assert.deepStrictEqual(slotClassesOf(mineOnly), ['ctx-adjust-button', 'mine-button']);
  await flush();
  // 「目录」钮也带 ctx-adjust-button 样式类，点的是句子上下文调整钮。
  Array.from(headerButtonsOf(mineOnly)).find((node) =>
    node.classList.contains('ctx-adjust-button') &&
    !node.classList.contains('toc-button')).onclick();
  assert.deepStrictEqual(calls, ['duplicateCheck', 'openSentenceContextModal']);
  calls.length = 0;
  win.__fushiBridgeCaps = {};
  await findByClassDeep(mineOnly, 'mine-button').onclick();
  await flush();
  assert.deepStrictEqual(calls, []);
}

async function testBridgeCapsDeferredSrsChecks() {
  const context = loadPopup();
  const calls = [];
  context.window.flutter_inappwebview.callHandler = async (name, request) => {
    calls.push(name);
    if (name === 'srsTermStatusBatch') {
      return {statuses: request.terms.map(() => ({
        queue: 'new', dueLabel: '新卡', cardId: 'c1', noteId: 'n1',
      }))};
    }
    return null;
  };
  context.window.__fushiBridgeCaps = {srsTermStatusBatch: true, srsOpenCard: true};
  const badge = context.createSrsStatusBadge('刀', '刀');
  await flush();
  assert.equal(srsLabelOf(badge), '新卡');
  assert.deepStrictEqual(calls, ['srsTermStatusBatch']);

  // 同一轮 JavaScript 中，调度完批量探测、但在它的微任务发出前撤销能力。
  calls.length = 0;
  context.createSrsStatusBadge('犬', '犬');
  context.createSrsStatusBadge('猫', '猫');
  context.window.__fushiBridgeCaps = {};
  await badge.onclick({stopPropagation() {}});
  await flush();
  assert.deepStrictEqual(calls, []);
}

async function testBridgeCapsLocalPlayback() {
  const context = loadPopup();
  const calls = [];
  const played = [];
  context.Audio = class {
    constructor(url) { this.url = url; }
    async play() { played.push(this.url); }
  };
  context.window.__fushiWordAudioViaHost = true;
  context.window.audioSources = [{}];
  context.window.__fushiBridgeCaps = {resolveWordAudio: true};
  context.window.flutter_inappwebview.callHandler = async (name) => {
    calls.push(name);
    return 'sample.mp3';
  };
  const header = context.createEntryHeader(srsEntry(), 0);
  const audio = findByClassDeep(header, 'audio-button');
  assert.ok(audio);
  assert.ok(!audio.getAttribute('aria-haspopup'));
  await audio.onclick();
  assert.deepStrictEqual(calls, ['resolveWordAudio']);
  assert.deepStrictEqual(played, ['sample.mp3']);
}

async function testBridgeCapsInPageFallback() {
  const context = loadPopup();
  const calls = newCalls();
  stubAppExternalHost(context, {matches: [{noteId: 7, preview: '刀'}], calls});
  context.window.__fushiMinedCardActionNative = true;
  context.window.__fushiBridgeCaps = {
    mineEntry: true, duplicateCheck: true, findMinedMatches: true, openMinedNote: true,
  };
  const mine = buildMineHeader(context);
  await flush();
  const pending = mine.onclick();
  await flush();
  assert.equal(calls.minedCardAction.length, 0);
  assert.equal(calls.findMinedMatches.length, 1);
  const panel = context.document.querySelector('.mined-action-panel');
  assert.ok(panel);
  assert.ok(!collectText(panel).includes('覆写这张卡'));
  await findPanelButton(context, '查看 / 在 Anki 中打开').onclick();
  await pending;
  assert.equal(calls.openMinedNote[0].noteId, 7);
  assert.equal(calls.mineEntry.length, 0);
}

testHeaderButtonsDefaultOrderUnchangedWithoutConfig()
  .then(testBridgeCapsSwitchWithinOneRealm)
  .then(testBridgeCapsDeferredSrsChecks)
  .then(testBridgeCapsLocalPlayback)
  .then(testBridgeCapsInPageFallback)
  .then(testHeaderButtonsFollowUserOrderAndHidden)
  .then(testMiningSchemeButtonIsItsOwnMineButton)
  .then(testMiningSchemeButtonTipShowsWhatItDoes)
  .then(testMiningSchemeButtonNotBlockedByQueuedPlainCard)
  .then(testMiningSchemeButtonsFollowTheirTier)
  .then(testMiningSchemeButtonsAbsentWhenMiningModuleOff)
  .then(
  () => console.log('header button arrangement tests passed'),
  (error) => {
    process.stderr.write(`${error && error.stack || error}
`);
    process.exitCode = 1;
  },
);

// BUG-6162：热槽 WebView 跨查词不重载，单词音频的播放缓存只属于当前这一轮结果。
// 用户在「来源顺序」里改了本地库子来源的顺序 / 开关（或改了音频源列表）后，
// 同一个词再查一次必须重新问宿主，不能沿用上一轮按旧设置解析出的 URL。
async function testNewLookupRenderDropsWordAudioCache() {
  const context = loadPopup();
  const container = new FakeElement('div');
  stubRenderPopupRuntime(context, container);
  const resolved = [];
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    if (name === 'resolveWordAudio') {
      resolved.push(payload);
      return Promise.resolve(`audio://${payload.expression}#${resolved.length}`);
    }
    return Promise.resolve(null);
  };
  const request = context.wordAudioRequestOf({expression: 'quite', reading: ''});

  const first = await context.resolveCachedAudioUrl(request, 0);
  assert.equal(first, 'audio://quite#1');
  assert.equal(await context.resolveCachedAudioUrl(request, 0), first,
    'replaying within the same lookup reuses the cache');
  assert.equal(resolved.length, 1);

  // 下一轮查词（同一个词、同一个下标）：设置已在宿主侧改过。
  context.window.lookupEntries = [];
  context.window.kanjiResults = [];
  context.window.renderPopup();

  const second = await context.resolveCachedAudioUrl(request, 0);
  assert.equal(resolved.length, 2,
    'a new lookup render must re-resolve word audio instead of replaying the previous lookup\'s URL');
  assert.equal(second, 'audio://quite#2');
}

testNewLookupRenderDropsWordAudioCache().then(
  () => console.log('word audio cache lookup-scope tests passed'),
  (error) => {
    process.stderr.write(`${error && error.stack || error}
`);
    process.exitCode = 1;
  },
);

// 反馈 JIzK04ifXB：「选择音频源」里明确点过的发音，制卡优先用它；没选过照旧走默认源；
// 换词清空，旧词的选择（含途中到达的）进不了新词的卡。
const PICK_MENU = [
  { name: 'NHK', variant: '', url: 'http://h/nhk?old', sourceIndex: '0', variantIndex: '0' },
  { name: 'Forvo', variant: 'bob', url: 'http://h/bob?old', sourceIndex: '1', variantIndex: '1' },
];

function loadWordAudioPick(choices = PICK_MENU) {
  const context = loadPopup();
  const container = new FakeElement('div');
  stubRenderPopupRuntime(context, container);
  context.window.audioSources = ['x'];
  context.window.needsAudio = true;
  const calls = [];
  const host = { resolve: (r) => r.audioChoice ? `fresh-${r.audioChoice.variant}` : `default-${r.expression}` };
  context.window.flutter_inappwebview.callHandler = (name, payload) => {
    calls.push({ name, payload });
    if (name === 'resolveWordAudio') return Promise.resolve(host.resolve(payload));
    if (name === 'listWordAudioSources') return Promise.resolve(choices);
    return Promise.resolve(true);
  };
  context.playWordAudio = () => Promise.resolve(true);
  const entry = (expression) => ({
    expression, reading: '', matched: expression, frequencies: [], pitches: [], rules: [],
    glossaries: [{ dictionary: 'dict', content: 'x', definitionTags: '', termTags: '' }],
  });
  const show = (expression) => {
    context.window.lookupEntries = [];
    context.window.kanjiResults = [];
    context.window.renderPopup();
    context.window.lookupEntries = [entry(expression)];
  };
  const menuFor = (expression) => {
    const menu = new FakeElement('div');
    context.renderAudioSourceMenuItems(menu, new FakeElement('button'), choices,
      context.wordAudioRequestOf(entry(expression)));
    return menu;
  };
  const pick = (menu, index) =>
    menu.children[index].dispatchEvent({ type: 'click', preventDefault() {}, stopPropagation() {} });
  const mineAudio = async (expression) => {
    await context.mineEntry(expression, '', [], [], [], expression, 0, '');
    return calls.filter((c) => c.name === 'mineEntry').pop().payload.audio;
  };
  return { context, calls, host, show, menuFor, pick, mineAudio };
}

async function testMiningUsesPickedWordAudio() {
  const t = loadWordAudioPick();
  t.show('猫');
  assert.equal(await t.mineAudio('猫'), 'default-猫', 'nothing picked → source order');

  const menu = t.menuFor('猫');
  assert.deepEqual(menu.children.map((c) => c.attributes['aria-checked']), ['false', 'false']);
  t.pick(menu, 1);
  assert.equal(await t.mineAudio('猫'), 'fresh-bob', 'the picked pronunciation is re-resolved');
  const request = t.calls.filter((c) => c.name === 'resolveWordAudio').pop().payload;
  assert.equal(request.expression, '猫');
  assert.equal(request.dictionary, 'dict');
  assert.equal(JSON.stringify(request.audioChoice),
    JSON.stringify({ sourceIndex: '1', variant: 'bob', variantIndex: '1' }));
  assert.deepEqual(t.menuFor('猫').children.map((c) => c.attributes['aria-checked']),
    ['false', 'true'], 'reopening the menu marks the current pick');

  // 单击 ♪ 仍播默认源；选过之后也不把选中的写进播放缓存。
  assert.equal(await t.context.resolveCachedAudioUrl(
    t.context.wordAudioRequestOf(t.context.window.lookupEntries[0]), 0), 'default-猫');

  t.host.resolve = () => null;
  assert.equal(await t.mineAudio('猫'), 'http://h/bob?old',
    'a failed re-resolve keeps the picked clip instead of silently switching source');

  t.host.resolve = (r) => `default-${r.expression}`;
  assert.equal(await t.context.mineEntry('犬', '', [], [], [], '犬', 0, ''), true);
  assert.equal(t.calls.pop().payload.audio, 'default-犬',
    'another word at the same index never inherits the pick');
}

async function testPickedWordAudioClearedOnNewLookup() {
  const t = loadWordAudioPick();
  t.show('猫');
  const staleMenu = t.menuFor('猫');
  t.pick(staleMenu, 1);
  t.show('猫');
  assert.equal(await t.mineAudio('猫'), 'default-猫', 'a new lookup starts without a pick');
  t.pick(staleMenu, 1);
  assert.equal(await t.mineAudio('猫'), 'default-猫',
    'a late click on the previous lookup\'s menu must not reach the new lookup');

  // 组包途中换词：选择与请求在第一个 await 之前就取定。
  t.pick(t.menuFor('猫'), 1);
  const pending = t.mineAudio('猫');
  t.show('犬');
  assert.equal(await pending, 'fresh-bob');
  const last = t.calls.filter((c) => c.name === 'resolveWordAudio').pop().payload;
  assert.equal(last.expression, '猫');
  assert.equal(await t.mineAudio('犬'), 'default-犬');
}

async function testPickedWordAudioWithoutIdentityOrWithBytes() {
  const old = loadWordAudioPick([{ name: 'A', variant: '', url: 'http://h/a' }]);
  old.show('猫');
  old.pick(old.menuFor('猫'), 0);
  assert.equal(await old.mineAudio('猫'), 'http://h/a', 'an old host carries no identity: use its URL');

  const data = loadWordAudioPick([
    { name: 'L', variant: '', url: 'data:audio/mpeg;base64,AA==', sourceIndex: '0', variantIndex: '0' }]);
  data.show('猫');
  data.pick(data.menuFor('猫'), 0);
  assert.equal(await data.mineAudio('猫'), 'data:audio/mpeg;base64,AA==');
  assert.equal(data.calls.some((c) => c.name === 'resolveWordAudio'), false);

  const tts = loadWordAudioPick([{ name: 'TTS', variant: '', url: 'http://h/tts?old', sourceIndex: '-1' }]);
  tts.show('猫');
  tts.pick(tts.menuFor('猫'), 0);
  assert.equal(await tts.mineAudio('猫'), 'default-猫', 'not a configured source: re-resolve as usual');
}

(async () => {
  await testMiningUsesPickedWordAudio();
  await testPickedWordAudioClearedOnNewLookup();
  await testPickedWordAudioWithoutIdentityOrWithBytes();
})().then(
  () => console.log('picked word audio tests passed'),
  (error) => {
    process.stderr.write(`${error && error.stack || error}\n`);
    process.exitCode = 1;
  },
);
