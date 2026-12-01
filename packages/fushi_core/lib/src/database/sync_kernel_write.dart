/// 「这个声明会写同步内核的表」的标注（架构重构 B7 复审，backup-merge-reimplements-sync）。
///
/// 同步内核的表 = 清单类同步种类（合集 / 标签 / 作品图谱）落地的那几张表，清单只在
/// `packages/fushi_lints/lib/src/ledger/backup_merge_kernel_tables.dart` 的
/// `BackupMergeKernelTables.kernelTables` 写一次。两条 fushi_lints 规则围着它转：
/// - `fushi_sync_kernel_write_marked`（作用域 `packages/fushi_core/lib/`）：方法体里写了
///   内核表（drift 写入口拿到内核表对象、内核表的 Companion、写内核表的 SQL），或调用了
///   带本标注的声明，就必须带本标注；带了却什么都不写也报——标注从定义处派生、不靠记性；
/// - `fushi_backup_merge_kernel_tables`（作用域备份合并引擎）：不许引用带本标注的声明——
///   备份合并只经同步内核的落地函数写这些表，不另长一份合并语义。
library;

/// 见库注释。用常量 [writesSyncKernelTable] 标注，不直接 new。
final class WritesSyncKernelTable {
  const WritesSyncKernelTable();
}

/// 标在写同步内核表的方法 / 函数 / getter 上（见 [WritesSyncKernelTable]）。
const WritesSyncKernelTable writesSyncKernelTable = WritesSyncKernelTable();
