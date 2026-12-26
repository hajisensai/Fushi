// 多列词典标题粘顶（qm9Vw-nIXh）的真浏览器断言页：由 popup_multicol_sticky_chrome_test.dart
// 拼进 HTML，跑真 popup.js / popup.css（扩展形态跑 vendor/content.css + shadow root）。
// 断言要真的逐帧跑（rAF / scroll 事件），所以不用 --dump-dom（load 即导出），结果 POST 回
// 起浏览器的测试。window.__case = { design, zoom, extension }。
(async () => {
  const failures = [];
  let passed = 0;
  const check = (ok, label, detail) => {
    if (ok) passed++; else failures.push(label + ' ' + JSON.stringify(detail === undefined ? null : detail));
  };
  const near = (a, b, label, tol = 1.1) => check(Math.abs(a - b) <= tol, label, { got: a, want: b });
  const frames = async (n = 6) => {
    for (let i = 0; i < n; i++) await new Promise((r) => requestAnimationFrame(() => setTimeout(r, 0)));
  };
  try {
    const { design, zoom, extension } = window.__case;
    const doc = document.documentElement;
    doc.style.setProperty('--dict-columns', '2');
    let root = document;
    let host = null;
    const styled = [];
    if (extension) {
      host = document.createElement('div');
      host.style.cssText = 'position:fixed;top:30px;left:20px;width:700px;height:420px;overflow-x:hidden;overflow-y:auto;';
      host.style.zoom = String(zoom);
      document.body.appendChild(host);
      root = host.attachShadow({ mode: 'open' });
      const css = document.createElement('style');
      css.textContent = '#entries-container{width:100%!important;max-width:none!important;' +
        'max-height:none!important;overflow:visible!important;zoom:1!important;}' + window.__contentCss;
      root.appendChild(css);
      const container = document.createElement('div');
      container.id = 'entries-container';
      root.appendChild(container);
      window.__fushiRoot = root;
      styled.push(container);
    } else {
      const container = document.createElement('div');
      container.id = 'entries-container';
      document.body.appendChild(container);
      doc.style.zoom = String(zoom);
      styled.push(doc);
    }
    for (const node of styled) {
      if (design) node.classList.add(design);
      node.style.setProperty('--background-color', '#ffffff');
      node.style.setProperty('--text-color', '#111111');
    }

    const lines = (n, tag) => Array.from({ length: n }, (_, i) => tag + ' sense ' + (i + 1) + ' lorem ipsum').join('\n');
    const entry = (word) => ({
      expression: word, reading: word, matched: word, deinflectionTrace: [], frequencies: [], pitches: [],
      glossaries: [['A', 70], ['B', 90], ['C', 40], ['D', 12], ['E', 60], ['F', 50], ['G', 70], ['H', 40]]
        .map(([name, n]) => ({ dictionary: word + name, content: lines(n, name), definitionTags: '', termTags: '' })),
    });
    window.collapseDictionaries = false;
    window.lookupEntries = [entry('one'), entry('two')];
    window.kanjiResults = [];
    window.renderPopup();
    for (let i = 0; i < 200 && (window._renderInProgress || root.querySelectorAll('.glossary-group').length < 16); i++) await frames(1);
    await frames();

    const cards = () => Array.from(root.querySelectorAll('.entry')[0].querySelectorAll('.glossary-section > .category-body > .glossary-group'));
    const header = (c) => c.querySelector('summary');
    const col = (c) => c.dataset.masonryCol;
    const rect = (n) => n.getBoundingClientRect();
    const byName = (name) => cards().find((c) => header(c).textContent.includes('one' + name));
    // 词典名的粘顶线：吸顶的词条头底边。
    const lineTop = () => rect(root.querySelector('.entry-header.is-active')).bottom;
    const scroller = host || document.scrollingElement;
    const scrollBy = async (dy) => { (host || window).scrollBy(0, dy); await frames(); };
    const stuckNames = () => cards().filter((c) => header(c).classList.contains('fushi-stuck')).map((c) => header(c).textContent);
    const columns = () => cards().map(col).join('');

    check(cards().length === 8, 'eight dictionaries', cards().length);
    check(new Set(cards().map(col)).size === 2, 'two columns', columns());
    const [A, B] = [byName('A'), byName('B')];
    const rest = rect(header(A)).top - rect(A).top;
    for (const c of cards()) near(rect(header(c)).top - rect(c).top, rest, 'unscrolled header sits at its card top');
    check(stuckNames().length === 0, 'nothing stuck before scrolling', stuckNames());

    // 1. 滚到两列长释义中段：每列各自吸住当前词典，其余标题不错位（BUG-6244 的遮字形态）。
    await scrollBy(500);
    for (const c of [A, B]) near(rect(header(c)).top, lineTop(), 'current title pins to the top of its column');
    for (const c of cards()) if (c !== A && c !== B) near(rect(header(c)).top - rect(c).top, rest, 'off-line header is not displaced');
    check(stuckNames().length === 2, 'both current titles carry the solid surface', stuckNames());
    for (const c of [A, B]) {
      const r = rect(header(c));
      const hit = (host ? root : document).elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
      check(!!hit && header(c).contains(hit), 'pinned title is on top of the text', hit && hit.className);
      const alpha = getComputedStyle(header(c));
      check(alpha.backgroundColor !== 'rgba(0, 0, 0, 0)' && alpha.opacity === '1', 'pinned title is opaque', alpha.backgroundColor);
    }

    // 2. 点粘住的标题：收起整本，标题留在原位，同列下一本接上，另一列不换列、不改开合。
    const text = B.querySelector('.glossary-content') || B;
    const walker = document.createTreeWalker(text, NodeFilter.SHOW_TEXT);
    const range = document.createRange();
    const node = walker.nextNode();
    range.setStart(node, 0);
    range.setEnd(node, 5);
    getSelection().removeAllRanges();
    getSelection().addRange(range);
    const selected = getSelection().toString();
    const colsBefore = columns();
    const openBefore = cards().map((c) => c.open).join();
    const next = cards().find((c) => c !== A && col(c) === col(A));
    header(A).click();
    const settle = async (label) => {
      near(rect(header(A)).top, lineTop(), label + ': title keeps its place');
      check(columns() === colsBefore, label + ': columns unchanged', columns() + ' vs ' + colsBefore);
      await frames(10);
      near(rect(header(A)).top, lineTop(), label + ': still there after relayout frames');
      check(columns() === colsBefore, label + ': columns still unchanged', columns());
    };
    check(A.open === false, 'collapsed');
    await settle('collapse');
    const gap = rect(next).top - rect(A).bottom;
    check(gap >= 0 && gap <= 6 * zoom + 1, 'next dictionary of the column follows directly', gap);
    check(cards().filter((c) => c !== A).every((c) => c.open), 'other dictionaries keep their state');
    check(getSelection().toString() === selected, 'selection survives', getSelection().toString());

    // 3. 再点恢复。
    header(A).click();
    check(cards().map((c) => c.open).join() === openBefore, 'restored');
    await settle('restore');

    // 4. 往下读：本卡读完标题停在卡底以内，同列下一本接上顶部。
    await scrollBy((rect(next).top - lineTop()) / (host ? zoom : 1) + 60);
    near(rect(header(next)).top, lineTop(), 'next dictionary takes over the pinned slot');
    check(rect(header(A)).bottom <= rect(A).bottom + 1, 'finished title stays inside its card', [rect(header(A)).bottom, rect(A).bottom]);
    check(!header(A).classList.contains('fushi-stuck'), 'finished title drops the solid surface');

    // 5. 没粘住的标题照旧：浏览器默认开合 + BUG-2998 按当前高度重新打包。
    scroller.scrollTop = 0;
    await frames();
    check(stuckNames().length === 0, 'nothing stuck back at the top', stuckNames());
    header(B).click();
    await frames(10);
    check(B.open === false && columns() !== colsBefore, 'unpinned collapse still repacks', columns());
  } catch (e) {
    failures.push('exception ' + (e && e.stack || e));
  }
  await fetch('/result', { method: 'POST', body: JSON.stringify({ passed, failures }) });
})();
