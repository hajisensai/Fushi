// 改宽后守阅读位置（BUG-6433 / BUG-6410）的真浏览器断言页：由 popup_reading_anchor_chrome_test.dart
// 拼进外层页。弹窗本体跑在同源 iframe 里，改 iframe 的宽就是改弹窗的宽（innerWidth 与 resize 都是
// 真的）。window.__popupHtml = 弹窗文档；window.__case = { extension }。
//
// 改宽后的预热节奏被放慢（stepMs），让「守位期」长到容得下整段滚动——真机上大词条就是数秒。
(async () => {
  const failures = [];
  const log = [];
  let passed = 0;
  const { extension } = window.__case;
  let stepMs = 0;
  // 量位置只在「弹窗自己的 rAF 都跑完、马上要画」的那一刻量：在定时器里量，会碰上内容刚换高度、
  // 补偿还没轮到的中间态，用户看不见。painted() 的续体是微任务，中间插不进别的定时器。
  const late = [];
  const painted = () => new Promise((r) => { late.push(r); w.requestAnimationFrame(() => {}); });
  const sleep = async (ms) => {
    await new Promise((r) => setTimeout(r, ms));
    await painted();
  };
  function orderFrames() {
    const real = w.requestAnimationFrame.bind(w);
    let queue = new Map();
    let nextId = 1;
    w.requestAnimationFrame = (fn) => {
      if (queue.size === 0) {
        real((ts) => {
          const batch = queue;
          queue = new Map();
          batch.forEach((cb, id) => { if (!cancelled.delete(id)) cb(ts); });
          late.splice(0).forEach((r) => r());
        });
      }
      queue.set(nextId, fn);
      return nextId++;
    };
    const cancelled = new Set();
    w.cancelAnimationFrame = (id) => { cancelled.add(id); };
  }
  let frame;
  let w;
  let host;
  let label = '';
  const check = (ok, what, detail) => {
    if (ok) passed++; else failures.push(`${label}: ${what} ${JSON.stringify(detail === undefined ? null : detail)}`);
  };
  const raf = async (n = 1) => { for (let i = 0; i < n; i++) await painted(); };
  const root = () => (host ? host.shadowRoot : w.document);
  const scroller = () => host || w.document.scrollingElement;
  const y = () => scroller().scrollTop;
  const native = (opts) => (host || w).scrollBy(opts);
  const settling = () => w.eval('__fushiRelazySettling');
  const topOf = (el) => el.getBoundingClientRect().top;
  // 视口顶端的一行正文：越过吸顶的词条头和粘住的词典名。
  const lineAt = (dy = 60) => root().elementFromPoint(80,
    root().querySelector('.entry-header.is-active').getBoundingClientRect().bottom + dy);

  async function open() {
    if (frame) frame.remove();
    stepMs = 0;
    frame = document.createElement('iframe');
    frame.style.cssText = 'border:0;width:880px;height:600px';
    const loaded = new Promise((r) => { frame.onload = r; });
    frame.srcdoc = window.__popupHtml;
    document.body.appendChild(frame);
    await loaded;
    w = frame.contentWindow;
    late.length = 0;
    orderFrames();
    const d = w.document;
    d.documentElement.style.setProperty('--dict-columns', '2');
    w.requestIdleCallback = (fn) => w.setTimeout(fn, stepMs);
    host = null;
    const container = d.createElement('div');
    container.id = 'entries-container';
    if (extension) {
      host = d.createElement('div');
      host.style.cssText = 'position:fixed;inset:0;overflow-x:hidden;overflow-y:auto;';
      d.body.appendChild(host);
      const shadow = host.attachShadow({ mode: 'open' });
      const css = d.createElement('style');
      css.textContent = '#entries-container{width:100%!important;max-width:none!important;' +
        'max-height:none!important;overflow:visible!important;zoom:1!important;}' + window.__contentCss;
      shadow.appendChild(css);
      shadow.appendChild(container);
      w.__fushiRoot = shadow;
    } else {
      d.body.appendChild(container);
    }
    // 每行长短不一：换宽后折行数变，上方内容的真实高度与旧占位对不上，才需要守位。
    const lines = (n, tag) => Array.from({ length: n }, (_, i) =>
      `${tag} sense ${i + 1} ` + 'lorem ipsum dolor sit amet '.repeat(1 + (i * 7) % 9)).join('\n');
    w.collapseDictionaries = false;
    w.kanjiResults = [];
    w.lookupEntries = Array.from({ length: 40 }, (_, e) => ({
      expression: 'word' + e, reading: 'word' + e, matched: 'word' + e, deinflectionTrace: [], frequencies: [], pitches: [],
      glossaries: [['A', 14], ['B', 22], ['C', 9]].map(([name, n]) => ({
        dictionary: name, content: lines(n + e % 5, 'w' + e + name), definitionTags: '', termTags: '',
      })),
    }));
    w.renderPopup();
    const lazyLeft = () => root().querySelectorAll('.fushi-lazy-entry, .fushi-lazy-chunk').length;
    for (let i = 0; i < 400 && (w._renderInProgress || lazyLeft() > 0 || root().querySelectorAll('.entry').length < 40); i++) await sleep(25);
    check(root().querySelectorAll('.entry').length === 40 && lazyLeft() === 0, '首轮预热补齐', lazyLeft());
    stepMs = 60;
  }

  // 滚到中段停稳，改宽；返回停稳时视口顶端那一行与它的位置。
  async function resizeMidway(at = 9000) {
    scroller().scrollTop = at;
    await sleep(500);
    const el = lineAt();
    const top = topOf(el);
    frame.style.width = '520px';
    await raf(3);
    check(settling() === true, '改宽后进入守位期');
    return { el, top };
  }

  // 接下来 ms 毫秒里 el 每一帧偏离 top 的最大值，与滚动位置走过的量（>0 说明上方内容真的在变）。
  async function drift(el, top, ms) {
    let worst = 0;
    let moved = 0;
    let last = y();
    const until = performance.now() + ms;
    while (performance.now() < until) {
      await painted();
      worst = Math.max(worst, Math.abs(topOf(el) - top));
      moved += Math.abs(y() - last);
      last = y();
    }
    return { worst, moved };
  }

  // 停下之后守位要在新位置重新生效。
  async function holdsHere(what) {
    await sleep(600);
    check(settling() === true, what + '：仍在守位期', settling());
    const el = lineAt();
    const d = await drift(el, topOf(el), 700);
    check(d.worst <= 2, what + '：停下后守住新位置', d);
    return d.moved;
  }

  try {
    label = '没有滚动';
    await open();
    {
      const { el, top } = await resizeMidway();
      const d = await drift(el, top, 2500);
      log.push([label, d]);
      check(d.worst <= 2, '阅读位置不动', d);
      check(d.moved > 50, '期间上方内容确实换过高度（否则这条什么也没验）', d);
      for (let i = 0; i < 800 && settling(); i++) await sleep(25);
      check(settling() === false, '守位期结束');
      check(Math.abs(topOf(el) - top) <= 2, '补齐后仍在原位', topOf(el) - top);
      check(!root().querySelector('#entries-container').style.overflowAnchor, '结束后还给浏览器自带的滚动锚定');
    }

    label = '程序滚动';
    await open();
    {
      const { el } = await resizeMidway();
      await sleep(500);
      const before = topOf(el);
      if (extension) native({ top: 800 }); else w.fushiPopupScrollBy(800);
      await raf(8);
      log.push([label, before - topOf(el)]);
      check(Math.abs(before - topOf(el) - 800) <= 60, '800px 走完', before - topOf(el));
      await holdsHere('程序滚动');
      // 不经任何入口、也没有输入事件的瞬时滚动。
      const from = y();
      native({ top: 500, behavior: 'instant' });
      check(Math.abs(y() - from - 500) <= 1, '第二次滚动发出');
      await raf(8);
      check(Math.abs(y() - from - 500) <= 60, '未知来源的 500px 走完', y() - from);
      await holdsHere('未知来源');
    }

    label = '平滑滚动';
    await open();
    {
      await resizeMidway();
      await sleep(500);
      const from = y();
      native({ top: 6000, behavior: 'smooth' });
      await sleep(1800);
      log.push([label, y() - from]);
      check(Math.abs(y() - from - 6000) <= 600, '不经入口的平滑滚动 6000px 走完', y() - from);
      await holdsHere('平滑滚动');
    }

    label = '目录跳转';
    await open();
    {
      await resizeMidway();
      await sleep(500);
      const target = root().querySelectorAll('.entry')[28];
      w.__probe = target;
      const start = topOf(target);
      w.eval('__fushiTocScrollTo(window.__probe, 0)');
      await sleep(1000);
      log.push([label, start, topOf(target)]);
      check(start > 3000, '目标在远处', start);
      check(Math.abs(topOf(target)) <= 40, '停在目标上', topOf(target));
      await holdsHere('目录跳转');
    }

    label = '惯性滚动';
    await open();
    {
      await resizeMidway();
      await sleep(500);
      const from = y();
      w.dispatchEvent(new w.Event('touchmove'));
      for (let i = 0; i < 60; i++) { native({ top: 20, behavior: 'instant' }); await raf(); }
      log.push([label, y() - from]);
      check(Math.abs(y() - from - 1200) <= 120, '松手后的 1200px 走完', y() - from);
      await holdsHere('惯性滚动');
    }

    label = '词条聚焦';
    await open();
    {
      await resizeMidway();
      await sleep(500);
      w.fushiFocusDictionaryEntry(20);
      await raf(8);
      const target = root().querySelectorAll('.entry')[20];
      log.push([label, topOf(target)]);
      check(Math.abs(topOf(target)) <= 40, '落在词条开头', topOf(target));
      await holdsHere('词条聚焦');
    }

    label = '滚动后立刻改宽';
    await open();
    {
      scroller().scrollTop = 6000;
      await sleep(600);
      const old = lineAt();
      scroller().scrollTop = 12000;
      await raf(2);
      frame.style.width = '520px';
      await sleep(700);
      log.push([label, topOf(old)]);
      check(topOf(old) < -3000, '不得拉回滚动之前的旧位置', topOf(old));
      await holdsHere('滚动后立刻改宽');
    }

    label = '锚点被隐藏';
    await open();
    {
      await resizeMidway();
      await sleep(400);
      const anchor = w.eval('__fushiReadingAnchor');
      check(!!anchor, '守着锚点');
      const next = anchor.el.closest('.entry').nextElementSibling;
      anchor.el.style.display = 'none';
      await raf(3);
      const top = topOf(next);
      const d = await drift(next, top, 700);
      log.push([label, d]);
      check(anchor.el.getClientRects().length === 0 && d.worst <= 2, '不逐帧漂移', d);
      check(w.eval('__fushiReadingAnchor') !== null, '就地换了一个锚点');
    }
  } catch (e) {
    failures.push(label + ': exception ' + (e && e.stack || e));
  }
  await fetch('/result', { method: 'POST', body: JSON.stringify({ passed, failures, log }) });
})();
