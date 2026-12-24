// BUG-3274：视频页换词时查词弹窗先闪「未找到」、结果多时滑动掉帧。
//
// 用 Node 真执行 popup.js（vm + 极简假 DOM，见 _popup_dom_host.js），守三件事：
//   1. 宿主推的空闲占位（lookupIdle=true，热槽 seed / 换词复位）只画空占位盒，绝不画
//      「未找到」——换词时隐藏层先收到它，结果一慢、宿主兜底强制翻可见就露出假空态。
//      查询真结束且为空（lookupIdle=false、pending=false）仍画「未找到」。
//   2. 浏览器跳过渲染的屏外词条（content-visibility 的 skipped 态）masonry 一律不碰：
//      读它的几何会把整棵子树强制排版，按需渲染就白做了。滚进视口的事件到来时就地铺好。
//   3. 列数从 documentElement 的内联 --dict-columns 读，不调 getComputedStyle（整页
//      样式重算；masonry 每帧都要问一次列数）。
//   4. 长释义切块：只给已有块级子元素加类、绝不插包装（平铺「文字 + <br>」正文不切）；
//      li 永不标记；词典 CSS / 正文内联样式含 counter 或 list-item 的整张卡不切；段进入
//      预渲染区（skipped=false）立刻回到普通渲染；空闲预热逐段释放，滚动中暂停。
//
// Run: node fushi/test/pages/popup_lookup_perf_bug3274_test.js
// (also driven from popup_lookup_perf_bug3274_test.dart inside `flutter test`).

const assert = require('assert');
const { loadPopup, makeElement, makeTextNode, dispatch } = require('./_popup_dom_host.js');

function withContainer(sandbox) {
  const container = sandbox.document.createElement('div');
  container.id = 'entries-container';
  sandbox.document.getElementById = (id) => (id === 'entries-container' ? container : null);
  return container;
}

function renderEmpty({ pending, idle }) {
  const sandbox = loadPopup();
  const container = withContainer(sandbox);
  sandbox.window.lookupEntries = [];
  sandbox.window.kanjiResults = [];
  sandbox.window.lookupPending = pending;
  sandbox.window.lookupIdle = idle;
  sandbox.window.renderPopup();
  return container.innerHTML;
}

// 1. 空闲占位不是「没有结果」。
{
  const idleHtml = renderEmpty({ pending: false, idle: true });
  assert.ok(!idleHtml.includes('no-results'),
    '空闲占位（换词复位）画成了「未找到」：兜底强制翻可见时就是用户看到的假空态');
  assert.ok(idleHtml.includes('popup-loading'), '空闲占位应留空占位盒');

  const pendingHtml = renderEmpty({ pending: true, idle: false });
  assert.ok(!pendingHtml.includes('no-results'), '查询中不得画「未找到」');

  const emptyHtml = renderEmpty({ pending: false, idle: false });
  assert.ok(emptyHtml.includes('no-results'), '查询真结束且为空仍应画「未找到」');
}

function makeMasonryBody(sandbox, skipped) {
  const doc = sandbox.document;
  const entry = doc.createElement('div');
  entry.className = 'entry';
  entry.__fushiRenderSkipped = skipped;
  entry.isConnected = true;
  const body = doc.createElement('div');
  let geometryReads = 0;
  Object.defineProperty(body, 'clientWidth', { get() { geometryReads++; return 600; } });
  body.closest = (sel) => (sel === '.entry' ? entry : null);
  const items = [0, 1, 2].map((i) => {
    const item = doc.createElement('details');
    item.classList.add('glossary-group');
    item.open = true;
    Object.defineProperty(item, 'offsetHeight', { get() { geometryReads++; return 100 + i * 10; } });
    body.appendChild(item);
    return item;
  });
  entry.querySelectorAll = (sel) => (sel === '.glossary-section > .category-body' ? [body] : []);
  return { entry, body, items, reads: () => geometryReads };
}

// 2. 跳过渲染的词条不铺；滚进视口（skipped=false）时就地铺好。
{
  const sandbox = loadPopup();
  withContainer(sandbox);
  sandbox.document.documentElement.style.getPropertyValue = (k) => (k === '--dict-columns' ? '2' : '');
  sandbox.window.innerWidth = 900;
  const skipped = makeMasonryBody(sandbox, true);
  sandbox.__body = skipped.body;
  sandbox.layoutMasonry([skipped.body]);
  assert.strictEqual(skipped.reads(), 0, '被跳过渲染的词条被读了几何：会强制排版整棵屏外子树');
  assert.strictEqual(skipped.body.style.position, '', '被跳过渲染的词条不应被 masonry 改写');

  sandbox.__entry = skipped.entry;
  // 词条里的切段变可见，事件会冒泡到词条：不能当成整个词条变可见。
  sandbox.__fushiOnLazyEntryVisibility({ currentTarget: skipped.entry, target: skipped.body, skipped: false });
  assert.strictEqual(skipped.entry.__fushiRenderSkipped, true, '冒泡上来的切段事件改了词条自己的状态');
  assert.strictEqual(skipped.reads(), 0, '冒泡上来的切段事件触发了整条重排');

  sandbox.__fushiOnLazyEntryVisibility({ currentTarget: skipped.entry, target: skipped.entry, skipped: false });
  assert.strictEqual(skipped.entry.__fushiRenderSkipped, false);
  assert.ok(skipped.reads() > 0, '滚进视口后应当就地铺 masonry');
  assert.strictEqual(skipped.body.style.position, 'relative');
  assert.ok(skipped.items.every((it) => it.style.position === 'absolute' && /px$/.test(it.style.top)),
    '滚进视口的词条每张卡都应被摆位');
}

// 3. 列数读内联值，不触发 getComputedStyle。
{
  let computedCalls = 0;
  const sandbox = loadPopup({ beforeRun: (sb) => {
    sb.getComputedStyle = () => { computedCalls++; return { getPropertyValue() { return '1'; } }; };
  } });
  sandbox.document.documentElement.style.getPropertyValue = (k) => (k === '--dict-columns' ? '3' : '');
  sandbox.window.innerWidth = 1200;
  computedCalls = 0;
  const cols = sandbox.effectiveDictColumns();
  assert.strictEqual(cols, 3);
  assert.strictEqual(computedCalls, 0, '内联值存在时不应调 getComputedStyle（整页样式重算）');
}

// ---------- 4. 长释义切块 ----------
// 共享宿主的假节点（真 DOM 的父子关系、节点移动、replaceWith 都有）。
const T = (s) => makeTextNode(s);
const E = (tag, ...kids) => { const n = makeElement(tag); kids.forEach((k) => n.appendChild(k)); return n; };
const txt = (n) => 'あ'.repeat(n);

const BLINK_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36 Edg/141.0.0.0';
const WEBKIT_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)';

function chunkSandbox(dictStyles, userAgent) {
  const sandbox = loadPopup({ beforeRun: (sb) => {
    sb.window.oncontentvisibilityautostatechange = null;
    sb.CSS = { supports: () => true };
    sb.navigator = { userAgent: userAgent || BLINK_UA };
  } });
  sandbox.document.documentElement.style.getPropertyValue = (k) => (k === '--dict-columns' ? '2' : '');
  sandbox.window.innerWidth = 900;
  sandbox.window.dictionaryStyles = dictStyles || {};
  const probe = E('DIV');
  sandbox.__fushiMarkLazyEntry(probe);
  assert.ok(probe.classList.contains('fushi-lazy-entry'), '沙盒应模拟支持 content-visibility 的引擎');
  return sandbox;
}

// 4a. 块级子元素直接标记；li 不标；短卡不切。
{
  const sandbox = chunkSandbox();
  const blocks = [0, 1, 2, 3].map(() => E('DIV', T(txt(800))));
  const li = E('LI', T(txt(1300)));
  const li2 = E('LI', T(txt(1300)));
  const root = E('DIV', E('DIV', ...blocks, E('OL', li, li2)));
  sandbox.__root = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root, '明鏡');
  assert.ok(blocks.every((b) => b.classList.contains('fushi-lazy-chunk')), '块级子元素应被标记成段');
  assert.ok(blocks.every((b) => /^auto \d+px$/.test(b.style.containIntrinsicSize)), '每段要有预估高度');
  assert.ok(!li.classList.contains('fushi-lazy-chunk') && !li2.classList.contains('fushi-lazy-chunk'), 'li 不得成段：style containment 会把列表编号断成每项都是 1');

  const small = E('DIV', E('DIV', T(txt(200))));
  sandbox.__small = small;
  sandbox.__fushiChunkLongGlossary(sandbox.__small, '明鏡');
  assert.strictEqual(small.querySelectorAll('.fushi-lazy-chunk').length, 0, '短卡不切');
}

// 4a'. WebKit（iOS / macOS WKWebView）不切：摘掉 content-visibility 后渲染对象不重建，
//      containment 期间的独立格式化上下文残留，释放后的排版与从没切过的不同（Mac 实测）。
{
  const sandbox = chunkSandbox({}, WEBKIT_UA);
  const root = E('DIV', E('DIV', ...[0, 1, 2, 3].map(() => E('DIV', T(txt(800))))));
  sandbox.__root = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root, '明鏡');
  assert.strictEqual(root.querySelectorAll('.fushi-lazy-chunk').length, 0, 'WebKit 上不得切块');
  const entryProbe = E('DIV');
  sandbox.__fushiMarkLazyEntry(entryProbe);
  assert.ok(entryProbe.classList.contains('fushi-lazy-entry'), '词条级按需渲染在 WebKit 上照常生效');
}

// 4b. 词典 CSS 含 counter：整张卡不切。
{
  const sandbox = chunkSandbox({ 'wty-ja-zh': 'ol > li { counter-increment: gloss; }' });
  const root = E('DIV', E('DIV', ...[0, 1, 2, 3].map(() => E('DIV', T(txt(400))))));
  sandbox.__root = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root, 'wty-ja-zh');
  assert.strictEqual(root.querySelectorAll('.fushi-lazy-chunk').length, 0, '计数器可能跨段累加，含 counter 的词典不切');
}

// 4b'. 样式里只有 list-item：折叠箭头不该让整本词典失去按需渲染；真正会打乱编号的只有
//      <ol> 里面、不自成列表的段（Chrome 实测 ol 内的 div{display:list-item} 占一个编号）。
{
  const sandbox = chunkSandbox({ '大辞泉': 'details > summary { display: list-item; }' });
  const outside = E('DIV', T(txt(800)));
  const insideOl = E('DIV', T(txt(800)));
  const nestedList = E('UL', E('LI', T(txt(800))));
  const root = E('DIV', E('DIV', outside, E('OL', E('LI', insideOl, nestedList, E('DIV', T(txt(900)))))));
  sandbox.__root = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root, '大辞泉');
  assert.ok(outside.classList.contains('fushi-lazy-chunk'), '<ol> 之外照切');
  assert.ok(!insideOl.classList.contains('fushi-lazy-chunk'), '<ol> 里的普通段不切，否则后面的编号少算');
  assert.ok(nestedList.classList.contains('fushi-lazy-chunk'), '嵌套列表自成一体，照切');
}

// 4b''. 全用 <span> 搭结构的 MDX 词典也要切：标上后继续往里找真正的块。
{
  const sandbox = chunkSandbox();
  const inner = [0, 1].map(() => E('SPAN', T(txt(700))));
  const outer = E('SPAN', ...inner);
  const root = E('DIV', E('DIV', outer, E('SPAN', T(txt(1300)))));
  sandbox.__root = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root, '柯林斯');
  assert.ok(outer.classList.contains('fushi-lazy-chunk'), 'span 段也标');
  assert.ok(inner.every((n) => n.classList.contains('fushi-lazy-chunk')), '外层可能是行内，里面的 span 也要标');

  // 预热一步只取一段，里面嵌着的段要跟着一起放开，不逐层重排。
  const container = E('DIV', root);
  container.id = 'entries-container';
  sandbox.document._byId['entries-container'] = container;
  const steps = [];
  sandbox.requestIdleCallback = (fn) => steps.push(fn);
  sandbox.window._renderGeneration = 5;
  sandbox.__fushiWarmLazyContent(5);
  steps.shift()();
  assert.ok(![outer, ...inner].some((n) => n.classList.contains('fushi-lazy-chunk')), '外层与内层同一步放开');
}

// 4c. 平铺「文字 + <br>」正文不插包装（会让词典 CSS 的 > / + / :first-child 失配）；
//     段进入预渲染区就回到普通渲染；内联样式含 counter 的卡不切；预热逐段释放。
{
  const sandbox = chunkSandbox();
  const flat = E('DIV');
  for (let i = 0; i < 40; i++) {
    flat.appendChild(T(txt(80)));
    flat.appendChild(E('BR'));
  }
  const original = [...flat.childNodes];
  sandbox.__root = E('DIV', flat);
  sandbox.__fushiChunkLongGlossary(sandbox.__root, '日本国語大辞典');
  assert.deepStrictEqual(flat.childNodes, original, '平铺正文的 DOM 结构不得被改动');
  assert.strictEqual(sandbox.__root.querySelectorAll('.fushi-lazy-chunk').length, 0);

  const inline = E('DIV', E('DIV', ...[0, 1, 2, 3].map(() => E('DIV', T(txt(800))))));
  inline.querySelector = (sel) => (sel.includes('counter') ? {} : null);
  sandbox.__inline = inline;
  sandbox.__fushiChunkLongGlossary(sandbox.__inline, 'x');
  assert.strictEqual(inline.querySelectorAll('.fushi-lazy-chunk').length, 0, '正文内联样式含 counter 的卡不切');

  const blocks = [0, 1, 2, 3].map(() => E('DIV', T(txt(800))));
  const root = E('DIV', E('DIV', ...blocks));
  root.querySelector = () => null;
  sandbox.__root2 = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root2, '明鏡');
  assert.strictEqual(root.querySelectorAll('.fushi-lazy-chunk').length, 4);
  // 浏览器判定第 0 段进入预渲染区：立刻回到普通渲染，用户看到的永远是原样排版。
  dispatch(blocks[0], 'contentvisibilityautostatechange', { skipped: false });
  assert.ok(!blocks[0].classList.contains('fushi-lazy-chunk'), '进入预渲染区的段要立刻摘掉 containment');
  assert.ok(blocks[0].style.containIntrinsicSize.startsWith('auto '), '占位高度留着：没有 containment 时不参与排版，改宽重切时按它占位');
  assert.strictEqual((blocks[0].listeners.contentvisibilityautostatechange || []).length, 0, '监听要卸掉');

  // 空闲预热释放其余的段。
  const container = E('DIV', root);
  container.querySelector = (sel) => (sel === '.fushi-lazy-chunk'
    ? (container.querySelectorAll('.fushi-lazy-chunk')[0] || null) : null);
  sandbox.document.getElementById = (id) => (id === 'entries-container' ? container : null);
  sandbox.window._renderGeneration = 7;
  let idle = null;
  sandbox.requestIdleCallback = (fn) => { idle = fn; return 1; };
  sandbox.__fushiWarmLazyContent(7);
  for (let i = 0; i < 100 && idle; i++) { const fn = idle; idle = null; fn(); }
  assert.strictEqual(container.querySelectorAll('.fushi-lazy-chunk').length, 0, '预热应释放全部段');
}

// 4d. 用户正在滚动时预热暂停，停下后继续。
{
  let clock = 1000;
  const listeners = {};
  const sandbox = loadPopup({ beforeRun: (sb) => {
    sb.window.oncontentvisibilityautostatechange = null;
    sb.CSS = { supports: () => true };
    sb.performance = { now: () => clock };
    sb.navigator = { userAgent: BLINK_UA };
    sb.window.addEventListener = (type, fn) => {
      if (!listeners[type]) listeners[type] = [];
      listeners[type].push(fn);
    };
  } });
  sandbox.document.documentElement.style.getPropertyValue = (k) => (k === '--dict-columns' ? '2' : '');
  sandbox.window.innerWidth = 900;
  sandbox.window.dictionaryStyles = {};
  const blocks = [0, 1, 2, 3].map(() => E('DIV', T(txt(800))));
  const root = E('DIV', E('DIV', ...blocks));
  sandbox.__root = root;
  sandbox.__fushiChunkLongGlossary(sandbox.__root, '明鏡');
  const container = E('DIV', root);
  container.querySelector = (sel) => (sel === '.fushi-lazy-chunk'
    ? (container.querySelectorAll('.fushi-lazy-chunk')[0] || null) : null);
  sandbox.document.getElementById = (id) => (id === 'entries-container' ? container : null);
  sandbox.window._renderGeneration = 3;
  const idle = [];
  const timers = [];
  sandbox.requestIdleCallback = (fn) => { idle.push(fn); return 1; };
  sandbox.setTimeout = (fn) => { timers.push(fn); return 1; };
  (listeners.scroll || []).forEach((fn) => fn({}));   // clock=1000 时用户在滚
  timers.length = 0;   // 滚动还会排一个「停下后记住阅读位置」的计时器，与预热无关
  clock = 1050;
  sandbox.__fushiWarmLazyContent(3);
  idle.shift()();
  assert.strictEqual(container.querySelectorAll('.fushi-lazy-chunk').length, 4, '滚动停下不足 200ms 时预热不得动任何段');
  assert.strictEqual(timers.length, 1, '应排一个延时，等滚动停下再继续');
  clock = 1400;
  timers.shift()();
  idle.shift()();
  assert.ok(container.querySelectorAll('.fushi-lazy-chunk').length < 4, '滚动停下后预热应继续');
}

// 5. 改窗口宽度：预热早已把全部段转回普通渲染，不切回去的话整页要在一帧里按新宽度排完，
//    旧宽度的画面停在屏幕上半秒以上。只有宽度真变了才切，切完停稳后重新预热。
{
  const listeners = {};
  const sandbox = loadPopup({ beforeRun: (sb) => {
    sb.window.oncontentvisibilityautostatechange = null;
    sb.CSS = { supports: () => true };
    sb.window.addEventListener = (type, fn) => { (listeners[type] = listeners[type] || []).push(fn); };
  } });
  const E = (tag, ...kids) => { const n = sandbox.document.createElement(tag); kids.forEach((k) => n.appendChild(k)); return n; };
  sandbox.document.documentElement.style.getPropertyValue = (k) => (k === '--dict-columns' ? '2' : '');
  sandbox.window.dictionaryStyles = {};
  sandbox.window.innerWidth = 900;
  const blocks = [0, 1, 2, 3].map(() => E('DIV', makeTextNode('あ'.repeat(800))));
  const root = E('DIV', E('DIV', ...blocks));
  const container = E('DIV', root);
  container.isConnected = true;
  blocks.forEach((b) => { b.isConnected = true; });
  sandbox.document.getElementById = (id) => (id === 'entries-container' ? container : null);
  const timers = [];
  sandbox.setTimeout = (fn) => { timers.push(fn); return timers.length; };
  sandbox.requestAnimationFrame = () => 1;
  sandbox.cancelAnimationFrame = () => {};
  const resize = (width) => { sandbox.window.innerWidth = width; (listeners.resize || []).forEach((fn) => fn({})); };
  const lazy = () => blocks.filter((b) => b.classList.contains('fushi-lazy-chunk')).length;

  sandbox.__fushiResetRelazy();
  sandbox.__fushiChunkLongGlossary(root, '明鏡');
  const reserved = blocks[0].style.containIntrinsicSize;
  blocks.forEach((b) => sandbox.__fushiReleaseLazyChunk(b));
  assert.strictEqual(lazy(), 0);
  assert.strictEqual(blocks[0].style.containIntrinsicSize, reserved, '放开后要留着占位高度，重新切块时按真实高度占位');

  resize(900);
  assert.strictEqual(lazy(), 0, '宽度没变（只变高、或重复通知）不得重切');
  sandbox.window._renderInProgress = true;
  resize(600);
  assert.strictEqual(lazy(), 0, '尾批在途时新内容本来就是按需渲染的，不插手');
  sandbox.window._renderInProgress = false;
  timers.length = 0;
  resize(500);
  assert.strictEqual(lazy(), 4, '改宽后全部段要切回按需渲染');
  assert.ok(blocks.every((b) => b.__fushiRenderSkipped === true));
  assert.ok(timers.length >= 1, '宽度停稳后要重新预热');

  // 换一次查询：上一轮的节点不再登记，改宽不碰它们。
  blocks.forEach((b) => sandbox.__fushiReleaseLazyChunk(b));
  sandbox.__fushiResetRelazy();
  resize(700);
  assert.strictEqual(lazy(), 0, '换代后不得再动上一轮的段');
}

console.log('all assertions passed');
