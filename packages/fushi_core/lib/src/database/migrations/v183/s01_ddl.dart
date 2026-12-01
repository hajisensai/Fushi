/// `s01/ddl`：第 3 批全部新表、新列、新索引、触发器，一个事务建完（SQLite 的 DDL 是
/// 事务性的）。表与索引都从 drift 生成的定义取（`batch3_tables.dart` / `tables.dart`
/// 的 `@TableIndex`），与新装库 `createAll` 建出来的逐项相同。
///
/// 删列（`video_books` 三个进度列、`audiobooks.follow_audio`）不在这里：它们要等数据
/// 段读完旧值再删，由 H1 / I2 的段做。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import 'managed_file_triggers.dart';
import 'segment.dart';

/// 本批新表（`schema_migration_segments` 由 `s00/ledger` 先建，不在此列）。
List<TableInfo<Table, Object?>> batch3NewTables(FushiDatabase db) =>
    <TableInfo<Table, Object?>>[
      db.managedFiles,
      db.managedFileRefs,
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

/// 本批新索引（定义在表类的 `@TableIndex` 上，drift 生成库上的 [Index] 字段）。按字段
/// 直接取而不是遍历 `allSchemaEntities` 按名字筛：漏一个是编译期就看得见的列表项，
/// 也不会让全表遍历碰到 `preferences`（`fushi_preferences_via_prefs_core`）。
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
  for (final Index index in batch3NewIndexes(db)) {
    await m.createIndex(index);
  }
  await createManagedFileTriggers(db, m);
}
