import 'package:flutter/painting.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubRubyAnnotation;

/// 拍板 GQoBc2cIjq（选 b）：片段画面恒显示覆盖这段音频的完整 cue 文本（逐句高亮），
/// cue 宽于选区时选区在画面里加强调。反馈原案：12 秒片段音轨约 6 句，画面 144 帧
/// 全是选区那一句静态字——cue 比选区宽、旧契约（BUG-968）不一致就降级为只渲选区。
void main() {
  group('audiobookClipSelectionEmphasis', () {
    test('cue text equal to the selection needs no emphasis', () {
      expect(
        audiobookClipSelectionEmphasis(
          selectedText: 'first\nsecond',
          cueTexts: const <String>['first', 'second'],
        ),
        <AudiobookClipEmphasisRange?>[null, null],
      );
    });

    test('a cue wider than the selection emphasizes only the selection', () {
      // 反馈原案形态：一个粗对齐 cue 盖住多句，用户只选了其中一句。
      const String cue = 'それで。もっととか、いくとか。そうだね。';
      expect(
        audiobookClipSelectionEmphasis(
          selectedText: 'もっととか、いくとか。',
          cueTexts: const <String>[cue],
        ),
        <AudiobookClipEmphasisRange?>[
          AudiobookClipEmphasisRange(start: 4, end: 15),
        ],
      );
    });

    test('a selection spanning cues maps to raw offsets in each cue, '
        'skipping whitespace', () {
      final List<AudiobookClipEmphasisRange?> ranges =
          audiobookClipSelectionEmphasis(
            selectedText: 'cd ef',
            cueTexts: const <String>['ab c', 'd e', 'fgh', 'ij'],
          );
      expect(ranges, <AudiobookClipEmphasisRange?>[
        const AudiobookClipEmphasisRange(start: 3, end: 4),
        const AudiobookClipEmphasisRange(start: 0, end: 3),
        const AudiobookClipEmphasisRange(start: 0, end: 1),
        null,
      ]);
    });

    test('differing subtitle wording keeps the cue text, without emphasis', () {
      expect(
        audiobookClipSelectionEmphasis(
          selectedText: 'epub wording',
          cueTexts: const <String>['subtitle wording'],
        ),
        <AudiobookClipEmphasisRange?>[null],
      );
      expect(
        audiobookClipSelectionEmphasis(
          selectedText: '   ',
          cueTexts: const <String>['x'],
        ),
        <AudiobookClipEmphasisRange?>[null],
      );
    });
  });

  test(
    'card text is the concatenated cue text (one source for every card)',
    () {
      expect(
        audiobookClipCardText(const <AudiobookClipCueSpan>[
          AudiobookClipCueSpan(text: '一。', startMs: 0, endMs: 10),
          AudiobookClipCueSpan(text: '二。', startMs: 10, endMs: 20),
        ]),
        '一。二。',
      );
    },
  );

  group('splitAudiobookClipEmphasis', () {
    test('splits around the emphasized range', () {
      expect(
        splitAudiobookClipEmphasis(
          'abcde',
          const AudiobookClipEmphasisRange(start: 1, end: 3),
        ),
        <({String text, bool emphasized})>[
          (text: 'a', emphasized: false),
          (text: 'bc', emphasized: true),
          (text: 'de', emphasized: false),
        ],
      );
    });

    test('null or out-of-range emphasis yields the plain text', () {
      expect(
        splitAudiobookClipEmphasis('abc', null),
        <({String text, bool emphasized})>[(text: 'abc', emphasized: false)],
      );
      expect(
        splitAudiobookClipEmphasis(
          'abc',
          const AudiobookClipEmphasisRange(start: 1, end: 9),
        ),
        <({String text, bool emphasized})>[(text: 'abc', emphasized: false)],
      );
    });
  });

  test('HTML wraps the emphasized part in an escaped .clip-sel', () {
    final String html = buildAudiobookClipHtml(
      segments: const <AudiobookClipTextSegment>[
        AudiobookClipTextSegment(
          text: 'a<b>c',
          emphasis: AudiobookClipEmphasisRange(start: 1, end: 4),
        ),
        AudiobookClipTextSegment(text: 'plain'),
      ],
      layout: computeClipTextLayout(
        textLength: 10,
        baseFontSize: 40,
        vertical: true,
        lineHeight: 1.6,
        background: const Color(0xFF101010),
        foreground: const Color(0xFFF0F0F0),
        highlight: const Color(0xFFFF0000),
      ),
    );
    expect(
      html,
      contains(
        '<span class="clip-cue" data-index="0">'
        'a<span class="clip-sel">&lt;b&gt;</span>c</span>',
      ),
    );
    expect(
      html,
      contains('<span class="clip-cue" data-index="1">plain</span>'),
    );
    expect(html, contains('.clip-sel {'));
  });

  test('horizontal HTML draws the same selection emphasis (horizontal-tb)', () {
    final AudiobookClipTextLayout layout = computeClipTextLayout(
      textLength: 8,
      baseFontSize: 40,
      vertical: false,
      lineHeight: 1.6,
      background: const Color(0xFF000000),
      foreground: const Color(0xFFFFFFFF),
      highlight: const Color(0xFFFF0000),
    );
    String htmlFor(AudiobookClipEmphasisRange? emphasis) =>
        buildAudiobookClipHtml(
          segments: <AudiobookClipTextSegment>[
            AudiobookClipTextSegment(text: 'abcdefgh', emphasis: emphasis),
          ],
          layout: layout,
        );
    final String plain = htmlFor(null);
    final String emphasized = htmlFor(
      const AudiobookClipEmphasisRange(start: 1, end: 7),
    );
    expect(emphasized, contains('writing-mode: horizontal-tb'));
    expect(
      emphasized,
      contains('a<span class="clip-sel">bcdefg</span>h</span>'),
    );
    // 无强调时不产生 .clip-sel 节点（样式规则本身仍在 CSS 里）。
    expect(plain.contains('<span class="clip-sel">'), isFalse);
    expect(emphasized, isNot(equals(plain)));
  });

  test('emphasis covering a ruby keeps the whole <ruby> inside .clip-sel', () {
    final AudiobookClipTextLayout layout = computeClipTextLayout(
      textLength: 4,
      baseFontSize: 40,
      vertical: false,
      lineHeight: 1.6,
      background: const Color(0xFF000000),
      foreground: const Color(0xFFFFFFFF),
      highlight: const Color(0xFFFF0000),
    );
    final String html = buildAudiobookClipHtml(
      segments: const <AudiobookClipTextSegment>[
        AudiobookClipTextSegment(
          text: '漢字だ',
          rubies: <EpubRubyAnnotation>[
            EpubRubyAnnotation(start: 0, end: 2, reading: 'かんじ'),
          ],
          emphasis: AudiobookClipEmphasisRange(start: 1, end: 3),
        ),
      ],
      layout: layout,
    );
    expect(
      html,
      contains(
        '<span class="clip-sel"><ruby>漢字<rt>かんじ</rt></ruby></span>'
        '<span class="clip-sel">だ</span>',
      ),
    );
  });
}
