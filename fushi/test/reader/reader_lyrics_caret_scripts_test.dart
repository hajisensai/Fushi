import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi/src/reader/reader_lyrics_caret_scripts.dart';

void main() {
  group('ReaderLyricsCaretScripts.source()', () {
    final String src = ReaderLyricsCaretScripts.source();

    test('anchor ring inside each transformed cue, not the viewport', () {
      expect(src, contains("closest('.cue')"));
      expect(src, contains('cue.appendChild(r)'));
      expect(src, contains('(rect.left - bounds.left) / sx'));
      expect(src, contains('(rect.top - bounds.top) / sy'));
    });

    test('defines the fushiLyricsCaret object and core API', () {
      expect(src, contains('window.fushiLyricsCaret'));
      for (final String fn in <String>[
        'enter:',
        'exit:',
        'move:',
        'lookup:',
        'activate:',
        'scrollPage:',
        'refresh:',
        'init:',
        'suspend:',
        'resume:',
      ]) {
        expect(src, contains(fn), reason: 'missing $fn');
      }
    });

    test('line moves go through cue index + __lyricsScrollToCue', () {
      expect(src, contains('__lyricsScrollToCue'));
      expect(src, contains('__lyricsGetCurrentIndex'));
      expect(src, contains('_lineMove'));
    });

    test(
      'lookup reuses fushiSelection.selectFromPosition with cue context',
      () {
        expect(src, contains('window.fushiSelection'));
        expect(src, contains('selectFromPosition'));
        expect(src, contains('__lyricsCueContext'));
        expect(src, contains('data-text-fragment-id'));
      },
    );
  });

  group('ReaderLyricsCaretScripts invocations target fushiLyricsCaret', () {
    test('enter/exit/move/scrollPage/lookup/activate/refresh', () {
      expect(
        ReaderLyricsCaretScripts.enterInvocation(),
        'JSON.stringify(window.fushiLyricsCaret.enter())',
      );
      expect(
        ReaderLyricsCaretScripts.exitInvocation(),
        'window.fushiLyricsCaret.exit()',
      );
      expect(
        ReaderLyricsCaretScripts.moveInvocation('up'),
        "JSON.stringify(window.fushiLyricsCaret.move('up'))",
      );
      expect(
        ReaderLyricsCaretScripts.scrollPageInvocation(true),
        'JSON.stringify(window.fushiLyricsCaret.scrollPage(true))',
      );
      expect(
        ReaderLyricsCaretScripts.lookupInvocation(),
        'window.fushiLyricsCaret.lookup()',
      );
      expect(
        ReaderLyricsCaretScripts.activateInvocation(),
        'window.fushiLyricsCaret.activate()',
      );
      expect(
        ReaderLyricsCaretScripts.refreshInvocation(),
        'JSON.stringify(window.fushiLyricsCaret.refresh())',
      );
      expect(
        ReaderLyricsCaretScripts.suspendInvocation(),
        'window.fushiLyricsCaret.suspend()',
      );
      expect(
        ReaderLyricsCaretScripts.resumeInvocation(),
        'JSON.stringify(window.fushiLyricsCaret.resume())',
      );
      expect(
        ReaderLyricsCaretScripts.longPressInvocation(),
        'window.fushiLyricsCaret.longPress()',
      );
    });

    test('initInvocation carries ring color', () {
      final String js = ReaderLyricsCaretScripts.initInvocation(
        color: 'rgba(1,2,3,0.98)',
        insetTop: 10,
        insetBottom: 0,
      );
      expect(js, contains('window.fushiLyricsCaret.init('));
      expect(js, contains('rgba(1,2,3,0.98)'));
    });

    // 竖排歌词：句子是右起左排的列、字自上而下，方向键转 90°（←/→ 换句、↑/↓
    // 句内逐字）；横排映射不变。在 node 里真执行 move() 验映射。无 node 时 skip。
    test(
      'arrow keys rotate with vertical lyrics (executes move via node)',
      () async {
        final String? node = _resolveNode();
        if (node == null) {
          markTestSkipped('node not found on PATH');
          return;
        }
        final Directory dir = Directory.systemTemp.createTempSync(
          'lyrics_caret_vertical',
        );
        final File js = File('${dir.path}${Platform.pathSeparator}h.js')
          ..writeAsStringSync(
            'var window = {}; var document = '
            '{ contains: function() { return true; } };\n'
            '${ReaderLyricsCaretScripts.source()}\n$_moveHarness',
          );
        try {
          final ProcessResult r = await Process.run(node, <String>[js.path]);
          expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
          expect('${r.stdout}', contains('MOVE_OK'));
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
    );

    test(
      'steps whole Devanagari grapheme clusters inside a cue (Intl.Segmenter + fallback)',
      () async {
        final String? node = _resolveNode();
        if (node == null) {
          markTestSkipped('node not found on PATH');
          return;
        }
        final Directory dir = Directory.systemTemp.createTempSync(
          'lyrics_caret_devanagari',
        );
        final File js = File('${dir.path}${Platform.pathSeparator}h.js')
          ..writeAsStringSync(
            'var window = {}; var document = '
            '{ contains: function() { return true; } };\n'
            '${ReaderLyricsCaretScripts.source()}\n$_devanagariHarness',
          );
        try {
          final ProcessResult r = await Process.run(node, <String>[js.path]);
          expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
          expect('${r.stdout}', contains('DEVA_OK'));
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
    );
  });
}

const String _devanagariHarness = r'''
var origIntl = globalThis.Intl;
var realSeg = new origIntl.Segmenter(undefined, { granularity: 'grapheme' });
var devaSplitRe = /(?=[\u0915-\u0939\u0958-\u095F])/g;
var preIcu74Intl = {
  Segmenter: function() {
    this.segment = function(text) {
      var list = [];
      for (var seg of realSeg.segment(text)) {
        var offset = seg.index;
        var parts = seg.segment.split(devaSplitRe).filter(Boolean);
        for (var part of parts) {
          list.push({ segment: part, index: offset, input: text });
          offset += part.length;
        }
      }
      return {
        containing: function(i) {
          if (i < 0 || i >= text.length) return undefined;
          return list.find(function(s) {
            return i >= s.index && i < s.index + s.segment.length;
          });
        }
      };
    };
  }
};

for (var mode of ['icu74', 'pre-icu74', 'fallback']) {
  var c = window.fushiLyricsCaret;
  c._graphemeSegmenter = undefined;
  c._segHasGb9c = false;
  c._segText = null;
  c._segs = null;
  globalThis.Intl = mode === 'icu74' ? origIntl : (mode === 'pre-icu74' ? preIcu74Intl : {});

  var textNode = { textContent: 'हिन्दी नमस्ते स्त्रीं क\u094D\u093Cष क\u094D\u0951ष क\u094D\u200D\u093Cष a\uDC00b' };
  var cueEl = {};
  c._cues = function() { return [cueEl]; };
  c._walker = function() {
    return {
      currentNode: null,
      nextNode: function() {
        if (this.currentNode === textNode) return null;
        this.currentNode = textNode;
        return textNode;
      },
      previousNode: function() { return null; }
    };
  };

  var first = c._firstStopInCue(cueEl);
  if (!first || first.offset !== 0) throw new Error('first stop failed');
  c.cueIndex = 0;
  c.node = first.node;
  c.offset = first.offset;

  var fwd = [textNode.textContent.slice(c.offset, c.offset + c._charLen(textNode.textContent, c.offset))];
  var next;
  while ((next = c._stepInCue(true))) {
    c.node = next.node;
    c.offset = next.offset;
    fwd.push(textNode.textContent.slice(c.offset, c.offset + c._charLen(textNode.textContent, c.offset)));
  }
  var want = ['हि', 'न्दी', 'न', 'म', 'स्ते', 'स्त्रीं', 'क\u094D\u093Cष', 'क\u094D\u0951ष', 'क\u094D\u200D\u093Cष', 'a', '\uDC00', 'b'];
  if (JSON.stringify(fwd) !== JSON.stringify(want)) {
    throw new Error(mode + ' fwd ' + JSON.stringify(fwd));
  }

  var bwd = [textNode.textContent.slice(c.offset, c.offset + c._charLen(textNode.textContent, c.offset))];
  var prev;
  while ((prev = c._stepInCue(false))) {
    c.node = prev.node;
    c.offset = prev.offset;
    bwd.push(textNode.textContent.slice(c.offset, c.offset + c._charLen(textNode.textContent, c.offset)));
  }
  bwd.reverse();
  if (JSON.stringify(bwd) !== JSON.stringify(want)) {
    throw new Error(mode + ' bwd ' + JSON.stringify(bwd));
  }
}
globalThis.Intl = origIntl;
console.log('DEVA_OK');
''';

const String _moveHarness = r'''
var c = window.fushiLyricsCaret;
var log = [];
c.active = true;
c.node = {};
c._lineMove = function(f) { log.push(f ? 'nextCue' : 'prevCue'); return {}; };
c._stepInCue = function(f) { log.push(f ? 'nextChar' : 'prevChar'); return null; };
function run(vertical) {
  window.__lyricsVertical = vertical;
  log = [];
  ['up', 'down', 'left', 'right'].forEach(function(d) { c.move(d); });
  return log.join(',');
}
var h = run(false), v = run(true);
if (h !== 'prevCue,nextCue,prevChar,nextChar') throw new Error('horizontal ' + h);
if (v !== 'prevChar,nextChar,nextCue,prevCue') throw new Error('vertical ' + v);
console.log('MOVE_OK');
''';

String? _resolveNode() {
  final String exe = Platform.isWindows ? 'node.exe' : 'node';
  final List<String> dirs = <String>[
    ...(Platform.environment['PATH'] ?? '').split(
      Platform.isWindows ? ';' : ':',
    ),
    '/opt/homebrew/bin',
    '/usr/local/bin',
  ];
  for (final String d in dirs) {
    if (d.isEmpty) continue;
    final File f = File('$d${Platform.pathSeparator}$exe');
    if (f.existsSync()) return f.path;
  }
  return null;
}
