import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_lyrics_caret_scripts.dart';

import '../helpers/reader_engine_sources.dart';

void main() {
  test(
    'continuous caret viewport stays in client coordinates after scrolling',
    () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'fushi-caret-viewport-',
      );
      final File payload = File('${temp.path}/caret.json')
        ..writeAsStringSync(
          jsonEncode(<String, String>{'caret': readerEngineFile('caret')}),
        );
      late final ProcessResult result;
      try {
        result = Process.runSync(
          'node',
          <String>['-e', _runner, payload.path],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
      } finally {
        temp.deleteSync(recursive: true);
      }
      expect(
        result.exitCode,
        0,
        reason:
            'caret viewport behavior failed:\n'
            'stdout=${result.stdout}\nstderr=${result.stderr}',
      );
      expect(result.stdout.toString().trim(), 'OK');
    },
  );

  test(
    'Devanagari grapheme-cluster stepping works with Intl.Segmenter and fallback',
    () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'fushi-caret-grapheme-',
      );
      final File payload = File('${temp.path}/caret.json')
        ..writeAsStringSync(
          jsonEncode(<String, String>{
            'caret': readerEngineFile('caret'),
            'lyrics': ReaderLyricsCaretScripts.source(),
          }),
        );
      late final ProcessResult result;
      try {
        result = Process.runSync(
          'node',
          <String>['-e', _graphemeRunner, payload.path],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
      } finally {
        temp.deleteSync(recursive: true);
      }
      expect(
        result.exitCode,
        0,
        reason:
            'caret Devanagari grapheme behavior failed:\n'
            'stdout=${result.stdout}\nstderr=${result.stderr}',
      );
      expect(result.stdout.toString().trim(), 'OK');
    },
  );
}

const String _runner = r'''
const fs = require('fs');
const source = JSON.parse(fs.readFileSync(process.argv[1], 'utf8')).caret;
function assert(value, message) { if (!value) throw new Error(message); }
const marker = 'window.fushiCaret = {';
const start = source.indexOf(marker);
const brace = source.indexOf('{', start);
const end = source.indexOf('\n};', brace);
assert(start >= 0 && end > brace, 'fushiCaret object missing');
const literal = source.slice(brace, end + 2);

function instantiate({paged, vertical, bodyLeft, bodyTop}) {
  const root = {};
  const body = {
    clientWidth: 375,
    clientHeight: 2400,
    getBoundingClientRect: () => ({
      left: bodyLeft, top: bodyTop,
      right: bodyLeft + 375, bottom: bodyTop + 2400,
      width: 375, height: 2400
    })
  };
  const document = {documentElement: root, body};
  // The caret asks the reader through its host contract (core.js): whether a
  // step past the page edge turns the page (the mode strategy's
  // caretPagesAtEdge) and the writing mode (isVertical). The stub implements
  // exactly that contract; a caret that probes reader internals instead
  // throws here.
  const window = {
    innerWidth: 0,
    innerHeight: 0,
    fushiReader: {
      caretPagesAtEdge: () => paged,
      isVertical: () => vertical,
    },
  };
  const getComputedStyle = element => element === root
    ? {getPropertyValue: name => name === '--page-width' ? '375px' :
        (name === '--reader-viewport-height' ? '667px' : '')}
    : {writingMode: vertical ? 'vertical-rl' : 'horizontal-tb'};
  const factory = new Function(
    'window', 'document', 'getComputedStyle',
    'window.fushiCaret = ' + literal + '; return window.fushiCaret;'
  );
  return factory(window, document, getComputedStyle);
}

// Continuous mode scrolls documentElement; body is content and its border box
// moves to -scrollY. Character rects stay in client coordinates.
const continuous = instantiate({
  paged: false, vertical: false, bodyLeft: 0, bodyTop: -1600
});
const visible = {left: 20, top: 100, right: 40, bottom: 120, width: 20, height: 20};
assert(continuous._inViewport(visible),
  'continuous viewport was incorrectly anchored to scrolled body.top');

// Paged vertical-rl uses the body's negative horizontal page frame.
const pagedVertical = instantiate({
  paged: true, vertical: true, bodyLeft: -375, bodyTop: 0
});
const pageGlyph = {left: -350, top: 100, right: -330, bottom: 120, width: 20, height: 20};
assert(pagedVertical._inViewport(pageGlyph),
  'paged vertical body frame must keep its negative horizontal anchor');

process.stdout.write('OK');
''';

const String _graphemeRunner = r'''
const fs = require('fs');
const data = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
function assert(value, message) { if (!value) throw new Error(message); }
function assertEq(a, b, message) {
  const ja = JSON.stringify(a), jb = JSON.stringify(b);
  if (ja !== jb) throw new Error(`${message}: got ${ja}, want ${jb}`);
}

function extractLiteral(src, marker) {
  const start = src.indexOf(marker);
  const brace = src.indexOf('{', start);
  const end = src.indexOf('\n};', brace);
  assert(start >= 0 && end > brace, `${marker} missing`);
  return src.slice(brace, end + 2);
}

const caretLiteral = extractLiteral(data.caret, 'window.fushiCaret = {');
const lyricsLiteral = extractLiteral(data.lyrics, 'window.fushiLyricsCaret = {');

// Verify byte-for-byte parity of shared grapheme helpers between caret.js and
// reader_lyrics_caret_scripts.dart.
for (const name of [
  '_segmentsOf:', '_initSegmenter:', '_cpStep:', '_isTrailSurrogate:',
  '_prevCpIndex:', '_isDevaConsonant:', '_isCombiningMark:',
  '_isClusterExtender:', '_isDevaConjunctExtend:', '_devaLinkBefore:',
  '_canMergeDevaAt:', '_fallbackStepBack:', '_fallbackClusterStart:',
  '_fallbackClusterEnd:', '_segClusterStart:', '_segClusterEnd:',
  '_clusterStart:', '_charLen:', '_prevIndex:',
]) {
  const a0 = caretLiteral.indexOf(name);
  const b0 = lyricsLiteral.indexOf(name);
  assert(a0 >= 0 && b0 >= 0, `shared helper ${name} missing`);
}
const caretBlock = caretLiteral.slice(
  caretLiteral.indexOf('_segmentsOf:'),
  caretLiteral.indexOf('_isStop:'),
);
const lyricsBlock = lyricsLiteral.slice(
  lyricsLiteral.indexOf('_segmentsOf:'),
  lyricsLiteral.indexOf('_isStop:'),
);
assertEq(caretBlock, lyricsBlock, 'shared grapheme helpers diverged between caret.js and lyrics caret');

// Simulated pre-ICU-74 Intl.Segmenter (iOS 15.1–17.3, macOS 13.4–14.3, older
// WebView): preserves Emoji/ZWJ/flags from real Intl.Segmenter, but splits
// Devanagari halant conjuncts at every following Devanagari consonant.
function makePreIcu74Intl() {
  const realSeg = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
  const devaSplitRe = /(?=[\u0915-\u0939\u0958-\u095F])/g;
  return {
    Segmenter: function() {
      this.segment = function(text) {
        const list = [];
        for (const seg of realSeg.segment(text)) {
          let offset = seg.index;
          const parts = seg.segment.split(devaSplitRe).filter(Boolean);
          for (const part of parts) {
            list.push({ segment: part, index: offset, input: text });
            offset += part.length;
          }
        }
        return {
          containing(i) {
            if (i < 0 || i >= text.length) return undefined;
            return list.find((s) => i >= s.index && i < s.index + s.segment.length);
          },
        };
      };
    },
  };
}

function makeCaret(mode) {
  const ranges = [];
  const document = {
    body: {},
    documentElement: {},
    createRange: () => ({
      setStart(n, o) { this.s = o; },
      setEnd(n, o) { this.e = o; ranges.push([this.s, this.e]); },
      getClientRects() { return [{ left: 0, top: 0, right: 10, bottom: 20, width: 10, height: 20 }]; },
      getBoundingClientRect() { return { left: 0, top: 0, right: 10, bottom: 20, width: 10, height: 20 }; },
    }),
    createTreeWalker: (root) => ({
      currentNode: null,
      nextNode() { return null; },
      previousNode() { return null; },
    }),
  };
  const window = { fushiReader: {} };
  const intlShim = mode === 'icu74'
    ? Intl
    : (mode === 'pre-icu74' ? makePreIcu74Intl() : {});
  const nodeFilter = { SHOW_TEXT: 4 };
  const factory = new Function(
    'window', 'document', 'Intl', 'NodeFilter',
    'window.fushiCaret = ' + caretLiteral + '; return window.fushiCaret;'
  );
  const caret = factory(window, document, intlShim, nodeFilter);
  return { caret, ranges };
}

const cases = [
  ['की', ['की']],
  ['क्ष', ['क्ष']],
  ['स्त्रीं', ['स्त्रीं']],
  ['क़ी', ['क़ी']],
  ['हिन्दी', ['हि', 'न्दी']],
  ['नमस्ते', ['न', 'म', 'स्ते']],
  ['क्योंकि', ['क्यों', 'कि']],
  ['द्वारा', ['द्वा', 'रा']],
  ['र्‍य', ['र्‍य']],
  ['क्\u200Cष', ['क्\u200C', 'ष']],
  ['क\u094D\u093Cष', ['क\u094D\u093Cष']],
  ['क\u094D\u0951ष', ['क\u094D\u0951ष']],
  ['क\u094D\u200D\u093Cष', ['क\u094D\u200D\u093Cष']],
  ['a\uDC00b', ['a', '\uDC00', 'b']],
  ['a𠀋b', ['a', '𠀋', 'b']],
  ['\uD840\uDC0B\u0301x', ['\uD840\uDC0B\u0301', 'x']],
  ['a\r\nb', ['a', '\r\n', 'b']],
];

for (const mode of ['icu74', 'pre-icu74', 'fallback']) {
  const { caret, ranges } = makeCaret(mode);

  for (const [text, wantClusters] of cases) {
    // Forward cluster scan via _charLen
    const fwd = [];
    const starts = [];
    for (let i = 0; i < text.length;) {
      const len = caret._charLen(text, i);
      assert(len > 0, `${mode} zero length on ${text}@${i}`);
      starts.push(i);
      fwd.push(text.slice(i, i + len));
      i += len;
    }
    assertEq(fwd, wantClusters, `${mode} forward clusters for "${text}"`);

    // Backward cluster scan via _prevIndex
    const bwdStarts = [];
    for (let i = caret._prevIndex(text, text.length); i >= 0; i = caret._prevIndex(text, i)) {
      bwdStarts.push(i);
    }
    bwdStarts.reverse();
    assertEq(bwdStarts, starts, `${mode} backward starts for "${text}"`);

    // _clusterStart snaps every interior UTF-16 offset to its cluster start
    for (let c = 0; c < starts.length; c++) {
      const cStart = starts[c];
      const cEnd = c + 1 < starts.length ? starts[c + 1] : text.length;
      for (let off = cStart; off < cEnd; off++) {
        assertEq(
          caret._clusterStart(text, off),
          cStart,
          `${mode} _clusterStart("${text}", ${off})`,
        );
      }
    }
  }

  // Pre-ICU-74 mode must keep Emoji/flag clusters intact from Intl.Segmenter
  // while still detecting lack of native GB9c.
  if (mode === 'pre-icu74') {
    assertEq(caret._segHasGb9c, false, 'pre-icu74 must detect missing GB9c');
    const emoji = '🇮🇳👨‍👩‍👧';
    const eFwd = [];
    for (let i = 0; i < emoji.length;) {
      const len = caret._charLen(emoji, i);
      eFwd.push(emoji.slice(i, i + len));
      i += len;
    }
    assertEq(eFwd, ['🇮🇳', '👨‍👩‍👧'], 'pre-icu74 preserves Emoji/flag clusters');
  } else if (mode === 'icu74') {
    assertEq(caret._segHasGb9c, true, 'icu74 must detect native GB9c');
  }

  // _nextStop / _prevStop step whole aksharas and skip spaces; _charRect frames the full cluster.
  const phrase = 'हिन्दी नमस्ते क्ष स्त्रीं';
  const node = { textContent: phrase };
  const stopOffsets = [0];
  let cur = { node, offset: 0 };
  while ((cur = caret._nextStop(cur.node, cur.offset))) {
    stopOffsets.push(cur.offset);
  }
  const gotStops = stopOffsets.map((o) => phrase.slice(o, o + caret._charLen(phrase, o)));
  assertEq(
    gotStops,
    ['हि', 'न्दी', 'न', 'म', 'स्ते', 'क्ष', 'स्त्रीं'],
    `${mode} _nextStop Devanagari phrase`,
  );

  const backOffsets = [stopOffsets[stopOffsets.length - 1]];
  cur = { node, offset: backOffsets[0] };
  while ((cur = caret._prevStop(cur.node, cur.offset))) {
    backOffsets.push(cur.offset);
  }
  backOffsets.reverse();
  assertEq(backOffsets, stopOffsets, `${mode} _prevStop mirrors _nextStop`);

  ranges.length = 0;
  caret._charRect(node, stopOffsets[stopOffsets.length - 1]);
  assertEq(
    ranges[0],
    [phrase.indexOf('स्त्रीं'), phrase.length],
    `${mode} _charRect selects full Devanagari conjunct cluster`,
  );

  // exit() clears the single-slot text cache.
  caret.exit();
  assertEq(caret._segText, null, `${mode} exit clears _segText`);
  assertEq(caret._segs, null, `${mode} exit clears _segs`);
}

process.stdout.write('OK');
''';
