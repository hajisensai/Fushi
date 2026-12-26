import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Regression test for Devanagari headword shaping inside popup `.expression`.
///
/// `wrapExpressionInlineKanji` wraps text under `.expression` in `.expr-char`
/// spans for inline kanji / suffix lookup. Splitting Devanagari by UTF-16 code
/// points puts matras and virama conjuncts into separate spans, which breaks
/// CoreText / HarfBuzz shaping and renders dotted circles (`◌`) on every mark.
/// Contiguous Devanagari words must stay intact inside a single `.expr-char`
/// span while preserving per-character CJK inline kanji / kana suffix lookup.
void main() {
  test(
    'wrapExpressionInlineKanji keeps Devanagari words intact and preserves CJK cells',
    () {
      final String popupJs = File('assets/popup/popup.js').readAsStringSync();
      const String startMarker =
          'function wrapExpressionInlineKanji(container) {';
      const String endMarker = '\nfunction createEntryHeader(entry, idx) {';
      final int start = popupJs.indexOf(startMarker);
      final int end = popupJs.indexOf(endMarker, start);
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final String snippet = popupJs.substring(start, end);

      const String driver = r'''
const snippet = process.argv[1];
const KANJI_PATTERN = /[\u4e00-\u9faf\u3400-\u4dbf]/;

class FakeElement {
  constructor(tag) {
    this.tagName = tag.toUpperCase();
    this.className = '';
    this.attrs = {};
    this.children = [];
    this.parentElement = null;
    this.textContent = '';
    this.classList = {
      contains: (c) => this.className.split(/\s+/).includes(c),
    };
  }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
  appendChild(child) {
    child.parentElement = this;
    this.children.push(child);
    return child;
  }
  closest(sel) {
    const parts = sel.split(',').map((s) => s.trim());
    let cur = this;
    while (cur) {
      for (const p of parts) {
        if (p.startsWith('.') && cur.classList.contains(p.slice(1))) return cur;
        if (!p.startsWith('.') && cur.tagName === p.toUpperCase()) return cur;
      }
      cur = cur.parentElement;
    }
    return null;
  }
}

class FakeText {
  constructor(text, parent) {
    this.textContent = text;
    this.parentElement = parent;
  }
  replaceWith(frag) {
    const idx = this.parentElement.children.indexOf(this);
    for (const c of frag.children) c.parentElement = this.parentElement;
    this.parentElement.children.splice(idx, 1, ...frag.children);
  }
}

function makeHarness(disableSegmenter) {
  const document = {
    createElement: (tag) => new FakeElement(tag),
    createDocumentFragment: () => ({
      children: [],
      appendChild(c) { this.children.push(c); return c; },
    }),
    createTreeWalker(root, _filter, acceptor) {
      const nodes = [];
      const walk = (el) => {
        for (const c of el.children) {
          if (c instanceof FakeText) {
            if (acceptor.acceptNode(c) === 1) nodes.push(c);
          } else {
            walk(c);
          }
        }
      };
      walk(root);
      let i = -1;
      return {
        currentNode: null,
        nextNode() {
          i += 1;
          if (i >= nodes.length) return false;
          this.currentNode = nodes[i];
          return true;
        },
      };
    },
  };
  const fn = new Function(
    'document',
    'Element',
    'NodeFilter',
    'KANJI_PATTERN',
    'Intl',
    snippet + '\nreturn { wrapExpressionInlineKanji, resolveExpressionTapTarget };',
  );
  return fn(
    document,
    FakeElement,
    { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 },
    KANJI_PATTERN,
    disableSegmenter ? undefined : Intl,
  );
}

function runCase(harness, text) {
  const root = new FakeElement('span');
  root.className = 'expression';
  root.children.push(new FakeText(text, root));
  harness.wrapExpressionInlineKanji(root);
  return root.children.map((span) => ({
    text: span.textContent,
    index: Number(span.getAttribute('data-char-index')),
    kanji: span.classList.contains('kanji-inline'),
    tap: harness.resolveExpressionTapTarget(text, span)?.term ?? null,
  }));
}

const std = makeHarness(false);
const fb = makeHarness(true);
console.log(JSON.stringify({
  hindi: runCase(std, 'हिन्दी'),
  strin: runCase(std, 'स्त्रीं'),
  zwj: runCase(std, 'र्\u200Dय'),
  zwnj: runCase(std, 'क्\u200Cष'),
  phrase: runCase(std, 'हिन्दी भाषा'),
  danda: runCase(std, 'नमस्ते।'),
  arabic: runCase(std, 'كتاب'),
  japanese: runCase(std, '置かない'),
  combiningStd: runCase(std, 'e\u0301a'),
  combiningFallback: runCase(fb, 'e\u0301a'),
  hindiFallback: runCase(fb, 'स्त्रीं'),
}));
''';

      final ProcessResult res = Process.runSync('node', <String>[
        '-e',
        driver,
        snippet,
      ]);
      expect(res.exitCode, 0, reason: '${res.stderr}\n${res.stdout}');
      final Map<String, dynamic> out =
          jsonDecode(res.stdout as String) as Map<String, dynamic>;

      // Single Devanagari words stay intact inside one `.expr-char` span.
      expect(out['hindi'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'हिन्दी',
          'index': 0,
          'kanji': false,
          'tap': 'हिन्दी',
        },
      ]);
      expect(out['strin'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'स्त्रीं',
          'index': 0,
          'kanji': false,
          'tap': 'स्त्रीं',
        },
      ]);
      expect(out['hindiFallback'], out['strin']);
      expect(out['zwj'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'र्\u200Dय',
          'index': 0,
          'kanji': false,
          'tap': 'र्\u200Dय',
        },
      ]);
      expect(out['zwnj'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'क्\u200Cष',
          'index': 0,
          'kanji': false,
          'tap': 'क्\u200Cष',
        },
      ]);

      // Multi-word Hindi phrases split at spaces while keeping each word intact.
      expect(out['phrase'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'हिन्दी',
          'index': 0,
          'kanji': false,
          'tap': 'हिन्दी भाषा',
        },
        <String, Object?>{
          'text': ' ',
          'index': 6,
          'kanji': false,
          'tap': ' भाषा',
        },
        <String, Object?>{
          'text': 'भाषा',
          'index': 7,
          'kanji': false,
          'tap': 'भाषा',
        },
      ]);
      expect(out['danda'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'नमस्ते',
          'index': 0,
          'kanji': false,
          'tap': 'नमस्ते।',
        },
        <String, Object?>{'text': '।', 'index': 6, 'kanji': false, 'tap': '।'},
      ]);
      expect(out['arabic'], <Map<String, Object?>>[
        <String, Object?>{
          'text': 'كتاب',
          'index': 0,
          'kanji': false,
          'tap': 'كتاب',
        },
      ]);

      // Japanese inline kanji & kana suffix lookup remains unchanged.
      expect(out['japanese'], <Map<String, Object?>>[
        <String, Object?>{'text': '置', 'index': 0, 'kanji': true, 'tap': '置'},
        <String, Object?>{
          'text': 'か',
          'index': 1,
          'kanji': false,
          'tap': 'かない',
        },
        <String, Object?>{'text': 'な', 'index': 2, 'kanji': false, 'tap': 'ない'},
        <String, Object?>{'text': 'い', 'index': 3, 'kanji': false, 'tap': 'い'},
      ]);

      // Non-Devanagari combining marks also remain grouped with their base.
      final List<Map<String, Object?>> expectedCombining =
          <Map<String, Object?>>[
            <String, Object?>{
              'text': 'e\u0301',
              'index': 0,
              'kanji': false,
              'tap': 'e\u0301a',
            },
            <String, Object?>{
              'text': 'a',
              'index': 2,
              'kanji': false,
              'tap': 'a',
            },
          ];
      expect(out['combiningStd'], expectedCombining);
      expect(out['combiningFallback'], expectedCombining);
    },
  );
}
