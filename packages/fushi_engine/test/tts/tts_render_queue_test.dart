import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 假制作端口：每次 run 都像真流程一样先建工作目录写个中间文件，然后按 [outcome]
/// 失败 / 成功（成功时与真流程一样删掉工作目录）。
class _FakeRunner implements TtsRenderRunner {
  _FakeRunner(this.workRoot);

  final Directory workRoot;
  String outcome = 'fail';
  String failureCode = 'synthesis_failed';
  String? failureDetail;

  /// 非 null 时失败抛「没配上的句子太多而停下」（带来由）。
  List<TtsUnvoicedCause>? stoppedCauses;

  @override
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) async {
    final Directory dir = ttsRenderJobWorkDir(workRoot, job.id);
    await dir.create(recursive: true);
    await File(p.join(dir.path, 'tts_000.m4a')).writeAsBytes(<int>[1, 2, 3]);
    if (outcome == 'fail') {
      final List<TtsUnvoicedCause>? causes = stoppedCauses;
      if (causes != null) {
        throw TtsRenderStopped(
          failureCode,
          detail: failureDetail,
          voice: failureDetail,
          causes: causes,
        );
      }
      throw TtsRenderFailure(failureCode, failureDetail);
    }
    await dir.delete(recursive: true);
    return (verified: false, flags: const <TtsRenderFlag>[]);
  }
}

Future<void> _untilTerminal(TtsRenderQueue queue, String id) async {
  bool terminal() {
    for (final TtsRenderJob job in queue.jobs) {
      if (job.id == id) return job.isTerminal;
    }
    return true;
  }

  if (terminal()) return;
  final Completer<void> done = Completer<void>();
  void listener() {
    if (terminal() && !done.isCompleted) done.complete();
  }

  queue.addListener(listener);
  await done.future.timeout(const Duration(seconds: 10));
  queue.removeListener(listener);
}

void main() {
  late Directory tmp;
  late Directory workRoot;
  late File store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('tts_render_queue_test_');
    workRoot = Directory(p.join(tmp.path, 'tts_render'));
    store = File(p.join(tmp.path, 'tts_render_jobs.json'));
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  TtsRenderQueue build(_FakeRunner runner) {
    int tick = 0;
    return TtsRenderQueue(
      store: store,
      workRoot: workRoot,
      runner: runner,
      now: () => DateTime.fromMillisecondsSinceEpoch(1000 + tick++),
    );
  }

  test('章节编码跨重启保留，旧任务默认 AAC', () async {
    final TtsRenderQueue queue = build(_FakeRunner(workRoot));
    final TtsRenderJob job = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
      opus: true,
    );
    final Map<String, Object?> json = job.toJson();
    expect(TtsRenderJob.fromJson(json).opus, isTrue);
    expect(TtsRenderJob.fromJson(json..remove('opus')).opus, isFalse);
    await _untilTerminal(queue, job.id);
    await queue.close();
  });

  test('排任务时记下会被整组替换的有声书；失败是「它变了」时重试才换成现在这一份', () async {
    String? existing = 'rev-1';
    final _FakeRunner runner = _FakeRunner(workRoot)..outcome = 'fail';
    final TtsRenderQueue queue = TtsRenderQueue(
      store: store,
      workRoot: workRoot,
      runner: runner,
      replacedAudiobook: (String bookKey) async => existing,
    );
    final TtsRenderJob job = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
    );
    expect(job.replaces, 'rev-1');
    expect(TtsRenderJob.fromJson(job.toJson()).replaces, 'rev-1');
    await _untilTerminal(queue, job.id);

    existing = 'rev-2';
    runner.failureCode = kTtsAudiobookChangedCode;
    await queue.retry(job.id);
    await _untilTerminal(queue, job.id);
    expect(job.replaces, 'rev-1', reason: '别的失败：重试不替用户答应替换另一份');

    await queue.retry(job.id);
    await _untilTerminal(queue, job.id);
    expect(job.replaces, 'rev-2');
    await queue.close();
  });

  test('准入判据拒收：enqueue 抛 TtsRenderRejected、不落清单；放行后照常排上', () async {
    final _FakeRunner runner = _FakeRunner(workRoot);
    final Set<String> blocked = <String>{'book-a'};
    final TtsRenderQueue queue = TtsRenderQueue(
      store: store,
      workRoot: workRoot,
      runner: runner,
      admission: (String bookKey) =>
          blocked.contains(bookKey) ? 'occupied' : null,
    );
    await expectLater(
      queue.enqueue(bookKey: 'book-a', title: 'A', presetId: 'v'),
      throwsA(
        isA<TtsRenderRejected>()
            .having((TtsRenderRejected e) => e.bookKey, 'bookKey', 'book-a')
            .having((TtsRenderRejected e) => e.reason, 'reason', 'occupied'),
      ),
    );
    expect(queue.jobs, isEmpty);
    expect(await store.exists(), isFalse);

    blocked.clear();
    final TtsRenderJob job = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
    );
    expect(queue.jobs.single.id, job.id);
    await _untilTerminal(queue, job.id);
    await queue.close();
  });

  test('准入判据同样管重试：被占着时不重新排上，任务原样留着', () async {
    final _FakeRunner runner = _FakeRunner(workRoot)..outcome = 'fail';
    bool blocked = false;
    final TtsRenderQueue queue = TtsRenderQueue(
      store: store,
      workRoot: workRoot,
      runner: runner,
      admission: (String _) => blocked ? 'occupied' : null,
    );
    final TtsRenderJob job = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
    );
    await _untilTerminal(queue, job.id);
    blocked = true;
    await expectLater(
      queue.retry(job.id),
      throwsA(isA<TtsRenderRejected>()),
    );
    expect(queue.jobs.single.status, TtsRenderJobStatus.failed);
    await queue.close();
  });

  test('remove 删清单条目的同时删掉它的工作目录', () async {
    final _FakeRunner runner = _FakeRunner(workRoot);
    final TtsRenderQueue queue = build(runner);
    final TtsRenderJob job = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
    );
    await _untilTerminal(queue, job.id);
    final Directory dir = ttsRenderJobWorkDir(workRoot, job.id);
    expect(dir.existsSync(), isTrue, reason: '失败任务的工作目录还在（可重试）');

    await queue.remove(job.id);
    expect(queue.jobs, isEmpty);
    expect(dir.existsSync(), isFalse);
    await queue.close();
  });

  test('同一本书排新任务时，之前已结束的任务连条目带目录一起删，别的书不动', () async {
    final _FakeRunner runner = _FakeRunner(workRoot);
    final TtsRenderQueue queue = build(runner);
    final TtsRenderJob first = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
    );
    await _untilTerminal(queue, first.id);
    final TtsRenderJob other = await queue.enqueue(
      bookKey: 'book-b',
      title: 'B',
      presetId: 'v',
    );
    await _untilTerminal(queue, other.id);
    final Directory firstDir = ttsRenderJobWorkDir(workRoot, first.id);
    final Directory otherDir = ttsRenderJobWorkDir(workRoot, other.id);
    expect(firstDir.existsSync(), isTrue);

    final TtsRenderJob second = await queue.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v2',
    );
    expect(second.id, isNot(first.id));
    await _untilTerminal(queue, second.id);

    expect(
      <String>[for (final TtsRenderJob j in queue.jobs) j.id],
      unorderedEquals(<String>[other.id, second.id]),
      reason: '每本书只留最新一条',
    );
    expect(firstDir.existsSync(), isFalse, reason: '被取代的任务目录要删');
    expect(otherDir.existsSync(), isTrue, reason: '别的书的目录不动');
    expect(ttsRenderJobWorkDir(workRoot, second.id).existsSync(), isTrue);
    await queue.close();
  });

  test('load 清掉清单里没有的孤儿工作目录，保留清单里的', () async {
    final _FakeRunner runner = _FakeRunner(workRoot);
    final TtsRenderQueue first = build(runner);
    final TtsRenderJob job = await first.enqueue(
      bookKey: 'book-a',
      title: 'A',
      presetId: 'v',
    );
    await _untilTerminal(first, job.id);
    await first.close();

    final Directory orphan = Directory(p.join(workRoot.path, 'stale-123'));
    await orphan.create(recursive: true);
    await File(p.join(orphan.path, 'mix.pcm')).writeAsBytes(<int>[0]);
    final File strayFile = File(p.join(workRoot.path, 'note.txt'));
    await strayFile.writeAsString('x');

    final TtsRenderQueue reopened = build(runner);
    await reopened.load();
    expect(orphan.existsSync(), isFalse);
    expect(ttsRenderJobWorkDir(workRoot, job.id).existsSync(), isTrue);
    expect(strayFile.existsSync(), isTrue, reason: '只清目录，不碰别的文件');
    expect(reopened.jobs.single.id, job.id);
    await reopened.close();
  });

  test('errorDetail 持久化到清单，重试时随 error 一起清空', () async {
    final _FakeRunner runner = _FakeRunner(workRoot)
      ..failureCode = 'tts_unsupportedParameter'
      ..failureDetail = 'instructions';
    final TtsRenderQueue first = build(runner);
    final TtsRenderJob job = await first.enqueue(
      bookKey: 'book-err-detail',
      title: 'B',
      presetId: 'v',
    );
    await _untilTerminal(first, job.id);
    expect(first.jobs.single.status, TtsRenderJobStatus.failed);
    expect(first.jobs.single.error, 'tts_unsupportedParameter');
    expect(first.jobs.single.errorDetail, 'instructions');
    await first.close();

    final TtsRenderQueue reopened = build(runner);
    await reopened.load();
    expect(reopened.jobs.single.error, 'tts_unsupportedParameter');
    expect(reopened.jobs.single.errorDetail, 'instructions');

    runner.failureCode = 'tts_rejected';
    runner.failureDetail = null;
    await reopened.retry(job.id);
    await _untilTerminal(reopened, job.id);
    expect(reopened.jobs.single.error, 'tts_rejected');
    expect(reopened.jobs.single.errorDetail, isNull);

    runner.outcome = 'done';
    await reopened.retry(job.id);
    await _untilTerminal(reopened, job.id);
    expect(reopened.jobs.single.status, TtsRenderJobStatus.done);
    expect(reopened.jobs.single.error, isNull);
    expect(reopened.jobs.single.errorDetail, isNull);
    await reopened.close();
  });

  test('停下（TtsRenderStopped）：来由记进任务并落盘，重试时清空', () async {
    final _FakeRunner runner = _FakeRunner(workRoot)
      ..failureCode = 'voice_failing'
      ..failureDetail = 'dead'
      ..stoppedCauses = const <TtsUnvoicedCause>[
        TtsUnvoicedCause(voice: 'dead', code: 'tts_serverError', lines: 12),
      ];
    final TtsRenderQueue first = build(runner);
    final TtsRenderJob job = await first.enqueue(
      bookKey: 'book-stopped',
      title: 'B',
      presetId: 'v',
    );
    await _untilTerminal(first, job.id);
    expect(first.jobs.single.status, TtsRenderJobStatus.failed);
    expect(first.jobs.single.error, 'voice_failing');
    expect(first.jobs.single.errorDetail, 'dead');
    expect(first.jobs.single.unvoicedCauses, runner.stoppedCauses);
    await first.close();

    final TtsRenderQueue reopened = build(runner);
    await reopened.load();
    expect(reopened.jobs.single.unvoicedCauses, runner.stoppedCauses);

    runner.outcome = 'done';
    await reopened.retry(job.id);
    await _untilTerminal(reopened, job.id);
    expect(reopened.jobs.single.status, TtsRenderJobStatus.done);
    expect(reopened.jobs.single.unvoicedCauses, isEmpty);
    await reopened.close();
  });
}
