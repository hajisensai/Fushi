// TODO-948/952 characterization harness for fushiSelection.getSentenceContext.
//
// PURPOSE: This test does NOT change getSentenceContext behaviour. It EXECUTES
// the real JS (extracted verbatim from reader_selection_scripts.dart) against a
// minimal fake DOM and RECORDS what getSentenceContext returns for boundary DOM
// shapes the user's "card has no sentence" report blamed:
//   (1) plain text with NO <p> wrapper and NO sentence delimiter,
//   (2) <p> present but NO sentence-ending punctuation at all,
//   (3) a sentence split ACROSS sibling text nodes (cross-node assembly),
//   (4) a truly empty (whitespace-only) container.
// It asserts the ACTUAL current return so we can state, with evidence, whether
// "content -> empty sentence" is a real failure mode. CONCLUSION (recorded by
// the assertions below): a NON-EMPTY container never yields an empty sentence
// (the extractor falls back to the whole container text); ONLY a whitespace-only
// container returns an empty sentence. So "card has no sentence" is NOT caused
// by missing <p> / missing punctuation per se -- it is caused either by a
// genuinely empty selection container or by an unmapped Anki {sentence} field
// (the other diagnostic the mining path now surfaces).
//
// Run: node fushi/test/reader/reader_get_sentence_context_boundary_test.js
// (also driven from the matching .dart so it runs inside `flutter test`).

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

// --- Extract the verbatim fushiSelection source from the Dart raw string. ---
const { engineFile } = require('../helpers/reader_engine_js.cjs');
const jsSource = engineFile('selection');
assert.ok(
  jsSource.includes('getSentenceContext: function'),
  'extracted source must contain getSentenceContext',
);

// --- Minimal fake DOM. ---------------------------------------------------
// A tree of TEXT/ELEMENT nodes. The TreeWalker we implement (SHOW_TEXT)
// iterates the text nodes in document order; furigana (rt/rp) nodes are
// REJECTED exactly like the real walker via acceptNode. closest() climbs the
// parent chain matching the tag/class selectors the reader actually queries
// (p, .glossary-content, .cue, rt, rp, ruby).
const NodeFilter = {
  SHOW_TEXT: 4,
  FILTER_ACCEPT: 1,
  FILTER_REJECT: 2,
  FILTER_SKIP: 3,
};
const Node = { ELEMENT_NODE: 1, TEXT_NODE: 3 };

function makeElement(tag, opts) {
  opts = opts || {};
  return {
    nodeType: Node.ELEMENT_NODE,
    tagName: tag.toUpperCase(),
    className: opts.className || '',
    attrs: opts.attrs || {},
    parentElement: null,
    childNodes: [],
    // Real DOM elements expose textContent (concatenation of descendant text);
    // fix 3's empty-after-trim fallback reads container.textContent.
    get textContent() {
      let out = '';
      (function collect(n) {
        for (const c of n.childNodes || []) {
          if (c.nodeType === Node.TEXT_NODE) out += c.textContent;
          else collect(c);
        }
      })(this);
      return out;
    },
    closest(selector) {
      const parts = selector.split(',').map((s) => s.trim());
      let cur = this;
      while (cur) {
        for (const part of parts) {
          if (part.startsWith('[') && part.endsWith(']')) {
            if (Object.prototype.hasOwnProperty.call(cur.attrs || {}, part.slice(1, -1))) {
              return cur;
            }
          } else if (part.startsWith('.')) {
            const cls = part.slice(1);
            if ((cur.className || '').split(/\s+/).includes(cls)) return cur;
          } else if (
            cur.tagName &&
            cur.tagName.toLowerCase() === part.toLowerCase()
          ) {
            return cur;
          }
        }
        cur = cur.parentElement;
      }
      return null;
    },
  };
}

function makeText(content, parent) {
  const t = {
    nodeType: Node.TEXT_NODE,
    textContent: content,
    // Real DOM text nodes expose nodeValue; createWalker's whitespace-only
    // filter (TODO-956) reads it, so the fake must mirror it for fidelity.
    nodeValue: content,
    parentElement: parent,
  };
  if (parent) parent.childNodes.push(t);
  return t;
}

function buildDocument(container) {
  return {
    body: container,
    createTreeWalker(root, whatToShow, filter) {
      const all = [];
      (function walk(n) {
        for (const c of n.childNodes || []) {
          if (c.nodeType === Node.TEXT_NODE) all.push(c);
          else walk(c);
        }
      })(root);
      const accepted = all.filter(
        (n) => filter.acceptNode(n) === NodeFilter.FILTER_ACCEPT,
      );
      let idx = -1;
      const walker = {
        currentNode: root,
        nextNode() {
          let start = accepted.indexOf(this.currentNode);
          if (start < 0) start = idx;
          idx = start + 1;
          this.currentNode = idx < accepted.length ? accepted[idx] : null;
          return this.currentNode;
        },
        previousNode() {
          let start = accepted.indexOf(this.currentNode);
          if (start < 0) start = idx;
          idx = start - 1;
          this.currentNode = idx >= 0 ? accepted[idx] : null;
          return this.currentNode;
        },
      };
      return walker;
    },
  };
}

function loadFushiSelection(document) {
  const windowObj = { scanNonJapaneseText: true };
  const sandbox = { window: windowObj, document, Node, NodeFilter, Math, console };
  vm.createContext(sandbox);
  vm.runInContext(jsSource, sandbox, { filename: 'fushi-selection.js' });
  assert.ok(windowObj.fushiSelection, 'window.fushiSelection must be defined');
  return windowObj.fushiSelection;
}

function record(label, value) {
  console.log('CHAR-RESULT ' + label + ' :: ' + JSON.stringify(value));
}

// A lookup on the middle particle must retain source readings on both sides,
// with offsets measured against the trimmed sentence, not the lookup window.
(function wholeSentenceRuby() {
  const p = makeElement('p');
  function addRuby(word, reading) {
    const ruby = makeElement('ruby');
    ruby.parentElement = p;
    p.childNodes.push(ruby);
    const base = makeText(word, ruby);
    const rt = makeElement('rt');
    rt.parentElement = ruby;
    makeText(reading, rt);
    ruby.childNodes.push(rt);
    ruby.firstChild = base;
    base.nextSibling = rt;
  }
  makeText('先。  📖', p);
  addRuby('本', 'ほん');
  const middle = makeText('を', p);
  addRuby('読', 'よ');
  makeText('む。後。', p);
  const sel = loadFushiSelection(buildDocument(p));
  const ctx = sel.getSentenceContext(middle, 0);
  assert.strictEqual(ctx.sentence, '📖本を読む。');
  const readings = sel.sentenceRubyReadings(ctx, ctx.sentence);
  assert.deepStrictEqual(JSON.parse(JSON.stringify(readings)), [
    {s: 2, e: 3, r: 'ほん'}, {s: 4, e: 5, r: 'よ'},
  ]);
  assert.strictEqual(sel.sentenceRubyReadings(ctx, '編集後').length, 0);
})();

let passed = 0;

// CASE 1: bare <div> (NOT a paragraph), one text node, NO delimiter.
// findParagraph() -> null -> container falls back to document.body (the div).
// EXPECTED (current behaviour): whole text returned, offset 0 (NOT empty).
(function case1() {
  const div = makeElement('div');
  makeText('これはテスト', div);
  const document = buildDocument(div);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(div.childNodes[0], 2);
  record('case1_no_p_no_delim', {
    sentence: ctx.sentence,
    offset: ctx.sentenceOffset,
  });
  assert.strictEqual(
    ctx.sentence,
    'これはテスト',
    'CASE1: no-<p>/no-delim falls back to the WHOLE container text (not empty)',
  );
  // Characterization: with no preceding delimiter the sentence starts at the
  // container head, so sentenceOffset == the caret startOffset (2) -- NOT 0.
  assert.strictEqual(ctx.sentenceOffset, 2, 'CASE1 offset == caret startOffset');
  passed++;
})();

// CASE 2: <p> present but NO ending punctuation.
(function case2() {
  const p = makeElement('p');
  makeText('吾輩は猫である', p);
  const document = buildDocument(p);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(p.childNodes[0], 3);
  record('case2_p_no_delim', {
    sentence: ctx.sentence,
    offset: ctx.sentenceOffset,
  });
  assert.strictEqual(
    ctx.sentence,
    '吾輩は猫である',
    'CASE2: <p> with no delimiter returns the full paragraph text (not empty)',
  );
  passed++;
})();

// CASE 3: sentence split across sibling text nodes, delimiter only at the end.
(function case3() {
  const p = makeElement('p');
  makeText('前半', p);
  makeText('後半。', p);
  const document = buildDocument(p);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(p.childNodes[1], 1);
  record('case3_cross_node', {
    sentence: ctx.sentence,
    offset: ctx.sentenceOffset,
  });
  assert.strictEqual(
    ctx.sentence,
    '前半後半。',
    'CASE3: sentence must assemble across sibling text nodes',
  );
  passed++;
})();

// CASE 4: truly empty (whitespace-only) container -> the ONLY empty-sentence path.
(function case4() {
  const p = makeElement('p');
  makeText('   ', p);
  const document = buildDocument(p);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(p.childNodes[0], 1);
  record('case4_whitespace_only', {
    sentence: ctx.sentence,
    offset: ctx.sentenceOffset,
  });
  assert.strictEqual(
    ctx.sentence,
    '',
    'CASE4: whitespace-only container is the real path that yields an EMPTY sentence',
  );
  passed++;
})();

// === TODO-956 regression cases (diverge pre/post block-bounded walk). ===
// Each builds a multi-block <body> tree. BEFORE the fix findParagraph() returns
// null for non-<p> blocks, so the walk falls back to document.body and crosses
// SIBLING blocks (and inter-block whitespace/newline nodes, where '\n' is a
// sentence delimiter). AFTER the fix the walk is bounded to the word's own
// block, so it returns exactly that block's sentence.

// CASE 5: word in <h2>, with a PRECEDING sibling block that has NO trailing
// delimiter. BEFORE: the "before" walk leaves the heading, crosses the inter-
// block whitespace + the previous <div>'s text, merging it into the heading
// "sentence". AFTER: bounded to <h2> -> just the heading.
(function case5_h2_crossblock() {
  const body = makeElement('body');
  const prev = makeElement('div');
  prev.parentElement = body;
  body.childNodes.push(prev);
  makeText('前の段落に句点なし', prev); // NO delimiter -> walk would keep going back
  makeText('\n  ', body);              // inter-block whitespace
  const h2 = makeElement('h2');
  h2.parentElement = body;
  body.childNodes.push(h2);
  const heading = makeText('見出し', h2);

  const document = buildDocument(body);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(heading, 1);
  record('case5_h2', { sentence: ctx.sentence, offset: ctx.sentenceOffset });
  assert.strictEqual(
    ctx.sentence,
    '見出し',
    'CASE5: <h2> word must NOT absorb the previous sibling block text',
  );
  passed++;
})();

// CASE 6: word in <li>, with a FOLLOWING sibling <li> that begins the same way.
// BEFORE: with no delimiter in the first item, the "after" walk crosses the
// inter-item whitespace into the next <li>, merging both items. AFTER: bounded
// to the first <li>.
(function case6_li_crossblock() {
  const ul = makeElement('ul');
  const li1 = makeElement('li');
  li1.parentElement = ul;
  ul.childNodes.push(li1);
  const item = makeText('一つ目の項目', li1); // no delimiter
  makeText('\n', ul);
  const li2 = makeElement('li');
  li2.parentElement = ul;
  ul.childNodes.push(li2);
  makeText('二つ目の項目', li2);

  const document = buildDocument(ul);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(item, 1);
  record('case6_li', { sentence: ctx.sentence, offset: ctx.sentenceOffset });
  assert.strictEqual(
    ctx.sentence,
    '一つ目の項目',
    'CASE6: <li> word must NOT absorb the following sibling <li> text',
  );
  passed++;
})();

// CASE 7: word in a <div> whose block holds visible text, but the selection is
// at offset 0 and the ONLY preceding node in body is a whitespace/newline node.
// BEFORE: findParagraph null -> body; the walk's "before" pass steps onto the
// whitespace node, and because '\n' counts as a delimiter the assembled sentence
// can collapse depending on layout. AFTER: createWalker REJECTs the whitespace
// node and the block bounds the walk, so the real sentence is returned and is
// never whitespace.
(function case7_div_leading_ws() {
  const body = makeElement('body');
  makeText('\n   \n', body); // leading inter-block whitespace/newline node
  const block = makeElement('div');
  block.parentElement = body;
  body.childNodes.push(block);
  const word = makeText('走れメロス。', block);

  const document = buildDocument(body);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(word, 0);
  record('case7_div_ws', { sentence: ctx.sentence, offset: ctx.sentenceOffset });
  assert.ok(
    ctx.sentence.trim().length > 0,
    'CASE7: visible word must never yield a whitespace/empty sentence',
  );
  assert.strictEqual(
    ctx.sentence,
    '走れメロス。',
    'CASE7: selection adjacent to whitespace nodes returns the real sentence',
  );
  passed++;
})();

// CASE 8 (regression): clean multi-sentence <p> still returns EXACTLY the one
// sentence containing the word -- unchanged by the block-bound / whitespace-skip
// fixes.
(function case8_multi_sentence_p() {
  const p = makeElement('p');
  const text = makeText('前の文。これが対象の文。次の文。', p);
  const document = buildDocument(p);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(text, 7);
  record('case8_multi_p', { sentence: ctx.sentence, offset: ctx.sentenceOffset });
  assert.strictEqual(
    ctx.sentence,
    'これが対象の文。',
    'CASE8: clean multi-sentence <p> returns exactly the containing sentence',
  );
  passed++;
})();

// CASE 9: export path (firstTextNode). The native-selection export resolves an
// ELEMENT start container down to its first text node. BEFORE the fix
// firstTextNode accepted ANY node with textContent.length > 0 -- including a
// leading whitespace/newline node -- so the export anchored on "\n   " and the
// sentence walk produced whitespace -> trim() => '' (the empty {sentence}). AFTER
// the fix it skips whitespace-only nodes and anchors on the visible word.
(function case9_firstTextNode_skips_ws() {
  const div = makeElement('div');
  const ws = makeText('\n   ', div);     // leading whitespace-only text node
  const word = makeText('本文です。', div); // the real visible word/sentence

  const document = buildDocument(div);
  const sel = loadFushiSelection(document);

  // Direct contract: firstTextNode(<div>) must skip the whitespace node.
  const first = sel.firstTextNode(div);
  record('case9_firstTextNode', {
    picked: first ? first.node.textContent : null,
  });
  assert.ok(first, 'CASE9: firstTextNode must resolve a node');
  assert.strictEqual(
    first.node,
    word,
    'CASE9: firstTextNode must skip the whitespace-only node and pick the word',
  );

  // End-to-end: the sentence resolved from that node is the real, non-empty one.
  const ctx = sel.getSentenceContext(first.node, first.offset);
  record('case9_sentence', { sentence: ctx.sentence });
  assert.strictEqual(
    ctx.sentence,
    '本文です。',
    'CASE9: export-path sentence is the real text, never whitespace/empty',
  );
  void ws;
  passed++;
})();

// CASE 10: empty-after-trim guard (TODO-956 fix 3). The caret lands right after
// a sentence delimiter, and the only text that follows in the walk is a
// whitespace-only node, so the assembled raw sentence trims to ''. BEFORE: the
// extractor returns '' even though the block has visible text. AFTER: it falls
// back to the block's own visible textContent, honoring the contract that a
// visible word in visible text yields a non-empty sentence.
(function case10_empty_after_trim_fallback() {
  const div = makeElement('div');
  // "文。" then a trailing whitespace node. Caret at offset 2 (just AFTER "。").
  const head = makeText('文。', div);
  makeText('   ', div); // whitespace-only trailing node
  const document = buildDocument(div);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(head, 2);
  record('case10_empty_trim', { sentence: ctx.sentence, offset: ctx.sentenceOffset });
  assert.ok(
    ctx.sentence.trim().length > 0,
    'CASE10: visible block must not yield an empty sentence after the delimiter',
  );
  assert.strictEqual(
    ctx.sentence,
    '文。',
    'CASE10: empty-after-trim falls back to the block textContent',
  );
  passed++;
})();

// CASE 11 (BUG-2196): a source-code hard wrap inside one <p>. This is the
// user's actual report: the EPUB text node is
//   "...shepherds abiding in the field,\n keeping watch over their flock..."
// BEFORE the fix '\n' was a sentenceDelimiter, so looking up any word in the
// first half returned the half sentence "shepherds abiding in the field,"
// (comma-terminated -- exactly what the user's screenshot shows), and the
// per-sentence audio range cut from it missed the rest of the line.
// AFTER: the whole line up to the real '.' is one sentence, and the newline
// itself is normalised to a space (EQUAL LENGTH, so offsets never shift).
(function case11_hard_wrap_is_not_a_sentence_boundary() {
  const p = makeElement('p');
  const text = makeText(
    'And there were in the same country shepherds abiding in the field,'
      + '\n keeping watch over their flock by night.',
    p,
  );
  const document = buildDocument(p);
  const sel = loadFushiSelection(document);
  // Caret on 'abiding' (before the wrap) and on 'watch' (after it) must
  // both yield the SAME full sentence.
  const onAbiding = sel.getSentenceContext(text, 55);
  const onWatch = sel.getSentenceContext(text, 76);
  record('case11_before_wrap', { sentence: onAbiding.sentence });
  record('case11_after_wrap', { sentence: onWatch.sentence });
  assert.ok(
    onAbiding.sentence.indexOf('keeping watch') >= 0,
    'CASE11: a hard wrap must not end the sentence (the audio range cut '
      + 'from a half sentence is what dropped the spoken words)',
  );
  assert.strictEqual(
    onAbiding.sentence,
    onWatch.sentence,
    'CASE11: both halves of a wrapped line belong to one sentence',
  );
  assert.ok(
    onAbiding.sentence.indexOf('\n') < 0,
    'CASE11: the newline must be normalised away, not shipped into {sentence}',
  );
  assert.ok(
    onAbiding.sentence.indexOf('field,  keeping') >= 0,
    'CASE11: normalisation is an EQUAL-LENGTH swap to a space, so offsets '
      + 'stay valid. TWO spaces here is the proof: the newline became one '
      + 'space and the original space is still there. A collapsing replace '
      + 'would leave one space and shift every later offset, breaking the '
      + 'normOffset/normLength fed to miningSentenceAudioRange.',
  );
  passed++;
})();

// CASE 12 (BUG-3630): the user's sentence, with the ruby on 書 that sits right
// before the place the VN screen split cut it. On a whole-chapter DOM (paginated
// / continuous) the walk crosses the <ruby> and skips its <rt>, so the sentence
// starts at the quote, never at 「き」, and the offset still points at the word.
(function case12_ruby_inside_sentence() {
  const p = makeElement('p');
  makeText('「作中の探偵役が、素人のミステリ', p);
  const ruby = makeElement('ruby');
  ruby.parentElement = p;
  p.childNodes.push(ruby);
  makeText('書', ruby);
  const rt = makeElement('rt');
  rt.parentElement = ruby;
  ruby.childNodes.push(rt);
  makeText('か', rt);
  const tail = makeText('きと同じ思考なのをひけらかされるのだからな」', p);
  const document = buildDocument(p);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(tail, tail.textContent.indexOf('ひけらか'));
  record('case12_ruby_inside_sentence', {
    sentence: ctx.sentence,
    offset: ctx.sentenceOffset,
  });
  assert.strictEqual(
    ctx.sentence,
    '「作中の探偵役が、素人のミステリ書きと同じ思考なのをひけらかされるのだからな」',
    'CASE12: the walk crosses the ruby base and drops its reading',
  );
  assert.strictEqual(
    ctx.sentence.substring(ctx.sentenceOffset).indexOf('ひけらか'),
    0,
    'CASE12: sentenceOffset points at the looked-up word in the full sentence',
  );
  passed++;
})();

// Builds the DOM `CuesToEpub` emits for a subtitle-synthesised book: one <p>
// per run of cues (gap < 2 s), one [data-cue-id] span per cue, with the
// indentation whitespace text nodes between spans that the generator writes.
function cueParagraph(texts) {
  const p = makeElement('p');
  const nodes = [];
  texts.forEach(function(text, i) {
    makeText('\n    ', p);
    const span = makeElement('span', { attrs: { 'data-cue-id': String(i) } });
    span.parentElement = p;
    p.childNodes.push(span);
    nodes.push(makeText(text, span));
  });
  makeText('\n  ', p);
  return { p: p, nodes: nodes };
}

// CASE 13 (BUG feedback fvrYPia3kW): an ASR transcript with NO punctuation at
// all. BEFORE: the walk only stops at delimiters / the <p> edge, so the card
// sentence was the whole paragraph (every cue). AFTER: the boundary between two
// unpunctuated cues is a sentence boundary -> the sentence is exactly the cue.
(function case13_unpunctuated_asr_cues_split_on_cue_boundary() {
  const built = cueParagraph([
    'きょうはいいてんきですね',
    'さんぽにいきましょうか',
    'そうしましょう',
  ]);
  const document = buildDocument(built.p);
  const sel = loadFushiSelection(document);
  const ctx = sel.getSentenceContext(built.nodes[1], 3);
  record('case13_unpunctuated_cues', {
    sentence: ctx.sentence,
    offset: ctx.sentenceOffset,
  });
  assert.strictEqual(
    ctx.sentence,
    'さんぽにいきましょうか',
    'CASE13: an unpunctuated transcript must not turn the whole paragraph into one sentence',
  );
  assert.strictEqual(ctx.sentenceOffset, 3, 'CASE13 offset is relative to the cue');
  assert.strictEqual(ctx.sStartNode, built.nodes[1], 'CASE13 starts at the cue');
  assert.strictEqual(ctx.sEndNode, built.nodes[1], 'CASE13 ends at the cue');
  passed++;
})();

// CASE 14: punctuated transcript whose sentence was split across two cues by a
// pause ("今日は天気が" | "いいですね。"). One side of that boundary has a
// delimiter, so it is NOT a sentence boundary: the sentence still spans both
// cues and stops at the previous cue's 。 -- punctuated books are unchanged.
(function case14_punctuated_sentence_across_cues_unchanged() {
  const built = cueParagraph(['前の文です。', '今日は天気が', 'いいですね。', '次の文。']);
  const document = buildDocument(built.p);
  const sel = loadFushiSelection(document);
  const fromFirstHalf = sel.getSentenceContext(built.nodes[1], 1);
  const fromSecondHalf = sel.getSentenceContext(built.nodes[2], 2);
  record('case14_split_sentence', {
    first: fromFirstHalf.sentence,
    second: fromSecondHalf.sentence,
  });
  assert.strictEqual(fromFirstHalf.sentence, '今日は天気がいいですね。');
  assert.strictEqual(fromSecondHalf.sentence, '今日は天気がいいですね。');
  passed++;
})();

// CASE 15（反馈 -0EmSzVTaa）：英文句点夹在 NO.11 / 3.5 / U.S.A 中间不是句末；后面是空白、
// 中日文或大写新句时仍是句末。
(function case15_period_inside_token_is_not_a_sentence_end() {
  const sel = loadFushiSelection(buildDocument(makeElement('p')));
  const sentenceAt = (text, offset) => {
    const p = makeElement('p');
    const node = makeText(text, p);
    return loadFushiSelection(buildDocument(p)).getSentenceContext(node, offset).sentence;
  };
  assert.strictEqual(sentenceAt('前。これはNO.11の部屋だ。次。', 4), 'これはNO.11の部屋だ。');
  assert.strictEqual(sentenceAt('It costs 3.5 dollars. Next one.', 14), 'It costs 3.5 dollars.');
  assert.strictEqual(sentenceAt('In the U.S.A. today. Next.', 3), 'In the U.S.A.');
  assert.strictEqual(sentenceAt('He left.Then she came.', 2), 'He left.');
  assert.strictEqual(sentenceAt('終わり.次の文。', 1), '終わり.');
  assert.strictEqual(sel.isSentenceDelimiterAt('end.', 3), true);
  passed++;
})();

console.log('passed ' + passed + ' cases');
console.log('all assertions passed');
