// 查词弹窗「渲染尾巴」行为测试：masonry 三相批处理 + 脏 body 作用域 + 尾批时间预算分片
// + MessageChannel 调度原语。用 Node 真执行 popup.js（vm 沙箱 + 最小假 DOM），不是源码扫描。
//
// 守的回归（每条都做过变异实测，见同名 .dart 包装里的说明）：
//   ① layoutMasonry 内所有卡片的 width 写 **先于** 任何 offsetHeight 读——回到「每张卡片写完
//      立刻读高」就是每卡一次强制同步布局（O(卡片数) 次回流/帧）。
//   ② markMasonryDirty(body) + scheduleMasonry() 只重铺该 body；scheduleMasonryAll()/无标脏的
//      scheduleMasonry() 铺全部——回到全量重铺就是 O((词条×词典)²)。
//   ③ 渲染尾批一个宏任务里连续建多块（时间预算），而不是一块一任务——但仍然让出主线程
//      （宏任务数 ≥ 2）。
//   ④ scheduleRenderTail 有 MessageChannel 时走它（FIFO），没有时回落 setTimeout(fn, 0)。
//   ⑤ 尾批在途（_renderInProgress）的 masonry 帧不回报高度——回到逐帧回报就是宿主逐帧
//      重定尺弹窗（「弹窗高度反复变」的抖动本体）；尾批收尾后照常复报。
//   ⑥ 每本词典一份 <style>（按词典名去重、文本变了就地改），挂 head / shadow root，且插在
//      `style.fushi-custom-css` 之前——回到每块一份就是 N×M 个样式表逐个让全文档样式失效。
//   ⑦ ResizeObserver 通知的高度与上一轮 masonry 量到的一致时不重铺；真实变化才排一帧；
//      renderPopup 换代断开旧 observer（热槽跨查词不攒已摘除卡片的强引用）。
//   ⑧ BUG-2998：辞典展开/收起后按当前高度重新分列；同高通知不振荡、窄屏回落单列，
//      只移动原 DOM 卡片，保持展开状态与滚动位置。
//
// Run: node fushi/test/pages/popup_render_tail_batching_test.js
// (also driven from popup_render_tail_batching_test.dart inside `flutter test`).

const assert = require('assert');
const { loadPopup: loadHost } = require('./_popup_dom_host.js');

// 共享宿主（_popup_dom_host.js）+ 本测试要的三样：可手动排空的 setTimeout 队列（__timers）、
// 可手动推帧的 requestAnimationFrame（__frames）、记录观察目标的 ResizeObserver（__ro）。
// `log` 记录几何读写顺序（宿主假元素的 width 写 / offsetHeight 读）。
function loadPopup(opts) {
  const o = opts || {};
  const timers = [];
  const globals = {
    setTimeout(cb) { timers.push(cb); return timers.length; },
    clearTimeout() {},
    __timers: timers,
  };
  if (o.performance) globals.performance = o.performance;
  if (o.MessageChannel) globals.MessageChannel = o.MessageChannel;
  return loadHost({
    log: o.log,
    dictColumns: o.dictColumns === undefined ? 2 : o.dictColumns,
    globals: globals,
    beforeRun(sandbox) {
      if (o.masonry === false) return;
      // masonrySupported() 要 requestAnimationFrame 与 ResizeObserver 都是 function。
      sandbox.__frames = [];
      sandbox.requestAnimationFrame = (cb) => { sandbox.__frames.push(cb); return sandbox.__frames.length; };
      sandbox.cancelAnimationFrame = () => {};
      // 记录回调与观察目标，供 ⑦ 手动触发「尺寸通知」。
      sandbox.ResizeObserver = class {
        constructor(cb) { this.cb = cb; this.targets = []; sandbox.__ro = this; }
        observe(t) { if (!this.targets.includes(t)) this.targets.push(t); }
        disconnect() { this.targets = []; sandbox.__roDisconnects = (sandbox.__roDisconnects || 0) + 1; }
      };
    },
    exports: `
      layoutMasonry, markMasonryDirty, scheduleMasonry, scheduleMasonryAll,
      scheduleRenderTail, observeMasonryTargets, ensureDictionaryStyle, createGlossarySection,
    `,
  });
}

function el(sb, cls) {
  const node = sb.document.createElement('div');
  node.className = cls;
  cls.split(/\s+/).forEach(c => node.classList.add(c));
  return node;
}

// 一个词条的 .glossary-section > .category-body，内含 n 张 .glossary-group 卡片。
function makeBody(sb, container, n, heights) {
  const section = el(sb, 'category-section glossary-section');
  const body = el(sb, 'category-body');
  section.appendChild(body);
  for (let i = 0; i < n; i++) {
    const card = el(sb, 'glossary-group');
    card._height = heights ? heights[i] : 40 + i * 10;
    body.appendChild(card);
  }
  container.appendChild(section);
  return body;
}

function setupContainer(sb) {
  const container = sb.document.createElement('div');
  container.id = 'entries-container';
  sb.document._byId['entries-container'] = container;
  return container;
}

function drainFrames(sb) {
  let ran = 0;
  while (sb.__frames.length) {
    const cb = sb.__frames.shift();
    cb(0);
    ran++;
  }
  return ran;
}

// ---------- ① 写读分相：所有 width 写在任何 offsetHeight 读之前 ----------
{
  const log = [];
  const sb = loadPopup({ log, dictColumns: 3 });
  const container = setupContainer(sb);
  makeBody(sb, container, 5);
  makeBody(sb, container, 4);
  sb.window.__test.layoutMasonry();

  const writes = log.map((e, i) => (e.op === 'write:width' ? i : -1)).filter(i => i >= 0);
  const reads = log.map((e, i) => (e.op === 'read:height' ? i : -1)).filter(i => i >= 0);
  assert.strictEqual(writes.length, 9, 'every card gets its column width written once');
  assert.strictEqual(reads.length, 9, 'every card height is read exactly once');
  assert.ok(Math.max(...writes) < Math.min(...reads),
    'batched layout: the LAST width write must precede the FIRST offsetHeight read ' +
    '(interleaving write→read per card = one forced synchronous layout per card)');

  // 结果仍是最短列打包 + 粘着列：每张卡片都拿到列号与 translate。
  const bodies = container.querySelectorAll('.glossary-section > .category-body');
  bodies.forEach(body => {
    assert.strictEqual(body.dataset.masonryCols, '3');
    body.children.forEach(card => {
      assert.ok(/^[0-2]$/.test(card.dataset.masonryCol), 'card has a sticky column');
      assert.ok(/px$/.test(card.style.left) && /px$/.test(card.style.top), 'card is placed via left / top');
      assert.strictEqual(card.style.position, 'absolute');
      assert.ok(!card.style.clipPath, 'pre-hidden cards are revealed');
    });
    assert.ok(/px$/.test(body.style.height), 'body height is pinned to the tallest column');
  });
}

// ---------- ② 脏 body 作用域：只铺标脏的 body；无标脏 / All 铺全部 ----------
// 探针用 offsetHeight 读（每次铺都必读）而非 width 写（同值不重写）来判断「谁被铺了」。
{
  const log = [];
  const sb = loadPopup({ log, dictColumns: 2 });
  const container = setupContainer(sb);
  const bodyA = makeBody(sb, container, 3);
  const bodyB = makeBody(sb, container, 3);
  const laidOut = () => new Set(log.filter(e => e.op === 'read:height').map(e => e.el.parentElement));

  sb.window.__test.markMasonryDirty(bodyA);
  sb.window.__test.scheduleMasonry();
  assert.strictEqual(sb.__frames.length, 1, 'one coalesced frame is queued');
  log.length = 0;
  drainFrames(sb);
  assert.ok(laidOut().has(bodyA), 'the dirty body is laid out');
  assert.ok(!laidOut().has(bodyB), 'a clean body must NOT be re-laid out (scoped masonry)');
  assert.strictEqual(bodyB.dataset.masonryCols, undefined, 'clean body untouched');

  // 无标脏的 scheduleMasonry() = 全量（历史语义）。
  log.length = 0;
  sb.window.__test.scheduleMasonry();
  drainFrames(sb);
  assert.ok(laidOut().has(bodyA) && laidOut().has(bodyB),
    'scheduleMasonry() without any dirty mark lays out every body');

  // 标脏 A 后又来一个 All：同一帧必须铺全部（All 不能被已有的脏集合降级成 A-only）。
  log.length = 0;
  sb.window.__test.markMasonryDirty(bodyA);
  sb.window.__test.scheduleMasonry();
  sb.window.__test.scheduleMasonryAll();
  assert.strictEqual(sb.__frames.length, 1, 'still one coalesced frame');
  drainFrames(sb);
  assert.ok(laidOut().has(bodyB), 'scheduleMasonryAll after a scoped mark still lays out every body');

  // 帧跑完脏集合清空：下一次纯 scoped 调用不会把旧脏 body 带上。
  log.length = 0;
  sb.window.__test.markMasonryDirty(bodyB);
  sb.window.__test.scheduleMasonry();
  drainFrames(sb);
  assert.ok(laidOut().has(bodyB) && !laidOut().has(bodyA), 'dirty set is consumed per frame');
}

// ---------- ③ 尾批时间预算分片：一个宏任务建多块，但仍让出主线程 ----------
{
  // performance.now 每调一次前进 2ms：预算 6ms ⇒ 每个宏任务约建 3 块；
  // 沙箱无 MessageChannel ⇒ scheduleRenderTail 回落到 setTimeout（假队列，手动排空）。
  let clock = 0;
  const sb = loadPopup({
    performance: { now() { clock += 2; return clock; } },
    dictColumns: 1,
  });
  const container = setupContainer(sb);
  const gloss = (d) => ({ dictionary: 'Dict' + d, content: '"def"', definitionTags: '', termTags: '' });
  const entries = [];
  for (let e = 0; e < 6; e++) {
    entries.push({
      expression: '語' + e, reading: 'ご' + e, frequencies: [], pitches: [],
      glossaries: [0, 1, 2, 3].map(gloss),
    });
  }
  sb.window.lookupEntries = entries;
  sb.window.renderPopup();
  assert.strictEqual(sb.window._renderInProgress, true, 'tail is pending after first entry');

  let macrotasks = 0;
  while (sb.__timers.length) {
    const cb = sb.__timers.shift();
    macrotasks++;
    cb();
    assert.ok(macrotasks < 1000, 'tail never settles');
  }
  const totalBlocks = 6 * 4 - 1; // 首词条首块同步建
  assert.strictEqual(sb.window._renderInProgress, false, 'tail settled');
  assert.strictEqual(container.querySelectorAll(':scope > .entry').length, 6, 'every entry rendered');
  assert.ok(macrotasks >= 2, 'the tail still yields to the event loop (>= 2 macrotasks), got ' + macrotasks);
  assert.ok(macrotasks < totalBlocks,
    'time-budgeted slicing builds several blocks per macrotask: ' +
    macrotasks + ' macrotasks for ' + totalBlocks + ' deferred blocks');
}

// ---------- ④ scheduleRenderTail：有 MessageChannel 走它（FIFO），否则 setTimeout ----------
{
  const posted = [];
  class FakeMessageChannel {
    constructor() {
      const self = this;
      this.port1 = { onmessage: null };
      this.port2 = { postMessage(v) { posted.push(() => self.port1.onmessage({ data: v })); } };
    }
  }
  const sb = loadPopup({ MessageChannel: FakeMessageChannel, masonry: false });
  const order = [];
  sb.window.__test.scheduleRenderTail(() => order.push('a'));
  sb.window.__test.scheduleRenderTail(() => order.push('b'));
  assert.strictEqual(sb.__timers.length, 0, 'with MessageChannel present, setTimeout is not used');
  assert.strictEqual(posted.length, 2, 'each task posts one message');
  posted.forEach(deliver => deliver());
  assert.deepStrictEqual(order, ['a', 'b'], 'tasks run FIFO');

  const sb2 = loadPopup({ masonry: false });
  sb2.window.__test.scheduleRenderTail(() => order.push('c'));
  assert.strictEqual(sb2.__timers.length, 1, 'without MessageChannel, falls back to setTimeout');
}

// ---------- ⑤ 尾批在途（_renderInProgress）时 masonry 帧不回报高度 ----------
{
  const sb = loadPopup({ dictColumns: 2 });
  const container = setupContainer(sb);
  const body = makeBody(sb, container, 3);
  const reports = [];
  sb.window.flutter_inappwebview.callHandler = (name) => {
    if (name === 'popupRendered') reports.push(name);
    return Promise.resolve(false);
  };
  sb.window._renderInProgress = true;
  sb.window.__test.markMasonryDirty(body);
  sb.window.__test.scheduleMasonry();
  assert.strictEqual(drainFrames(sb), 1);
  assert.strictEqual(reports.length, 0,
    'mid-tail masonry frames must not report height (host would resize the popup every frame)');
  assert.strictEqual(body.dataset.masonryCols, '2', 'the layout itself still runs');

  sb.window._renderInProgress = false;
  sb.window.__test.markMasonryDirty(body);
  sb.window.__test.scheduleMasonry();
  drainFrames(sb);
  assert.strictEqual(reports.length, 1, 'once the tail settled, the corrected height is reported');
}

// ---------- ⑥ 每本词典一份 <style>：挂在 head / shadow root，且插在自定义 CSS 之前 ----------
{
  const sb = loadPopup({ dictColumns: 1 });
  const head = sb.document.head;
  const styles = () => head.children.filter(c => c.tagName === 'STYLE');
  sb.window.__test.ensureDictionaryStyle('JMdict', '.a{}');
  sb.window.__test.ensureDictionaryStyle('JMdict', '.a{}');
  sb.window.__test.ensureDictionaryStyle('大辞林', '.b{}');
  assert.strictEqual(styles().length, 2, 'same dictionary name shares one style node');
  assert.strictEqual(styles()[0].getAttribute('data-dictionary'), 'JMdict');
  sb.window.__test.ensureDictionaryStyle('JMdict', '.a2{}');
  assert.strictEqual(styles().length, 2, 'changed text updates in place instead of adding a node');
  assert.strictEqual(styles()[0].textContent, '.a2{}');

  // shadow root（浏览器扩展）：用户自定义 CSS 已在末尾时，词典样式必须插在它前面，
  // 保持「基础 css < 词典样式 < 自定义 CSS」的层叠顺序与旧位置等价。
  const root = sb.document.createElement('div');
  const custom = sb.document.createElement('style');
  custom.className = 'fushi-custom-css';
  custom.classList.add('fushi-custom-css');
  root.appendChild(custom);
  sb.window.__fushiRoot = root;
  sb.window.__test.ensureDictionaryStyle('JMdict', '.a{}');
  assert.strictEqual(root.children.length, 2);
  assert.strictEqual(root.children[0].tagName, 'STYLE');
  assert.strictEqual(root.children[0].getAttribute('data-dictionary'), 'JMdict');
  assert.strictEqual(root.children[1], custom, 'dictionary style precedes the custom-css node');
  assert.strictEqual(styles().length, 1, 'node re-homed from head into the shadow root');
  delete sb.window.__fushiRoot;
}

// ---------- ⑦ ResizeObserver：高度与上一轮 masonry 量到的一致 → 不重铺 ----------
{
  const sb = loadPopup({ dictColumns: 2 });
  const container = setupContainer(sb);
  const body = makeBody(sb, container, 3);
  sb.window.__test.layoutMasonry();
  sb.window.__test.observeMasonryTargets();
  const ro = sb.__ro;
  assert.ok(ro && ro.targets.length === 3, 'every card is observed');
  ro.cb(ro.targets.map(t => ({ target: t })));
  assert.strictEqual(sb.__frames.length, 0,
    'initial/steady-state notifications with unchanged height must not queue a relayout');
  ro.targets[1]._height += 30; // <details> 展开这类真实高度变化
  ro.cb([{ target: ro.targets[1] }]);
  assert.strictEqual(sb.__frames.length, 1, 'a real height change queues one relayout');
  drainFrames(sb);
  assert.strictEqual(ro.targets[1].__fushiMasonryHeight, ro.targets[1]._height,
    'the relayout records the new height as the next baseline');

  // renderPopup 换代必须断开旧 observer（否则热槽跨查词攒着已摘除卡片的强引用）。
  sb.window.lookupEntries = [];
  sb.window.renderPopup();
  assert.ok((sb.__roDisconnects || 0) >= 1, 'renderPopup disconnects the previous observer');
}

// ---------- ⑧ BUG-2998：同词条辞典展开 / 收起重新使用当前空间 ----------
// 执行生产 createGlossarySection / ResizeObserver / RAF / layoutMasonry 全链路；
// 假 DOM 只提供浏览器的尺寸读数，列号、位置、容器高度都由真实 popup.js 算出。
{
  const log = [];
  const sb = loadPopup({ log, dictColumns: 2 });
  const container = setupContainer(sb);
  container.scrollTop = 72;
  sb.window.collapseDictionaries = true;
  sb.window.autoExpandRows = 0;
  const body = makeBody(sb, container, 0);
  const expandedHeights = [100, 400, 80, 80];
  const cards = expandedHeights.map((height, index) => {
    const card = sb.window.__test.createGlossarySection(`Dictionary ${index}`,
      [{ content: '"synthetic definition"', definitionTags: '', termTags: '' }],
      index, 0, expandedHeights.length);
    assert.strictEqual(card.tagName, 'DETAILS', 'use production disclosure elements');
    // The minimal DOM does not reflect className into classList automatically.
    card.classList.add('glossary-group');
    Object.defineProperty(card, '_height', { get: () => card.open ? height : 40 });
    body.appendChild(card);
    return card;
  });
  // 收起态显式为 false（用户 10-09：收起卡片下方的 masonry 行距是 4px，展开卡是 6px）。
  cards.forEach((card) => { card.open = false; });
  cards[0].open = true;
  const cleanBody = makeBody(sb, container, 3);
  sb.window.__test.layoutMasonry();
  sb.window.__test.observeMasonryTargets();
  const observer = sb.__ro;
  const columns = () => cards.map(card => Number(card.dataset.masonryCol));
  const positions = () => cards.map(card => `${card.style.left} ${card.style.top}`);
  assert.deepStrictEqual(columns(), [0, 1, 1, 1], 'initial shortest-column packing');
  // 三张收起卡（40px）叠在第二列：40 + 4 + 40 + 4 + 40。
  assert.strictEqual(body.style.height, '128px');
  const initialPositions = positions();
  const initialNodes = [...body.children];
  const cleanPositions = cleanBody.children.map(card => `${card.style.left} ${card.style.top}`);

  cards[1].open = true;
  log.length = 0;
  observer.cb([{ target: cards[1] }]);
  observer.cb([{ target: cards[1] }]);
  assert.strictEqual(sb.__frames.length, 1, 'repeated changes coalesce into one frame');
  assert.strictEqual(drainFrames(sb), 1);
  assert.deepStrictEqual(columns(), [0, 1, 0, 0],
    'expanded second dictionary moves later cards into the newly shortest column');
  assert.strictEqual(body.style.height, '400px', 'expanded layout avoids the old 492px column');
  assert.strictEqual(`${cards[2].style.left} ${cards[2].style.top}`, '0px 106px');
  assert.ok(!log.some(event => event.op === 'read:height' && event.el.parentElement === cleanBody),
    'another term body is not remeasured for this disclosure');
  assert.deepStrictEqual(cleanBody.children.map(card => `${card.style.left} ${card.style.top}`), cleanPositions);

  const expandedPositions = positions();
  for (let iteration = 0; iteration < 5; iteration++) {
    observer.cb(cards.map(target => ({ target })));
    assert.strictEqual(sb.__frames.length, 0, 'same-height notifications must not loop');
    sb.window.__test.scheduleMasonryAll();
    assert.strictEqual(drainFrames(sb), 1);
    assert.deepStrictEqual(positions(), expandedPositions, 'unchanged explicit measurement is stable');
  }

  cards[1].open = false;
  observer.cb([{ target: cards[1] }]);
  assert.strictEqual(drainFrames(sb), 1);
  assert.deepStrictEqual(columns(), [0, 1, 1, 1], 'collapse redistributes using the smaller height');
  assert.deepStrictEqual(positions(), initialPositions, 'collapse restores the compact layout');
  assert.strictEqual(body.style.height, '128px');
  assert.deepStrictEqual(body.children, initialNodes, 'relayout preserves the original DOM cards and order');
  assert.strictEqual(cards[0].open, true, 'another dictionary keeps its disclosure state');
  assert.strictEqual(cards[1].open, false, 'the changed dictionary stays collapsed');
  assert.strictEqual(container.scrollTop, 72, 'relayout does not reset the scroll position');

  sb.window.innerWidth = 240;
  body.clientWidth = 240;
  sb.window.__test.scheduleMasonryAll();
  drainFrames(sb);
  assert.strictEqual(body.dataset.masonryCols, undefined, 'narrow viewport falls back to CSS single column');
  for (const card of cards) {
    assert.strictEqual(card.style.position, '');
    assert.strictEqual(card.style.top, '');
    assert.strictEqual(card.dataset.masonryCol, undefined);
  }
  cards[1].open = true;
  observer.cb([{ target: cards[1] }]);
  drainFrames(sb);
  assert.strictEqual(body.style.height, '', 'single-column disclosure remains natural CSS flow');
  assert.deepStrictEqual(body.children, initialNodes);
  assert.strictEqual(container.scrollTop, 72);
}

// ---------- ⑨ 尾批卡片一次到位：不继承的预藏 + 预写最终列宽 + 先写布局后读宽 ----------
{
  const sb = loadPopup({ dictColumns: 3 });
  const container = setupContainer(sb);
  const gloss = (d) => ({ dictionary: 'Dict' + d, content: '"def"', definitionTags: '', termTags: '' });
  sb.window.lookupEntries = [{
    expression: '語', reading: 'ご', frequencies: [], pitches: [], glossaries: [0, 1, 2, 3].map(gloss),
  }];
  sb.window.renderPopup();
  const body = container.querySelector('.glossary-section > .category-body');
  const expected = (600 - 2 * 6) / 3 + 'px';
  assert.strictEqual(body.dataset.masonryCols, '3', '首帧就按最终本数进 masonry');
  assert.strictEqual(body.children[0].style.width, expected, '首卡直接落在最终列宽，不先占满整行');

  while (sb.__timers.length && body.children.length < 2) sb.__timers.shift()();
  const card = body.children[1];
  assert.strictEqual(card.style.clipPath, 'inset(100%)', '新卡片摆位前不可见');
  assert.ok(!card.style.visibility, 'visibility 会继承：显隐各让整张卡片全部后代重算样式');
  assert.strictEqual(card.style.width, expected, '插入时就有最终列宽，不按内容自适应先量一遍');

  while (sb.__timers.length) sb.__timers.shift()();
  drainFrames(sb);
  body.children.forEach(c => assert.ok(!c.style.clipPath, '全部摆位后可见'));

  // 还没进 masonry 的 body：读宽度时最终布局必须已经写好。
  const fresh = makeBody(sb, container, 2);
  let positionsAtRead = null;
  Object.defineProperty(fresh, 'clientWidth', { configurable: true, get() {
    positionsAtRead = positionsAtRead || fresh.children.map(c => c.style.position);
    return 600;
  } });
  sb.window.__test.layoutMasonry([fresh]);
  assert.deepStrictEqual(positionsAtRead, ['absolute', 'absolute'],
    '先读宽度会让新内容按 grid 完整算一遍再推倒重来');
}

// ---------- ⑩ 词典样式作用域带专属类名：浏览器才能整本跳过别的词典的规则 ----------
{
  const sb = loadPopup({});
  setupContainer(sb);
  sb.window.dictionaryStyles = { 甲: '.a { color: red }', 乙: '.b { color: blue }' };
  const scopes = ['甲', '乙'].map((name, i) => {
    const group = sb.window.__test.createGlossarySection(
      name, [{ content: '"x"', definitionTags: '', termTags: '' }], i, 0, 2);
    const wrapper = group.querySelector('[data-dictionary]');
    const scope = [...wrapper.classList].find(c => c.startsWith('fushi-dict-scope-'));
    assert.ok(scope, '词典容器挂专属类名');
    const style = sb.document.head.children.find(n => n.getAttribute && n.getAttribute('data-dictionary') === name);
    assert.ok(style.textContent.includes(`[data-dictionary="${name}"]:where(.${scope}) .`),
      '规则前缀带同一个类名，且用 :where 不改特异度');
    return scope;
  });
  assert.notStrictEqual(scopes[0], scopes[1], '每本词典各一个');
}

console.log('all assertions passed');
