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
  frame.posted = [];
  frame.contentWindow = { postMessage: (msg) => frame.posted.push(msg) };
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

    // 锚点：宿主文档里没有 → 问 frame；frame 回报位置后才滚，且只认正在等的那个。
    assert.strictEqual(w.__fushiArticleScrollTo('mk1'), false, 'anchor not in host doc');
    assert.deepEqual(frame.posted.pop(), { type: 'fushi-article-anchor', id: 'mk1' }, 'asked frame');
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'other', x: 0, y: 0, width: 10 });
    assert.strictEqual(scrolls.length, 0, 'unexpected anchor ignored');
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk1', x: 300, y: 0, width: 40 });
    // frame.left(-1200) + x(300) + width(40) = -860 → 相对容器右沿 500：-1360。
    assert.deepEqual(scrolls.pop(), { left: -1360, behavior: 'auto' }, 'scroll so anchor column is at the right edge');
    w.__test.sandboxMessage(frame, { type: 'anchor', id: 'mk1', x: 0, y: 0, width: 10 });
    assert.strictEqual(scrolls.length, 0, 'anchor consumed once');

    // frame 还没载完：articleReady 时再问一次。
    w.__fushiArticleScrollTo('mk2');
    frame.posted.length = 0;
    w.__test.sandboxMessage(frame, { type: 'articleReady' });
    assert.deepEqual(frame.posted.pop(), { type: 'fushi-article-anchor', id: 'mk2' }, 're-asked on ready');

    // 宿主文档的滚轮：竖排时 capture 监听器吃掉并横向滚。
    const wheel = (winListeners.wheel || []).find((l) => l.opts && l.opts.capture);
    assert.ok(wheel, 'capture wheel listener registered');
    const ev = { deltaX: 0, deltaY: 3, deltaMode: 1, ctrlKey: false, prevented: false,
      preventDefault() { this.prevented = true; }, stopImmediatePropagation() {} };
    wheel.fn(ev);
    assert.ok(ev.prevented, 'vertical wheel prevented');
    assert.deepEqual(scrolls.pop(), { left: -48, behavior: 'auto' }, 'line-mode wheel scaled');

    // 横排：frame 宽度消息不改宽，滚轮不拦。
    w.__fushiSetArticle({ dictionary: '大辞林', vertical: false });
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
