import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

import '../helpers/video_progress_seed.dart';

Future<FushiDatabase> _openDb() async {
  final db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

VideoBooksCompanion _book() => VideoBooksCompanion(
  bookUid: Value('video/1'),
  title: Value('Sample'),
  videoPath: Value(rootRegistry.toStored('/abs/sample.mp4')),
  subtitleFormat: Value('srt'),
);

void main() {
  group('VideoBooks table', () {
    test('upsert and retrieve by bookUid', () async {
      final db = await _openDb();
      await db.upsertVideoBook(_book());
      final row = await db.getVideoBookByBookUid('video/1');
      expect(row, isNotNull);
      expect(row!.title, 'Sample');
      expect(row.lastPositionMs, 0);
    });

    test('progress store position reads back through the row view', () async {
      final db = await _openDb();
      await db.upsertVideoBook(_book());
      await VideoProgressStore.of(
        db,
      ).putPosition(VideoProgressKey('video/1'), positionMs: 12345, at: 1700);
      final row = await db.getVideoBookByBookUid('video/1');
      expect(row!.lastPositionMs, 12345);
    });

    test(
      'upsert with same bookUid updates in place (no duplicate row)',
      () async {
        final db = await _openDb();
        await db.upsertVideoBook(_book());
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value('video/1'),
            title: Value('Updated'),
            videoPath: Value(rootRegistry.toStored('/abs/sample2.mp4')),
          ),
        );
        await seedVideoProgress(db, 'video/1', positionMs: 999);
        final row = await db.getVideoBookByBookUid('video/1');
        expect(row!.title, 'Updated');
        expect(rootRegistry.resolveNullable(row.videoPath), '/abs/sample2.mp4');
        expect(row.lastPositionMs, 999);
        final all = await db.select(db.videoBookEntries).get();
        expect(all, hasLength(1));
      },
    );
  });
}
