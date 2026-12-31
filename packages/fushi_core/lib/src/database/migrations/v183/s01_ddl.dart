/// `s01/ddl`：第 3 批全部新表、新列、新索引、触发器，一个事务建完（SQLite 的 DDL 是
/// 事务性的）。表与索引都从 drift 生成的定义取（`batch3_tables.dart` / `tables.dart`
/// 的 `@TableIndex`），与新装库 `createAll` 建出来的逐项相同。
///
/// 删列（`video_books` 三个进度列、`audiobooks.follow_audio`）不在这里：它们要等数据
/// 段读完旧值再删，由 H1 / I2 的段做。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import 'i1_audiobook_identity_sql.dart';
import 'managed_file_triggers.dart';
import 'segment.dart';

/// 本批新表（`schema_migration_segments` 由 `s00/ledger` 先建，不在此列）。
List<TableInfo<Table, Object?>> batch3NewTables(FushiDatabase db) =>
    <TableInfo<Table, Object?>>[
      db.managedFiles,
      db.managedFileRefs,
      db.managedFileIntake,
      db.sourceEntries,
      db.libraryEnrichmentJobs,
      db.videoProgressRecords,
      db.audiobookIdentities,
      db.audiobookProgressRecords,
      db.audiobookPlaybackSettings,
      db.lnreaderStores,
      db.lnreaderPlugins,
      db.lnreaderPluginStorage,
      db.videoPlaybackSettings,
      db.videoCollectionPlaybackSettings,
      db.mediaPlayCoverage,
      db.ttsResumePoints,
      db.airingCalendarCache,
      db.updateFeedChecks,
      db.epubSpreadCache,
      db.galgameCaptureMemories,
      db.galgameLookupSurfaces,
    ];

/// 本批新索引（定义在表类的 `@TableIndex` 上，drift 生成具名的 [Index] 访问器）。按访问器
/// 点名，不遍历 `allSchemaEntities` 按名字筛：漏改名、删索引在编译期就暴露，也不会顺手
/// 摸到 `preferences` 等无关表。
List<Index> batch3NewIndexes(FushiDatabase db) => <Index>[
  db.idxManagedFilesState,
  db.idxManagedFilesArea,
  db.idxManagedFileRefsOwner,
  db.idxSourceEntriesMedia,
  db.idxSourceEntriesSourceState,
  db.idxAudiobooksAudiobookId,
  db.idxSrtBooksAudiobookId,
];

/// `s01/ddl` 的段体。
Future<void> runS01Ddl(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final Migrator m = ctx.migrator;
  for (final TableInfo<Table, Object?> table in batch3NewTables(db)) {
    await m.createTable(table);
  }
  await m.addColumn(db.mediaSources, db.mediaSources.lastScanId);
  await m.addColumn(db.audiobooks, db.audiobooks.audiobookId);
  await m.addColumn(db.srtBooks, db.srtBooks.audiobookId);
  await m.addColumn(db.srtBooks, db.srtBooks.audioMissingDismissedPathsJson);
  await m.addColumn(db.srtBooks, db.srtBooks.detachedAudioPathsJson);
  // `manga_chapter_states` 是旧阶梯 v89 用**当前** drift 定义 `createTable` 建的：从 v89 以前
  // 一路升上来的库建表时就带上了这一列，只有 v89～v182 建的表缺它（其余加列的表都早于
  // 旧阶梯里任何 `createTable`，没有这种分叉）。
  if (!await _hasColumn(db, 'manga_chapter_states', 'viewed_at')) {
    await m.addColumn(db.mangaChapterStates, db.mangaChapterStates.viewedAt);
  }
  for (final Index index in batch3NewIndexes(db)) {
    await m.createIndex(index);
  }
  await createManagedFileTriggers(db, m, schemaVersion: 183);
  await createAudiobookIdentityTriggers(m);
}

Future<bool> _hasColumn(FushiDatabase db, String table, String column) async =>
    (await db
            .customSelect(
              "SELECT 1 FROM pragma_table_info('$table') WHERE name = ?1",
              variables: <Variable<Object>>[Variable<String>(column)],
            )
            .get())
        .isNotEmpty;
