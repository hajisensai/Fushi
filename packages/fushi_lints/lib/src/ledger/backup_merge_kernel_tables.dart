import 'ledger.dart';

/// `fushi_backup_merge_kernel_tables` 的账。规则说明见
/// `lib/src/rules/backup_merge_kernel_tables.dart`。
///
/// 2026-12-01 迁入（架构重构 B7 复审，BUG-5722）：取代
/// `fushi/test/sync/backup_merge_kernel_test.dart` 里读源码文本的守卫。迁入时备份合并
/// 引擎已经不碰这几张表，没有豁免。
abstract final class BackupMergeKernelTables {
  static const String ruleName = 'fushi_backup_merge_kernel_tables';

  /// 字符串（常量求值之后；求不出的插值 / 拼接段当通配）里出现内核表的 SQL 名。
  static const String sqlKind = 'kernel_table_sql';

  /// 静态类型是内核表的 drift 表对象或它的 Companion（任何写法：`_db.mediaLinks`、
  /// 别名变量、`into(t)` 的实参……）。
  static const String tableObjectKind = 'kernel_table_object';

  /// 在静态类型是 `FushiDatabase`（或其子类型）的接收者上调用 / 拆下写内核表的 DAO。
  static const String daoKind = 'kernel_table_dao';

  /// 走同步内核落地的表：SQL 名 → drift 表类名（`tables.dart` 里的 `Table` 子类；生成的
  /// `$<名>Table` 继承它，Companion 是 `<名>Companion`）。
  static const Map<String, String> kernelTables = <String, String>{
    'media_collection_items': 'MediaCollectionItems',
    'collection_member_tombstones': 'CollectionMemberTombstones',
    'tag_assignments': 'TagAssignments',
    'book_tags': 'BookTags',
    'book_tag_membership_tombstones': 'BookTagMembershipTombstones',
    'media_links': 'MediaLinks',
  };

  /// 表类与数据库类所在的包（库 URI 前缀）。
  static const String corePackage = 'package:fushi_core/';

  /// DAO 的接收者类型。
  static const String databaseClass = 'FushiDatabase';

  /// 写内核表的 DAO 方法名形状（动词前缀 + 内核实体名）。接收者按静态类型认，名字只用来
  /// 从数据库的几百个方法里挑出写这几张表的那些；读的 DAO（`all*` / `get*` / `is*`…）
  /// 不在其中——备份合并经清单 loader 读，经 `applyCollectionLocalChanges` /
  /// `applyTagManifest` / `applyMediaLinkManifest` 写。
  static const String daoNamePattern =
      r'^(?:add|remove|delete|upsert|create|set|merge|insert|update|apply|'
      r'rename|move|reorder|clear|purge|retarget|enforce|write)\w*'
      r'(?:Tag|CollectionItem|CollectionMember|ToCollection|FromCollection|'
      r'MediaLink)\w*$';

  /// SQL 字符串命中至少要有这么多个内核表名的字符落在已知（非通配）片段上：通配段
  /// 前后各一个字母不算拼出了表名。
  static const int minLiteralChars = 5;

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/src/sync/backup_merge/'],
    kinds: <String>{sqlKind, tableObjectKind, daoKind},
    allowances: exemptions,
  );
}
