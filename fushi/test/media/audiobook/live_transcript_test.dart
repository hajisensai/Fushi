import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/media/audiobook/live_transcript_reader.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

import '../../helpers/fake_just_audio.dart';
import '../../helpers/pump_real_until.dart';

String segment(int file, int ms, String text) =>
    '${jsonEncode(AsrTranscribedSegment(audioFileIndex: file, startMs: ms, endMs: ms + 900, tokens: <String>[text], tokenTimesMs: <int>[ms]).toJson())}\n';

AsrCue _cue(int ms, String text) =>
    AsrCue(audioFileIndex: 0, startMs: ms, endMs: ms + 900, text: text);

/// just_audio 载入时取消流订阅等的是根 zone 的 future，只 pump 假时钟永远等不到，
/// 每帧之间要让真实事件循环转一圈。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 等 [finder] 出现（断言读的那份状态），不按轮数猜。
Future<void> _until(WidgetTester tester, Finder finder, String what) =>
    pumpRealUntil(
      tester,
      () => finder.evaluate().isNotEmpty,
      what: what,
      pumpStep: const Duration(milliseconds: 100),
    );

Future<void> _openReader(WidgetTester tester, LiveTranscript live) async {
  installFakeJustAudio();
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => unawaited(showLiveTranscript(context, live)),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _settle(tester);
}

Future<void> _closeReader(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _settle(tester);
}

Finder _button(IconData icon) => find.byWidgetPredicate(
  (Widget w) => w is FushiIconButton && w.icon == icon,
);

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

  testWidgets('文稿读取失败后下一批读成功，错误提示随之消失', (WidgetTester tester) async {
    bool broken = true;
    final LiveTranscript live = LiveTranscript(<String>['a.mp3'], (
      int offset,
    ) async {
      if (broken) throw const FileSystemException('busy');
      return (offset: 1, cues: <AsrCue>[_cue(0, '早')]);
    });
    live.update(1);
    await _openReader(tester, live);
    expect(find.text(t.audiobook_transcribe_preview_error), findsOneWidget);

    broken = false;
    live.update(2);
    await _until(tester, find.text('早'), '下一批读成功');
    expect(find.text('早'), findsOneWidget);
    expect(find.text(t.audiobook_transcribe_preview_error), findsNothing);
    await _closeReader(tester);
  });

  testWidgets('读取期间到达的通知不因这一轮失败而丢失', (WidgetTester tester) async {
    final Completer<TranscriptBatch> first = Completer<TranscriptBatch>();
    int reads = 0;
    final LiveTranscript live = LiveTranscript(<String>['a.mp3'], (int offset) {
      if (reads++ == 0) return first.future;
      return Future<TranscriptBatch>.value((
        offset: 1,
        cues: <AsrCue>[_cue(0, '早')],
      ));
    });
    live.update(1);
    await _openReader(tester, live);
    live.update(2);
    first.completeError(const FileSystemException('busy'));
    await _until(tester, find.text('早'), '补读到那一批');
    expect(reads, 2);
    expect(find.text('早'), findsOneWidget);
    expect(find.text(t.audiobook_transcribe_preview_error), findsNothing);
    await _closeReader(tester);
  });

  testWidgets('音频失败不被文稿刷新抹掉，再次点句播放成功才清除', (WidgetTester tester) async {
    int reads = 0;
    final LiveTranscript live = LiveTranscript(<String>['a.mp3'], (
      int offset,
    ) async {
      final int n = reads++;
      return (offset: n + 1, cues: <AsrCue>[_cue(n * 1000, 'line $n')]);
    });
    live.update(1);
    await _openReader(tester, live);
    failFakeAudioPlay(Exception('no output device'));
    await tester.tap(_button(FushiIcons.play));
    await _until(
      tester,
      find.text(t.audiobook_transcribe_preview_error),
      '播放失败的提示',
    );
    expect(find.text(t.audiobook_transcribe_preview_error), findsOneWidget);
    expect(_button(FushiIcons.play), findsOneWidget, reason: '没播起来不能显示暂停');

    live.update(2);
    await _until(tester, find.text('line 1'), '第二批文稿');
    expect(find.text('line 1'), findsOneWidget);
    expect(find.text(t.audiobook_transcribe_preview_error), findsOneWidget);

    failFakeAudioPlay(null);
    await tester.tap(find.text('line 0'));
    await _until(tester, _button(FushiIcons.pause), '播起来了');
    expect(find.text(t.audiobook_transcribe_preview_error), findsNothing);
    expect(_button(FushiIcons.pause), findsOneWidget);
    await _closeReader(tester);
  });

  testWidgets('关闭窗口后撤掉转录监听', (WidgetTester tester) async {
    int reads = 0;
    final LiveTranscript live = LiveTranscript(<String>['a.mp3'], (
      int offset,
    ) async {
      reads++;
      return (offset: offset, cues: <AsrCue>[]);
    });
    live.update(1);
    await _openReader(tester, live);
    expect(reads, 1);
    await _closeReader(tester);
    live.update(2);
    await _settle(tester);
    expect(reads > 1, isFalse, reason: '窗口关了就不该再读');
  });
}
