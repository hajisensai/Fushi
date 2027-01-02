// 标题行「翻阅」按钮的真浏览器断言页：由 popup_browse_header_width_chrome_test.dart 拼进
// HTML，跑真 popup.js / popup.css，结果 POST 回测试。window.__case = { toc }，设计系统写在 <html> 的 class 上。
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
    const { toc } = window.__case;
    window.__fushiTocFeatureEnabled = toc;
    const doc = document.documentElement;
    doc.style.setProperty('--dict-columns', '2');
    doc.style.setProperty('--background-color', '#ffffff');
    doc.style.setProperty('--text-color', '#111111');
    const container = document.createElement('div');
    container.id = 'entries-container';
    document.body.style.width = '760px';
    document.body.appendChild(container);

    // 长名、短名、无空格外文名；前三本可翻阅，最后一本不是（没有按钮，当对照）。
    const names = ['小学館例解学習国語辞典 第十二版', '広辞苑', 'LongmanDictionaryOfContemporaryEnglish6th', '使い方の分かる 類語例解辞典 新装版'];
    const browsable = names.slice(0, 3);
    window.collapseDictionaries = false;
    window.lookupEntries = [{
      expression: '食事', reading: 'しょくじ', matched: '食事', deinflectionTrace: [], frequencies: [], pitches: [],
      glossaries: names.flatMap((dictionary) => ['n', 'vt'].map((tag) => ({
        dictionary, definitionTags: tag, termTags: '', content: '「めし」は、「食事」よりもくだけた言い方',
      }))),
    }];
    window.kanjiResults = [];
    window.__fushiBrowseBridge = {
      dicts: browsable, displayNames: {},
      labels: { open: '在{name}中翻阅', openShort: '翻阅', alsoHere: '本词典还有：', more: '＋ {count} 个候选' },
    };
    window.renderPopup();
    const headers = () => Array.from(container.querySelectorAll('.glossary-group > summary'));
    const buttons = () => container.querySelectorAll('.fushi-toc-button:not(.is-reserved)').length;
    for (let i = 0; i < 300 && (window._renderInProgress || headers().length < names.length || (toc && buttons() < names.length)); i++) await frames(1);
    window.__fushiDecorateBrowseBridges();
    await frames(5);
    check(container.querySelectorAll('.fushi-browse-open').length === browsable.length, 'only browsable dictionaries get the button',
      container.querySelectorAll('.fushi-browse-open').length);
    if (toc) check(buttons() === names.length, 'every header has a contents button', buttons());

    const shown = (el) => el.getClientRects().length > 0;
    const nameOf = (h) => h.querySelector('.dict-name');
    const firstLineChars = (h) => {
      // 第一行放得下几个字：逐字取框，与首字同一行的个数。
      const text = nameOf(h).firstChild;
      const range = document.createRange();
      let top = null;
      let count = 0;
      for (let i = 0; i < text.length; i++) {
        range.setStart(text, i); range.setEnd(text, i + 1);
        const y = range.getBoundingClientRect().top;
        if (top === null) top = y;
        if (Math.abs(y - top) > 2) break;
        count++;
      }
      return count;
    };

    // 2. 真的多列：视口 900px 宽，每张卡只有它的一半不到，长文案不该出现。
    const masonry = headers().map((h) => {
      const open = h.querySelector('.fushi-browse-open');
      return { width: h.clientWidth, chars: firstLineChars(h), long: !!open && shown(open.querySelector('.fushi-browse-open-long')) };
    });
    check(masonry.every((m) => m.width < 480), 'the two-column cards are narrow', masonry);
    check(masonry.every((m) => !m.long), 'narrow cards never show the long label', masonry);

    // 3. 任意卡宽：词典名第一行至少几个字，标题行里没有东西顶出去。
    const groups = headers().map((h) => h.parentElement);
    const squeezed = [];
    const spilled = [];
    const byWidth = {};
    for (let w = 170; w <= 720; w += 10) {
      groups.forEach((g) => g.style.setProperty('width', w + 'px', 'important'));
      headers().forEach((h, i) => {
        const chars = firstLineChars(h);
        const want = Math.min(names[i].length, w < 190 ? 2 : (w < 280 ? 4 : 7));
        if (chars < want) squeezed.push([w, names[i], chars]);
        const box = h.getBoundingClientRect();
        for (const c of h.children) {
          const r = c.getBoundingClientRect();
          if (r.width && r.right > box.right + 0.5) spilled.push([w, c.className, r.right - box.right]);
        }
        const open = h.querySelector('.fushi-browse-open');
        if (i === 0) {
          byWidth[w] = [chars, Math.round(nameOf(h).getBoundingClientRect().width), Math.round(open.getBoundingClientRect().width),
            shown(open.querySelector('.fushi-browse-open-long')) ? 'long' : (shown(open.querySelector('.fushi-browse-open-short')) ? 'short' : 'icon')];
        }
      });
    }
    check(squeezed.length === 0, 'the dictionary name keeps a readable width', [squeezed.length, squeezed.slice(0, 12)]);
    check(spilled.length === 0, 'nothing spills out of the title row', [spilled.length, spilled.slice(0, 6)]);
    check(byWidth[720][3] === 'long' && byWidth[400][3] === 'short', 'label follows the card width', byWidth);
  } catch (e) {
    failures.push('exception ' + (e && e.stack || e));
  }
  await fetch('/result', { method: 'POST', body: JSON.stringify({ passed, failures }) });
})();
