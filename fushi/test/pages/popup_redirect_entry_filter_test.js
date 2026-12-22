// Redirect-only dictionary records should not occupy result cards. This executes
// the real popup.js grouping function against the shapes reported for LDOCE5 and
// OALD10, while protecting an ordinary definition that happens to use the word
// "redirect".
//
// Run: node fushi/test/pages/popup_redirect_entry_filter_test.js

const assert = require('assert');
const { loadPopup: loadHost, waitForRenderSettled } = require('./_popup_dom_host.js');
const {
  assertBuildersDelegate,
  exportedOutputs,
  loadGlossaryExporter,
} = require('./_popup_glossary_export_host.js');

function loadPopup() {
  return loadHost({
    exports: `
      isRedirect: function(glossary) { return isRedirectGlossary(glossary); },
      wrap: function(entry) { return createGlossarySectionWrapper(entry); },
    `,
  });
}

function structured(...content) {
  return { tag: 'div', content };
}

function glossary(dictionary, content, termTags = '', definitionTags = '') {
  return { dictionary, content, termTags, definitionTags };
}

(async function run() {
  const sb = loadPopup();
  const ldoceRedirect = glossary(
    'LDOCE5',
    structured(
      { tag: 'span', content: 'repair' },
      { tag: 'span', content: 'Redirected from repaired' },
    ),
  );
  const oaldRedirect = glossary(
    'OALD10',
    structured(
      { tag: 'span', content: 'repair' },
      { tag: 'span', content: 'redirect' },
    ),
    'non-lemma',
  );
  const oxfordDefinition = glossary(
    'Oxford Dictionary of English',
    structured({ tag: 'span', content: 'restore something damaged to good condition' }),
  );

  assert.strictEqual(sb.window.__test.isRedirect(ldoceRedirect), true,
    'the LDOCE "Redirected from ..." record must be recognized');
  assert.strictEqual(sb.window.__test.isRedirect(oaldRedirect), true,
    'the OALD non-lemma + redirect record must be recognized');
  assert.strictEqual(sb.window.__test.isRedirect(oxfordDefinition), false,
    'a real definition must remain visible');

  const out = sb.window.__test.wrap({
    expression: 'repaired',
    reading: '',
    glossaries: [ldoceRedirect, oaldRedirect, oxfordDefinition],
    frequencies: [],
    pitches: [],
  });
  assert.notStrictEqual(out, null, 'the surviving Oxford definition needs a wrapper');
  assert.deepStrictEqual(out.dictNames, ['Oxford Dictionary of English'],
    'redirect-only dictionaries must disappear from the grouped results');

  assert.strictEqual(
    sb.window.__test.isRedirect(glossary(
      'Technical English',
      'Use a 301 redirect to move traffic.',
    )),
    false,
    'definitions containing the word redirect must not be filtered',
  );
  assert.strictEqual(
    sb.window.__test.isRedirect(glossary('Technical English', 'redirect')),
    false,
    'a standalone word without redirect metadata must not be guessed away',
  );

  // BUG-2566: OALDPE10 real shapes (dumped from the user's dictionary). Every
  // phrasal-verb record starts with a self-redirect label and then carries the
  // definition as structured content; alias records carry the label alone.
  const oaldpeAliasOnly = glossary(
    'OALDPE10',
    [['give-up', ['Redirected from give up']]],
  );
  const oaldpePhrasalContent = [
    ['give up', ['Redirected from give up']],
    {
      type: 'structured-content',
      content: {
        tag: 'div',
        content: [
          { tag: 'div', content: 'give up' },
          {
            tag: 'ol',
            content: [
              { tag: 'li', content: [{ tag: 'span', content: 'to stop trying to do something' }] },
            ],
          },
        ],
      },
    },
  ];
  const oaldpePhrasal = glossary('OALDPE10', oaldpePhrasalContent, '', 'phrasal');
  // The popup bridge hands content over as a JSON string; same verdict.
  const oaldpePhrasalJson = glossary(
    'OALDPE10',
    JSON.stringify(oaldpePhrasalContent),
    '',
    'phrasal',
  );
  assert.strictEqual(sb.window.__test.isRedirect(oaldpeAliasOnly), true,
    'an OALDPE10 alias record (label only) is redirect-only');
  assert.strictEqual(sb.window.__test.isRedirect(oaldpePhrasal), false,
    'an OALDPE10 phrasal-verb record with a definition next to the label must stay');
  assert.strictEqual(sb.window.__test.isRedirect(oaldpePhrasalJson), false,
    'the JSON-string form of that record must stay too');
  const phrasalOut = sb.window.__test.wrap({
    expression: 'give up',
    reading: '',
    glossaries: [oaldpeAliasOnly, oaldpePhrasal, oxfordDefinition],
    frequencies: [],
    pitches: [],
  });
  assert.deepStrictEqual(phrasalOut.dictNames, ['OALDPE10', 'Oxford Dictionary of English'],
    'OALDPE10 keeps its card through the definition-bearing record');

  // Every other path that walks entry.glossaries applies the same predicate:
  // the mining fields, the favourite snapshot and the incremental update.
  const mixed = {
    expression: 'repaired', reading: '',
    glossaries: [ldoceRedirect, oxfordDefinition, oaldRedirect],
    frequencies: [], pitches: [],
  };
  const exporter = loadGlossaryExporter(mixed);
  assertBuildersDelegate(exporter);
  assert.deepStrictEqual(Object.keys(exporter.fields().singleGlossaries),
    ['Oxford Dictionary of English'],
    'mining must not export a field for a redirect-only dictionary');
  for (const { name, html } of exportedOutputs(exporter, 'Oxford Dictionary of English')) {
    assert.deepStrictEqual(
      [...html.matchAll(/<li data-dictionary="([^"]*)">/g)].map((m) => m[1]),
      ['Oxford Dictionary of English'],
      `${name} must drop redirect-only records; got ${html}`);
  }
  assert.strictEqual(exporter.favorite(),
    '【Oxford Dictionary of English】restore something damaged to good condition',
    'the favourite snapshot must drop redirect-only records');

  // Incremental update: a late batch adds a redirect and a real definition to
  // an entry that is already on screen; only the definition gets a card.
  const live = {
    expression: 'repaired', reading: '',
    glossaries: [oxfordDefinition], frequencies: [], pitches: [],
  };
  const page = loadHost({ window: { lookupEntries: [live] } });
  const container = page.document.createElement('div');
  container.id = 'entries-container';
  page.document.body.appendChild(container);
  const dictionariesOnScreen = () =>
    container.querySelectorAll('.glossary-group > [data-dictionary]')
      .map((node) => node.getAttribute('data-dictionary'));
  page.window.renderPopup();
  await waitForRenderSettled(page);
  assert.deepStrictEqual(dictionariesOnScreen(), ['Oxford Dictionary of English']);
  live.glossaries.push(ldoceRedirect, oaldRedirect, glossary('Collins', 'to mend'));
  page.window.updatePopupIncremental();
  assert.deepStrictEqual(dictionariesOnScreen(), ['Oxford Dictionary of English', 'Collins'],
    'an incremental update must not add a card for a redirect-only dictionary');

  console.log('popup_redirect_entry_filter_test.js: all assertions passed');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
