// v187 段 12（用户 2026-12-17「删掉视频文件，留下记录和封面纪念」）：`video_books` 加
// 「已归档」时刻列 `archived_at`，视频库读模型视图 `video_book_entries` 投影它。
//
// 钉两件事：
// - 186 形状的库（视图是 v183 建的那份、表里没有 archived_at）升级后：列在、存量行全是 null
//   （没有一行被误当归档），视图按当前定义重建、读得出新列，行数据不丢；
// - v183 建视图用的是冻结的 DDL（[kV183VideoBookEntriesViewSql]），不随当前视图定义变：
//   旧步骤在列还没加的阶段建视图，若引用新列，后面任何 ALTER TABLE 都会报 "error in view"。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/h1_progress.dart'
    show kV183VideoBookEntriesViewSql;
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_arch_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('v183 冻结的视图 DDL 不引用 archived_at', () {
    expect(kV183VideoBookEntriesViewSql, isNot(contains('archived_at')));
    expect(kV183VideoBookEntriesViewSql, contains('vp.duration_ms'));
  });

  test('186 → 187：加列、存量行未归档、视图重建后投影新列', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await seed.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/a'),
        title: const Value('A'),
        videoPath: Value(StoredPath.external('/m/a.mkv')),
        importedAt: const Value(1),
      ),
    );
    // 回到 186 的形状：视图是 v183 的那份，表里没有 archived_at。
    await seed.customStatement('DROP VIEW video_book_entries');
    await seed.customStatement(
      'ALTER TABLE video_books DROP COLUMN archived_at',
    );
    await seed.customStatement(kV183VideoBookEntriesViewSql);
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      kFushiDbSchemaVersion,
    );
    final List<VideoBookRow> rows = await db.allVideoBooks();
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>['video/a']);
    expect(rows.single.archivedAt, isNull);
    final String viewSql =
        (await db
                .customSelect(
                  "SELECT sql FROM sqlite_master WHERE type = 'view' "
                  "AND name = 'video_book_entries'",
                )
                .getSingle())
            .read<String>('sql');
    expect(viewSql, contains('archived_at'));

    // 新列可写可读，经视图读出来。
    expect(await db.markVideoBooksArchived(<String>['video/a'], 42), 1);
    expect((await db.allVideoBooks()).single.archivedAt, 42);
  });
}
