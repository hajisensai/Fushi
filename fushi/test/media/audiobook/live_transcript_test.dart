import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/media/audiobook/live_transcript_reader.dart';

String segment(int file, int ms, String text) =>
    '${jsonEncode(AsrTranscribedSegment(audioFileIndex: file, startMs: ms, endMs: ms + 900, tokens: <String>[text], tokenTimesMs: <int>[ms]).toJson())}\n';

void main() {
  test('完整行增量读取，乱序组批、多文件、重开和最终稿共用同一播放位置', () async {
    final Directory dir = await Directory.systemTemp.createTemp('live-asr');
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/segments.jsonl');
    final List<int> tail = utf8.encode(segment(0, 0, '早'));
    final int split = tail.indexOf(utf8.encode('早').first) + 1;
    await file.writeAsBytes(<int>[
      ...utf8.encode(segment(0, 1000, '晚')),
      ...tail.take(split),
    ]);
    final LiveTranscript live = LiveTranscript(<String>[
      'a',
      'b',
    ], (int offset) => readTranscriptBatch(file, offset));
    int notifications = 0;
    live.addListener(() => notifications++);
    live.update(1);
    live.update(1);
    expect(notifications, 1);
    final TranscriptCursor cursor = TranscriptCursor();
    await cursor.refresh(live);
    expect(cursor.cues.single.text, '晚');
    expect(cursor.active(0, 1100), 0);
    expect(cursor.active(0, 2100), -1);
    await file.writeAsBytes(<int>[
      ...tail.skip(split),
      ...utf8.encode(segment(1, 0, '次')),
    ], mode: FileMode.append);
    live.update(3);
    await cursor.refresh(live);
    expect(cursor.cues.map((AsrCue c) => c.text), <String>['早', '晚', '次']);
    expect(cursor.active(0, 1100), 1);
    expect(cursor.active(1, 100), 2);
    final TranscriptCursor reopened = TranscriptCursor();
    await reopened.refresh(live);
    expect(reopened.cues.length, 3);
    final File srt = File('${dir.path}/full.srt');
    await srt.writeAsString(
      '1\n00:00:00,000 --> 00:00:01,900\n甲\n\n2\n00:00:02,000 --> 00:00:02,900\n乙\n',
    );
    live.finish(
      AsrTranscribeResult(
        srtPath: srt.path,
        segmentsPath: file.path,
        cueCount: 2,
        segmentCount: 3,
        totalMs: 3000,
        fileDurationsMs: const <int>[2000, 1000],
      ),
    );
    await cursor.refresh(live);
    expect(cursor.complete, isTrue);
    expect(cursor.cues[cursor.active(1, 100)].text, '乙');
    expect(cursor.active(1, 900), -1);
    expect(cursor.cues.length, 2);
  });

  test('按时刻找句子：跨文件、句间空白、早于首句与空稿都有落点', () {
    AsrCue cue(int file, int ms) => AsrCue(
      audioFileIndex: file,
      startMs: ms,
      endMs: ms + 900,
      text: '$file/$ms',
    );
    final List<AsrCue> cues = <AsrCue>[
      cue(0, 500),
      cue(0, 2000),
      cue(1, 500),
      cue(1, 2000),
    ];
    expect(transcriptIndexAt(cues, 0, 2000), 1);
    expect(transcriptIndexAt(cues, 0, 9000), 1);
    expect(transcriptIndexAt(cues, 1, 1500), 2);
    expect(transcriptIndexAt(cues, 1, 0), 1);
    expect(transcriptIndexAt(cues, 0, 0), 0);
    expect(transcriptIndexAt(const <AsrCue>[], 3, 100), 0);
  });

  test('取消后不读下一轮重写的断点', () async {
    final LiveTranscript live = LiveTranscript(<String>[
      'a',
    ], (int offset) => throw StateError('unexpected read'));
    live.update(1);
    live.stop();
    live.update(2);
    expect(live.count, 1);
    await TranscriptCursor().refresh(live);
  });

  testWidgets('跟读列表可跳句，可以在长稿中直接定位', (WidgetTester tester) async {
    final List<AsrCue> cues = List<AsrCue>.generate(
      5000,
      (int i) => AsrCue(
        audioFileIndex: 1,
        startMs: i * 1000,
        endMs: i * 1000 + 900,
        text: 'line $i',
      ),
    );
    AsrCue? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: TranscriptLines(
          cues: cues,
          active: 4000,
          anchor: 4000,
          follow: true,
          onBrowse: () {},
          onSeek: (AsrCue c) => selected = c,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('line 4000'), findsOneWidget);
    await tester.tap(find.text('line 4001'));
    expect(selected, cues[4001]);
  });
}
