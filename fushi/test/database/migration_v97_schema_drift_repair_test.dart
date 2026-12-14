import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../../../packages/fushi_core/test/support/legacy_ladder_fixture.dart';

/// v97（schema 漂移修补，BUG-2162）：真实用户库 `user_version = 95`，却缺 v52 /
/// v57 / v87 / v88 四级台阶的产物——五个 `language` 系列列、`media_collections`
/// 的 `audio_track_id` / `subtitle_delay_ms`、两张墓碑表的 `removed_at` 没改名
/// `deleted_at`。版本号已经写高，`from < N` 对它永远不会再进；导入书时
/// `INSERT INTO epub_books (... language)` 直接 no such column。
///
/// 这里从「真实的漂移 v95 库」出发：建 v182 库 → DROP 掉那七列、把两列改回旧名 →
/// `user_version` 写回 95。只有 95 这个起点能证明修补落在 v97 而不是被并进了
/// 已发布的旧台阶。
void main() {
  late Directory tempDir;
  late String dbPath;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('fushi_v97_schema_drift');
    dbPath = '${tempDir.path}${Platform.pathSeparator}v95-drifted.db';
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  /// 建一个真实漂移形状的 v95 库：v182 发版结构建满，摘掉四级台阶的产物并把版本写回 95。
  Future<void> seedDriftedV95() async {
    final FushiDatabase fresh = createV182Database(dbPath);
    // 存量行：迁移必须无损带过去（包括改名列所在的墓碑行）。
    await fresh.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) '
      "VALUES ('video/ep0', '第 1 集', '/abs/ep0.mkv')",
    );
    await fresh.customStatement(
      'INSERT INTO collection_member_tombstones '
      '(collection_name, collection_type, media_type, entry_key, deleted_at) '
      "VALUES ('c', 'manual', 'book', 'k', 1234)",
    );
    await fresh.close();
    forgeLegacyVersion(dbPath, 95, (sqlite3.Database raw) {
      // v95 时还没有 v124 的整理字段和 v126 的发布时刻。验证改名不依赖后来的列。
      for (final String column in <String>[
        'organize_key',
        'organize_merged',
        'published_at',
      ]) {
        raw.execute(
          'ALTER TABLE collection_member_tombstones DROP COLUMN $column',
        );
      }
      raw.execute(
        'INSERT INTO book_tag_membership_tombstones '
        "(item_key, media_type, tag_name, deleted_at) VALUES ('b', 'epub', 't', 5678)",
      );
      raw.execute('ALTER TABLE epub_books DROP COLUMN language');
      raw.execute(
        'ALTER TABLE dictionary_metadata DROP COLUMN language_override',
      );
      raw.execute('ALTER TABLE video_books DROP COLUMN language');
      raw.execute('ALTER TABLE srt_books DROP COLUMN language');
      raw.execute('ALTER TABLE galgames DROP COLUMN language');
      raw.execute('ALTER TABLE media_collections DROP COLUMN audio_track_id');
      raw.execute(
        'ALTER TABLE media_collections DROP COLUMN subtitle_delay_ms',
      );
      raw.execute(
        'ALTER TABLE collection_member_tombstones '
        'RENAME COLUMN deleted_at TO removed_at',
      );
      raw.execute(
        'ALTER TABLE book_tag_membership_tombstones '
        'RENAME COLUMN deleted_at TO removed_at',
      );
      raw.execute(
        'CREATE INDEX legacy_collection_removed ON collection_member_tombstones (removed_at)',
      );
      raw.execute(
        'CREATE INDEX legacy_tag_removed ON book_tag_membership_tombstones (removed_at)',
      );
    });
  }

  bool hasColumn(sqlite3.Database db, String table, String column) {
    final sqlite3.ResultSet rows = db.select('PRAGMA table_info($table)');
    return rows.any((sqlite3.Row r) => r['name'] == column);
  }

  test('漂移 v95 库确实缺列（前提自检）', () async {
    await seedDriftedV95();
    final sqlite3.Database probe = sqlite3.sqlite3.open(
      dbPath,
      mode: sqlite3.OpenMode.readOnly,
    );
    try {
      expect(probe.select('PRAGMA user_version').first.values.first, 95);
      expect(hasColumn(probe, 'epub_books', 'language'), isFalse);
      expect(hasColumn(probe, 'media_collections', 'audio_track_id'), isFalse);
      expect(
        hasColumn(probe, 'collection_member_tombstones', 'removed_at'),
        isTrue,
      );
    } finally {
      probe.dispose();
    }
  });

  test('v95 -> v97：七列补齐、墓碑列改名、存量行无损、导入书能落库', () async {
    await seedDriftedV95();

    final FushiDatabase migrated = FushiDatabase.atFile(
      dbPath,
      isMainProcess: false,
      hostContext: ladderTo(97),
    );
    // 线上炸的那一句：epub_books 插入带 language 列。
    await migrated.customStatement(
      'INSERT INTO epub_books (book_key, uid, title, epub_path, extract_dir, '
      'chapter_count, chapters_json, imported_at, language) '
      "VALUES ('book/x', 'uid-x', 'x', '/abs/x.epub', '/abs/x', 1, '[]', 1, 'ja')",
    );
    expect(
      (await migrated
              .customSelect('SELECT language FROM epub_books')
              .getSingle())
          .read<String>('language'),
      'ja',
    );
    final List<QueryRow> rows = await migrated
        .customSelect('SELECT language FROM video_books')
        .get();
    expect(rows, hasLength(1), reason: '迁移丢一行就是丢一部视频的记录');
    expect(rows.single.readNullable<String>('language'), isNull);
    final QueryRow tomb = await migrated
        .customSelect('SELECT deleted_at FROM collection_member_tombstones')
        .getSingle();
    expect(
      tomb.read<int>('deleted_at'),
      1234,
      reason: 'removed_at 的值要搬到 deleted_at',
    );
    expect(
      (await migrated
              .customSelect(
                'SELECT deleted_at FROM book_tag_membership_tombstones',
              )
              .getSingle())
          .read<int>('deleted_at'),
      5678,
    );
    for (final String index in <String>[
      'legacy_collection_removed',
      'legacy_tag_removed',
    ]) {
      final QueryRow info = await migrated
          .customSelect("PRAGMA index_info('$index')")
          .getSingle();
      expect(info.read<String>('name'), 'deleted_at');
    }
    await migrated.close();

    final sqlite3.Database probe = sqlite3.sqlite3.open(
      dbPath,
      mode: sqlite3.OpenMode.readOnly,
    );
    try {
      expect(probe.select('PRAGMA user_version').first.values.first, 97);
      for (final (String table, String column) in <(String, String)>[
        ('epub_books', 'language'),
        ('dictionary_metadata', 'language_override'),
        ('video_books', 'language'),
        ('srt_books', 'language'),
        ('galgames', 'language'),
        ('media_collections', 'audio_track_id'),
        ('media_collections', 'subtitle_delay_ms'),
        ('collection_member_tombstones', 'deleted_at'),
        ('book_tag_membership_tombstones', 'deleted_at'),
      ]) {
        expect(
          hasColumn(probe, table, column),
          isTrue,
          reason: '$table.$column',
        );
      }
      expect(
        hasColumn(probe, 'collection_member_tombstones', 'removed_at'),
        isFalse,
      );
    } finally {
      probe.dispose();
    }
  });

  test('v95 漂移墓碑可继续升到当前版，后续列各自使用对应台阶的默认值', () async {
    await seedDriftedV95();
    final FushiDatabase db = FushiDatabase.atFile(dbPath, isMainProcess: false);
    addTearDown(db.close);
    final QueryRow row = await db
        .customSelect(
          'SELECT deleted_at, organize_key, organize_merged, published_at, auto_pruned '
          'FROM collection_member_tombstones',
        )
        .getSingle();
    expect(row.read<int>('deleted_at'), 1234);
    expect(row.readNullable<String>('organize_key'), isNull);
    expect(row.read<int>('organize_merged'), 0);
    expect(row.readNullable<int>('published_at'), isNull);
    expect(row.read<int>('auto_pruned'), 0);
    final QueryRow tag = await db
        .customSelect('SELECT deleted_at FROM book_tag_membership_tombstones')
        .getSingle();
    expect(tag.read<int>('deleted_at'), 5678);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'book/y',
        title: 'y',
        epubPath: '/abs/y.epub',
        extractDir: rootRegistry.toStored('/abs/y'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    expect(await db.getEpubBook('book/y'), isNotNull);
  });

  test('新旧墓碑列并存时保留现值、额外列及其索引', () async {
    await seedDriftedV95();
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath);
    try {
      for (final String table in <String>[
        'collection_member_tombstones',
        'book_tag_membership_tombstones',
      ]) {
        raw.execute(
          'ALTER TABLE $table ADD COLUMN deleted_at INTEGER NOT NULL DEFAULT 9999',
        );
      }
    } finally {
      raw.close();
    }
    final FushiDatabase db = FushiDatabase.atFile(
      dbPath,
      isMainProcess: false,
      hostContext: ladderTo(97),
    );
    addTearDown(db.close);
    for (final (String table, String index, int oldValue)
        in <(String, String, int)>[
          ('collection_member_tombstones', 'legacy_collection_removed', 1234),
          ('book_tag_membership_tombstones', 'legacy_tag_removed', 5678),
        ]) {
      final QueryRow row = await db
          .customSelect('SELECT removed_at, deleted_at FROM $table')
          .getSingle();
      expect(row.read<int>('deleted_at'), 9999);
      expect(row.read<int>('removed_at'), oldValue);
      final QueryRow info = await db
          .customSelect("PRAGMA index_info('$index')")
          .getSingle();
      expect(info.read<String>('name'), 'removed_at');
    }
  });

  test('正常 v95 库（列齐全）升到 v97 全部短路 no-op、不报列已存在', () async {
    createV182File(dbPath);
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath);
    try {
      raw.execute('PRAGMA user_version = 95');
    } finally {
      raw.dispose();
    }
    final FushiDatabase migrated = FushiDatabase.atFile(
      dbPath,
      isMainProcess: false,
      hostContext: ladderTo(97),
    );
    await migrated.customSelect('SELECT language FROM epub_books').get();
    await migrated.close();
    final sqlite3.Database probe = sqlite3.sqlite3.open(
      dbPath,
      mode: sqlite3.OpenMode.readOnly,
    );
    try {
      expect(probe.select('PRAGMA user_version').first.values.first, 97);
    } finally {
      probe.dispose();
    }
  });
}
