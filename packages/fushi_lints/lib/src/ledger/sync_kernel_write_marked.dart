import 'ledger.dart';

/// `fushi_sync_kernel_write_marked` 的账。规则说明见
/// `lib/src/rules/sync_kernel_write_marked.dart`。
///
/// 2026-12-02 新增（架构重构 B7 第 4 次复审）：「这个 DAO 写不写同步内核的表」从定义处
/// 派生，给 `fushi_backup_merge_kernel_tables` 认。内核表集合与标注类名都在
/// `backup_merge_kernel_tables.dart` 的 `BackupMergeKernelTables` 写一次。没有豁免：
/// 新增时 fushi_core 里每个写内核表的声明都已标上。
abstract final class SyncKernelWriteMarks {
  static const String ruleName = 'fushi_sync_kernel_write_marked';

  /// 声明体写了内核表（或调用了带标注的声明），自己却没带 `@writesSyncKernelTable`。
  static const String unmarkedKind = 'unmarked_kernel_write';

  /// 声明带了 `@writesSyncKernelTable`，体里却找不到任何写内核表的证据——标注会把读的
  /// DAO 也挡在备份合并之外，多标与漏标一样要改。
  static const String unneededKind = 'unneeded_kernel_write_mark';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['packages/fushi_core/lib/'],
    kinds: <String>{unmarkedKind, unneededKind},
    allowances: exemptions,
  );
}
