import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_db_ro_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> seedStudySegments(FushiDatabase db, int count) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    await db.batch((Batch b) {
      b.insertAll(db.studySegments, <StudySegmentsCompanion>[
        for (int i = 0; i < count; i++)
          StudySegmentsCompanion.insert(
            uid: 'seg-$i',
            deviceId: 'dev-1',
            mediaKind: i.isEven ? 'book' : 'video',
            mediaKey: 'media-${i % 40}',
            title: 'Media Title ${i % 40}',
            startAt: now - (count - i) * 1000,
            endAt: now - (count - i) * 1000 + 500,
            dateKey: '2026-12-${((i % 28) + 1).toString().padLeft(2, '0')}',
            hour: i % 24,
            durationMs: const Value<int>(30000),
            chars: const Value<int>(120),
            lookups: Value<int>(i % 5),
            updatedAt: now,
            profileId: const Value<int>(1),
          ),
      ]);
    });
  }

  test(
    'routes statistics and list queries to read-only connection, falls back inside transactions for read-your-writes',
    () async {
      final FushiDatabase db = FushiDatabase(tmp.path);
      addTearDown(db.close);

      await seedStudySegments(db, 20);
      await db
          .into(db.galgameSessions)
          .insert(
            GalgameSessionsCompanion.insert(
              gameId: 'g1',
              startMs: 1000,
              endMs: 4000,
              durationSeconds: 30,
              dateKey: '2026-12-01',
              profileId: const Value<int>(1),
              gameTitle: const Value<String>('Test VN'),
            ),
          );
      final int colId = await db
          .into(db.mediaCollections)
          .insert(
            MediaCollectionsCompanion.insert(
              name: 'Collection A',
              createdAt: 1000,
            ),
          );
      await db
          .into(db.mediaCollectionItems)
          .insert(
            MediaCollectionItemsCompanion.insert(
              collectionId: colId,
              mediaType: 'book',
              entryKey: 'book-1',
            ),
          );

      // 首次只读查询触发惰性开启独立只读连接，结果与主连接一致。
      expect(db.hasOpenReadOnlyConnection, isFalse);
      final List<StudySegmentRow> roSegments = await db.getStudySegments(
        profileId: 1,
      );
      final List<LookupMiningCounterRow> roCounters = await db
          .getStudySegmentLookupCounters(profileId: 1);
      final List<(String, String, int)> roGalDaily = await db
          .getGalgameDailySecondsByGame(profileId: 1);
      final Map<String, String> roGalTitles = await db
          .getGalgameSessionTitles();
      final List<MediaCollectionRow> roCols = await db.getAllMediaCollections();
      final List<MediaCollectionItemRow> roItems = await db
          .getAllCollectionItems();

      expect(db.hasOpenReadOnlyConnection, isTrue);
      expect(db.readOnlyCompletedQueries, greaterThanOrEqualTo(6));
      expect(roSegments, hasLength(20));
      expect(roCounters, isNotEmpty);
      expect(roGalDaily, <(String, String, int)>[('g1', '2026-12-01', 30)]);
      expect(roGalTitles, <String, String>{'g1': 'Test VN'});
      expect(roCols.map((MediaCollectionRow c) => c.name), <String>[
        'Collection A',
      ]);
      expect(roItems, hasLength(1));

      // 关闭只读分流对照主连接结果，确保逐行一致。
      db.useReadOnlyConnection = false;
      final List<StudySegmentRow> primarySegments = await db.getStudySegments(
        profileId: 1,
      );
      expect(
        roSegments.map((StudySegmentRow r) => r.uid).toList(),
        primarySegments.map((StudySegmentRow r) => r.uid).toList(),
      );
      db.useReadOnlyConnection = true;

      // 事务内必须回落主连接，保证立刻读到未提交的新写入。
      final int roBeforeTx = db.readOnlyCompletedQueries;
      await db.transaction(() async {
        await db
            .into(db.studySegments)
            .insert(
              StudySegmentsCompanion.insert(
                uid: 'seg-uncommitted',
                deviceId: 'dev-1',
                mediaKind: 'book',
                mediaKey: 'media-tx',
                title: 'In Tx',
                startAt: 1000,
                endAt: 2000,
                dateKey: '2026-12-30',
                hour: 10,
                updatedAt: 2000,
                profileId: const Value<int>(1),
              ),
            );
        final List<StudySegmentRow> inTx = await db.getStudySegments(
          profileId: 1,
        );
        expect(
          inTx.any((StudySegmentRow r) => r.uid == 'seg-uncommitted'),
          isTrue,
        );
      });
      expect(
        db.readOnlyCompletedQueries,
        roBeforeTx,
        reason: '事务内查询必须走主连接，不走只读连接',
      );

      // 事务提交后，事务外只读连接立即可见已提交写入。
      final List<StudySegmentRow> afterCommit = await db.getStudySegments(
        profileId: 1,
      );
      expect(
        afterCommit.any((StudySegmentRow r) => r.uid == 'seg-uncommitted'),
        isTrue,
      );
      expect(db.readOnlyCompletedQueries, greaterThan(roBeforeTx));
    },
  );

  test('read-only connection rejects write SQL statements', () async {
    final FushiDatabase db = FushiDatabase(tmp.path);
    addTearDown(db.close);

    await expectLater(
      db.selectReadOnlyForTesting(
        "INSERT INTO preferences (key, value) VALUES ('k', 'v')",
      ),
      throwsA(isA<Object>()),
    );
  });

  test(
    'enforces single-query timeout and releases WAL snapshot so checkpoint can truncate',
    () async {
      final FushiDatabase db = FushiDatabase(tmp.path);
      addTearDown(db.close);

      await db.setPref('k', 'v1');
      db.readOnlyQueryTimeout = const Duration(milliseconds: 25);

      // 生成足够多行以触发只读游标超时打断。
      await expectLater(
        db.selectReadOnlyForTesting(
          'WITH RECURSIVE cnt(x) AS ('
          '  SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < 5000000'
          ') SELECT x FROM cnt',
        ),
        throwsA(isA<FushiReadOnlyQueryTimeoutException>()),
      );

      // 超时后立即写入并做 TRUNCATE checkpoint：若快照残留，busy != 0 且 WAL 不截断。
      for (int i = 0; i < 100; i++) {
        await db.setPref('wal_probe_$i', 'payload_${'x' * 512}');
      }
      final List<QueryRow> ckpt = await db
          .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
          .get();
      expect(ckpt.single.read<int>('busy'), 0);
      final File walFile = File(p.join(tmp.path, '$fushiDatabaseFileName-wal'));
      expect(walFile.existsSync() ? walFile.lengthSync() : 0, 0);
    },
  );

  test(
    'corrupt sidecar recovery runs before read-only connection opens',
    () async {
      final FushiDatabase initial = FushiDatabase(tmp.path);
      await seedStudySegments(initial, 5);
      await initial.close();

      // 注入损坏的 -wal 侧车文件，确保只读连接不会抢在主连接恢复前打开。
      final File walFile = File(p.join(tmp.path, '$fushiDatabaseFileName-wal'));
      walFile.writeAsBytesSync(List<int>.filled(4096, 0xff));

      final FushiDatabase recovered = FushiDatabase(tmp.path);
      addTearDown(recovered.close);

      final List<StudySegmentRow> rows = await recovered.getStudySegments(
        profileId: 1,
      );
      expect(recovered.hasOpenReadOnlyConnection, isTrue);
      expect(rows, hasLength(5));
    },
  );

  test(
    'close() shuts down read-only isolate cleanly and releases file handles',
    () async {
      final Directory subDir = Directory(p.join(tmp.path, 'closable'))
        ..createSync(recursive: true);
      final FushiDatabase db = FushiDatabase(subDir.path);

      await db.getStudySegments(profileId: 1);
      expect(db.hasOpenReadOnlyConnection, isTrue);

      await db.close();
      expect(db.hasOpenReadOnlyConnection, isFalse);
      await expectLater(
        db.getStudySegments(profileId: 1),
        throwsA(isA<DatabaseWorkCancelledException>()),
      );

      // Windows 上若只读 isolate 句柄未释放，删除目录会抛 PathAccessException。
      subDir.deleteSync(recursive: true);
      expect(subDir.existsSync(), isFalse);
    },
  );

  test(
    'concurrent long statistics reads do not queue short UI reads and WAL checkpoints cleanly',
    () async {
      final FushiDatabase db = FushiDatabase(tmp.path);
      addTearDown(db.close);

      await seedStudySegments(db, 12000);
      await db.setPref('active_profile_id', '1');

      Future<({double p95Ms, double maxMs, int walPeakBytes, int walAfterCkpt})>
      measure({required bool readOnly}) async {
        db.useReadOnlyConnection = readOnly;
        final List<double> shortLatenciesMs = <double>[];
        final File walFile = File(
          p.join(tmp.path, '$fushiDatabaseFileName-wal'),
        );
        int walPeak = 0;

        for (int round = 0; round < 4; round++) {
          final Future<List<StudySegmentRow>> longRead = db.getStudySegments(
            profileId: 1,
          );
          final Future<List<LookupMiningCounterRow>> longAgg = db
              .getStudySegmentLookupCounters(profileId: 1);
          // 紧随长读发起主连接 UI 短读 + 少量写，观察排队延迟与 WAL 增长。
          for (int j = 0; j < 5; j++) {
            final Stopwatch sw = Stopwatch()..start();
            await db
                .customSelect(
                  'SELECT value FROM preferences WHERE "key" = ?',
                  variables: <Variable<Object>>[
                    Variable.withString('active_profile_id'),
                  ],
                )
                .get();
            sw.stop();
            shortLatenciesMs.add(sw.elapsedMicroseconds / 1000.0);
          }
          await db.setPref('wal_tick_$round', 'v_${'a' * 256}');
          if (walFile.existsSync()) {
            final int sz = walFile.lengthSync();
            if (sz > walPeak) walPeak = sz;
          }
          await Future.wait<Object>(<Future<Object>>[longRead, longAgg]);
        }

        shortLatenciesMs.sort();
        final int p95Idx = ((shortLatenciesMs.length - 1) * 0.95).round();
        final List<QueryRow> ckpt = await db
            .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
            .get();
        expect(ckpt.single.read<int>('busy'), 0);
        final int walAfter = walFile.existsSync() ? walFile.lengthSync() : 0;
        return (
          p95Ms: shortLatenciesMs[p95Idx],
          maxMs: shortLatenciesMs.last,
          walPeakBytes: walPeak,
          walAfterCkpt: walAfter,
        );
      }

      final ({double p95Ms, double maxMs, int walPeakBytes, int walAfterCkpt})
      singleConn = await measure(readOnly: false);
      final ({double p95Ms, double maxMs, int walPeakBytes, int walAfterCkpt})
      withRo = await measure(readOnly: true);

      // ignore: avoid_print
      print(
        '[#5592 bench 12k segments] '
        'single: short_p95=${singleConn.p95Ms.toStringAsFixed(2)}ms '
        'max=${singleConn.maxMs.toStringAsFixed(2)}ms '
        'wal_peak=${singleConn.walPeakBytes}B wal_after_ckpt=${singleConn.walAfterCkpt}B | '
        'read_only: short_p95=${withRo.p95Ms.toStringAsFixed(2)}ms '
        'max=${withRo.maxMs.toStringAsFixed(2)}ms '
        'wal_peak=${withRo.walPeakBytes}B wal_after_ckpt=${withRo.walAfterCkpt}B',
      );

      expect(db.readOnlyCompletedQueries, greaterThanOrEqualTo(8));
      expect(withRo.walAfterCkpt, 0);
      expect(withRo.p95Ms, lessThan(singleConn.p95Ms));
    },
  );
}
