import 'package:test/test.dart';
import 'package:fushi/src/reader/lyrics_position_jump.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset, StudySpan;

AudioCue _cue(int index, {int section = 0, int? ns, int? ne, String? raw}) =>
    AudioCue()
      ..bookKey = 'book'
      ..chapterHref = 'ch.xhtml'
      ..sentenceIndex = index
      ..textFragmentId =
          raw ??
          SubtitleRematchCodec.encodeHit(
            sectionIndex: section,
            normCharStart: ns!,
            normCharEnd: ne!,
          )
      ..text = 's$index'
      ..startMs = index * 1000
      ..endMs = index * 1000 + 900
      ..audioFileIndex = 0;

/// 学习单位比 matchable 坐标「拉长一倍」：模拟章内大量标点 / 空白 / ruby 让两套坐标
/// 逐渐偏离（越往后差得越多）。
StudySpan? _doubled(SubtitleRematchFragment f) => (
  offset: StudyOffset(f.normCharStart * 2),
  length: (f.normCharEnd - f.normCharStart) * 2,
);

void main() {
  // matchable：A [0,10) · B [10,20) · C [20,30)
  // study   ：A [0,20) · B [20,40) · C [40,60)
  final List<AudioCue> cues = <AudioCue>[
    _cue(0, ns: 0, ne: 10),
    _cue(1, ns: 10, ne: 20),
    _cue(2, ns: 20, ne: 30),
  ];

  AudioCue? near(int offset, {CueStudyRangeOf studyRangeOf = _doubled}) =>
      audioCueNearStudyOffset(
        cues,
        section: 0,
        studyOffset: StudyOffset(offset),
        studyRangeOf: studyRangeOf,
      );

  test('按学习单位区间比较，不拿学习偏移直接比 matchable 坐标', () {
    // 学习偏移 25 落在 B 的学习区间 [20,40)；直接比 matchable 会错落到 C [20,30)。
    expect(near(25)?.sentenceIndex, 1);
    expect(near(45)?.sentenceIndex, 2);
    expect(near(0)?.sentenceIndex, 0);
    expect(near(19)?.sentenceIndex, 0);
  });

  test('书签和收藏回查猫だ的学习偏移 3，不能选中匹配区间 [0,8) 的前一句', () {
    // chapter_text_map_test 的 ABC 123𠮷猫だ：猫だ在匹配文本中位于 [8,10)，
    // 映射到学习单位后为 [3,5)。精确命中与字数跳转的相邻吸附语义不同。
    final List<AudioCue> chapter = <AudioCue>[
      _cue(0, ns: 0, ne: 8),
      _cue(1, ns: 8, ne: 10),
    ];
    AudioCue? exact(int offset) => audioCueNearStudyOffset(
      chapter,
      section: 0,
      studyOffset: StudyOffset(offset),
      studyRangeOf: (SubtitleRematchFragment f) => f.normCharStart == 8
          ? (offset: const StudyOffset(3), length: 2)
          : (offset: const StudyOffset(0), length: 3),
      requireCoverage: true,
    );
    expect(exact(2)?.sentenceIndex, 0);
    expect(exact(3)?.sentenceIndex, 1);
    expect(exact(4)?.sentenceIndex, 1);
    expect(exact(5), isNull);
  });

  test('落在两句之间取其后第一句，章尾之后取最后一句', () {
    final List<AudioCue> gapped = <AudioCue>[
      _cue(0, ns: 0, ne: 5),
      _cue(1, ns: 10, ne: 20),
    ];
    // study：[0,10) · [20,40)；15 在两句之间。
    expect(
      audioCueNearStudyOffset(
        gapped,
        section: 0,
        studyOffset: const StudyOffset(15),
        studyRangeOf: _doubled,
      )?.sentenceIndex,
      1,
    );
    expect(near(999)?.sentenceIndex, 2);
  });

  test('换算不出学习区间的 cue 不参与比较（不拿可匹配区间顶替）', () {
    expect(near(25, studyRangeOf: (_) => null), isNull);
    // 只有 B 换算不出：25 落在 A [0,20) 与 C [40,60) 之间，取其后第一句 C。
    expect(
      near(
        25,
        studyRangeOf: (SubtitleRematchFragment f) =>
            f.normCharStart == 10 ? null : _doubled(f),
      )?.sentenceIndex,
      2,
    );
  });

  test('只认本章的 fushi-cue:// 家族；没有可比的 cue 返回 null', () {
    final List<AudioCue> mixed = <AudioCue>[
      _cue(0, raw: '#s1'),
      _cue(1, section: 3, ns: 0, ne: 100),
    ];
    expect(
      audioCueNearStudyOffset(
        mixed,
        section: 0,
        studyOffset: const StudyOffset(10),
        studyRangeOf: _doubled,
      ),
      isNull,
    );
  });
}
