import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi_core/fushi_core.dart';

/// 测试里交给备份合并引擎的备份库只读视图：[target] 上 ATTACH 成 [alias] 的那个文件另开
/// 一条连接包成 [BackupMergeSource]，在当前测试结束时关掉。
///
/// 产品代码里这条连接是恢复流程迁移备份库时开的同一条（见 `restore.part.dart`）；测试
/// 直接造好备份库再 ATTACH，没有那一步，所以在这里开。
Future<BackupMergeSource> mergeSourceOf(
  FushiDatabase target, {
  String alias = 'mergesrc',
}) async {
  final QueryRow row = await target
      .customSelect(
        'SELECT file FROM pragma_database_list WHERE name = ?',
        variables: <Variable<Object>>[Variable<String>(alias)],
      )
      .getSingle();
  final FushiDatabase source = FushiDatabase.atFile(
    row.read<String>('file'),
    isMainProcess: false,
  );
  addTearDown(source.close);
  return BackupMergeSource(source);
}
