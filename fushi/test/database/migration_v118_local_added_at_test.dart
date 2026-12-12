import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../packages/fushi_core/test/support/legacy_ladder_fixture.dart';

/// v118：epub_books / srt_books / video_books 各加 `local_added_at`（本机开始拥有
/// 该条目的时刻），从 `imported_at`（原始入库时刻）里拆出来。
///
/// 存量行回填 = imported_at（两者在存量里本就同义）；视频 imported_at 为 NULL 的
/// 旧行保持 NULL（时刻未知）。重跑幂等：已有值的行不被回填覆盖。
void main() {
  const List<String> tables = <String>[
    'epub_books',
    'srt_books',
    'video_books',
  ];

  Set<String> columnsOf(sqlite.Database raw, String table) => <String>{
    for (final sqlite.Row row in raw.select("PRAGMA table_info('$table')"))
      row['name'] as String,
  };

  /// 按 v117 形态写入三类存量行，避免经当前写入口触发新版进度、音频等关联表。
  String createV117Db(Directory directory) {
    final String path = '${directory.path}/test.db';
    createV182File(path);
    forgeLegacyVersion(path, 117, (sqlite.Database raw) {
      raw.execute(
        'INSERT INTO epub_books (book_key, title, epub_path, extract_dir, '
        'chapter_count, chapters_json, imported_at) '
        "VALUES ('Book', 'Book', 'b.epub', '/abs/b', 1, '[]', 1111)",
      );
      raw.execute(
        'INSERT INTO srt_books (uid, title, srt_path, imported_at) '
        "VALUES ('srt-1', 'Srt', '/abs/s.srt', 2222)",
      );
      raw.execute(
        'INSERT INTO video_books (book_uid, title, video_path, imported_at) '
        "VALUES ('vid-1', 'Vid', '/abs/v.mp4', 3333), "
        "('vid-legacy', 'Legacy', '/abs/l.mp4', NULL)",
      );
      for (final String t in tables) {
        raw.execute('ALTER TABLE $t DROP COLUMN local_added_at');
        expect(columnsOf(raw, t), isNot(contains('local_added_at')));
      }
    });
    return path;
  }

  test('v117 → v118 加列并以 imported_at 回填；NULL 导入时刻保持 NULL；重跑不覆盖已有值', () async {
    final Directory directory = Directory.systemTemp.createTempSync(
      'local_added_at_v118',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final String path = createV117Db(directory);

    final FushiDatabase migrated = FushiDatabase.atFile(
      path,
      isMainProcess: false,
      hostContext: ladderTo(118),
    );
    await migrated.customSelect('SELECT 1').get();
    await migrated.close();

    final sqlite.Database probe = sqlite.sqlite3.open(path);
    expect(probe.select('PRAGMA user_version').first.values.first, 118);
    for (final String t in tables) {
      expect(columnsOf(probe, t), contains('local_added_at'), reason: t);
    }
    int? localAddedAt(String sql) =>
        probe.select(sql).first.values.first as int?;
    expect(localAddedAt('SELECT local_added_at FROM epub_books'), 1111);
    expect(localAddedAt('SELECT local_added_at FROM srt_books'), 2222);
    expect(
      localAddedAt(
        "SELECT local_added_at FROM video_books WHERE book_uid = 'vid-1'",
      ),
      3333,
    );
    expect(
      localAddedAt(
        'SELECT local_added_at FROM video_books '
        "WHERE book_uid = 'vid-legacy'",
      ),
      isNull,
      reason: '导入时刻本就未知的旧视频不编造拥有时刻',
    );

    // 重跑 v118 步：列已在、值已有，回填只碰 NULL 行——改过的值必须原样保留。
    probe.execute('UPDATE epub_books SET local_added_at = 9999');
    probe.execute('PRAGMA user_version = 117');
    probe.dispose();

    final FushiDatabase reopened = FushiDatabase.atFile(
      path,
      isMainProcess: false,
      hostContext: ladderTo(118),
    );
    await reopened.customSelect('SELECT 1').get();
    await reopened.close();

    final sqlite.Database probe2 = sqlite.sqlite3.open(path);
    addTearDown(probe2.dispose);
    expect(probe2.select('PRAGMA user_version').first.values.first, 118);
    expect(
      probe2.select('SELECT local_added_at FROM epub_books').first.values.first,
      9999,
    );
  });
}
