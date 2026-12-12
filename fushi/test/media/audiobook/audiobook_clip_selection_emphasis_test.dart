import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_text_render.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';

import '../../helpers/real_until.dart';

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

  test('vertical HTML wraps the emphasized part in an escaped .clip-sel', () {
    final String html = buildAudiobookClipVerticalHtml(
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

  testWidgets('horizontal frame draws the selection emphasis (pixels differ)', (
    WidgetTester tester,
  ) async {
    final GlobalKey<OverlayState> overlayKey = GlobalKey<OverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Overlay(
          key: overlayKey,
          initialEntries: <OverlayEntry>[
            OverlayEntry(
              builder: (BuildContext context) => const SizedBox.expand(),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final OverlayState overlay = overlayKey.currentState!;
    final AudiobookClipTextLayout layout = computeClipTextLayout(
      textLength: 8,
      baseFontSize: 40,
      vertical: false,
      lineHeight: 1.6,
      background: const Color(0xFF000000),
      foreground: const Color(0xFFFFFFFF),
      highlight: const Color(0xFFFF0000),
    );

    Future<Uint8List?> renderOnce(AudiobookClipEmphasisRange? emphasis) async {
      Uint8List? frame;
      await tester.runAsync(() async {
        bool done = false;
        final Future<void> future =
            renderAudiobookClipFrames(
              overlay: overlay,
              // 测试字体 Ahem 的字形是实心方块，会盖住同色下划线；强调区间覆盖
              // 无墨的空格，下划线才落在可见像素上。
              segments: <AudiobookClipTextSegment>[
                AudiobookClipTextSegment(text: 'ab    gh', emphasis: emphasis),
              ],
              layout: layout,
              highlightIndices: const <int>[-1],
              onFrame: (int highlightIndex, Uint8List? png) async {
                frame = png;
                return false;
              },
            ).whenComplete(() {
              done = true;
            });
        await untilRealAsync(
          () async {
            await tester.pump(const Duration(milliseconds: 16));
            return done;
          },
          what: 'done',
          interval: const Duration(milliseconds: 1),
        );
        await future;
      });
      return frame;
    }

    final Uint8List? plain = await renderOnce(null);
    final Uint8List? emphasized = await renderOnce(
      const AudiobookClipEmphasisRange(start: 1, end: 7),
    );
    expect(plain, isNotNull);
    expect(emphasized, isNotNull);
    expect(emphasized, isNot(equals(plain)));
  });
}
