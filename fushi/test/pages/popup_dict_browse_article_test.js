// 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md §6–§7）的 popup.js 行为测试：
//
// ① 整条阅读呈现（article）：__fushiSetArticle 打标记、注入样式、强制展开该词典；竖排时
//    沙箱 frame 的宽度 / 滚轮 / 锚点消息只用 scrollBy 驱动横向滚动；关掉后查词弹窗不受影响。
// ② 正文链接：article 模式下 entry:// / bword:// / 裸键 / 带 #锚点 的链接交「原始 href」给
//    宿主（onEntryLink），页内 #id 照旧在页内跳；http / sound 不交；非 article 模式（查词弹窗）
//    行为不变，仍走 onLinkClick（可见文字）。沙箱 frame 发来的 link 消息同理。
// ③ 沙箱文档：article 时 <html data-fushi-article> + 竖排时 writing-mode 样式；非 article 时
//    文档里没有这些。帮助脚本（DICT_SANDBOX_HELPER_JS）整段能被 JS 解析。
// ④ 查词结果里的翻阅桥：卡头「在 X 中翻阅」只给可翻阅词典、幂等；候选推来后卡底出
//    「本词典还有」，点了带（词典, 键）调 openInBrowse；撤桥后清干净。
//
// Run: node fushi/test/pages/popup_dict_browse_article_test.js
// （也由 popup_dict_browse_article_test.dart 在 `flutter test` 里驱动）。

const assert = require('assert');
const { loadPopup, makeElement, dispatch } = require('./_popup_dom_host.js');

function harness(extraWindow) {
  const calls = [];
  const winListeners = {};
  const sb = loadPopup({
    window: Object.assign({
      flutter_inappwebview: {
        callHandler(name, ...args) {
          calls.push({ name, args });
          return Promise.resolve(null);
        },
      },
      addEventListener(type, fn, opts) {
        (winListeners[type] = winListeners[type] || []).push({ fn, opts });
      },
      removeEventListener(type, fn, opts) {
        const capture = opts === true || !!(opts && opts.capture);
        winListeners[type] = (winListeners[type] || []).filter((l) => {
          const lc = l.opts === true || !!(l.opts && l.opts.capture);
          return !(l.fn === fn && lc === capture);
        });
      },
      getSelection() { return { isCollapsed: true, toString() { return ''; } }; },
      innerHeight: 800,
    }, extraWindow || {}),
    globals: {
      CSS: { escape: (s) => String(s) },
      navigator: { userActivation: { isActive: true } },
    },
    exports: `
      handleGlossaryAnchorClick: handleGlossaryAnchorClick,
      sandboxDocument: __dictSandboxDocument,
      sandboxMessage: __dictSandboxHandleMessage,
      helperJs: DICT_SANDBOX_HELPER_JS,
      articleState: __fushiArticleState,
      swipeDir: __fushiArticleSwipeDir,
    `,
  });
  const container = makeElement('div');
  container.id = 'entries-container';
  sb.document.body.appendChild(container);
  return { sb, calls, winListeners, container };
}

function scrollRecorder(node) {
  const log = [];
  node.scrollBy = (opts) => log.push(opts);
  return log;
}

function anchorIn(container, href, text, dict) {
  const wrap = makeElement('div');
  wrap.setAttribute('data-dictionary', dict || '大辞林');
  const a = makeElement('a');
  a.setAttribute('href', href);
  a.textContent = text;
  wrap.appendChild(a);
  container.appendChild(wrap);
  return a;
}

function clickEvent() {
  return { prevented: false, preventDefault() { this.prevented = true; } };
}

function frameIn(container, dict) {
  const frame = makeElement('iframe');
  frame.className = 'dict-script-sandbox';
  frame.setAttribute('data-dictionary', dict || '大辞林');
  // 父页面往沙箱 frame 投递只走 frame 自己随 articleReady 交来的 port（不透明源，不对 '*'
  // 广播）；contentWindow.postMessage 记下来只为断言它从未被用到。
  frame.posted = [];
  frame.broadcast = [];
  frame.port = { postMessage: (msg) => frame.posted.push(msg) };
  frame.contentWindow = { postMessage: (msg, origin) => frame.broadcast.push({ msg, origin }) };
  container.appendChild(frame);
  return frame;
}

(async function run() {
  // ── ① article 标记 / 样式 / 强制展开 ──────────────────────────────────
  {
    const { sb } = harness({ expandedDictionaryNames: ['JMdict'] });
    const w = sb.window;
    assert.strictEqual(w.__test.articleState(), null, 'no article by default');
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false, scale: 1.25 });
    const root = sb.document.documentElement;
    assert.ok(root.classList.contains('fushi-article'), 'html.fushi-article set');
    assert.ok(!root.classList.contains('fushi-article-vertical'), 'horizontal: no vertical class');
    assert.strictEqual(root.style.getPropertyValue('--fushi-article-scale'), '1.25', 'scale var');
    assert.ok(sb.document.getElementById('fushi-article-style'), 'article style injected');
    assert.deepEqual(
      Array.from(w.expandedDictionaryNames), ['JMdict', '大辞林'], 'article dictionary force-expanded');
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true, scale: 99 });
    assert.ok(root.classList.contains('fushi-article-vertical'), 'vertical class set');
    assert.strictEqual(w.__fushiArticle.scale, 3, 'scale clamped to 3');
    // Linux 引擎不自动开 vert：宿主给了特性就下发成变量，没给就是 normal。
    const features = () => root.style.getPropertyValue('--fushi-article-vertical-features');
    assert.strictEqual(features(), 'normal', 'no vertical features by default');
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true, verticalFeatures: "'vert' 1" });
    assert.strictEqual(features(), "'vert' 1", 'vertical features passed through');
    assert.strictEqual(
      w.expandedDictionaryNames.filter((d) => d === '大辞林').length, 1, 'expanded list not duplicated');
    w.__fushiSetArticle(null);
    assert.strictEqual(w.__test.articleState(), null, 'cleared');
    assert.ok(!root.classList.contains('fushi-article'), 'class removed when cleared');
  }

  // ── ② 正文链接（非沙箱）──────────────────────────────────────────────
  {
    const { sb, calls, container } = harness();
    const w = sb.window;
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
    const forms = [
      'entry://%E3%81%8D%E3%81%8F【菊】#mk80-36004-4001',
      'entry://きく',
      'ENTRY:きく',
      'bword://きく',
      'きく',
      'entry://:monokakido-search',
    ];
    for (const href of forms) {
      calls.length = 0;
      const a = anchorIn(container, href, 'きく');
      const ev = clickEvent();
      w.__test.handleGlossaryAnchorClick(ev, a);
      assert.ok(ev.prevented, `navigation prevented for ${href}`);
      const link = calls.find((c) => c.name === 'onEntryLink');
      assert.ok(link, `onEntryLink for ${href}`);
      assert.strictEqual(link.args[0], href, `raw href passed for ${href}`);
      assert.strictEqual(link.args[1], 'きく', `visible text passed for ${href}`);
      assert.ok(link.args[2] && typeof link.args[2].x === 'number', 'rect passed');
      assert.ok(!calls.some((c) => c.name === 'onLinkClick'), `no onLinkClick in article for ${href}`);
    }
    // 页内锚点照旧在页内跳，不交宿主。
    calls.length = 0;
    const target = makeElement('span');
    target.id = 'sec2';
    const a = anchorIn(container, '#sec2', '二');
    a.parentElement.appendChild(target);
    let scrolled = false;
    sb.window.scrollTo = () => { scrolled = true; };
    w.__test.handleGlossaryAnchorClick(clickEvent(), a);
    assert.ok(!calls.some((c) => c.name === 'onEntryLink'), 'in-page #id stays local');
    void scrolled;
    // http 与 sound 不交宿主。
    for (const href of ['https://example.com/x', 'sound://a.mp3']) {
      calls.length = 0;
      w.__test.handleGlossaryAnchorClick(clickEvent(), anchorIn(container, href, 'x'));
      assert.ok(!calls.some((c) => c.name === 'onEntryLink'), `${href} not routed as entry`);
    }
  }

  // ── ② 查词弹窗（非 article）行为不变 ─────────────────────────────────
  {
    const { sb, calls, container } = harness();
    const a = anchorIn(container, 'entry://きく', 'きく');
    sb.window.__test.handleGlossaryAnchorClick(clickEvent(), a);
    assert.ok(!calls.some((c) => c.name === 'onEntryLink'), 'lookup popup: no onEntryLink');
    assert.ok(calls.some((c) => c.name === 'onLinkClick' && c.args[0] === 'きく'),
      'lookup popup: still onLinkClick with visible text');
  }

  // ── ② 沙箱 frame 的 link 消息 ────────────────────────────────────────
  {
    const { sb, calls, container } = harness();
    const w = sb.window;
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
    const frame = frameIn(container);
    w.__test.sandboxMessage(frame, {
      type: 'link', href: 'entry://%E3%81%8D%E3%81%8F#a1', text: 'きく',
      rect: { x: 1, y: 2, width: 3, height: 4 },
    });
    const link = calls.find((c) => c.name === 'onEntryLink');
    assert.ok(link, 'sandbox link routed to onEntryLink in article');
    assert.strictEqual(link.args[0], 'entry://%E3%81%8D%E3%81%8F#a1', 'sandbox raw href');
  }

  // ── ① 竖排：frame 宽度 / 滚轮 / 锚点 / 翻页只用 scrollBy ────────────────
  {
    const { sb, container, winListeners } = harness();
    const w = sb.window;
    const scrolls = scrollRecorder(container);
    container.clientWidth = 500;
    container.getBoundingClientRect = () => ({ left: 0, top: 0, right: 500, bottom: 800, width: 500, height: 800 });
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true });
    const frame = frameIn(container);
    frame.getBoundingClientRect = () => ({ left: -1200, top: 0, right: 500, bottom: 800, width: 1700, height: 800 });

    w.__test.sandboxMessage(frame, { type: 'width', value: 1700 });
    assert.strictEqual(frame.style.width, '1700px', 'vertical: frame width follows content');

    w.__test.sandboxMessage(frame, { type: 'wheel', dx: 0, dy: 100, mode: 0 });
    assert.deepEqual(scrolls.pop(), { left: -100, behavior: 'auto' }, 'wheel down = scroll left');

    w.__fushiArticlePage(1);
    assert.deepEqual(scrolls.pop(), { left: -450, behavior: 'auto' }, 'page forward = left by 90% width');
    w.__fushiArticlePage(-1);
    assert.deepEqual(scrolls.pop(), { left: 450, behavior: 'auto' }, 'page back = right');

    // 锚点：frame 还没交 port 时不广播，等它的 articleReady。
    assert.strictEqual(w.__fushiArticleScrollTo('mk0'), false, 'anchor not in host doc');
    assert.strictEqual(frame.posted.length, 0, 'no port yet: nothing sent');
    // articleReady 不带 port（或带多个）不认。
    w.__test.sandboxMessage(frame, { type: 'articleReady' });
    w.__test.sandboxMessage(frame, { type: 'articleReady' }, [frame.port, frame.port]);
    assert.strictEqual(frame.posted.length, 0, 'articleReady without exactly one port ignored');
    w.__test.sandboxMessage(frame, { type: 'articleReady' }, [frame.port]);
    assert.deepEqual(frame.posted.pop(), { type: 'fushi-article-anchor', id: 'mk0' }, 'asked over the port on ready');
    // 重复的 articleReady 换不掉已登记的 port。
    const intruder = { sent: [], postMessage(msg) { this.sent.push(msg); } };
    w.__test.sandboxMessage(frame, { type: 'articleReady' }, [intruder]);
    assert.strictEqual(intruder.sent.length, 0, 'second articleReady cannot swap the port');
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk0', y: 0, right: 0 });
    scrolls.length = 0;
    // 宿主文档里没有 → 经 port 问 frame；frame 回报位置后才滚，且只认正在等的那个。
    assert.strictEqual(w.__fushiArticleScrollTo('mk1'), false, 'anchor not in host doc');
    assert.deepEqual(frame.posted.pop(), { type: 'fushi-article-anchor', id: 'mk1' }, 'asked frame');
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'other', y: 0, right: 0 });
    assert.strictEqual(scrolls.length, 0, 'unexpected anchor ignored');
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk1', y: 0, right: 1360 });
    // 离 frame 右沿 1360，frame 右沿就在容器右沿：往左滚 1360。
    assert.deepEqual(scrolls.pop(), { left: -1360, behavior: 'auto' }, 'scroll so anchor column is at the right edge');
    // 字体晚到把目标推走：同一个锚点重报还跟；用户动过手（或别的 frame 冒充）就不跟了。
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk1', y: 0, right: 1400 });
    assert.deepEqual(scrolls.pop(), { left: -1400, behavior: 'auto' }, 'held anchor follows a late reflow');
    w.__test.sandboxMessage(frameIn(container), { type: 'anchor', id: 'mk1', y: 0, right: 10 });
    assert.strictEqual(scrolls.length, 0, 'another frame cannot move a held anchor');
    w.__test.sandboxMessage(frame, { type: 'anchorRelease' });
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk1', y: 0, right: 0 });
    assert.strictEqual(scrolls.length, 0, 'released after user input');
    // 界面缩放 0.5：frame 内 px 与滚动量都是缩放前的，视口坐标是缩放后的。
    frame.offsetWidth = 3400;
    container.offsetWidth = 1000;
    w.__fushiArticleScrollTo('mk1');
    frame.posted.pop();
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk1', y: 0, right: 1360 });
    assert.deepEqual(scrolls.pop(), { left: -1360, behavior: 'auto' }, 'zoomed page: same distance in layout px');
    frame.offsetWidth = 1700;
    container.offsetWidth = 500;

    // 第二个 frame 还没载完：articleReady 交来 port 时再问一次。
    const late = frameIn(container);
    late.getBoundingClientRect = frame.getBoundingClientRect;
    w.__fushiArticleScrollTo('mk2');
    assert.deepEqual(frame.posted.pop(), { type: 'fushi-article-anchor', id: 'mk2' }, 'ready frame asked');
    assert.strictEqual(late.posted.length, 0, 'loading frame not asked yet');
    w.__test.sandboxMessage(late, { type: 'articleReady' }, [late.port]);
    assert.deepEqual(late.posted.pop(), { type: 'fushi-article-anchor', id: 'mk2' }, 're-asked on ready');
    assert.deepEqual([...frame.broadcast, ...late.broadcast], [], 'never window.postMessage to a sandbox frame');

    // 宿主文档的滚轮：竖排时 capture 监听器吃掉并横向滚。
    const wheel = (winListeners.wheel || []).find((l) => l.opts && l.opts.capture);
    assert.ok(wheel, 'vertical article: capture wheel listener attached');
    const ev = { deltaX: 0, deltaY: 3, deltaMode: 1, ctrlKey: false, prevented: false,
      preventDefault() { this.prevented = true; }, stopImmediatePropagation() {} };
    wheel.fn(ev);
    assert.ok(ev.prevented, 'vertical wheel prevented');
    assert.deepEqual(scrolls.pop(), { left: -48, behavior: 'auto' }, 'line-mode wheel scaled');

    // 竖排页内跳转（沙箱回报离 frame 右沿多远）：横向把目标列滚到右沿，不纵向滚。
    w.__test.sandboxMessage(frame, { type: 'scroll', y: 4000, right: 1580 });
    assert.deepEqual(scrolls.pop(), { left: -1580, behavior: 'auto' }, 'vertical in-frame jump is horizontal');

    // 横排：frame 宽度消息不改宽，滚轮不拦（监听已摘）。
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
    assert.strictEqual((winListeners.wheel || []).filter((l) => l.opts && l.opts.passive === false).length, 0,
      'horizontal: blocking wheel listener detached');
    frame.style.width = '';
    w.__test.sandboxMessage(frame, { type: 'width', value: 900 });
    assert.strictEqual(frame.style.width, '', 'horizontal: width message ignored');
    const ev2 = { deltaX: 0, deltaY: 3, deltaMode: 1, prevented: false, preventDefault() { this.prevented = true; } };
    wheel.fn(ev2);
    assert.ok(!ev2.prevented, 'horizontal wheel not intercepted');

    // 非 article：消息全部不起作用。
    w.__fushiSetArticle(null);
    w.__test.sandboxMessage(frame, { type: 'wheel', dx: 0, dy: 100, mode: 0 });
    assert.strictEqual(scrolls.length, 0, 'no article: wheel message ignored');
  }

  // ── H1（BUG-1078）：非 article 时宿主 window 上没有任何常驻 wheel / keydown / touch 监听 ──
  {
    const { sb, winListeners } = harness();
    const w = sb.window;
    // 松开锚点用的 passive 监听不算在内，它们另在下面数。
    const release = (l) => l.fn.name === '__fushiArticleReleaseAnchor';
    const count = (type) => (winListeners[type] || []).filter((l) => !release(l)).length;
    for (const type of ['wheel', 'keydown', 'touchstart', 'touchend']) {
      assert.strictEqual(count(type), 0, `no resident ${type} listener outside article`);
    }
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
    assert.strictEqual(count('wheel'), 0, 'horizontal article: no wheel listener');
    assert.strictEqual(count('keydown'), 1, 'article: keydown attached');
    assert.strictEqual(count('touchstart'), 1, 'article: touchstart attached');
    assert.ok(winListeners.touchstart.every((l) => l.opts && l.opts.passive),
      'touch listeners are passive');
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true });
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true, scale: 1.5 });
    assert.strictEqual(count('wheel'), 1, 'vertical: exactly one wheel listener');
    assert.strictEqual(count('keydown'), 1, 'keydown not duplicated');
    w.__fushiSetArticle(null);
    for (const type of ['wheel', 'keydown', 'touchstart', 'touchend']) {
      assert.strictEqual(count(type), 0, `${type} detached when article ends`);
    }
  }

  // ── M4：竖排时宿主文档里的页内 #id 横向定位 ───────────────────────────
  {
    const { sb, container, calls } = harness();
    const w = sb.window;
    const scrolls = scrollRecorder(container);
    container.getBoundingClientRect = () => ({ left: 0, top: 0, right: 500, bottom: 800, width: 500, height: 800 });
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true });
    const target = makeElement('span');
    target.id = 'sec9';
    target.setAttribute('id', 'sec9');
    target.getBoundingClientRect = () => ({ left: -340, top: 0, right: -300, bottom: 400, width: 40, height: 400 });
    const a = anchorIn(container, '#sec9', '九');
    a.parentElement.appendChild(target);
    w.__test.handleGlossaryAnchorClick(clickEvent(), a);
    assert.deepEqual(scrolls.pop(), { left: -800, behavior: 'auto' }, 'vertical #id: column moved to right edge');
    assert.ok(!calls.some((c) => c.name === 'onEntryLink'), 'in-page #id stays local');
    // __fushiArticleScrollTo 在宿主文档里找到目标时同样横向定位。
    assert.strictEqual(w.__fushiArticleScrollTo('sec9'), true, 'local anchor found');
    assert.deepEqual(scrolls.pop(), { left: -800, behavior: 'auto' }, 'scrollTo local anchor horizontal');
  }

  // ── M3：横排整条阅读的左右滑 → onArticleSwipe（竖排 / 非 article 不发）─────────
  {
    const { sb, calls, container, winListeners } = harness();
    const w = sb.window;
    const dir = w.__test.swipeDir;
    const t0 = { x: 300, y: 300, at: 1000 };
    assert.strictEqual(dir(t0, 200, 310, 1200), 1, 'swipe left = forward');
    assert.strictEqual(dir(t0, 400, 290, 1200), -1, 'swipe right = back');
    assert.strictEqual(dir(t0, 260, 300, 1200), 0, 'too short');
    assert.strictEqual(dir(t0, 200, 380, 1200), 0, 'too diagonal');
    assert.strictEqual(dir(t0, 200, 300, 1800), 0, 'too slow');

    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
    const start = winListeners.touchstart.find((l) => l.fn.name !== '__fushiArticleReleaseAnchor').fn;
    const end = winListeners.touchend[0].fn;
    start({ touches: [{ clientX: 300, clientY: 300 }], target: container });
    end({ changedTouches: [{ clientX: 180, clientY: 310 }] });
    const swipe = calls.find((c) => c.name === 'onArticleSwipe');
    assert.ok(swipe, 'host-doc swipe reported');
    assert.strictEqual(swipe.args[0], 1, 'left swipe = next');

    // 沙箱 frame 的 swipe 消息同样上报。
    calls.length = 0;
    const frame = frameIn(container);
    w.__test.sandboxMessage(frame, { type: 'swipe', dir: -1 });
    assert.deepEqual(calls.filter((c) => c.name === 'onArticleSwipe').map((c) => c.args[0]), [-1],
      'sandbox swipe reported');
    // 沙箱来的滑动不看用户激活（滑动手势在 Chromium 不授予激活），但节流：紧跟着的一条丢掉。
    w.__test.sandboxMessage(frame, { type: 'swipe', dir: 1 });
    assert.strictEqual(calls.filter((c) => c.name === 'onArticleSwipe').length, 1,
      'frame swipes throttled');

    // 竖排：左右滑只滚动，不翻条。
    calls.length = 0;
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true });
    w.__test.sandboxMessage(frame, { type: 'swipe', dir: 1 });
    assert.ok(!calls.some((c) => c.name === 'onArticleSwipe'), 'vertical: no swipe navigation');
    // 非 article：沙箱 swipe 消息无效。
    w.__fushiSetArticle(null);
    w.__test.sandboxMessage(frame, { type: 'swipe', dir: 1 });
    assert.ok(!calls.some((c) => c.name === 'onArticleSwipe'), 'no article: swipe ignored');
    assert.ok(w.__test.helperJs.includes("type: 'swipe'"), 'helper posts swipe messages');
  }

  // ── ③ 沙箱文档 ───────────────────────────────────────────────────────
  {
    const { sb } = harness();
    const w = sb.window;
    // 帮助脚本整段可解析（它是模板串里的源码，语法错误只会在 iframe 里静默失败）。
    assert.doesNotThrow(() => new Function(w.__test.helperJs), 'helper JS parses');
    assert.ok(w.__test.helperJs.includes("'fushi-article-anchor'"), 'helper handles anchor requests');
    const plain = w.__test.sandboxDocument('<p>x</p><script src="a.js"></script>', '大辞林', null);
    assert.ok(!/writing-mode:vertical-rl;height:100%/.test(plain), 'lookup doc has no article css');
    assert.ok(!/^<!doctype html><html[^>]*data-fushi-article/.test(plain), 'lookup doc: no article attribute');
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: true });
    const vertical = w.__test.sandboxDocument('<p>x</p>', '大辞林', null);
    assert.ok(/^<!doctype html><html[^>]*data-fushi-article="vertical"/.test(vertical), 'vertical article attribute');
    assert.ok(/writing-mode:vertical-rl;height:100%/.test(vertical), 'vertical article css');
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
    const horizontal = w.__test.sandboxDocument('<p>x</p>', '大辞林', null);
    assert.ok(/^<!doctype html><html[^>]*data-fushi-article="horizontal"/.test(horizontal), 'horizontal article attribute');
    assert.ok(!/writing-mode:vertical-rl;height:100%/.test(horizontal), 'horizontal: no vertical css');
  }

  // ── ④ 查词结果里的翻阅桥 ─────────────────────────────────────────────
  {
    const { sb, calls, container } = harness();
    const w = sb.window;
    function card(dicts) {
      const entry = makeElement('div');
      entry.className = 'entry';
      for (const d of dicts) {
        const group = makeElement('details');
        group.className = 'glossary-group';
        const summary = makeElement('summary');
        summary.className = 'dict-label';
        summary.textContent = d;
        const wrap = makeElement('div');
        wrap.setAttribute('data-dictionary', d);
        group.appendChild(summary);
        group.appendChild(wrap);
        entry.appendChild(group);
      }
      container.appendChild(entry);
      return entry;
    }
    card(['大辞林', 'JMdict']);
    w.lookupEntries = [{ expression: '菊' }];
    w._entryDomIndex = [0];
    assert.strictEqual(w.__fushiDecorateBrowseBridges(), 0, 'no bridge → nothing drawn');
    w.__fushiSetBrowseBridge({
      dicts: ['大辞林'],
      displayNames: { 大辞林: '大辞林 第四版' },
      labels: { open: '在{name}中翻阅', openShort: '翻阅', alsoHere: '本词典还有：', more: '＋ {count} 个候选' },
    });
    const buttons = container.querySelectorAll('.fushi-browse-open');
    assert.strictEqual(buttons.length, 1, 'only browseable dictionary gets the header button');
    assert.strictEqual(buttons[0].getAttribute('data-dict'), '大辞林', 'button on 大辞林');
    assert.ok(buttons[0].textContent.includes('在大辞林 第四版中翻阅'), 'label uses display name');
    assert.strictEqual(w.__fushiDecorateBrowseBridges(), 0, 'idempotent');
    const ev = { prevented: false, stopped: false,
      preventDefault() { this.prevented = true; }, stopPropagation() { this.stopped = true; } };
    dispatch(buttons[0], 'click', ev);
    const open = calls.find((c) => c.name === 'openInBrowse');
    assert.ok(open, 'openInBrowse called');
    assert.deepEqual(open.args, ['大辞林', '菊'], 'carries (dictionary, key)');

    w.__fushiSetBrowseCandidates({ '菊\u0000大辞林': { rows: ['菊人形', '菊花'], more: 7 } });
    const more = container.querySelectorAll('.fushi-browse-more');
    assert.strictEqual(more.length, 1, 'candidates footer drawn');
    const chips = more[0].querySelectorAll('.fushi-browse-chip');
    assert.strictEqual(chips.length, 3, 'two candidates + more chip');
    assert.strictEqual(chips[2].textContent, '＋ 7 个候选', 'more label');
    calls.length = 0;
    dispatch(chips[1], 'click', { preventDefault() {}, stopPropagation() {} });
    assert.deepEqual(calls.find((c) => c.name === 'openInBrowse').args, ['大辞林', '菊花'], 'chip opens candidate');
    w.__fushiSetBrowseCandidates({ '菊\u0000大辞林': { rows: ['菊人形', '菊花'], more: 7 } });
    assert.strictEqual(container.querySelectorAll('.fushi-browse-more').length, 1, 'footer not duplicated');

    w.__fushiSetBrowseBridge(null);
    assert.strictEqual(container.querySelectorAll('.fushi-browse-open').length, 0, 'bridge removed: buttons gone');
    assert.strictEqual(container.querySelectorAll('.fushi-browse-more').length, 0, 'bridge removed: footer gone');
  }

  console.log('popup_dict_browse_article_test: all assertions passed');
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
