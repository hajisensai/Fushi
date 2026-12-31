// tests-for-changes: packages/fushi_core/lib/src/database/database_row_undo.part.dart

// 逐行撤销日志（recordRowUndo / applyRowUndo）：删视频连带清掉的每张表都放得回来；之后又
// 变过的行不动；记录结束后不留触发器；列值按存储类型原样往返。
import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> video(String uid) => db
      .into(db.videoBooks)
      .insert(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: StoredPath.external('/$uid.mkv'),
        ),
      );

  Future<Map<String, List<String>>> dump() async {
    final Map<String, List<String>> out = <String, List<String>>{};
    for (final TableInfo<Table, Object?> t in db.allTables) {
      if (t.actualTableName.startsWith('managed_file')) continue;
      out[t.actualTableName] = <String>[
        for (final QueryRow r
            in await db
                .customSelect('SELECT * FROM "${t.actualTableName}"')
                .get())
          '${r.data}',
      ]..sort();
    }
    return out;
  }

  Future<int> tempObjects() async =>
      (await db
              .customSelect(
                "SELECT COUNT(*) AS n FROM sqlite_temp_master WHERE name LIKE 'fushi_row_undo%'",
              )
              .getSingle())
          .read<int>('n');

  RowUndoLog roundTrip(RowUndoLog log) => RowUndoLog.fromJson(
    jsonDecode(jsonEncode(log.toJson())) as List<Object?>,
  );

  test('删视频连带的写入（标签、合集成员、移空的合集）全部放回', () async {
    await video('v1');
    await video('v2');
    final int tag = await db.createTag('t', 1);
    await db.addTagToVideoBook('v1', tag);
    final int alone = await db.createMediaCollection('Alone');
    await db.addToCollection(alone, MediaKind.video, 'v1');
    await db.addTagToCollection(alone, tag);
    final int both = await db.createMediaCollection('Both');
    await db.addToCollection(both, MediaKind.video, 'v1');
    await db.addToCollection(both, MediaKind.video, 'v2');
    final Map<String, List<String>> before = await dump();

    final (List<VideoBookRow> rows, RowUndoLog log) = await db.recordRowUndo(
      () => db.deleteVideoBooks(<String>['v1']),
    );
    expect(rows.single.bookUid, 'v1');
    expect(await db.getMediaCollectionById(alone), isNull);
    expect(await tempObjects(), 0);

    final RowUndoResult result = await db.applyRowUndo(roundTrip(log));
    expect(result.skipped, isEmpty);
    expect(await dump(), before);
    expect((await db.applyRowUndo(log)).applied, isEmpty);
  });

  test('记录期间改的偏好不记、不放回', () async {
    await db.setPref('undo_probe', 'before');
    final (_, RowUndoLog log) = await db.recordRowUndo(() async {
      await video('v1');
      await db.setPref('undo_probe', 'after');
    });
    expect(<String>{
      for (final RowUndoEntry e in log.entries) e.table,
    }, isNot(contains('preferences')));
    await db.applyRowUndo(roundTrip(log));
    expect(await db.getPref('undo_probe'), 'after');
  });

  test('改过的列只在仍是改后的值时放回；加进来的行没变过才删', () async {
    await video('v1');
    await video('v2');
    final (_, RowUndoLog log) = await db.recordRowUndo(() async {
      await db.updateVideoBookTitle('v1', 'x1');
      await db.updateVideoBookTitle('v2', 'x2');
      await video('n1');
      await video('n2');
    });
    await db.updateVideoBookTitle('v2', 'mine');
    await db.updateVideoBookTitle('n2', 'mine');
    final RowUndoResult result = await db.applyRowUndo(roundTrip(log));
    expect(result.skipped, isNotEmpty);
    expect(
      <String, String>{
        for (final VideoBookRow r in await db.allVideoBooks())
          r.bookUid: r.title,
      },
      <String, String>{'v1': 'v1', 'v2': 'mine', 'n2': 'mine'},
    );
  });

  test('外键指向的行已不在：跳过那一行，不抛错', () async {
    await video('v1');
    final int tag = await db.createTag('t', 1);
    await db.addTagToVideoBook('v1', tag);
    final (_, RowUndoLog log) = await db.recordRowUndo(
      () => db.deleteVideoBooks(<String>['v1']),
    );
    await db.deleteTag(tag);
    final RowUndoResult result = await db.applyRowUndo(log);
    expect(result.skipped.map((RowUndoEntry e) => e.table), <String>[
      db.tagAssignments.actualTableName,
    ]);
    expect((await db.allVideoBooks()).single.bookUid, 'v1');
  });

  test('写入抛错：连同触发器一起回滚', () async {
    await video('v1');
    await expectLater(
      db.recordRowUndo(() async {
        await db.deleteVideoBooks(<String>['v1']);
        throw StateError('stop');
      }),
      throwsStateError,
    );
    expect((await db.allVideoBooks()).single.bookUid, 'v1');
    expect(await tempObjects(), 0);
  });

  test('二进制、浮点、带引号换行的文本原样往返', () async {
    final RowUndoLog log = RowUndoLog(const <RowUndoEntry>[]);
    expect(roundTrip(log).entries, isEmpty);
    await video('q"\'\n\\');
    final Map<String, List<String>> before = await dump();
    final (_, RowUndoLog real) = await db.recordRowUndo(() async {
      await db.deleteVideoBooks(<String>['q"\'\n\\']);
    });
    await db.applyRowUndo(roundTrip(real));
    expect(await dump(), before);
  });

  test('日志里的表在本库没有：拒绝，什么都不动', () async {
    await expectLater(
      db.applyRowUndo(
        const RowUndoLog(<RowUndoEntry>[
          RowUndoEntry(
            RowUndoOp.delete,
            'no_such_table',
            before: <String, Object?>{'id': 1},
          ),
        ]),
      ),
      throwsFormatException,
    );
  });
}
