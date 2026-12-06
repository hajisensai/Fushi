// TODO-833 behavior test: when the hidden-dictionary filter (BUG-419) strips a
// term entry's only glossary, the entry must NOT render as a header-only shell
// card ("标题+频率徽章但正文空白"). The whole card is skipped.
//
// Root cause: buildEntryElement (popup.js) used to unconditionally append the
// entry header (+ frequency / pitch badges) and only *optionally* append the
// glossary. createGlossarySectionWrapper returns null when every dictionary for
// the entry is hidden (or it has no glossary), so the body vanished but the
// header + frequency shell stayed — an empty duplicate card. Same expression
// with two readings split into two cards, one of them this empty shell.
//
// Fix (TODO-833): buildEntryElement returns null when the glossary wrapper is
// null; renderPopup / updatePopupIncremental skip null cards and keep a
// _entryDomIndex map so the DOM `.entry` nodes (now sparse vs `entries`) stay
// aligned — otherwise an incremental load-more would pour entry A's definitions
// into entry B's card.
//
// This EXECUTES the real popup.js against a fake DOM rich enough to build the
// entry tree, run renderPopup / updatePopupIncremental, and count `.entry` cards.
// Reverting the fix turns these red.
//
// Run: node fushi/test/pages/popup_empty_entry_card_test.js
// (also driven from popup_empty_entry_card_test.dart inside `flutter test`).

const assert = require('assert');
const { loadPopup, waitForRenderSettled } = require('./_popup_dom_host.js');

const EXPORTS = `
  build: function(entry, idx) { return buildEntryElement(entry, idx); },
  wrap: function(entry) { return entryGlossaryWrapperOrNull(entry); },
`;

function gloss(dictionary) {
  return { dictionary: dictionary, content: '"def"', definitionTags: '', termTags: '' };
}

// entry with the given dictionary names; reading defaults differ so callers can
// model "same expression, two readings".
function entry(dictNames, opts) {
  const o = opts || {};
  return {
    expression: o.expression || '猫',
    reading: o.reading || 'ねこ',
    glossaries: dictNames.map(gloss),
    frequencies: o.frequencies || [],
    pitches: o.pitches || [],
  };
}

function hasClass(node, cls) {
  if (!node) return false;
  if (node.classList && node.classList.contains(cls)) return true;
  const cn = typeof node.className === 'string' ? node.className : '';
  return cn.split(/\s+/).indexOf(cls) >= 0;
}

function countEntryCards(sb) {
  const container = sb.document.getElementById('entries-container');
  return container.querySelectorAll(':scope > .entry').length;
}

function setupContainer(sb) {
  const container = sb.document.createElement('div');
  container.id = 'entries-container';
  sb.document.body.appendChild(container);
  return container;
}

(async function run() {
  // Test 1: two entries, same expression different reading. entry0 has no glossary
  // left (+ has a frequency badge; dictionary visibility is filtered host-side,
  // popup.js only sees what survived), entry1 is normal → only ONE .entry card, and
  // no leading/dangling <hr>.
  {
    const sb = loadPopup({ exports: EXPORTS });
    setupContainer(sb);
    sb.window.lookupEntries = [
      entry([], { reading: 'おおかた', frequencies: [{ dictionary: 'JPDBv2', frequencies: [{ value: '15199' }] }] }),
      entry(['Meikyo'], { reading: 'おおがた' }),
    ];
    sb.window.renderPopup();
    await waitForRenderSettled(sb);
    assert.strictEqual(countEntryCards(sb), 1,
      'an entry without any glossary must not render a shell card; expected 1 card, got '
        + countEntryCards(sb));
    // No <hr> should precede the single surviving card (it became the first card).
    const container = sb.document.getElementById('entries-container');
    const hrCount = container.children.filter(c => c.tagName === 'HR').length;
    assert.strictEqual(hrCount, 0,
      'no separator hr should remain when one of two entries is skipped; got ' + hrCount);
  }

  // Test 2: single normal entry → exactly one card (no regression).
  {
    const sb = loadPopup({ exports: EXPORTS });
    setupContainer(sb);
    sb.window.lookupEntries = [entry(['JMdict'])];
    sb.window.renderPopup();
    await waitForRenderSettled(sb);
    assert.strictEqual(countEntryCards(sb), 1,
      'a normal single entry must render one card; got ' + countEntryCards(sb));
  }

  // Test 3: kanji-only result (no term entries) → kanji card path unaffected
  // (buildEntryElement is never reached). Assert buildEntryElement isn't what
  // gates kanji and that a normal kanji card still produces a kanji-card-section.
  {
    const sb = loadPopup({ exports: EXPORTS });
    setupContainer(sb);
    sb.window.lookupEntries = [];
    sb.window.kanjiResults = [{ character: '猫', onyomi: 'ビョウ', kunyomi: 'ねこ', meanings: ['cat'] }];
    sb.window.renderPopup();
    await waitForRenderSettled(sb);
    const container = sb.document.getElementById('entries-container');
    const kanjiSections = container.children.filter(c => hasClass(c, 'kanji-card-section'));
    assert.strictEqual(kanjiSections.length, 1,
      'kanji-only result must still render its kanji card; got ' + kanjiSections.length);
    assert.strictEqual(countEntryCards(sb), 0,
      'kanji-only result has no term cards; got ' + countEntryCards(sb));
  }

  // Test 4: entry has visible glossary AND frequencies → the freq badge still
  // shows (must NOT degrade into "has freq, keep the shell"). The card renders
  // and contains a frequency section.
  {
    const sb = loadPopup({ exports: EXPORTS });
    const card = sb.window.__test.build(
      entry(['JMdict'], { frequencies: [{ dictionary: 'JPDBv2', frequencies: [{ value: '15199' }] }] }), 0);
    assert.notStrictEqual(card, null, 'an entry with a visible glossary must render');
    // 10-09 起频率 / 音调挪进词头右侧的 .entry-header-meta 列，不再是卡片直接子节点；
    // 按子树找。
    const hasFreqDeep = (node) => !!node && (hasClass(node, 'frequency-section') ||
      (node.children || []).some(hasFreqDeep));
    const hasFreq = hasFreqDeep(card);
    assert.ok(hasFreq, 'a visible entry with frequencies must keep its frequency section');
  }

  // Test 4b: pure predicate — an entry with no glossary yields a
  // null card (the skip judgement is exactly "glossaryWrapper === null").
  {
    const sb = loadPopup({ exports: EXPORTS });
    const card = sb.window.__test.build(entry([]), 0);
    assert.strictEqual(card, null,
      'an entry without any glossary must produce no card (return null)');
    assert.strictEqual(sb.window.__test.wrap(entry([])), null,
      'entryGlossaryWrapperOrNull must be null when the entry has no glossary');
  }

  // Test 5 (incremental alignment, the highest-risk path): three entries rendered
  // where the MIDDLE one is skipped (no glossary). A load-more then attaches a new
  // glossary to the LAST entry. The new definition must land in the LAST card, not
  // be mis-indexed into another card. With the bug (raw existingEntries[idx]) the
  // skipped middle shifts indices and the wrong card gets the definition.
  {
    const sb = loadPopup({ exports: EXPORTS });
    setupContainer(sb);
    const e0 = entry(['JMdict'], { reading: 'a' });
    const e1 = entry([], { reading: 'b' }); // skipped (no glossary at all)
    const e2 = entry(['Daijirin'], { reading: 'c' });
    sb.window.lookupEntries = [e0, e1, e2];
    sb.window.renderPopup();
    await waitForRenderSettled(sb);
    assert.strictEqual(countEntryCards(sb), 2,
      'two visible entries (middle skipped) → 2 cards; got ' + countEntryCards(sb));

    // Now a load attaches a SECOND dictionary's glossary to e2 (the last entry).
    e2.glossaries = [gloss('Daijirin'), gloss('Kojien')];
    sb.window.updatePopupIncremental();

    const container = sb.document.getElementById('entries-container');
    const cards = container.querySelectorAll(':scope > .entry');
    assert.strictEqual(cards.length, 2, 'still 2 cards after incremental; got ' + cards.length);
    // The e2 card is the SECOND visible card. Its glossary body must now hold both
    // dictionaries. The e0 card (first) must still hold exactly one.
    const dictNamesIn = (cardEl) => {
      const body = cardEl.querySelector('.glossary-section .category-body');
      if (!body) return [];
      return body.querySelectorAll(':scope > .glossary-group > [data-dictionary]')
        .map(d => d.getAttribute('data-dictionary'));
    };
    const e0Dicts = dictNamesIn(cards[0]);
    const e2Dicts = dictNamesIn(cards[1]);
    assert.deepStrictEqual(e0Dicts.sort(), ['JMdict'],
      'e0 card must keep exactly its own dictionary; got ' + JSON.stringify(e0Dicts));
    assert.deepStrictEqual(e2Dicts.sort(), ['Daijirin', 'Kojien'],
      'the new glossary must land in the e2 card (alignment via _entryDomIndex); got '
        + JSON.stringify(e2Dicts));
  }

  console.log('popup_empty_entry_card_test.js: all assertions passed');
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
