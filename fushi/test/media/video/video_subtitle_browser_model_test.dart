import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_model.dart';
import 'package:fushi_audio/fushi_audio.dart';

AudioCue _cue(int start, int end, String text) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = start
  ..textFragmentId = ''
  ..text = text
  ..startMs = start
  ..endMs = end
  ..audioFileIndex = 0;

void main() {
  final List<AudioCue> cues = <AudioCue>[
    for (int i = 0; i < 6; i++) _cue(i * 2000, i * 2000 + 1500, '第$i句'),
  ];
  final List<SubtitleBrowserSentence> sentences = subtitleBrowserSentences(
    cues,
  );

  SubtitleBrowserMineRange press(int pressed, int? current) =>
      SubtitleBrowserMineRange.fromPress(
        sentences: sentences,
        pressed: cues[pressed],
        current: current == null ? null : cues[current],
        grapheme: 1,
      )!;

  test('长按：当前句到所按句；往回按反过来连；没有当前句只取这一句', () {
    final SubtitleBrowserMineRange forward = press(3, 1);
    expect(<int>[forward.first, forward.last], <int>[1, 3]);
    expect(forward.word, (sentence: 3, line: 0, grapheme: 1));
    expect(forward.startMs, 2000);
    expect(forward.endMs, 7500);
    expect(forward.before.length, 2);
    expect(forward.after, isEmpty);

    final SubtitleBrowserMineRange back = press(1, 3);
    expect(<int>[back.first, back.last], <int>[1, 3]);
    expect(back.word.sentence, 1);
    expect(back.before, isEmpty);
    expect(back.after.length, 2);

    expect(press(2, null).length, 1);
  });

  test('不在字幕流里的行没有范围', () {
    expect(
      SubtitleBrowserMineRange.fromPress(
        sentences: sentences,
        pressed: _cue(90000, 91000, '别处'),
        current: cues[0],
        grapheme: 0,
      ),
      isNull,
    );
  });

  test('挪起止句：不越界、不交叉，词被挪出去时换到边上那句', () {
    final SubtitleBrowserMineRange range = press(3, 1);
    expect(range.moveFirst(-1).first, 0);
    expect(range.moveFirst(-5), same(range));
    expect(range.moveFirst(3), same(range), reason: '起点不能越过终点');
    final SubtitleBrowserMineRange shorter = range.moveLast(-1);
    expect(shorter.last, 2);
    expect(shorter.word, (sentence: 2, line: 0, grapheme: 0));
    expect(range.moveLast(1).word, range.word);
    expect(press(5, 5).canMoveLast(1), isFalse);
  });

  test('同一 ASS 样式同时显示的两行算一句', () {
    const SubtitleCueStyle style = SubtitleCueStyle(fontName: 'A');
    AudioCue styled(int start, int end, String text) => _cue(start, end, text)
      ..markup = SubtitleMarkup(
        plainText: text,
        spans: const <SubtitleSpan>[],
        cueStyle: style,
      );
    final List<SubtitleBrowserSentence> grouped = subtitleBrowserSentences(
      <AudioCue>[
        styled(0, 1000, '甲'),
        styled(0, 1000, '乙'),
        styled(2000, 3000, '丙'),
      ],
    );
    expect(grouped.length, 2);
    expect(grouped.first.cues.length, 2);
  });

  test('副字幕只取大半时间重叠的行，两条轨各自的调轴算进去', () {
    final List<AudioCue> secondary = <AudioCue>[
      _cue(0, 2200, 'previous'),
      _cue(2300, 3600, 'mine'),
      _cue(3400, 5000, 'next'),
    ];
    expect(subtitleBrowserSecondaryText(cues[1], secondary), 'mine');
    expect(
      subtitleBrowserSecondaryText(cues[1], <AudioCue>[
        _cue(12000, 13500, 'shifted'),
      ], secondaryShiftMs: -10000),
      'shifted',
    );
    expect(subtitleBrowserSecondaryText(cues[1], const <AudioCue>[]), '');
  });
}
