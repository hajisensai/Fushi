// 标题行目录按钮的真浏览器断言页：由 popup_toc_header_height_chrome_test.dart 拼进 HTML，跑真
// popup.js / popup.css（扩展形态跑 vendor/content.css + shadow root），结果 POST 回测试。
// window.__case = { design, extension }。
(async () => {
  const failures = [];
  let passed = 0;
  const check = (ok, label, detail) => {
    if (ok) passed++; else failures.push(label + ' ' + JSON.stringify(detail === undefined ? null : detail));
  };
  const frames = async (n) => {
    for (let i = 0; i < n; i++) await new Promise((r) => requestAnimationFrame(() => setTimeout(r, 0)));
  };
  try {
    const { design, extension } = window.__case;
    window.__fushiTocFeatureEnabled = true;
    const doc = document.documentElement;
    doc.style.setProperty('--dict-columns', '2');
    let root = document;
    let host = null;
    const container = document.createElement('div');
    container.id = 'entries-container';
    if (extension) {
      host = document.createElement('div');
      host.style.cssText = 'position:fixed;top:30px;left:20px;width:760px;height:420px;overflow-x:hidden;overflow-y:auto;';
      document.body.appendChild(host);
      root = host.attachShadow({ mode: 'open' });
      const css = document.createElement('style');
      css.textContent = '#entries-container{width:100%!important;max-width:none!important;' +
        'max-height:none!important;overflow:visible!important;zoom:1!important;}' + window.__contentCss;
      root.appendChild(css);
      root.appendChild(container);
      window.__fushiRoot = root;
    } else {
      document.body.style.width = '760px';
      document.body.appendChild(container);
    }
    const styled = extension ? container : doc;
    if (design) styled.classList.add(design);
    styled.style.setProperty('--background-color', '#ffffff');
    styled.style.setProperty('--text-color', '#111111');

    const senses = (dictionary) => ['n', 'vt', 'vi'].flatMap((tag) => [0, 1, 2, 3, 4, 5].map((i) => ({
      dictionary, definitionTags: tag, termTags: '',
      content: i % 2 ? '食' : '「めし」は、「食事」よりもくだけた言い方で、日常会話で使う ' + i,
    })));
    const names = ['日语类义词群辞典 双解版', '広辞苑', '研究社 日本語コロケーション辞典', '使い方の分かる 類語例解辞典 新装版'];
    window.collapseDictionaries = false;
    window.lookupEntries = [{
      expression: '食事', reading: 'しょくじ', matched: '食事', deinflectionTrace: [], frequencies: [], pitches: [],
      glossaries: names.flatMap(senses),
    }];
    window.kanjiResults = [];
    // 0. 目录空闲时才扫完：扫完前后标题行高度、词典名尺寸、正文位置都不许变。最后一本推不出目录。
    window.lookupEntries[0].glossaries.push({
      dictionary: '三省堂国語辞典 第8版', definitionTags: '', termTags: '', content: 'たべること。',
    });
    const idle = [];
    const realIdle = window.requestIdleCallback;
    window.requestIdleCallback = (fn) => idle.push(fn);
    window.renderPopup();
    const headers = () => Array.from(root.querySelectorAll('.glossary-group > summary'));
    const buttons = () => Array.from(root.querySelectorAll('.fushi-toc-button:not(.is-reserved)'));
    const rows = () => headers().map((h) => {
      const name = h.querySelector('.dict-name').getBoundingClientRect();
      const body = h.parentElement.querySelector('[data-dictionary]').getBoundingClientRect();
      return [h.getBoundingClientRect().height, name.width, name.height, body.top].map((v) => v.toFixed(2)).join('x');
    });
    const sized = {};
    const widths = [160, 200, 240, 300, 400];
    const sweep = () => widths.map((w) => {
      headers().forEach((h) => h.parentElement.style.setProperty('width', w + 'px', 'important'));
      const got = rows();
      headers().forEach((h) => h.parentElement.style.removeProperty('width'));
      return got;
    });
    for (let i = 0; i < 300 && (window._renderInProgress || !idle.length); i++) await frames(1);
    await frames(10);
    sized.pending = buttons().length;
    sized.before = sweep();
    window.requestIdleCallback = realIdle;
    idle.splice(0).forEach((fn) => fn());
    for (let i = 0; i < 300 && (window._renderInProgress || buttons().length < names.length); i++) await frames(1);
    await frames(10);
    sized.after = sweep();
    check(sized.pending === 0 && headers().length === names.length + 1, 'first paint measured before the contents scan', [sized.pending, headers().length]);
    check(JSON.stringify(sized.before) === JSON.stringify(sized.after), 'the contents scan never moves the title row', [sized.before, sized.after]);
    check(buttons().length === names.length, 'every dictionary with contents shows the button', buttons().length);

    // 1. 真滚动：每停一处，画面都要立刻稳定。
    const scroller = host || document.scrollingElement;
    const state = () => scroller.scrollTop + '|' + scroller.scrollHeight + '|' +
      headers().map((h) => h.getBoundingClientRect().height + ':' + h.textContent).join('|');
    const restless = [];
    const max = scroller.scrollHeight - scroller.clientHeight;
    for (let y = 0; y < Math.min(max, 600); y += 24) {
      scroller.scrollTop = y;
      await frames(2);
      const before = state();
      let still = true;
      for (let i = 0; i < 3; i++) {
        await frames(1);
        still = still && state() === before;
      }
      if (!still) restless.push(y);
    }
    check(restless.length === 0, 'nothing moves while the scroll position rests', [restless.length, restless.slice(0, 8)]);

    // 2. 当前在哪一节：打开菜单时按滚动位置标出来。
    const currentRow = async (y) => {
      scroller.scrollTop = y;
      await frames(3);
      buttons()[0].click();
      await frames(3);
      const rows = Array.from(__fushiAudioMenuMount().querySelectorAll('.fushi-toc-menu.visible .fushi-toc-list .fushi-toc-row'));
      const at = rows.findIndex((r) => r.classList.contains('is-current'));
      const expanded = buttons()[0].getAttribute('aria-expanded');
      buttons()[0].click();
      await frames(15);
      return [at, rows.length, expanded];
    };
    const first = await currentRow(0);
    const card = headers()[0].parentElement;
    const later = await currentRow(Math.min(max, card.getBoundingClientRect().height * 0.7));
    check(first[0] >= 0 && later[0] > first[0] && first[2] === 'true', 'the menu marks the section being read', [first, later]);

    // 3. 任意宽度、有没有「翻阅」按钮：目录按钮显形与否不动标题行，也没有东西顶出去。
    const moved = [];
    const spilled = [];
    const measure = (reserved) => {
      const all = Array.from(root.querySelectorAll('.fushi-toc-button'));
      const was = all.map((b) => b.classList.contains('is-reserved'));
      all.forEach((b) => b.classList.toggle('is-reserved', reserved));
      const got = headers().map((h) => {
        const box = h.getBoundingClientRect();
        for (const c of h.children) if (c.getBoundingClientRect().right > box.right + 0.5) spilled.push([box.width, c.className]);
        const name = h.querySelector('.dict-name').getBoundingClientRect();
        const b = h.querySelector('.fushi-toc-button').getBoundingClientRect();
        return [box.height, name.width, name.height, b.width, b.height].map((v) => v.toFixed(2)).join('x');
      });
      all.forEach((b, i) => b.classList.toggle('is-reserved', was[i]));
      return got;
    };
    const cards = headers().map((h) => h.parentElement);
    for (const browse of [false, true]) {
      if (browse) {
        headers().forEach((h) => {
          const b = document.createElement('button');
          b.className = 'fushi-browse-open';
          b.style.cssText = 'white-space:nowrap;height:28px;padding:0 12px;border:0;font-size:12px;';
          b.textContent = '翻阅 ↗';
          h.appendChild(b);
        });
      }
      for (let w = 180; w <= 720; w += 12) {
        cards.forEach((c) => c.style.setProperty('width', w + 'px', 'important'));
        const hidden = measure(true);
        const shown = measure(false);
        if (hidden.join() !== shown.join() || !shown.every((v) => v.endsWith('x28.00x28.00'))) moved.push([w, browse, hidden, shown]);
      }
    }
    check(moved.length === 0, 'the button is a fixed square that never changes the title row', moved.slice(0, 3));
    check(spilled.length === 0, 'nothing spills out of the title row', spilled.slice(0, 5));
  } catch (e) {
    failures.push('exception ' + (e && e.stack || e));
  }
  await fetch('/result', { method: 'POST', body: JSON.stringify({ passed, failures }) });
})();
