import 'dart:collection';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_file_timeline.dart';
import 'package:fushi/src/media/audiobook/audiobook_section_cue_index.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset;

/// BUG-6295：全书时间轴起点查表、目录起点 cue 一遍算齐，结果与旧的逐条扫描 / 逐文件
/// 累加逐个一致。

AudioCue _cue({
  required int file,
  required int startMs,
  required int endMs,
  required String fragment,
}) => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = 'c'
  ..sentenceIndex = 0
  ..textFragmentId = fragment
  ..text = 't'
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = file;

String _hit(int section, int start) => SubtitleRematchCodec.encodeHit(
  sectionIndex: section,
  normCharStart: start,
  normCharEnd: start + 5,
);

/// 旧 `globalMsOfCue`：从第 0 个文件逐个累加。
int _oldGlobalMs(AudioCue cue, List<int> durations) {
  int base = 0;
  for (int i = 0; i < cue.audioFileIndex && i < durations.length; i++) {
    base += durations[i];
  }
  return base + cue.startMs;
}

/// 旧 `sectionCueFrom` / `sectionFirstCue`：每个目录项扫一遍全书 cue。
AudioCue? _oldStartCue(
  List<AudioCue> cues,
  List<int> durations,
  SectionCueAnchor anchor,
  StudyOffset? Function(SubtitleRematchFragment fragment) studyOffsetOf,
) {
  AudioCue? best;
  int bestMs = 0;
  for (final AudioCue cue in cues) {
    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag == null || frag.sectionIndex != anchor.section) continue;
    if (anchor.from.value > 0) {
      final StudyOffset? offset = studyOffsetOf(frag);
      if (offset == null || offset < anchor.from) continue;
    }
    final int ms = _oldGlobalMs(cue, durations);
    if (best == null || ms < bestMs) {
      best = cue;
      bestMs = ms;
    }
  }
  return best;
}

class _CountingList extends ListBase<int> {
  _CountingList(this._values);
  final List<int> _values;
  int reads = 0;

  @override
  int get length => _values.length;
  @override
  set length(int value) => throw UnsupportedError('fixed');
  @override
  int operator [](int index) {
    reads++;
    return _values[index];
  }

  @override
  void operator []=(int index, int value) => throw UnsupportedError('fixed');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('文件起点只在建表时读一遍时长，越界与负下标口径不变', () {
    final _CountingList durations = _CountingList(<int>[
      for (int i = 0; i < 10000; i++) i % 7,
    ]);
    final AudiobookFileTimeline timeline = AudiobookFileTimeline(durations);
    final int readsToBuild = durations.reads;
    expect(readsToBuild, lessThanOrEqualTo(durations.length * 2));
    int start = 0;
    for (int i = 0; i < durations.length; i++) {
      expect(timeline.startOfFile(i), start);
      start += i % 7;
    }
    expect(timeline.startOfFile(durations.length), start);
    expect(timeline.startOfFile(durations.length + 50), start);
    expect(timeline.startOfFile(-1), 0);
    expect(durations.reads, readsToBuild);
    expect(AudiobookFileTimeline.empty.startOfFile(3), 0);
  });

  test('目录起点 cue 与旧算法逐项一致（乱序 / 跨文件 / 换算不出 / 同时刻 / 章首）', () {
    // 每 7 个可匹配单位有一处换算不出；学习单位比可匹配坐标少，两者不能混用。
    StudyOffset? studyOffsetOf(SubtitleRematchFragment f) =>
        f.normCharStart % 7 == 3 ? null : StudyOffset(f.normCharStart * 2 ~/ 3);

    for (int seed = 0; seed < 40; seed++) {
      final Random random = Random(seed);
      final List<AudioCue> cues = <AudioCue>[
        for (int i = 0; i < 160; i++)
          () {
            final int startMs = random.nextInt(6) * 100;
            return _cue(
              file: random.nextInt(9),
              startMs: startMs,
              endMs: startMs + random.nextInt(3) * 100,
              fragment: random.nextInt(8) == 0
                  ? '#s$i'
                  : _hit(random.nextInt(6), random.nextInt(60)),
            );
          }(),
      ];
      final AudiobookPlayerController controller = AudiobookPlayerController();
      controller.setAllBookCues(cues);
      final List<int> durations = controller.fileDurationsMs;
      for (final AudioCue cue in cues) {
        expect(controller.globalMsOfCue(cue), _oldGlobalMs(cue, durations));
      }
      // 第 6、7 章没有 cue；偏移 0 / 负数是章首，50 起越过章尾。
      final List<SectionCueAnchor> anchors = <SectionCueAnchor>[
        for (int section = 0; section < 8; section++)
          for (final int from in <int>[0, 25, 3, 4, -1, 12, 50, 4])
            (section: section, from: StudyOffset(from)),
      ];
      final List<AudioCue?> got = controller.sectionStartCues(
        anchors,
        studyOffsetOf: studyOffsetOf,
      );
      expect(got, hasLength(anchors.length));
      for (int i = 0; i < anchors.length; i++) {
        expect(
          got[i],
          same(_oldStartCue(cues, durations, anchors[i], studyOffsetOf)),
          reason: 'seed $seed anchor ${anchors[i]}',
        );
      }
      controller.dispose();
    }
  });

  test('换 cue 列表后索引重建；就地改时长后起点跟着新时间轴走', () {
    final AudiobookPlayerController controller = AudiobookPlayerController();
    addTearDown(controller.dispose);
    final AudioCue a = _cue(
      file: 0,
      startMs: 0,
      endMs: 1000,
      fragment: _hit(0, 0),
    );
    final AudioCue b = _cue(
      file: 1,
      startMs: 0,
      endMs: 1000,
      fragment: _hit(1, 0),
    );
    controller.setAllBookCues(<AudioCue>[a, b]);
    expect(controller.sectionFirstCue(1), same(b));
    expect(controller.globalMsOfCue(b), 1000);

    a.endMs = 4000;
    controller.refreshCueTimings();
    expect(controller.globalMsOfCue(b), 4000);
    expect(controller.totalDuration, const Duration(milliseconds: 5000));

    final AudioCue c = _cue(
      file: 0,
      startMs: 0,
      endMs: 10,
      fragment: _hit(1, 0),
    );
    controller.setAllBookCues(<AudioCue>[c]);
    expect(controller.sectionFirstCue(1), same(c));
    expect(controller.sectionFirstCue(0), isNull);
  });
}
