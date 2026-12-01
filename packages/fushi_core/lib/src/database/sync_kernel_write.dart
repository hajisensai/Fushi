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

/// 标在写同步内核表的方法 / 函数 / getter / 构造函数 / 带初始化式的字段与顶层变量上
/// （见 [WritesSyncKernelTable]）。
const WritesSyncKernelTable writesSyncKernelTable = WritesSyncKernelTable();

/// 「这个形参给出要写的表名」的标注（架构重构 B7 第 5 次复审）：通用写入 helper 的 SQL
/// 表名经字符串形参传进来（`'INSERT OR IGNORE INTO "$table" …'`），helper 自己看不出写的
/// 是哪张表，由调用方定。`fushi_sync_kernel_write_marked` 据此把判据挪到调用处：调用方给
/// 这个形参传的串拼得出内核表名，调用方就是写内核表的（要带 [writesSyncKernelTable]）；
/// 传的是求不出的名字，调用方自己也要表态——经自己的 [writtenTableName] 形参往上交、带
/// [writesSyncKernelTable]，或在账本里登记成动态表名写入。表名在运行时才定、又不经形参
/// 的写入同样要这样表态。用常量 [writtenTableName] 标注，不直接 new。
final class WrittenTableName {
  const WrittenTableName();
}

/// 标在通用写入 helper 的表名形参上（见 [WrittenTableName]）。
const WrittenTableName writtenTableName = WrittenTableName();
