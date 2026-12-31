import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/audiobook/live_transcript.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_transcribe_tasks_section.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show AudiobookAlignmentStep;
import 'package:fushi_engine/media/audiobook/audiobook_text_coverage.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:path/path.dart' as p;
import '../../helpers/download_task_browser_actions.dart';
import '../../helpers/real_until.dart';
import '../../helpers/shortcut_scope.dart';

/// 永不结束的转录（取消时按契约抛 Cancelled），让任务停在 running。
class _HangingTranscriber implements AudiobookTranscriber {
  @override
  Future<String> transcribe(
    AudiobookTranscribeJob job, {
    required void Function(AudiobookTranscribeJobPhase phase, double? progress)
    onProgress,
    required AudiobookTranscribeCancelToken cancel,
  }) {
    LiveTranscript.jobs[job] = LiveTranscript(
      job.audioPaths,
      (int _) => throw StateError('unexpected read'),
    )..update(1);
    onProgress(AudiobookTranscribeJobPhase.transcribing, 0.42);
    final Completer<String> c = Completer<String>();
    cancel.onCancel(() {
      if (!c.isCompleted) c.completeError(const AudiobookTranscribeCancelled());
    });
    return c.future;
  }
}

AudiobookTranscribeJob _job(
  AudiobookTranscribeJobStatus status, {
  AudiobookTranscribeJobPhase? phase,
  double? progress,
  String? error,
  String? resultKey,
}) => AudiobookTranscribeJob(
  id: '1',
  title: 'Book',
  audioPaths: const <String>['/a.mp3'],
  createdAt: 0,
  updatedAt: 0,
  status: status,
  phase: phase,
  progress: progress,
  error: error,
  resultKey: resultKey,
);

void main() {
  group('audiobookTranscribeJobStatusLabel', () {
    test('运行中带步骤与百分比;无进度只给步骤', () {
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(
            AudiobookTranscribeJobStatus.running,
            phase: AudiobookTranscribeJobPhase.transcribing,
            progress: 0.426,
          ),
        ),
        '${t.audiobook_transcribe_status_transcribing} · 43%',
      );
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(
            AudiobookTranscribeJobStatus.running,
            phase: AudiobookTranscribeJobPhase.downloadingModel,
          ),
        ),
        t.audiobook_transcribe_status_downloading_model,
      );
    });

    test('完成区分已入库与同名跳过;失败带原文', () {
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(AudiobookTranscribeJobStatus.done, resultKey: 'k'),
        ),
        t.audiobook_transcribe_status_done,
      );
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(AudiobookTranscribeJobStatus.done),
        ),
        t.audiobook_transcribe_status_skipped,
      );
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(AudiobookTranscribeJobStatus.failed, error: 'no speech'),
        ),
        contains('no speech'),
      );
    });
  });

  group('阶段 / 覆盖情况', () {
    test('加载模型与匹配正文有自己的状态；匹配不估百分比、带细分步骤', () {
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(
            AudiobookTranscribeJobStatus.running,
            phase: AudiobookTranscribeJobPhase.loadingModel,
          ),
        ),
        t.audiobook_transcribe_status_loading_model,
      );
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(
            AudiobookTranscribeJobStatus.running,
            phase: AudiobookTranscribeJobPhase.matching,
          )..alignmentStep = AudiobookAlignmentStep.finishing,
        ),
        '${t.audiobook_transcribe_status_matching} · '
        '${t.audiobook_transcribe_step_finishing}',
      );
    });

    test('完成且有覆盖情况：已入库后附覆盖率与命中句数', () {
      final AudiobookTranscribeJob job =
          _job(AudiobookTranscribeJobStatus.done, resultKey: 'k')
            ..coverage = const AudiobookTextCoverage(
              matchedCues: 99,
              totalCues: 100,
              coveredChars: 985,
              spanChars: 1000,
            );
      expect(
        audiobookTranscribeJobStatusLabel(job),
        '${t.audiobook_transcribe_status_done} · '
        '${t.audiobook_transcribe_coverage_text(pct: '98.5')} · '
        '${t.audiobook_transcribe_coverage_cues(matched: 99, total: 100)}',
      );
      // 任务卡标题行：百分比由卡片拼、覆盖率在摘要标签里，都不重复。
      expect(
        audiobookTranscribeJobStatusLabel(job, compact: true),
        t.audiobook_transcribe_status_done,
      );
      expect(
        audiobookTranscribeJobStatusLabel(
          _job(
            AudiobookTranscribeJobStatus.running,
            phase: AudiobookTranscribeJobPhase.transcribing,
            progress: 0.43,
          ),
          compact: true,
        ),
        t.audiobook_transcribe_status_transcribing,
      );
    });
  });

  testWidgets('队列任务并入统一任务列表:状态/进度/动作槽位正确', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('abts_');
    addTearDown(() => root.deleteSync(recursive: true));
    // 队列必须在真实 zone 里构造：它内部的落盘链从构造时的 Future 起链，
    // 那个 Future 若生在 fake-async zone，后续 then 回调要等 fake zone 冲刷
    // 微任务——而 runAsync 里永远等不到，整条用例挂到超时。
    late final AudiobookTranscribeImportQueue queue;
    await tester.runAsync(() async {
      queue = AudiobookTranscribeImportQueue(
        store: File(p.join(root.path, 'jobs.json')),
        transcriber: _HangingTranscriber(),
        importer:
            (
              AudiobookTranscribeJob job,
              String srt,
              AudiobookTranscribeImportSink sink,
            ) async => 'k',
      );
      await queue.enqueue(audioPaths: <String>['/a/01.mp3'], title: 'Running');
      await queue.enqueue(audioPaths: <String>['/b/01.mp3'], title: 'Waiting');
      // 让第一本进入 running。
      await untilReal(
        () => queue.jobs.first.progress != null,
        what: 'queue.jobs.first.progress != null',
      );
    });

    List<DownloadTaskEntry> entries = const <DownloadTaskEntry>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: AudiobookTranscribeTasksSection(
            queueOverride: queue,
            tasksBuilder: (BuildContext context, List<DownloadTaskEntry> e) {
              entries = e;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(entries.map((DownloadTaskEntry e) => e.title), <String>[
      'Running',
      'Waiting',
    ]);
    final DownloadTaskEntry running = entries.first;
    expect(running.kind, DownloadTaskKind.transcribe);
    expect(running.status, DownloadTaskStatus.active);
    expect(running.progress, closeTo(0.42, 1e-9));
    expect(running.actions.cancel, isNotNull);
    expect(running.actions.retry, isNull);
    expect(running.actions.clear, isNull);
    expect(entries.last.status, DownloadTaskStatus.queued);

    // 任务行详情里有阶段轨（转录中：前两格走过、第三格高亮）。
    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: withShortcutScope(
                DownloadTaskBrowser(tasks: <DownloadTaskEntry>[running]),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    // 已出第一段文本：行尾主操作是边转边读。
    expect(find.byKey(ValueKey<String>('${running.id}-read')), findsOneWidget);
    // 阶段轨在详情里：点开那一行就看得到。
    await tester.tap(find.text('Running'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // 详情里主操作仍是边转边读，取消另有一颗。
    expect(
      find.descendant(
        of: find.byKey(
          ValueKey<String>('download-task-detail-quick-${running.id}'),
        ),
        matching: find.text(t.audiobook_transcribe_read),
      ),
      findsOneWidget,
    );
    expect(downloadDetailAction(running.id, 'cancel'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-2-active')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asr-pipeline-stage-0-skipped')),
      findsOneWidget,
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: AudiobookTranscribeTasksSection(
            queueOverride: queue,
            tasksBuilder: (BuildContext context, List<DownloadTaskEntry> e) {
              entries = e;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // 取消正在跑的那本 → 列表随队列刷新,可重试/可移出。
    // 等的是「队列广播了终态」而不是「状态字段变了」：终态先写盘再通知，
    // 写盘是真实 IO，只在 runAsync 里推进。
    bool terminalNotified = false;
    void onChange() {
      if (queue.jobs.first.isTerminal) terminalNotified = true;
    }

    queue.addListener(onChange);
    await tester.runAsync(() async {
      await running.actions.cancel!();
      await untilReal(() => terminalNotified, what: 'terminalNotified');
    });
    queue.removeListener(onChange);
    expect(terminalNotified, isTrue);
    await tester.pump();
    final DownloadTaskEntry cancelled = entries.first;
    expect(cancelled.status, DownloadTaskStatus.cancelled);
    expect(cancelled.actions.retry, isNotNull);
    expect(cancelled.actions.clear, isNotNull);
    expect(cancelled.actions.cancel, isNull);

    await tester.runAsync(queue.close);
  });
}
