import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/media/audiobook/lyrics_cue_text.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/epub/epub_book.dart';

import '../../helpers/source_guard.dart';

/// 用户报「导出片段视频少了振假名」：画面文本此前直接排 cue.text（听写稿，没有 ruby），
/// 横排还走排不了 ruby 的 Flutter 栅格化。现在画面文本取 EPUB 正文
/// （[LyricsCueTextResolver.resolveClipSegments]），横竖排同一份 HTML 画 `<ruby>`。
/// 同时钉死「选区的字一个不少、可以多」的覆盖契约。

EpubBook _book(List<String> bodies) => EpubBook(
  title: 'Clip export',
  chapters: <EpubChapter>[
    for (int i = 0; i < bodies.length; i++)
      EpubChapter(
        id: '$i',
        href: '$i.xhtml',
        mediaType: 'application/xhtml+xml',
        html: '<html><body>${bodies[i]}</body></html>',
      ),
  ],
);

AudioCue _cue(
  int start,
  int end, {
  int section = 0,
  String text = 'ASR',
  int startMs = 0,
  int endMs = 1000,
}) => AudioCue()
  ..bookKey = 'book'
  ..chapterHref = '$section.xhtml'
  ..sentenceIndex = 0
  ..textFragmentId = SubtitleRematchCodec.encodeHit(
    sectionIndex: section,
    normCharStart: start,
    normCharEnd: end,
  )
  ..text = text
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = 0;

AudiobookClipTextLayout _layout({
  bool vertical = true,
  AudiobookClipFurigana furigana = AudiobookClipFurigana.shown,
}) => computeClipTextLayout(
  textLength: 10,
  baseFontSize: 22,
  vertical: vertical,
  lineHeight: 1.65,
  background: const Color(0xFFFFFFFF),
  foreground: const Color(0xFF000000),
  highlight: const Color(0x66FFCC00),
  furigana: furigana,
);

void main() {
  // 归一化：彼0女1は2花3巻4桔5梗6で7す8（「。」被剥掉）。
  const String rubyBody = '<p>彼女は<ruby>花巻桔梗<rt>はなまききょう</rt></ruby>です。</p>';

  group('LyricsCueTextResolver.resolveClipSegments', () {
    test('book text with ruby replaces the ASR transcript', () {
      final List<LyricsCueText>? segs =
          LyricsCueTextResolver(_book(<String>[rubyBody])).resolveClipSegments(
            cues: <AudioCue>[
              _cue(0, 3, text: 'かのじょは'),
              _cue(3, 9, text: 'はなまききょうです'),
            ],
          );
      expect(segs, isNotNull);
      expect(segs!.map((LyricsCueText s) => s.text), <String>[
        '彼女は',
        '花巻桔梗です。',
      ]);
      expect(segs[0].rubies, isEmpty);
      final EpubRubyAnnotation ruby = segs[1].rubies.single;
      expect((ruby.start, ruby.end, ruby.reading), (0, 4, 'はなまききょう'));
    });

    test('cue boundary inside a ruby base moves out, ruby is kept whole', () {
      // cue 边界切在「花巻|桔梗」之间：切点挪到整颗 ruby 之后，读音不丢、不被切开。
      final List<LyricsCueText> segs = LyricsCueTextResolver(
        _book(<String>[rubyBody]),
      ).resolveClipSegments(cues: <AudioCue>[_cue(0, 5), _cue(5, 9)])!;
      expect(segs.map((LyricsCueText s) => s.text), <String>['彼女は花巻桔梗', 'です。']);
      expect(segs[0].rubies.single.reading, 'はなまききょう');
      expect(segs[1].rubies, isEmpty);
    });

    test('cue starting inside a ruby base extends back to the ruby start', () {
      final List<LyricsCueText> segs = LyricsCueTextResolver(
        _book(<String>[rubyBody]),
      ).resolveClipSegments(cues: <AudioCue>[_cue(5, 9)])!;
      expect(segs.single.text, '花巻桔梗です。');
      expect(segs.single.rubies.single.reading, 'はなまききょう');
    });

    test('selection wider than the cues is fully included (more is fine)', () {
      // 归一化：あ0い1う2か3き4く5さ6し7す8。cue 只认领「かきく」，选区盖住三句。
      final List<LyricsCueText> segs =
          LyricsCueTextResolver(
            _book(<String>['<p>あいう。かきく。さしす。</p>']),
          ).resolveClipSegments(
            cues: <AudioCue>[_cue(3, 6)],
            selectionSectionIndex: 0,
            selectionNormStart: 0,
            selectionNormEnd: 9,
          )!;
      expect(segs.single.text, 'あいう。かきく。さしす。');
    });

    test('selection in another section is ignored', () {
      final List<LyricsCueText> segs =
          LyricsCueTextResolver(
            _book(<String>['<p>あいう。かきく。さしす。</p>']),
          ).resolveClipSegments(
            cues: <AudioCue>[_cue(3, 6)],
            selectionSectionIndex: 1,
            selectionNormStart: 0,
            selectionNormEnd: 9,
          )!;
      expect(segs.single.text, 'かきく。');
    });

    test('unclaimed text between two cues goes to the earlier segment', () {
      // 中间「かきく」没被任何 cue 认领（跳读 / 漏转）：并进前一段，不丢。
      final List<LyricsCueText> segs = LyricsCueTextResolver(
        _book(<String>['<p>あいう。かきく。さしす。</p>']),
      ).resolveClipSegments(cues: <AudioCue>[_cue(0, 3), _cue(6, 9)])!;
      expect(segs.map((LyricsCueText s) => s.text), <String>[
        'あいう。かきく。',
        'さしす。',
      ]);
      expect(segs.map((LyricsCueText s) => s.text).join(), 'あいう。かきく。さしす。');
    });

    test('returns null when a cue has no book range or spans sections', () {
      final LyricsCueTextResolver resolver = LyricsCueTextResolver(
        _book(<String>['<p>あいう。</p>', '<p>かきく。</p>']),
      );
      final AudioCue unmatched = _cue(0, 3)..textFragmentId = 'srt://1';
      expect(resolver.resolveClipSegments(cues: <AudioCue>[unmatched]), isNull);
      expect(
        resolver.resolveClipSegments(
          cues: <AudioCue>[_cue(0, 3), _cue(0, 3, section: 1)],
        ),
        isNull,
      );
      expect(resolver.resolveClipSegments(cues: const <AudioCue>[]), isNull);
    });
  });

  group('withAudiobookClipBookText', () {
    test('swaps text and rubies, keeps the audio timing', () {
      const List<AudiobookClipCueSpan> spans = <AudiobookClipCueSpan>[
        AudiobookClipCueSpan(text: 'はなまききょう', startMs: 100, endMs: 900),
      ];
      const LyricsCueText book = LyricsCueText('花巻桔梗', <EpubRubyAnnotation>[
        EpubRubyAnnotation(start: 0, end: 4, reading: 'はなまききょう'),
      ]);
      final AudiobookClipCueSpan out = withAudiobookClipBookText(
        spans,
        const <LyricsCueText>[book],
      ).single;
      expect(out.text, '花巻桔梗');
      expect(out.rubies.single.reading, 'はなまききょう');
      expect((out.startMs, out.endMs), (100, 900));
    });

    test('null or mismatched book text leaves the spans untouched', () {
      const List<AudiobookClipCueSpan> spans = <AudiobookClipCueSpan>[
        AudiobookClipCueSpan(text: 'a', startMs: 0, endMs: 1),
      ];
      expect(identical(withAudiobookClipBookText(spans, null), spans), isTrue);
      expect(
        identical(
          withAudiobookClipBookText(spans, const <LyricsCueText>[]),
          spans,
        ),
        isTrue,
      );
    });
  });

  group('buildAudiobookClipHtml', () {
    const AudiobookClipTextSegment rubySeg = AudiobookClipTextSegment(
      text: '花巻桔梗です。',
      rubies: <EpubRubyAnnotation>[
        EpubRubyAnnotation(start: 0, end: 4, reading: 'はなまききょう'),
      ],
    );

    test('draws furigana as <ruby><rt> in both orientations', () {
      for (final bool vertical in <bool>[true, false]) {
        final String html = buildAudiobookClipHtml(
          segments: const <AudiobookClipTextSegment>[rubySeg],
          layout: _layout(vertical: vertical),
        );
        expect(
          html,
          contains('<ruby>花巻桔梗<rt>はなまききょう</rt></ruby>です。'),
          reason: 'vertical=$vertical',
        );
        expect(
          html,
          contains(
            vertical
                ? 'writing-mode: vertical-rl;'
                : 'writing-mode: horizontal-tb;',
          ),
        );
        expect(html, isNot(contains(r'$WRITINGMODE')));
        expect(html, isNot(contains(r'$FURIGANA')));
      }
    });

    test('emphasis touching a ruby underlines the whole ruby', () {
      final String html = buildAudiobookClipHtml(
        segments: const <AudiobookClipTextSegment>[
          AudiobookClipTextSegment(
            text: '花巻桔梗です。',
            rubies: <EpubRubyAnnotation>[
              EpubRubyAnnotation(start: 0, end: 4, reading: 'はなまききょう'),
            ],
            emphasis: AudiobookClipEmphasisRange(start: 2, end: 6),
          ),
        ],
        layout: _layout(),
      );
      expect(
        html,
        contains(
          '<span class="clip-sel"><ruby>花巻桔梗<rt>はなまききょう</rt></ruby></span>'
          '<span class="clip-sel">です</span>。',
        ),
      );
    });

    test('ruby text is HTML-escaped and invalid rubies render as plain', () {
      final String html = buildAudiobookClipHtml(
        segments: const <AudiobookClipTextSegment>[
          AudiobookClipTextSegment(
            text: 'a<b',
            rubies: <EpubRubyAnnotation>[
              EpubRubyAnnotation(start: 0, end: 3, reading: '<x>'),
              EpubRubyAnnotation(start: 1, end: 9, reading: 'oob'),
            ],
          ),
        ],
        layout: _layout(),
      );
      expect(html, contains('<ruby>a&lt;b<rt>&lt;x&gt;</rt></ruby>'));
      expect(html, isNot(contains('oob')));
    });

    test('furigana display follows the reader furiganaMode', () {
      String css(AudiobookClipFurigana f) => buildAudiobookClipHtml(
        segments: const <AudiobookClipTextSegment>[rubySeg],
        layout: _layout(furigana: f),
      );
      expect(
        css(AudiobookClipFurigana.hidden),
        contains('rt { display: none; }'),
      );
      expect(css(AudiobookClipFurigana.dimmed), contains('opacity: 0.45'));
      expect(
        css(AudiobookClipFurigana.shown),
        isNot(contains('display: none')),
      );

      expect(audiobookClipFuriganaFor('off'), AudiobookClipFurigana.shown);
      // toggle 在阅读器里是「点按揭示」，视频点不了，导出按显示。
      expect(audiobookClipFuriganaFor('toggle'), AudiobookClipFurigana.shown);
      expect(audiobookClipFuriganaFor('dimmed'), AudiobookClipFurigana.dimmed);
      expect(audiobookClipFuriganaFor('hidden'), AudiobookClipFurigana.hidden);
    });
  });

  group('pipeline wiring (source guard)', () {
    final String part = File(
      'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
    ).readAsStringSync();
    final String pipeline = File(
      'lib/src/media/audiobook/audiobook_clip_pipeline.dart',
    ).readAsStringSync();

    test('clip frame text comes from the EPUB via resolveClipSegments', () {
      expect(part, contains('.resolveClipSegments('));
      expect(pipeline, contains('withAudiobookClipBookText('));
      expect(pipeline, contains('rubies: cueSpans[i].rubies'));
    });

    test('one HTML renderer for dynamic frames and the static fallback', () {
      expect(part, contains('synthAudiobookClip('));
      expect(pipeline, contains('renderAudiobookClipFramesViaWebView('));
      expect(pipeline, contains('renderAudiobookClipStillViaWebView('));
      for (final String source in <String>[part, pipeline]) {
        expect(source, isNot(contains('renderAudiobookClipTextToPng')));
        expect(source, isNot(contains('renderAudiobookClipFrames(')));
      }
    });

    test('a native selection never falls back to the current sentence', () {
      // 选了多句却只导出当前句的声音 = 违背「选区音频至少都要包含」。
      expect(
        containsCodeLine(
          part,
          '(hasNativeSelection ? null : _currentSentenceAudioRange())',
        ),
        isTrue,
      );
    });
  });
}
