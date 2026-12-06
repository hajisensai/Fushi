// BUG-733 behavior test: dictionary glossary furigana whose ruby base is an
// ELEMENT (<rb> / <span> / nested structured-content, as monolingual dicts like
// 明鏡 emit) must still get a per-base <span class="ruby-unit"> so its <rt>
// anchors to — and reserves vertical room above — its own kanji. Before the fix,
// postProcessRuby only wrapped BARE TEXT NODE bases (node.nodeType !== TEXT_NODE
// → continue), so an element base got no .ruby-unit; popup.css's
// rt{position:absolute; top:0} then anchored the reading to the bare <ruby>
// (line-height:1, no padding-top reserve) and the furigana collapsed onto the
// base (the reported "注音重叠上文字了" screenshot).
//
// This EXECUTES the real popup.js renderStructuredContent + postProcessRuby
// against a fake-but-sibling-correct DOM and asserts, per base kind, that the
// <rt> lands INSIDE a .ruby-unit rather than staying a direct child of <ruby>
// (= the overlap signature). Reverting the fix turns the element-base cases red.
//
// Run: node fushi/test/pages/popup_glossary_ruby_element_base_test.js
// (also driven from popup_glossary_ruby_element_base_test.dart inside `flutter test`).

const assert = require('assert');
const { loadPopup, makeElement: mkEl } = require('./_popup_dom_host.js');

const sandbox = loadPopup({ exports: 'render: renderStructuredContent, post: postProcessRuby' });

// Render a structured-content ruby node into a .glossary-content div, run
// postProcessRuby, and report where each <rt> landed.
function analyze(rubyNode) {
  const gloss = mkEl('div');
  gloss.classList.add('glossary-content');
  sandbox.window.__test.render(gloss, rubyNode);
  sandbox.window.__test.post(gloss);
  const ruby = gloss.querySelectorAll('.glossary-content ruby')[0];
  assert.ok(ruby, 'renderStructuredContent must produce a <ruby> under .glossary-content');
  const units = ruby.childNodes.filter((n) => n.nodeType === 1 && n.classList && n.classList.contains('ruby-unit'));
  const rtDirectlyUnderRuby = ruby.childNodes.filter((n) => n.nodeType === 1 && n.tagName === 'RT').length;
  // BUG-1487: the <rt> now lives one level deeper, inside the per-reading
  // <span class="ruby-rt"> that carries position:absolute (WebKit force-resets
  // `position` on <rt> itself, so the box can never be the rt). What this test
  // pins down is unchanged — the reading must end up INSIDE its own base's
  // unit rather than staying a sibling of the whole <ruby> — so count the rt
  // anywhere in the unit's subtree instead of only its direct children.
  const rtInSubtree = (el) => el.childNodes.reduce(
    (a, n) => a + (n.nodeType !== 1 ? 0 : (n.tagName === 'RT' ? 1 : 0) + rtInSubtree(n)), 0);
  const rtInsideUnits = units.reduce((a, u) => a + rtInSubtree(u), 0);
  // BUG-1487 shape check: every reading is wrapped in exactly one positioned
  // <span class="ruby-rt">, and the <rt> is inside it (never a bare child of
  // the unit — a bare <rt> gets no position in WebKit and falls back inline).
  const rtBoxes = units.reduce((a, u) => a + u.childNodes.filter(
    (n) => n.nodeType === 1 && n.classList && n.classList.contains('ruby-rt')).length, 0);
  const rtBareInUnits = units.reduce((a, u) => a + u.childNodes.filter(
    (n) => n.nodeType === 1 && n.tagName === 'RT').length, 0);
  return {
    units: units.length, rtDirectlyUnderRuby, rtInsideUnits,
    rtBoxes, rtBareInUnits, ruby, unitList: units, rtInSubtree,
  };
}

function ruby(content) { return { tag: 'ruby', content }; }
function rt(reading) { return { tag: 'rt', content: reading }; }

// Case 1 — bare text base (regression: this already worked pre-fix).
{
  const r = analyze(ruby(['未然形', rt('みぜんけい')]));
  assert.strictEqual(r.units, 1, 'bare-text base: one .ruby-unit; got ' + r.units);
  assert.strictEqual(r.rtDirectlyUnderRuby, 0, 'bare-text base: no <rt> left directly under <ruby>; got ' + r.rtDirectlyUnderRuby);
  assert.strictEqual(r.rtInsideUnits, 1, 'bare-text base: the <rt> must live inside the .ruby-unit; got ' + r.rtInsideUnits);
}

// Case 2 — <rb> element base (明鏡-style). THE bug: pre-fix this had 0 units and
// the <rt> stayed a direct child of <ruby> (collapsed onto the base).
{
  const r = analyze(ruby([{ tag: 'rb', content: '未然形' }, rt('みぜんけい')]));
  assert.strictEqual(r.units, 1, '<rb> element base: must still get one .ruby-unit (BUG-733); got ' + r.units);
  assert.strictEqual(r.rtDirectlyUnderRuby, 0,
    '<rb> element base: NO <rt> may remain a direct child of <ruby> — that is the overlap signature (BUG-733); got ' + r.rtDirectlyUnderRuby);
  assert.strictEqual(r.rtInsideUnits, 1, '<rb> element base: the <rt> must be moved INTO the .ruby-unit (BUG-733); got ' + r.rtInsideUnits);
  // The <rb> element itself must survive inside the unit (lookup selection stays live).
  const unit = r.unitList[0];
  const hasRb = unit.childNodes.some((n) => n.nodeType === 1 && n.tagName === 'RB');
  assert.ok(hasRb, '<rb> element base: the base element must be moved into the unit, not flattened away');
  assert.ok(unit.textContent.indexOf('未然形') >= 0, '<rb> element base: base text must remain selectable inside the unit');
}

// Case 3 — <span> element base (structured-content wrapper).
{
  const r = analyze(ruby([{ tag: 'span', content: '未然形' }, rt('みぜんけい')]));
  assert.strictEqual(r.units, 1, '<span> element base: must get one .ruby-unit (BUG-733); got ' + r.units);
  assert.strictEqual(r.rtDirectlyUnderRuby, 0, '<span> element base: no <rt> may remain under <ruby> (BUG-733); got ' + r.rtDirectlyUnderRuby);
  assert.strictEqual(r.rtInsideUnits, 1, '<span> element base: the <rt> must live inside the .ruby-unit (BUG-733); got ' + r.rtInsideUnits);
}

// Case 4 — nested structured-content base ({type:'structured-content'} → <span>).
{
  const r = analyze(ruby([{ type: 'structured-content', content: '未然形' }, rt('みぜんけい')]));
  assert.strictEqual(r.units, 1, 'nested structured-content base: must get one .ruby-unit (BUG-733); got ' + r.units);
  assert.strictEqual(r.rtDirectlyUnderRuby, 0, 'nested base: no <rt> may remain under <ruby> (BUG-733); got ' + r.rtDirectlyUnderRuby);
  assert.strictEqual(r.rtInsideUnits, 1, 'nested base: the <rt> must live inside the .ruby-unit (BUG-733); got ' + r.rtInsideUnits);
}

// Case 5 — multi-kanji word, bare-text bases (BUG-722 must not regress): each
// base's own <rt> anchors into its own unit; no <rt> superimposes on the whole word.
{
  const r = analyze(ruby(['将', rt('しょう'), '棋', rt('ぎ')]));
  assert.strictEqual(r.units, 2, 'multi-kanji: one .ruby-unit per base (BUG-722); got ' + r.units);
  assert.strictEqual(r.rtDirectlyUnderRuby, 0, 'multi-kanji: no <rt> left under <ruby> (BUG-722); got ' + r.rtDirectlyUnderRuby);
  assert.strictEqual(r.rtInsideUnits, 2, 'multi-kanji: each <rt> inside its own unit (BUG-722); got ' + r.rtInsideUnits);
  assert.strictEqual(r.rtInSubtree(r.unitList[0]), 1, 'unit 0 holds exactly its own <rt>');
  assert.strictEqual(r.rtInSubtree(r.unitList[1]), 1, 'unit 1 holds exactly its own <rt>');
}

// Case 7 — BUG-1487: every reading must be wrapped in a positioned
// <span class="ruby-rt">, and NO <rt> may stay a bare child of the unit.
// WebKit force-resets `position` to static on <rt> at the renderer level, so an
// unwrapped <rt> silently loses the absolute anchor on iOS/macOS and the
// reading renders inline to the right of its kanji (将しょう棋ぎ) while the
// padding-top reserve sits empty. Blink honoured it, which is why this only
// ever surfaced on Apple platforms.
{
  for (const [label, node] of [
    ['bare-text bases', ruby(['将', rt('しょう'), '棋', rt('ぎ')])],
    ['<rb> element bases', ruby([
      { tag: 'rb', content: '将' }, rt('しょう'),
      { tag: 'rb', content: '棋' }, rt('ぎ'),
    ])],
  ]) {
    const r = analyze(node);
    assert.strictEqual(r.rtBoxes, 2,
      label + ': each reading needs its own .ruby-rt positioning box (BUG-1487); got ' + r.rtBoxes);
    assert.strictEqual(r.rtBareInUnits, 0,
      label + ': no <rt> may remain a BARE child of the unit — WebKit refuses to '
      + 'position an <rt>, so a bare one falls back inline beside its kanji (BUG-1487); got '
      + r.rtBareInUnits);
    assert.strictEqual(r.rtInsideUnits, 2,
      label + ': both readings still live inside their own unit; got ' + r.rtInsideUnits);
  }
}

// Case 6 — multi-kanji word, <rb> element bases (both prior bugs at once).
{
  const r = analyze(ruby([
    { tag: 'rb', content: '将' }, rt('しょう'),
    { tag: 'rb', content: '棋' }, rt('ぎ'),
  ]));
  assert.strictEqual(r.units, 2, 'multi-kanji <rb> bases: one .ruby-unit per base; got ' + r.units);
  assert.strictEqual(r.rtDirectlyUnderRuby, 0, 'multi-kanji <rb> bases: no <rt> left under <ruby>; got ' + r.rtDirectlyUnderRuby);
  assert.strictEqual(r.rtInsideUnits, 2, 'multi-kanji <rb> bases: each <rt> inside its own unit; got ' + r.rtInsideUnits);
}

console.log('popup_glossary_ruby_element_base_test.js: all assertions passed');
