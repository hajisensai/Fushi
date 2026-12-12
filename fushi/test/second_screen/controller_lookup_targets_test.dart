import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_controller_cursor_scripts.dart';
import 'package:fushi/src/media/manga/reader/page/manga_controller_lookup_target.dart'
    show
        mangaControllerBlockText,
        mangaControllerFirstTextBlock,
        mangaControllerGraphemesFromCursor,
        mangaControllerNextTextBlock;
import 'package:fushi/src/media/manga/reader/page/manga_selection_dispatch.dart'
    show mangaControllerLookupQuery;
import 'package:fushi/src/media/shared/controller_lookup_steps.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_page.dart'
    show musicControllerNextTextLine;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show readerControllerLineAction;
import 'package:fushi/src/shortcuts/reader_caret_router.dart' show CaretAction;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_music/fushi_music.dart';

/// Deterministic split: words are separated by `|` in the test input (the
/// markers are not in the text).
List<String> _words(String marked) => marked.split('|');

MokuroBlock _block(List<String> lines) => MokuroBlock(
  rectangle: MokuroRect.zero,
  isVertical: true,
  fontSize: 10,
  zIndex: 0,
  lines: lines,
);

LyricLine _line(String text) => LyricLine(
  startMs: 0,
  endMs: 1000,
  syllables: <LyricSyllable>[
    LyricSyllable(text: text, startMs: 0, endMs: 1000),
  ],
);

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('controller lookup steps', () {
    test('character steps are grapheme-safe and clamp at the ends', () {
      const String text = 'a😀b';
      expect(controllerLookupCharStep(text, 0, 1), 1);
      expect(controllerLookupCharStep(text, 1, 1), 3, reason: 'skips pair');
      expect(controllerLookupCharStep(text, 3, 1), 3, reason: 'clamped');
      expect(controllerLookupCharStep(text, 3, -1), 1);
      expect(controllerLookupCharStep(text, 0, -1), 0);
      expect(controllerLookupCharStep('', 0, 1), 0);
    });

    test('word steps go to word starts, back from inside a word to its '
        'start, null at the ends', () {
      final List<String> tok = _words('私は|先生と|呼んだ');
      const String text = '私は先生と呼んだ';
      expect(controllerLookupWordStep(text, 0, 1, words: tok), 2);
      expect(controllerLookupWordStep(text, 2, 1, words: tok), 5);
      expect(controllerLookupWordStep(text, 5, 1, words: tok), isNull);
      expect(controllerLookupWordStep(text, 3, -1, words: tok), 2);
      expect(controllerLookupWordStep(text, 2, -1, words: tok), 0);
      expect(controllerLookupWordStep(text, 0, -1, words: tok), isNull);
      expect(
        controllerLookupWordStep('', 0, 1, words: const <String>[]),
        isNull,
      );
    });

    test('entering a block lands on its first / last word start, leading '
        'whitespace and punctuation skipped', () {
      final List<String> tok = _words('「|私は|先生|」');
      const String text = '「私は先生」';
      // Forward: entered on the first character 「 -> the first word 私.
      expect(controllerLookupBlockEntryWord(text, 0, 1, words: tok), 1);
      // Already on a word start: stays.
      expect(controllerLookupBlockEntryWord(text, 1, 1, words: tok), 1);
      // Back: entered on the last character 」 -> the last word 先生.
      expect(controllerLookupBlockEntryWord(text, 5, -1, words: tok), 3);
      // Back onto the inside of the last word -> that word's start.
      expect(controllerLookupBlockEntryWord(text, 4, -1, words: tok), 3);
      // Ideographic space opening a block is skipped too.
      expect(
        controllerLookupBlockEntryWord(
          '\u3000あの',
          0,
          1,
          words: _words('\u3000|あの'),
        ),
        1,
      );
      // A block without words: nowhere to land.
      expect(
        controllerLookupBlockEntryWord('……', 0, 1, words: _words('…|…')),
        isNull,
      );
      expect(
        controllerLookupBlockEntryWord('……', 1, -1, words: _words('…|…')),
        isNull,
      );
      expect(
        controllerLookupBlockEntryWord('', 0, 1, words: const <String>[]),
        isNull,
      );
    });

    test('subtitle word entry: same cue only, -1 at the ends, null to fall '
        'back to characters', () {
      final Object cueA = Object();
      final Object cueB = Object();
      // Registry: cue A 'あいう' (3 chars) then cue B 'あいう'.
      final List<ControllerLookupSubtitleChar> entries =
          <ControllerLookupSubtitleChar>[
            for (int i = 0; i < 3; i++)
              (sentence: 'あいう', graphemeIndex: i, cue: cueA),
            for (int i = 0; i < 3; i++)
              (sentence: 'あいう', graphemeIndex: i, cue: cueB),
          ];
      int? step(int current, int dir) => controllerLookupSubtitleWordEntry(
        current: current,
        dir: dir,
        entryCount: entries.length,
        charAt: (int i) => entries[i],
        sentence: 'あいう',
        words: _words('あ|いう'),
      );
      expect(step(0, 1), 1);
      expect(step(1, 1), -1, reason: 'last word of the cue');
      expect(step(2, -1), 1, reason: 'back to the start of its word');
      expect(step(4, -1), 3, reason: 'stays in cue B');
      expect(step(3, -1), -1);
      expect(
        controllerLookupSubtitleWordEntry(
          current: 0,
          dir: 1,
          entryCount: 0,
          charAt: (int _) => null,
          sentence: '',
          words: const <String>[],
        ),
        isNull,
      );
      // The cursor moved to another sentence after the caller tokenized: no
      // word step from a split of a different sentence.
      expect(
        controllerLookupSubtitleWordEntry(
          current: 0,
          dir: 1,
          entryCount: entries.length,
          charAt: (int i) => entries[i],
          sentence: 'えお',
          words: _words('え|お'),
        ),
        isNull,
      );
    });
  });

  group('reader', () {
    test('line steps use the physical direction of the writing mode', () {
      expect(
        readerControllerLineAction(1, vertical: true),
        CaretAction.moveLeft,
      );
      expect(
        readerControllerLineAction(-1, vertical: true),
        CaretAction.moveRight,
      );
      expect(
        readerControllerLineAction(1, vertical: false),
        CaretAction.moveDown,
      );
      expect(
        readerControllerLineAction(-1, vertical: false),
        CaretAction.moveUp,
      );
    });
  });

  group('manga', () {
    test('cursor offsets follow dehyphenated text and inserted word gaps', () {
      final String text = mangaControllerBlockText(
        _block(const <String>['Under-', 'stands', 'the tree']),
      );
      expect(text, 'Understands the tree');
      expect(text[controllerLookupCharStep(text, 7, 1)], 'n');
      expect(
        controllerLookupWordStep(
          text,
          0,
          1,
          words: const <String>['Understands ', 'the ', 'tree'],
        ),
        12,
      );
    });

    test('blocks with text in reading order; empty blocks are skipped', () {
      final List<MokuroBlock> blocks = <MokuroBlock>[
        _block(const <String>[' ']),
        _block(const <String>['大丈夫', 'だよな']),
        _block(const <String>[]),
        _block(const <String>['?']),
      ];
      expect(mangaControllerFirstTextBlock(blocks), 1);
      expect(mangaControllerNextTextBlock(blocks, 1, 1), 3);
      expect(mangaControllerNextTextBlock(blocks, 3, 1), -1);
      expect(mangaControllerNextTextBlock(blocks, 3, -1), 1);
      expect(mangaControllerNextTextBlock(blocks, 1, -1), -1);
      expect(mangaControllerBlockText(blocks[1]), '大丈夫だよな');
      expect(mangaControllerFirstTextBlock(const <MokuroBlock>[]), -1);
    });

    test('cursor scripts target the page / block / offset and use the '
        "document's own selection path", () {
      final String place = MangaControllerCursorScripts.place(
        page: 4,
        block: 2,
        utf16: 7,
        color: 'rgba(1,2,3,0.95)',
      );
      expect(place, endsWith('(4,2,7,"rgba(1,2,3,0.95)",false,0)'));
      expect(place, contains('.manga-page[data-page="'));
      expect(place, contains("querySelectorAll('.ocr-box')[block]"));
      expect(place, contains('data-utf16-start'));
      final String lookup = MangaControllerCursorScripts.place(
        page: 0,
        block: 0,
        utf16: 0,
        color: 'red',
        lookup: true,
      );
      expect(lookup, endsWith(',true,0)'));
      expect(lookup, contains('selection.clearSelection()'));
      expect(lookup, contains('selection.selectFromPosition(node, offset, 40'));
      expect(
        MangaControllerCursorScripts.clear(),
        endsWith('(-1,0,0,"",false,0)'),
      );
    });

    test('a lookup stamps its token on that one payload and restores the '
        'builder; no payload reports empty', () {
      final String lookup = MangaControllerCursorScripts.place(
        page: 1,
        block: 0,
        utf16: 3,
        color: 'red',
        lookup: true,
        lookupToken: 42,
      );
      expect(lookup, endsWith(',true,42)'));
      expect(lookup, contains('payload.controllerLookup = token'));
      expect(lookup, contains('finally {'));
      expect(lookup, contains('selection.buildSelectionPayload = build;'));
      expect(lookup, contains("return text ? 'lookup' : 'empty';"));
    });

    test('the query is cut to the right-end cap in graphemes', () {
      expect(mangaControllerLookupQuery('大丈夫だよな', null), '大丈夫だよな');
      expect(mangaControllerLookupQuery('大丈夫だよな', 3), '大丈夫');
      expect(mangaControllerLookupQuery('大丈夫', 9), '大丈夫');
      // Graphemes, not UTF-16 units: a surrogate pair / combining mark stays
      // whole.
      expect(mangaControllerLookupQuery('𠮷野家です', 2), '𠮷野');
      expect(mangaControllerLookupQuery('がきく', 1), 'が');
    });

    test('graphemes from the cursor to the block end', () {
      expect(mangaControllerGraphemesFromCursor('大丈夫だよな', 0), 6);
      expect(mangaControllerGraphemesFromCursor('大丈夫だよな', 3), 3);
      expect(mangaControllerGraphemesFromCursor('大丈夫だよな', 5), 1);
      expect(mangaControllerGraphemesFromCursor('大丈夫だよな', 6), 0);
      expect(mangaControllerGraphemesFromCursor('𠮷野家', 2), 2);
      expect(mangaControllerGraphemesFromCursor('', 0), 0);
    });
  });

  group('music', () {
    test('line steps skip empty lyric lines', () {
      final LyricTimeline t = LyricTimeline(
        format: 'lrc',
        timingQuality: LyricTimingQuality.line,
        lines: <LyricLine>[_line('一'), _line(' '), _line('二')],
      );
      expect(musicControllerNextTextLine(t, -1, 1), 0);
      expect(musicControllerNextTextLine(t, 0, 1), 2);
      expect(musicControllerNextTextLine(t, 2, 1), -1);
      expect(musicControllerNextTextLine(t, 2, -1), 0);
    });
  });

  group('page wiring (source)', () {
    const String reader =
        'lib/src/pages/implementations/reader_fushi_page.dart';
    const String video = 'lib/src/pages/implementations/video_fushi_page.dart';
    const String manga = 'lib/src/media/manga/reader/manga_fushi_page.dart';
    const String music =
        'lib/src/pages/implementations/music/music_lyrics_page.dart';

    test('every page attaches its target in initState and detaches it in '
        'dispose', () {
      for (final String page in <String>[reader, video]) {
        final String src = _read(page);
        expect(src, contains('_attachControllerLookup();'), reason: page);
        // 摘除登记进撤销清单（BUG-5604：挂载失败也摘），dispose 里按位置 release。
        expect(
          src,
          contains(
            '_controllerLookupRelease = onTeardown(_detachControllerLookup);',
          ),
          reason: page,
        );
        expect(
          src,
          contains('_controllerLookupRelease.release();'),
          reason: page,
        );
      }
      final String mangaSrc = _read(manga);
      expect(mangaSrc, contains(')..attach();'));
      expect(
        mangaSrc,
        contains(
          '_controllerLookupRelease = onTeardown(_controllerLookup.detach);',
        ),
      );
      expect(mangaSrc, contains('_controllerLookupRelease.release();'));
      final String src = _read(music);
      expect(
        src,
        contains(
          'ControllerLookupMode.instance.attach(_controllerLookupTarget)',
        ),
      );
      expect(
        src,
        contains(
          'ControllerLookupMode.instance.detach(_controllerLookupTarget)',
        ),
      );
      expect(src, contains('cursor: _lookupCursor'));
    });

    test('companion claims count lookups with the page counter', () {
      expect(
        _read(
          'lib/src/second_screen/companion/modules/reader_companion_hook.dart',
        ),
        contains('onLookupCounted: _page.countLookup'),
      );
      expect(
        _read('lib/src/media/manga/reader/manga_companion_hook.dart'),
        contains('onLookupCounted: _reader.countLookup'),
      );
      expect(_read(music), contains('onLookupCounted: recordCompanionLookup'));
      expect(
        _read('lib/src/pages/implementations/reader_fushi/companion.part.dart'),
        contains('_state.recordCompanionLookup()'),
      );
      expect(
        _read(
          'lib/src/media/manga/reader/page/manga_companion_controller.dart',
        ),
        contains('_host.companionHostCountLookup()'),
      );
      expect(
        _read(manga),
        contains('void companionHostCountLookup() => recordCompanionLookup();'),
      );
    });

    test('targets stay out of focus requests and the gamepad channel', () {
      for (final String part in <String>[
        'lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart',
        'lib/src/pages/implementations/video_fushi/controller_lookup.part.dart',
        'lib/src/media/manga/reader/page/manga_controller_lookup_target.dart',
        'lib/src/pages/implementations/music/music_lyrics_controller_lookup.part.dart',
      ]) {
        final String src = _read(part);
        expect(src, isNot(contains('requestFocus')), reason: part);
        expect(src, isNot(contains('resolveGamepad')), reason: part);
        expect(src, isNot(contains('GamepadButtonIntent')), reason: part);
      }
    });
  });
}
