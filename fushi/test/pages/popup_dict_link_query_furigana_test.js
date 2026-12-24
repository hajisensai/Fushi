// BUG-2456 behavior test: a dictionary-body link (惯用句 / 交叉引用) whose text
// carries furigana must send the BASE text as the lookup query, never the
// reading.
//
// Root cause: both link paths in popup.js took the query from `textContent`:
//   - structured-content <a> without `?query=` (renderStructuredContent onclick)
//   - MDX raw-HTML <a href="entry://…"> (handleGlossaryAnchorClick)
// A ruby link `<ruby>足<rt>あし</rt></ruby>が<ruby>棒<rt>ぼう</rt></ruby>になる`
// therefore became「足あしが棒ぼうになる」— and after postProcessRuby, which
// clones every reading into a leading `.ruby-reserve` twin, even
//「あし足あしが棒ぼうになる」. The Dart side runs a longest-prefix scan from
// the head of the string (scan_candidates only yields prefixes), so the only
// hit left is the first kanji「足」→ single-character result → kanji card. That
// is the user-visible「惯用句开头是汉字就进不去，被重定向到那个汉字」.
//
// Fix: `linkVisibleBaseText(el)` collects only base text nodes, skipping
// rt / rp / .ruby-rt / .ruby-reserve; both call sites use it.
//
// This EXECUTES the real popup.js (renderStructuredContent + postProcessRuby +
// the link onclick / handleGlossaryAnchorClick) against a fake-but-sibling-
// correct DOM and asserts the query that reaches `onLinkClick`. A negative
// control asserts the fixture's raw textContent really IS polluted, so the
// test cannot pass hollowly.
//
// Run: node fushi/test/pages/popup_dict_link_query_furigana_test.js
// (also driven from popup_dict_link_query_furigana_test.dart inside `flutter test`).

const assert = require('assert');
const { loadPopup, makeElement: mkEl } = require('./_popup_dom_host.js');

const linkCalls = [];
const entryLinkCalls = [];
const sandbox = loadPopup({
  window: {
    flutter_inappwebview: {
      callHandler(name, ...args) {
        if (name === 'onLinkClick') linkCalls.push(args);
        if (name === 'onEntryLink') entryLinkCalls.push(args);
        return Promise.resolve(false);
      },
    },
  },
  globals: { URLSearchParams },
  exports: `
    render: renderStructuredContent,
    post: postProcessRuby,
    anchorClick: handleGlossaryAnchorClick,
    baseText: linkVisibleBaseText,
  `,
});

const fakeEvent = { preventDefault() {}, stopPropagation() {} };

// 明鏡 逆引き 惯用句链接的结构化内容形态：每个汉字自带 <ruby>/<rt>。
function idiomLinkNode(href) {
  return {
    tag: 'a', href,
    content: [
      { tag: 'ruby', content: ['足', { tag: 'rt', content: 'あし' }] },
      'が',
      { tag: 'ruby', content: ['棒', { tag: 'rt', content: 'ぼう' }] },
      'になる',
    ],
  };
}

function renderLink(href) {
  const gloss = mkEl('div');
  gloss.classList.add('glossary-content');
  sandbox.window.__test.render(gloss, idiomLinkNode(href), 'ja', '明鏡国語辞典 第三版', false);
  sandbox.window.__test.post(gloss);
  const a = gloss.querySelectorAll('.glossary-content a')[0];
  assert.ok(a, 'renderStructuredContent must produce an <a> under .glossary-content');
  return a;
}

// (1) Structured-content link WITHOUT ?query= (query comes from the link text).
{
  linkCalls.length = 0;
  const a = renderLink('entry://足が棒になる');
  // Negative control: the raw textContent really is polluted by readings (and
  // by the .ruby-reserve twin postProcessRuby inserts BEFORE each base), so the
  // assertion below cannot pass by accident.
  const raw = a.textContent;
  assert.ok(raw.includes('あし') && raw.includes('ぼう'),
    `fixture must carry furigana in textContent, got ${JSON.stringify(raw)}`);
  assert.notStrictEqual(raw, '足が棒になる', 'negative control: raw textContent must differ from the base text');
  assert.strictEqual(typeof a.onclick, 'function', 'structured-content link must install onclick');
  a.onclick(fakeEvent);
  assert.strictEqual(linkCalls.length, 1, 'link click must trigger exactly one onLinkClick');
  assert.strictEqual(linkCalls[0][0], '足が棒になる',
    `structured-content link query must be the base text, got ${JSON.stringify(linkCalls[0][0])}`);
}

// (2) Structured-content link WITH ?query= keeps using the explicit query.
{
  linkCalls.length = 0;
  const a = renderLink('?query=足が棒になる&x=1');
  a.onclick(fakeEvent);
  assert.strictEqual(linkCalls.length, 1);
  assert.strictEqual(linkCalls[0][0], '足が棒になる', '?query= stays authoritative');
}

// (3) ?query= present but empty falls back to the base text, not textContent.
{
  linkCalls.length = 0;
  const a = renderLink('?foo=bar');
  a.onclick(fakeEvent);
  assert.strictEqual(linkCalls.length, 1);
  assert.strictEqual(linkCalls[0][0], '足が棒になる', 'missing query param falls back to base text');
}

// (4) MDX raw-HTML anchor path (handleGlossaryAnchorClick) after postProcessRuby.
{
  linkCalls.length = 0;
  const gloss = mkEl('div');
  gloss.classList.add('glossary-content');
  const a = mkEl('a');
  // 相对路径链接（不指名键）才按可见文字查；entry://<键> 按键查（BUG-6136），见
  // test/js/dict_glossary_crossref_link.test.mjs。
  a.setAttribute('href', '足が棒になる_1');
  const r1 = mkEl('ruby'); r1.append('足'); const t1 = mkEl('rt'); t1.append('あし'); r1.appendChild(t1);
  const r2 = mkEl('ruby'); r2.append('棒'); const t2 = mkEl('rt'); t2.append('ぼう'); r2.appendChild(t2);
  a.appendChild(r1); a.append('が'); a.appendChild(r2); a.append('になる');
  gloss.appendChild(a);
  sandbox.window.__test.post(gloss);
  assert.notStrictEqual(a.textContent, '足が棒になる', 'negative control (MDX): textContent polluted');
  let prevented = false;
  sandbox.window.__test.anchorClick({ preventDefault() { prevented = true; } }, a);
  assert.strictEqual(prevented, true, 'MDX anchor click must preventDefault (BUG-767)');
  assert.strictEqual(linkCalls.length, 1);
  assert.strictEqual(linkCalls[0][0], '足が棒になる',
    `MDX anchor query must be the base text, got ${JSON.stringify(linkCalls[0][0])}`);
}

// (5) Plain (no ruby) links are unchanged; whitespace collapses to one space.
{
  const a = mkEl('a');
  a.append('run '); const s = mkEl('span'); s.append('  away\n'); a.appendChild(s);
  assert.strictEqual(sandbox.window.__test.baseText(a), 'run away');
  assert.strictEqual(sandbox.window.__test.baseText(null), '');
}

// (6) 词典翻阅（整条阅读）：结构化释义里的链接交原始 href 给宿主按键路由，不直接查词。
{
  linkCalls.length = 0;
  sandbox.window.__fushiArticle = { dictionary: '明鏡国語辞典 第三版', vertical: false, scale: 1 };
  const a = renderLink('?query=足が棒になる&wildcards=off');
  a.onclick(fakeEvent);
  assert.strictEqual(linkCalls.length, 0, 'article mode must not fire a plain lookup');
  assert.strictEqual(entryLinkCalls.length, 1);
  assert.deepStrictEqual(entryLinkCalls[0].slice(0, 2), ['?query=足が棒になる&wildcards=off', '足が棒になる']);
  sandbox.window.__fushiArticle = null;
}

console.log('all assertions passed');
