// 入库后增强 worker 的作业结局闭合（设计 §3.4）：认领之后，handler 的任何抛出都把这一行落成
// 终态再上抛 / 记录；drain 只数本 worker 能认领的 pending，不会为 running 空转。
import 'dart:async';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:test/test.dart';

/// 记下引擎日志（区分可恢复 / 致命）。
final class _RecordingLog implements EngineLogSink {
  final List<String> logged = <String>[];
  final List<String> fatal = <String>[];

  @override
  void log(String source, Object error, [StackTrace? stack]) =>
      logged.add('$source: $error');

  @override
  void logDiagnostic(String source, Object info) {}

  @override
  void logFatal(String source, Object error, [StackTrace? stack]) =>
      fatal.add('$source: $error');
}

/// 只入列一条作业、做的时候按 [runError] / [signatureError] 抛的 handler。
final class _ThrowingHandler implements EnrichmentHandler {
  _ThrowingHandler({required this.runError, this.signatureError});

  final Object runError;
  final Object? signatureError;
  int runs = 0;

  @override
  EnrichmentUnitType get unitType => EnrichmentUnitType.video;

  @override
  EnrichmentJobKind get kind => EnrichmentJobKind.cover;

  @override
  Future<void> plan(LibraryEnrichmentQueue queue) async {
    await queue.enqueue(const EnrichmentUnit.video('u1'), kind);
  }

  @override
  Stream<void> planTriggers() => const Stream<void>.empty();

  @override
  Stream<void> unblocked() => const Stream<void>.empty();

  @override
  Future<String?> signatureOf(EnrichmentUnit unit) async {
    final Object? error = signatureError;
    // 要抛的是 Exception 与 Error 两类（静态类型只能是 Object），原样抛出。
    if (error != null) Error.throwWithStackTrace(error, StackTrace.current);
    return 'sig';
  }

  @override
  Future<EnrichmentOutcome> run(
    EnrichmentJob job,
    DatabaseWorkToken token,
  ) async {
    runs++;
    Error.throwWithStackTrace(runError, StackTrace.current);
  }
}

void main() {
  late FushiDatabase db;
  late _RecordingLog log;
  late EngineLogSink previousLog;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    log = _RecordingLog();
    previousLog = engineLog;
    engineLog = log;
  });

  tearDown(() async {
    engineLog = previousLog;
    await db.close();
  });

  Future<List<Map<String, Object?>>> jobs() async => <Map<String, Object?>>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT state, input_signature, last_error, attempts, '
              'claimed_by FROM library_enrichment_jobs',
            )
            .get())
      row.data,
  ];

  LibraryEnrichmentWorker workerWith(EnrichmentHandler handler) =>
      LibraryEnrichmentWorker(
        db,
        handlers: <EnrichmentHandler>[handler],
        workerId: 'test',
      );

  test(
    'run 与 signatureOf 都抛 Exception：作业落成 failed（签名 null），drain 结束',
    () async {
      final _ThrowingHandler handler = _ThrowingHandler(
        runError: const FormatException('db busy'),
        signatureError: const FormatException('db busy again'),
      );
      final LibraryEnrichmentWorker worker = workerWith(handler);
      addTearDown(worker.stop);
      worker.start();
      await worker.drain().timeout(const Duration(seconds: 20));

      final Map<String, Object?> job = (await jobs()).single;
      expect(job['state'], 'failed');
      expect(job['input_signature'], isNull);
      expect(job['last_error'], contains('db busy'));
      expect(job['claimed_by'], isNull);
      expect(handler.runs, 1);
      expect(log.fatal, isEmpty, reason: '运行期失败不是致命错误');

      // 再 drain 一次：签名还是拿不到，作业留在 failed，不重跑、不空转。
      await worker.drain().timeout(const Duration(seconds: 20));
      expect(handler.runs, 1);
    },
  );

  test('run 抛编程错误：作业先落成 failed，再上报致命错误、worker 停下，drain 结束', () async {
    final _ThrowingHandler handler = _ThrowingHandler(
      runError: StateError('handler bug'),
    );
    final LibraryEnrichmentWorker worker = workerWith(handler);
    addTearDown(worker.stop);
    final Completer<void> unhandled = Completer<void>();
    await runZonedGuarded(
      () async {
        worker.start();
        await worker.drain().timeout(const Duration(seconds: 20));
      },
      (Object error, StackTrace stack) {
        if (!unhandled.isCompleted) unhandled.complete();
      },
    );

    final Map<String, Object?> job = (await jobs()).single;
    expect(job['state'], 'failed');
    expect(job['input_signature'], 'sig');
    expect(job['last_error'], contains('handler bug'));
    expect(log.fatal.single, contains('handler bug'));
    expect(unhandled.isCompleted, isFalse, reason: '循环的 future 不带着错误结束');
    // 停下的 worker 不再认领。
    await worker.drain().timeout(const Duration(seconds: 20));
    expect(handler.runs, 1);
  });

  test('drain 不数 running：本 worker 认领不到的 running 不让 drain 空转', () async {
    final LibraryEnrichmentWorker worker = workerWith(
      _ThrowingHandler(runError: const FormatException('x')),
    );
    addTearDown(worker.stop);
    worker.start();
    await worker.drain().timeout(const Duration(seconds: 20));
    // 起动复位之后才出现的 running（同一类作业、别的认领者）：本 worker 永远认领不到它。
    await db.customStatement(
      'INSERT INTO library_enrichment_jobs (unit_type, unit_uid, job_kind, '
      "state, claimed_by, created_at, updated_at) VALUES ('video', 'other', "
      "'cover', 'running', 'other-process', 1, 1)",
    );
    expect(await LibraryEnrichmentQueue(db).pendingCount(), 0);
    await worker.drain().timeout(const Duration(seconds: 20));
  });
}
