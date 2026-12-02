// 入库后增强队列的读写口（设计 §3.4）：入列 / 认领 / 结局 / 复位 / 重新获取的状态机。
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:test/test.dart';

const Set<(EnrichmentUnitType, EnrichmentJobKind)> _videoCover =
    <(EnrichmentUnitType, EnrichmentJobKind)>{
      (EnrichmentUnitType.video, EnrichmentJobKind.cover),
    };

void main() {
  late FushiDatabase db;
  late LibraryEnrichmentQueue queue;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    queue = LibraryEnrichmentQueue(db, clock: () => 1000);
  });

  tearDown(() => db.close());

  const EnrichmentUnit a = EnrichmentUnit.video('a');
  const EnrichmentUnit b = EnrichmentUnit.video('b');

  test('入列：新作业 pending；同一单元同一种类只有一行', () async {
    expect(await queue.enqueue(a, EnrichmentJobKind.cover), isTrue);
    expect(
      await queue.enqueue(a, EnrichmentJobKind.cover, inputSignature: 's1'),
      isTrue,
    );
    final EnrichmentJob job = (await queue.jobFor(a, EnrichmentJobKind.cover))!;
    expect(job.state, EnrichmentJobState.pending);
    expect(job.inputSignature, 's1', reason: '还在等的作业补上入列方给的签名');
    expect(await queue.outstandingCount(), 1);
  });

  test('认领按入列顺序、只认 handled 的种类；做完删行', () async {
    await queue.enqueue(a, EnrichmentJobKind.cover);
    await queue.enqueue(b, EnrichmentJobKind.fingerprint);
    await queue.enqueue(b, EnrichmentJobKind.cover);
    final EnrichmentJob first = (await queue.claimNext('w', _videoCover))!;
    expect(first.unit, a);
    expect(first.state, EnrichmentJobState.running);
    expect(first.claimedBy, 'w');
    final EnrichmentJob second = (await queue.claimNext('w', _videoCover))!;
    expect(second.unit, b);
    expect(second.kind, EnrichmentJobKind.cover);
    expect(await queue.claimNext('w', _videoCover), isNull);
    await queue.complete(first);
    expect(await queue.jobFor(a, EnrichmentJobKind.cover), isNull);
  });

  test('失败是终态：签名不变不再入列，签名变了才回到 pending', () async {
    await queue.enqueue(a, EnrichmentJobKind.cover);
    final EnrichmentJob job = (await queue.claimNext('w', _videoCover))!;
    await queue.fail(job, error: 'extract-failed', signature: '10:1');
    EnrichmentJob stored = (await queue.jobFor(a, EnrichmentJobKind.cover))!;
    expect(stored.state, EnrichmentJobState.failed);
    expect(stored.attempts, 1);
    expect(stored.lastError, 'extract-failed');
    expect(stored.claimedBy, isNull);

    expect(await queue.enqueue(a, EnrichmentJobKind.cover), isFalse);
    expect(
      await queue.enqueue(a, EnrichmentJobKind.cover, inputSignature: '10:1'),
      isFalse,
    );
    expect(await queue.claimNext('w', _videoCover), isNull);

    expect(
      await queue.enqueue(a, EnrichmentJobKind.cover, inputSignature: '20:2'),
      isTrue,
    );
    stored = (await queue.jobFor(a, EnrichmentJobKind.cover))!;
    expect(stored.state, EnrichmentJobState.pending);
    expect(stored.inputSignature, '20:2');
    expect(stored.lastError, isNull);
    expect(stored.attempts, 1, reason: '失败次数跨重试累计');
  });

  test('release 放回 pending；resetRunning 复位上一个进程留下的认领', () async {
    await queue.enqueue(a, EnrichmentJobKind.cover);
    await queue.enqueue(b, EnrichmentJobKind.cover);
    final EnrichmentJob ja = (await queue.claimNext('w', _videoCover))!;
    await queue.claimNext('w', _videoCover);
    await queue.release(ja);
    expect(
      (await queue.jobFor(a, EnrichmentJobKind.cover))!.state,
      EnrichmentJobState.pending,
    );
    expect(await queue.resetRunning(), 1);
    final EnrichmentJob jb = (await queue.jobFor(b, EnrichmentJobKind.cover))!;
    expect(jb.state, EnrichmentJobState.pending);
    expect(jb.claimedBy, isNull);
  });

  test('retryFailed 只放回 failed（可按种类收窄）', () async {
    await queue.enqueue(a, EnrichmentJobKind.cover);
    await queue.enqueue(b, EnrichmentJobKind.fingerprint);
    await queue.fail(
      (await queue.jobFor(a, EnrichmentJobKind.cover))!,
      error: 'x',
      signature: null,
    );
    await queue.fail(
      (await queue.jobFor(b, EnrichmentJobKind.fingerprint))!,
      error: 'y',
      signature: null,
    );
    expect(
      await queue.retryFailed(
        unitType: EnrichmentUnitType.video,
        kind: EnrichmentJobKind.cover,
      ),
      1,
    );
    expect(
      (await queue.jobFor(a, EnrichmentJobKind.cover))!.state,
      EnrichmentJobState.pending,
    );
    expect(
      (await queue.jobFor(b, EnrichmentJobKind.fingerprint))!.state,
      EnrichmentJobState.failed,
    );
    expect(
      await queue.failedJobs(
        unitType: EnrichmentUnitType.video,
        kind: EnrichmentJobKind.fingerprint,
      ),
      hasLength(1),
    );
  });

  test('pruneOrphans 删掉单元已不在的作业', () async {
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) '
      "VALUES ('a', 'a', 'D:/a.mkv')",
    );
    await queue.enqueue(a, EnrichmentJobKind.cover);
    await queue.enqueue(b, EnrichmentJobKind.cover);
    expect(
      await queue.pruneOrphans(
        unitType: EnrichmentUnitType.video,
        liveUnitsSql: 'SELECT book_uid FROM video_books',
      ),
      1,
    );
    expect(await queue.jobFor(a, EnrichmentJobKind.cover), isNotNull);
    expect(await queue.jobFor(b, EnrichmentJobKind.cover), isNull);
  });
}
