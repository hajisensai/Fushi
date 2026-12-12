import 'package:drift/drift.dart' show Table, TableInfo;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';

/// 备份合并门面（`BackupMergeTarget`）的结构保证：引擎能直写的表与同步内核的表不相交，
/// 原始 SQL 写不出第二条语句，读入口只收 SELECT。
void main() {
  late FushiDatabase db;
  late BackupMergeTarget target;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    target = BackupMergeTarget(db);
  });
  tearDown(() => db.close());

  /// 同步内核的表：备份合并经内核落地的种类（[BackupMergeViaKernel]）的落地表。
  Set<String> kernelTables() => <String>{
    for (final SyncKind kind in kSyncKinds)
      if (backupMergeCoverageOf(kind.id) is BackupMergeViaKernel)
        ...(kind.manifest! as HostedManifestKind).landingTables,
  };

  test('可直写的表与同步内核的表不相交，且两边的表名都在 schema 里', () {
    final Set<String> schema = <String>{
      for (final TableInfo<Table, dynamic> t in db.allTables) t.actualTableName,
    };
    final Set<String> kernel = kernelTables();
    expect(kernel, isNotEmpty);
    expect(kernel.difference(schema), isEmpty, reason: '内核落地表名拼错');
    final Set<String> direct = <String>{
      for (final BackupMergeTable t in BackupMergeTable.values) t.sql,
    };
    expect(direct.difference(schema), isEmpty, reason: '可直写表名拼错');
    expect(direct.intersection(kernel), isEmpty);
    for (final BackupMergeScratchTable t in BackupMergeScratchTable.values) {
      expect(schema, isNot(contains(t.name)));
    }
  });

  test('原始 SQL 写入只能写它声明的目标表，带语句分隔符整条拒绝，什么都不执行', () async {
    await db.createMediaCollection('Kept');
    Future<int> collections() async =>
        (await db
                .customSelect('SELECT COUNT(*) AS c FROM media_collections')
                .getSingle())
            .read<int>('c');
    expect(await collections(), 1);
    for (final String sql in <String>[
      // 目标与语句不符：声明写搜索历史，语句写合集。
      'DELETE FROM media_collections',
      'UPDATE media_collections SET name = 1',
      'INSERT INTO media_collections (name) VALUES (1)',
      // 前缀相同的别的表名不算目标。
      'DELETE FROM search_history_items_x',
      // 第二条语句。
      "INSERT INTO search_history_items (unique_key) VALUES ('x'); "
          'DELETE FROM media_collections',
      'DELETE FROM search_history_items WHERE 1; DELETE FROM media_collections',
      // 动词前缀之外的写法（CTE 打头）。
      'WITH x AS (SELECT 1) DELETE FROM media_collections',
    ]) {
      await expectLater(
        target.write(BackupMergeTable.searchHistoryItems, sql),
        throwsArgumentError,
        reason: sql,
      );
    }
    expect(await collections(), 1);
    await target.write(
      BackupMergeTable.searchHistoryItems,
      'INSERT OR IGNORE INTO search_history_items '
      "(history_key, search_term, unique_key) VALUES ('h', 't', 'u')",
    );
    expect(
      (await db
              .customSelect('SELECT COUNT(*) AS c FROM search_history_items')
              .getSingle())
          .read<int>('c'),
      1,
    );
  });

  test('读入口只收 SELECT', () async {
    for (final String sql in <String>[
      'DELETE FROM media_links RETURNING id',
      'WITH x AS (SELECT 1) DELETE FROM media_links',
      'PRAGMA table_info(media_links)',
      'SELECT 1; DELETE FROM media_links',
    ]) {
      expect(() => target.select(sql), throwsArgumentError, reason: sql);
    }
    expect(
      (await target.select('SELECT 1 AS one').getSingle()).read<int>('one'),
      1,
    );
  });
}
