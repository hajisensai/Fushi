/// v191：制卡释义拆表、反查索引、MV 匹配记录改存编号（用户 2026-12-23 拍板）。
///
/// 1. 数据（[splitStoredMinedGlossaries]）：`mined_sentences.glossary` 搬进
///    `mined_glossaries`，长样式按内容去重进 `mined_glossary_styles`，原列删掉。释义拼回与
///    搬之前逐字节相同（`mined_glossary_store.dart`）。
/// 2. 索引：删 `idx_audio_cues_book_key`——`idx_audio_cues_book_chapter_sentence` 以同一列
///    打头，按书取 / 删 / 数都走得到。新索引
///    `idx_media_collection_items_entry` 是 `@TableIndex`，由台阶收尾按声明建。
/// 3. 数据（[reshapeMusicVideoMatchChecks]）：`music_video_match_checks` 里的视频路径与文件戳
///    收进 `music_video_match_files`，配对只存编号。**不在本台阶里跑，在整条阶梯最前面跑**：
///    v183 / v185 / v187 按当前路径清单逐列改写路径，它们要看到的是当前形状。
///
/// 段 1 与段 3 各是一个事务：中途崩溃 / 被杀整段回滚，下次开库从头再跑；做完了再跑是空操作
/// （按旧列在不在判）。搬走的空间留作空闲页，不在迁移里 `VACUUM`（要再占一份整库大小的空间，
/// 且整段时间打不开库）：后续写入先复用，删视频时空闲页够多会自动压缩，设置里的「检查数据库」
/// 随时可以压。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../mined_glossary_store.dart';
import '../../mined_glossary_tables.dart';
import '../../music_video_match_cache_tables.dart';

/// 段 1 每批搬的行数（一行约 86 KB）。
const int _kGlossaryBatchRows = 32;

/// 跑 v191（见库文档）。
Future<void> runV191Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  await db.transaction(
    () => splitStoredMinedGlossaries(
      db,
      migrator,
      hasGlossaryColumn: () => columnExists('mined_sentences', 'glossary'),
    ),
  );
  await db.customStatement('DROP INDEX IF EXISTS idx_audio_cues_book_key');
  await createMusicVideoMatchTriggers(migrator);
}

/// 段 1（见库文档）。须在事务里调。
Future<void> splitStoredMinedGlossaries(
  FushiDatabase db,
  Migrator migrator, {
  required Future<bool> Function() hasGlossaryColumn,
}) async {
  // drift 的 createTable 是 CREATE TABLE IF NOT EXISTS。
  await migrator.createTable(db.minedGlossaries);
  await migrator.createTable(db.minedGlossaryStyles);
  await migrator.createTable(db.minedGlossaryStyleRefs);
  if (await hasGlossaryColumn()) {
    final Map<String, int> styleIds = <String, int>{};
    int last = 0;
    while (true) {
      final List<QueryRow> rows = await db
          .customSelect(
            'SELECT id, glossary FROM mined_sentences WHERE id > ? '
            'ORDER BY id LIMIT $_kGlossaryBatchRows',
            variables: <Variable<Object>>[Variable<int>(last)],
          )
          .get();
      if (rows.isEmpty) break;
      last = rows.last.read<int>('id');
      await insertMinedGlossaries(db, <int, String>{
        for (final QueryRow r in rows)
          r.read<int>('id'): r.read<String>('glossary'),
      }, styleIds: styleIds);
    }
    await db.customStatement(
      'ALTER TABLE mined_sentences DROP COLUMN glossary',
    );
  }
  await createMinedGlossaryTriggers(migrator);
}

/// 段 3（见库文档）：库里是旧形状的配对表时换成当前形状，否则什么都不做。
///
/// 同一路径记过两个版本（文件换过）的只留最近对齐的那个版本：旧版本的配对本来就因文件戳
/// 对不上而不作数。
Future<void> reshapeMusicVideoMatchChecks(
  FushiDatabase db,
  Migrator migrator, {
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  if (!await columnExists('music_video_match_checks', 'video_path')) return;
  await db.transaction(() async {
    const String old = 'music_video_match_checks_v173';
    await db.customStatement(
      'CREATE TEMP TABLE $old AS SELECT track_uid, video_path, '
      'file_size_bytes, file_modified_at, checked_at '
      "FROM music_video_match_checks WHERE video_path <> ''",
    );
    await db.customStatement('DROP TABLE music_video_match_checks');
    await migrator.createTable(db.musicVideoMatchFiles);
    await migrator.createTable(db.musicVideoMatchChecks);
    await db.customStatement(
      'INSERT INTO music_video_match_files '
      '(path, file_size_bytes, file_modified_at) '
      'SELECT video_path, file_size_bytes, file_modified_at FROM ('
      'SELECT *, row_number() OVER (PARTITION BY video_path '
      'ORDER BY checked_at DESC, file_modified_at DESC, file_size_bytes DESC) '
      'AS rn FROM temp.$old) WHERE rn = 1 ORDER BY video_path',
    );
    await db.customStatement(
      'INSERT INTO music_video_match_checks (video_id, track_uid) '
      'SELECT f.id, o.track_uid FROM temp.$old AS o '
      'JOIN music_video_match_files AS f ON f.path = o.video_path '
      'AND f.file_size_bytes = o.file_size_bytes '
      'AND f.file_modified_at = o.file_modified_at',
    );
    await db.customStatement('DROP TABLE temp.$old');
  });
}
