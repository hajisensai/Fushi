// BUG-1773 行为守卫：取词的前向扫描必须把空格当**词间连接符**，而不是终点。
//
// 症状：英文正文里点 "listen" 只查到 listen，`listen to` 这类空格分词短语的词条
// 永远匹配不到——因为 selectFromPosition 的前向扫描一遇空白就 break，喂给引擎的
// 查询串被截成单个单词。C++ scan_candidates 本来就按空格分词生成
// `listen to music` / `listen to` / `listen` 三级候选（禁止在单词中间切），拿不到
// 空格就等于把短语整类排除。
//
// 根因修复：把混成一坨的 isScanBoundary 拆成两个语义不同的谓词——
//   isScanBoundary（词边界：点击命中判定 + 词首回退用，含空白，语义不变）
//   isScanStop    （扫描终点：标点 / 门控，**不含空白**）
// 空白能否跨过去由桥接规则单独决定：只在**同一文本节点内部**跨、且只跨一个
// （左边必须已有本节点扫入的内容，右边必须紧跟一个可扫字符）。
//
// 本 harness 用 node:vm 在最小 fake DOM 里真执行两份实现的 selectFromPosition：
//   ① assets/popup/selection.js（浮窗 / 浏览器扩展，三镜像 parity 另有测试守）
//   ② 阅读器注入脚本 ReaderSelectionScripts.source()——由 .dart wrapper 落到临时
//      文件，路径经环境变量 FUSHI_READER_SELECTION_JS 传入；没传就只测 ①。
//
// 运行：node fushi/test/lookup/phrase_lookup_whitespace_bridge_bug1773_test.js

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { installPopupBridgeGate } = require('./popup_bridge_gate_fixture.js');

// ---- 最小 fake DOM -------------------------------------------------------

function makeText(content, parent) {
  return { nodeType: 3, textContent: content, nodeValue: content, parentElement: parent };
}

function selectorTags(selector) {
  return selector
    .split(',')
    .map((s) => s.trim().toLowerCase())
    .filter((s) => s.length > 0 && !s.startsWith('.') && !s.startsWith('['));
}

function makeElement(tagName) {
  const el = {
    nodeType: 1,
    tagName,
    className: '',
    parentElement: null,
    childNodes: [],
    get textContent() {
      return this.childNodes.map((c) => c.textContent).join('');
    },
    closest(selector) {
      const tags = selectorTags(selector);
      let node = this;
      while (node && node.nodeType === 1) {
        if (tags.includes((node.tagName || '').toLowerCase())) return node;
        node = node.parentElement;
      }
      return null;
    },
  };
  return el;
}

function makeRange() {
  return {
    startContainer: null,
    startOffset: 0,
    endContainer: null,
    endOffset: 0,
    setStart(node, offset) {
      this.startContainer = node;
      this.startOffset = offset;
    },
    setEnd(node, offset) {
      this.endContainer = node;
      this.endOffset = offset;
    },
    collapse() {},
    getClientRects() {
      return [{ left: 0, right: 10, top: 0, bottom: 10, x: 0, y: 0, width: 10, height: 10 }];
    },
    getBoundingClientRect() {
      return { left: 0, right: 10, top: 0, bottom: 10, x: 0, y: 0, width: 10, height: 10 };
    },
  };
}

// TreeWalker：尊重 acceptNode 的 FILTER_REJECT（阅读器版据此跳过纯空白节点）。
function makeTreeWalker(root, filter) {
  const out = [];
  (function walk(node) {
    for (const child of node.childNodes || []) {
      if (child.nodeType === 3) {
        if (!filter || filter.acceptNode(child) === 1) out.push(child);
      } else if (child.nodeType === 1) {
        walk(child);
      }
    }
  })(root);
  return {
    currentNode: root,
    nextNode() {
      const from = out.indexOf(this.currentNode);
      const next = out[from + 1] || null;
      if (next) this.currentNode = next;
      return next;
    },
    // 真 TreeWalker 语义：没有前一个时返回 null、currentNode 不动（selection.js 的
    // getSentence 向前扩句用它）。
    previousNode() {
      const from = out.indexOf(this.currentNode);
      const prev = from > 0 ? out[from - 1] : null;
      if (prev) this.currentNode = prev;
      return prev;
    },
  };
}

/// 建一个 <p>，其中每段文字是一个 <span> 里的文本节点（segments 长度 > 1 时用来
/// 覆盖「跨文本节点续扫」）。返回 { sandbox, textNodes }。
function buildContext(src, segments, style) {
  const body = makeElement('body');
  const p = makeElement('p');
  p.parentElement = body;
  body.childNodes = [p];
  // 漫画 OCR 块（<p class="ocr-box">，每个字格一个文本节点）。
  if (style && style.ocrBox) p.classList = { contains: (c) => c === 'ocr-box' };

  const textNodes = [];
  for (const seg of segments) {
    const span = makeElement('span');
    span.parentElement = p;
    const t = makeText(seg, span);
    span.childNodes = [t];
    p.childNodes.push(span);
    textNodes.push(t);
  }

  const document = {
    body,
    createRange: makeRange,
    createTreeWalker: (root, _whatToShow, filter) => makeTreeWalker(root, filter),
    caretPositionFromPoint: () => null,
    caretRangeFromPoint: () => null,
    elementFromPoint: () => null,
  };

  const window = {
    // 所有 span 都是行内盒 → crossesRenderBoundary 判「同一行连排」，跨节点续扫放行
    // （popup 版的 BUG-1645 路径；阅读器版没有这个函数，行为一致）。
    // style（BUG-6204）：叠加 whiteSpace / whiteSpaceCollapse。默认不带 → 「拿不到」，走旧规则。
    getComputedStyle: () => Object.assign({ display: 'inline', content: 'none' }, style || {}),
    getSelection: () => ({ removeAllRanges() {} }),
    flutter_inappwebview: { callHandler: () => {} },
    scanNonJapaneseText: true,
  };
  const sandbox = {
    window,
    document,
    Node: { ELEMENT_NODE: 1, TEXT_NODE: 3 },
    NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
    CSS: undefined,
    console,
  };
  sandbox.globalThis = sandbox;
  installPopupBridgeGate(window);
  vm.createContext(sandbox);
  vm.runInContext(src, sandbox);

  // 阅读器版的收尾走 fireTextSelected → buildSelectionPayload（依赖整套
  // window.fushiReader 归一化偏移）。本测试只关心扫描产出的查询串，stub 掉收尾。
  sandbox.window.fushiSelection.fireTextSelected = function () {
    return this.selection ? this.selection.text : null;
  };
  return { sandbox, textNodes };
}

/// 跑一次取词，返回喂给引擎的查询串（没选到返回 null）。
function scan(src, segments, nodeIndex, offset, maxLength, style) {
  const { sandbox, textNodes } = buildContext(src, segments, style);
  const sel = sandbox.window.fushiSelection;
  sel.selection = null;
  sel.selectFromPosition(textNodes[nodeIndex], offset, maxLength === undefined ? 24 : maxLength);
  return sel.selection ? sel.selection.text : null;
}

// ---- 断言 ----------------------------------------------------------------

function runSuite(label, src) {
  // ① 根因回归：点 "listen" 的任意字母，查询串都必须带上后面的 " to"。
  //    修复前这里是 "listen"，短语词条永远匹配不到。
  for (const offset of [2, 4, 7]) {
    assert.strictEqual(
      scan(src, ['I listen to music.'], 0, offset),
      // 句尾 '.' 紧贴字母时带上这一个点再终止（缩写句点，同 Yomitan；引擎候选由长到短，
      // `listen to music` / `listen to` / `listen` 照样都在）。终止语义不变。
      'listen to music.',
      `[${label}] 点 listen 的第 ${offset} 位必须扫出跨空格的短语查询串（'.' 处终止）`,
    );
  }

  // ② 起点仍回退到词首（TODO-916 症状③向后兼容）。
  assert.strictEqual(
    scan(src, ['say hello world'], 0, 6),
    'hello world',
    `[${label}] 点单词中间字母仍从词首起扫`,
  );

  // ③ 连续空白终止——空格只是词间连接符，不是「吞掉排版空白」的许可证。
  assert.strictEqual(scan(src, ['a  b'], 0, 0), 'a', `[${label}] 连续空白必须终止扫描`);

  // ④ 节点末尾的空白终止（后面没有可扫字符）。
  assert.strictEqual(scan(src, ['listen '], 0, 0), 'listen', `[${label}] 节点末尾空白必须终止`);

  // ⑤ 空白后接标点终止。
  assert.strictEqual(scan(src, ['listen ,to'], 0, 0), 'listen', `[${label}] 空白后接标点必须终止`);

  // ⑥ 本节点**开头**的空白不桥接 → 跨节点不会把块间空白粘成一个词。
  assert.strictEqual(
    scan(src, ['listen', ' to'], 0, 0),
    'listen',
    `[${label}] 跨文本节点时新节点开头的空白不得桥接`,
  );

  // ⑦ 行内标签劈开的单词仍照旧续扫（BUG-1645 向后兼容，非空白续接不受影响）。
  assert.strictEqual(
    scan(src, ['lis', 'ten'], 0, 0),
    'listen',
    `[${label}] 行内标签劈开的单词必须继续粘`,
  );

  // ⑧ 日文逐字扫描不受影响。
  assert.strictEqual(
    scan(src, ['素晴らしい世界'], 0, 0),
    '素晴らしい世界',
    `[${label}] 日文扫描行为不变`,
  );

  // ⑨ maxLength 仍然是硬上限。
  assert.strictEqual(
    scan(src, ['I listen to music.'], 0, 2, 8),
    'listen t',
    `[${label}] maxLength 必须仍然截断`,
  );
}

// BUG-6204：white-space 会折叠换行的上下文（EPUB 正文默认 normal）里，源码换行 / 连写空白
// 是**一个**词间空格，前向扫描要跨过去；保留换行的上下文（pre / pre-wrap / pre-line）里换行
// 仍是终点。
function runCollapseSuite(label, src) {
  const normal = { whiteSpace: 'normal' };
  assert.strictEqual(
    scan(src, ['I look\nforward to it.'], 0, 3, 40, normal),
    'look\nforward to it.',
    `[${label}] 折叠上下文里源码换行必须当空格跨过（look 换行 forward to）`,
  );
  assert.strictEqual(
    scan(src, ['a well-\nknown fact'], 0, 3, 40, normal),
    'well-\nknown fact',
    `[${label}] 行末连字符 + 换行必须整段扫进（引擎再拼回 well-known）`,
  );
  assert.strictEqual(
    scan(src, ['look \n\t  forward'], 0, 0, 40, normal),
    'look \n\t  forward',
    `[${label}] 折叠上下文里连写空白（缩进）是一个空格`,
  );
  assert.strictEqual(
    scan(src, ['look\nforward'], 0, 0, 40, { whiteSpace: 'nowrap' }),
    'look\nforward',
    `[${label}] nowrap 同样折叠换行`,
  );
  for (const keep of [{ whiteSpace: 'pre-wrap' }, { whiteSpace: 'pre-line' }, { whiteSpace: 'pre' },
    { whiteSpace: '', whiteSpaceCollapse: 'preserve-breaks' }]) {
    assert.strictEqual(
      scan(src, ['look\nforward'], 0, 0, 40, keep),
      'look',
      `[${label}] 保留换行的上下文（${JSON.stringify(keep)}）里换行仍是终点`,
    );
  }
  assert.strictEqual(
    scan(src, ['look\nforward'], 0, 0, 40, { whiteSpace: 'pre-wrap', whiteSpaceCollapse: 'collapse' }),
    'look\nforward',
    `[${label}] whiteSpaceCollapse 优先于 whiteSpace 简写`,
  );
  // 终止规则与 BUG-1773 同口径：空白串在节点末尾 / 后接标点 / 新节点开头都不跨。
  assert.strictEqual(scan(src, ['listen \n'], 0, 0, 40, normal), 'listen', `[${label}] 末尾空白串终止`);
  assert.strictEqual(scan(src, ['listen \n, to'], 0, 0, 40, normal), 'listen', `[${label}] 空白串后接标点终止`);
  assert.strictEqual(
    scan(src, ['listen', '\n to'], 0, 0, 40, normal),
    'listen',
    `[${label}] 新节点开头的空白串不桥接`,
  );
  // maxLength 仍是硬上限（空白串只扫到上限为止）。
  assert.strictEqual(scan(src, ['look\n\n\nforward'], 0, 0, 6, normal), 'look\n\n', `[${label}] maxLength 截断空白串`);
  // 日文不受影响（无空白可跨）。
  assert.strictEqual(scan(src, ['素晴らしい世界'], 0, 0, 40, normal), '素晴らしい世界', `[${label}] 日文扫描不变`);
}

// BUG-6169：点英语缩合形撇号后半截，起点退到整个缩合形的词首；法语省音的实词后半截不退。
function runContractionSuite(label, src) {
  assert.strictEqual(scan(src, ['I don’t know'], 0, 6, 40), 'don’t know', `[${label}] 点 don’t 的 t 从 don 起查`);
  assert.strictEqual(scan(src, ["I don't know"], 0, 6, 40), "don't know", `[${label}] 直撇号同样`);
  assert.strictEqual(scan(src, ['it’s fine'], 0, 3, 40), 'it’s fine', `[${label}] 点 it’s 的 s`);
  assert.strictEqual(scan(src, ['they’re here'], 0, 6, 40), 'they’re here', `[${label}] 点 they’re 的 re`);
  assert.strictEqual(scan(src, ['John’s book'], 0, 5, 40), 'John’s book', `[${label}] 所有格`);
  assert.strictEqual(scan(src, ['you shouldn’t’ve gone'], 0, 15, 40), 'shouldn’t’ve gone', `[${label}] 连退`);
  // 法语 / 意大利语省音：后半截是实词，仍从被点的词起查（BUG-2056 的取舍不变）。
  assert.strictEqual(scan(src, ['l’homme est'], 0, 3, 40), 'homme est', `[${label}] l’homme 点 homme 不退`);
  assert.strictEqual(scan(src, ['dell’arte'], 0, 6, 40), 'arte', `[${label}] dell’arte 点 arte 不退`);
  // 撇号前不是字母（引号起头）不退。
  assert.strictEqual(scan(src, ['say ’s ok'], 0, 5, 40), 's ok', `[${label}] 撇号前不是字母不退`);
  // 点撇号前半截照旧（起点本来就在词首）。
  assert.strictEqual(scan(src, ['I don’t know'], 0, 3, 40), 'don’t know', `[${label}] 点 don 照旧`);
}

function run() {
  const popupSrc = fs.readFileSync(
    path.resolve(__dirname, '..', '..', 'assets', 'popup', 'selection.js'),
    'utf8',
  );
  runSuite('popup/extension', popupSrc);
  runCollapseSuite('popup/extension', popupSrc);
  runContractionSuite('popup/extension', popupSrc);

  const readerJsPath = process.env.FUSHI_READER_SELECTION_JS;
  if (readerJsPath && fs.existsSync(readerJsPath)) {
    const readerSrc = fs.readFileSync(readerJsPath, 'utf8');
    runSuite('reader', readerSrc);
    runCollapseSuite('reader', readerSrc);
    runContractionSuite('reader', readerSrc);
    // 漫画 OCR：DON’T 每个字格一个文本节点，点 T 也要从 D 起查（跨节点退过撇号）。
    assert.strictEqual(
      scan(readerSrc, ['D', 'O', 'N', '’', 'T'], 4, 0, 40, { ocrBox: true }),
      'DON’T',
      '[reader] 漫画逐字节点里点 DON’T 的 T 从 D 起查',
    );
  } else {
    console.log('reader selection script not provided; skipped that suite');
  }

  console.log('all assertions passed');
}

run();
