/// 主库升级的跨进程排他锁（设计 batch3 §7.4「主进程 + `:popup`」）。
///
/// 锁住的是「改主库文件」这一类动作：整条 `onUpgrade` 阶梯（含升级前还原点，
/// `restore_points.dart` 的 [takePreUpgradeRestorePoint]），以及换库类的离线操作（还原点回滚与
/// 它的崩溃补完、旧 `.pre-v183` 快照收编）。同一把锁保证「升级前还原点」一定拍在升级之前、
/// 不会拍到另一个进程升到一半的库，回滚也不会与另一进程的升级交错。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'database.dart' show FushiDatabase;
import 'migrations/v183/segment.dart' show V183UpgradeBusyException;

/// 锁文件后缀：`fushi.db.pre-v183.lock`。名字是 v183 时落下的磁盘名，**冻结**：旧调试版与
/// 新版同时开同一个库时要锁到同一个文件上，改名会让两边各拿一把锁。锁文件本身不删。
const String kDatabaseUpgradeLockSuffix = '.pre-v183.lock';

/// 整条升级阶梯 / 换库被另一个进程占着时 [V183UpgradeBusyException.segmentId] 里的名字。
const String kDatabaseUpgradeLockStepId = 'upgrade';

/// 主进程的「恢复更新前的数据」没做完（回滚日志在）时，别的进程开库被拒的
/// [V183UpgradeBusyException.segmentId]：活库可能正挪在回滚前还原点里，只有主进程补完它。
const String kDatabaseRollbackStepId = 'rollback';

/// 整条 `onUpgrade` 阶梯的跨进程排他：先非阻塞地拿 [DatabaseUpgradeLock]，拿不到抛类型化的
/// [V183UpgradeBusyException]（调用方显示「主程序正在升级数据」，不在原地重试），拿到后再读
/// 一次 `user_version`——别的进程在我们读到旧版本号之后已经把库升完时（`user_version` 比
/// [from] 高）整条阶梯跳过，不在已升好的库上重跑一遍（重跑会重建触发器，改变 `sqlite_schema`
/// 的对象顺序），也不再拍一份「升级前」还原点。
///
/// 阶梯里 v184 以后的 DDL（`columnExists` 探测 + `ALTER TABLE ADD COLUMN`）不在 v183 的
/// 段事务里：两个进程交错就会各自探到「没有」、后加的一个撞「duplicate column name」；只靠
/// 段账本串行化不了它们。所以排他覆盖整条阶梯，不只快照那一步。
///
/// 内存库 / 无文件路径（[dbFilePath] 为 null）没有第二个进程，直接跑 [body]。
Future<void> runUnderUpgradeLock({
  required FushiDatabase db,
  required String? dbFilePath,
  required int from,
  required Future<void> Function() body,
}) async {
  if (dbFilePath == null) return body();
  final DatabaseUpgradeLock lock = DatabaseUpgradeLock.acquireOrThrow(
    dbFilePath,
  );
  try {
    final int current =
        (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
          'user_version',
        );
    if (current > from) return;
    await body();
  } finally {
    lock.release();
  }
}

/// 升级 / 换库的跨进程排他锁（`<库>.pre-v183.lock`，见 [kDatabaseUpgradeLockSuffix]）。
///
/// 两层：本 isolate 内按锁文件规范路径登记（同一 isolate 里两条连接互斥），跨进程靠
/// [RandomAccessFile.lockSync]（Windows `LockFileEx` 按句柄互斥；POSIX `fcntl` 按进程互斥，
/// 进程死了锁自动释放，崩溃不会留下死锁）。锁文件本身不删：删锁文件会让「先打开旧 inode
/// 的一方」和「新建文件的一方」各拿一把锁。
final class DatabaseUpgradeLock {
  DatabaseUpgradeLock._(this._key, this._file);

  static final Set<String> _heldInIsolate = <String>{};

  final String _key;
  final RandomAccessFile _file;

  /// 非阻塞地拿 [dbFilePath] 的升级锁；别人持有时返回 null（调用方报「正在升级」，
  /// 不原地重试；还原点的残留清理拿不到就跳过这一次）。锁文件打不开（目录不存在、无权限）照常抛。
  static DatabaseUpgradeLock? tryAcquire(String dbFilePath) {
    final String lockPath = '$dbFilePath$kDatabaseUpgradeLockSuffix';
    final String key = p.canonicalize(lockPath);
    if (!_heldInIsolate.add(key)) return null;
    final RandomAccessFile file;
    try {
      file = File(lockPath).openSync(mode: FileMode.append);
    } on Object {
      _heldInIsolate.remove(key);
      rethrow;
    }
    try {
      file.lockSync(FileLock.exclusive);
    } on FileSystemException {
      file.closeSync();
      _heldInIsolate.remove(key);
      return null;
    }
    return DatabaseUpgradeLock._(key, file);
  }

  /// 拿 [dbFilePath] 的升级锁；别人持有时抛 [V183UpgradeBusyException]（开库拒绝，app 层按
  /// 类型提示「正在升级数据」）。
  static DatabaseUpgradeLock acquireOrThrow(String dbFilePath) {
    final DatabaseUpgradeLock? lock = tryAcquire(dbFilePath);
    if (lock == null) {
      throw const V183UpgradeBusyException(kDatabaseUpgradeLockStepId);
    }
    return lock;
  }

  /// 放锁（关句柄即释放文件锁）。
  void release() {
    try {
      _file.unlockSync();
    } finally {
      _file.closeSync();
      _heldInIsolate.remove(_key);
    }
  }
}
