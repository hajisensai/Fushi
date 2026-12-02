import 'ledger.dart';

/// `fushi_backup_merge_database_handle` 的账。规则说明见
/// `lib/src/rules/backup_merge_database_handle.dart`。
///
/// 2026-12-02（架构重构 B7 收口）：取代 `fushi_backup_merge_kernel_tables` 与
/// `fushi_sync_kernel_write_marked`。「备份合并只经内核落地函数写同步内核的表」不再按写法
/// 追（DAO 标注、包装层、动态表名、接口派发），改成结构：备份合并引擎只拿门面
/// （`fushi/lib/src/sync/backup_merge_target.dart` 的 `BackupMergeTarget` /
/// `BackupMergeSource`），本规则只守「引擎里没有数据库句柄」这一件事。没有豁免。
abstract final class BackupMergeDatabaseHandle {
  static const String ruleName = 'fushi_backup_merge_database_handle';

  /// 引擎作用域里出现数据库类型的值或类型注解（`FushiDatabase`、drift 的
  /// `DatabaseConnectionUser` / `QueryExecutor` / `DatabaseConnection` / `Batch`、
  /// sqlite3 的 `CommonDatabase`，及其子类型）。
  static const String handleKind = 'database_handle';

  /// 动态调用（接收者 / 被调函数的静态类型是 `dynamic` 或 `Function`）：数据库句柄被
  /// 擦成 `Object` / `dynamic` 再调，类型就看不见了。
  static const String dynamicKind = 'dynamic_invocation';

  /// drift / sqlite3 里「能执行语句」的类型（库 URI 前缀 → 类名）：本身或超类型是其中之一
  /// 的值就是数据库句柄。
  static const Map<String, Set<String>> handleTypes = <String, Set<String>>{
    'package:drift/': <String>{
      'DatabaseConnectionUser',
      'QueryExecutor',
      'DatabaseConnection',
      'Batch',
    },
    'package:sqlite3/': <String>{'CommonDatabase', 'CommonPreparedStatement'},
  };

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/src/sync/backup_merge/'],
    kinds: <String>{handleKind, dynamicKind},
    allowances: exemptions,
  );
}
