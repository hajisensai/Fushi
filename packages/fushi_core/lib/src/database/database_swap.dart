/// 换库与开库的跨进程协议（拍板 design-db-swap-handover）。
///
/// 会换掉 / 挪走库文件的流程（降级屏回滚、备份覆盖 / 合并导入、覆盖前快照合并、数据目录
/// 迁移、回滚崩溃补完）以前只关本进程的连接。Android 的 `:popup` / `:second_screen` 进程
/// 常驻、一直开着同一个库：POSIX 上改名照样成功，它们接着往被挪走的旧文件里写（写入随后
/// 丢失），或在原位置建一个空库。这里把「换库」与「开着库」收成同一把锁上的两种持有：
///
/// - **开着库**：每条活连接（[_openDb] 按目录开的库）在连接整个寿命里持
///   `<库目录>/fushi.db.open.lock` 的**共享**锁（[DatabaseOpenLock]），连接关掉（开库 isolate
///   退出）才放。同一目录下的复习库与主库同寿（同一代 session 里先关复习库、后关主库），由
///   主库的这把锁一起罩住。
/// - **换库**：只有 [runDatabaseSwap] 一个入口。它先非阻塞拿**排他**锁；拿不到就请进程级
///   登记的「让别的进程交出库」（[registerDatabaseHolderEviction]，Android 主进程结束
///   `:popup` / `:second_screen`）做完、再试一次；还拿不到就抛 [DatabaseSwapBusyException]，
///   什么都不动。持着排他锁时别的进程开库被拒（[V183UpgradeBusyException]，
///   [kDatabaseSwapStepId]），本进程自己在换库途中开的库（备份恢复要开活库回灌设置）不受拦。
///
/// 锁按「打开的文件对象」记（POSIX `flock`、Windows `LockFileEx`），同一进程里另一个句柄
/// 也会撞上：本进程别的 isolate 漏关的连接同样让换库拒绝。`dart:io` 的
/// `RandomAccessFile.lock` 在 POSIX 上是按进程记的 `fcntl` 锁（同进程再锁总成功、关掉任何
/// 一个句柄就把锁全放了），判不出这些，所以这里直接调系统调用。句柄不被子进程继承。
///
/// 换库方把「本进程这一生」的名字（pid + 进程启动时刻，[processStartStamp]）写进锁文件：
/// 本进程别的 isolate 开库 / 嵌套换库时认得出「排他锁是自己人持着」。名字只在拿不到锁时
/// 才读，读到的一定是此刻持锁者写的（崩溃留下的旧名字只会出现在没人持锁的文件里）。
///
/// 锁文件本身不删（删了会让「先打开旧 inode 的一方」和「新建文件的一方」各拿一把锁）；
/// 唯一例外是数据目录迁移把库搬走之后 [DatabaseSwapLease.vacate]：旧目录从此不再是库的位置。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/process_directory_lock.dart' show advisoryFileLocks;
import '../utils/process_start_stamp.dart' show processStartStamp;
import 'database.dart'
    show databaseRestorePendingMarkerFileName, fushiDatabaseFileName;
import 'restore_points.dart' show RestorePointStore;
import 'upgrade_lock.dart' show kDatabaseRollbackStepId;
import 'migrations/v183/segment.dart' show V183UpgradeBusyException;

/// 开库 / 换库锁文件名：`fushi.db.open.lock`（与主库同目录）。磁盘名，**冻结**：新旧版本
/// 同时开同一个库时要锁到同一个文件上。
const String kDatabaseOpenLockFileName = '$fushiDatabaseFileName.open.lock';

/// 换库方持着排他锁时，别的进程开库被拒的 [V183UpgradeBusyException.segmentId]。
const String kDatabaseSwapStepId = 'swap';

/// [dbDirectory] 下的开库 / 换库锁文件路径。
String databaseOpenLockPath(String dbDirectory) =>
    p.join(dbDirectory, kDatabaseOpenLockFileName);

/// 换库拿不到排他锁（让别的进程交出库之后仍有连接开着）：什么都没动。
final class DatabaseSwapBusyException implements Exception {
  /// 见字段。
  const DatabaseSwapBusyException(this.dbDirectory);

  /// 要换的库所在目录。
  final String dbDirectory;

  @override
  String toString() =>
      'DatabaseSwapBusyException: another connection still has the database in '
      '$dbDirectory open; nothing was changed';
}

/// 让本进程以外开着库的进程交出库（关库退出 / 被结束），**返回前它们已经不在**。
typedef DatabaseHolderEviction = Future<void> Function();

DatabaseHolderEviction? _holderEviction;

/// 进程级登记「让别的进程交出库」的做法（只有会换库的主进程登记；Android 结束 `:popup` /
/// `:second_screen`，桌面 / iOS 只有一个进程，不登记）。传 null 撤销。[runDatabaseSwap] 拿
/// 不到排他锁时调它一次再重试。
void registerDatabaseHolderEviction(DatabaseHolderEviction? eviction) {
  _holderEviction = eviction;
}

/// 本 isolate 正持着的换库（规范化目录 → 租约），嵌套换库 / 换库途中开库按它放行。
final Map<String, DatabaseSwapLease> _heldLeases =
    <String, DatabaseSwapLease>{};

String _key(String dbDirectory) => p.canonicalize(dbDirectory);

/// 「本进程这一生」的名字，换库方写进锁文件。
String _processToken() => '$pid:${processStartStamp()}';

/// 锁文件里写着的持锁者是不是本进程（只在拿不到锁时调用，见库注释）。
bool _heldByThisProcess(String lockPath) {
  try {
    return File(lockPath).readAsStringSync().trim() == _processToken();
  } on FileSystemException {
    return false;
  }
}

/// 一把开库共享锁（[_openDb] 开活库时拿，开库 isolate 退出时 [release]）。
final class DatabaseOpenLock {
  DatabaseOpenLock._(this._handle);

  int? _handle;

  /// 拿 [dbDirectory] 的开库共享锁。别的进程正在换库时抛 [V183UpgradeBusyException]
  /// （[kDatabaseSwapStepId]：调用方按「主程序正在处理数据」提示，不原地重试）；本进程自己
  /// 正在换库（换库途中开活库回灌）时返回一把空锁——排他锁已经罩住它。目录不存在时也返回空锁
  /// （那里开不出库，开库自己会报错）。
  static DatabaseOpenLock acquireShared(String dbDirectory) {
    if (_heldLeases.containsKey(_key(dbDirectory)) ||
        !Directory(dbDirectory).existsSync()) {
      return DatabaseOpenLock._(null);
    }
    final String lockPath = databaseOpenLockPath(dbDirectory);
    final int handle = advisoryFileLocks.open(lockPath);
    if (advisoryFileLocks.tryLock(handle, exclusive: false)) {
      // BUG-6060：在共享锁内看日志。先看再拿锁会漏掉两步之间开始换库又崩溃的进程。
      // 只有上面已持换库租约的恢复方可以在标记仍在时开活库回灌。合并导入是单个
      // 事务，其标记只用于清理暂存文件，不代表活库未提交。
      try {
        if (RestorePointStore(dbDirectory).hasPendingRollback) {
          throw const V183UpgradeBusyException(kDatabaseRollbackStepId);
        }
        if (File(
          p.join(dbDirectory, databaseRestorePendingMarkerFileName),
        ).existsSync()) {
          throw const V183UpgradeBusyException(kDatabaseSwapStepId);
        }
        return DatabaseOpenLock._(handle);
      } on Object {
        advisoryFileLocks.unlockAndClose(handle);
        rethrow;
      }
    }
    advisoryFileLocks.close(handle);
    if (_heldByThisProcess(lockPath)) return DatabaseOpenLock._(null);
    throw const V183UpgradeBusyException(kDatabaseSwapStepId);
  }

  /// 放锁（幂等）。
  void release() {
    final int? handle = _handle;
    _handle = null;
    if (handle != null) advisoryFileLocks.unlockAndClose(handle);
  }
}

/// 换库租约：[runDatabaseSwap] 持着排他锁期间交给换库体的凭据。
final class DatabaseSwapLease {
  DatabaseSwapLease._(this.dbDirectory, this._handle);

  /// 换的是哪个目录下的库。
  final String dbDirectory;

  int? _handle;

  /// 库已经整体搬离 [dbDirectory]（数据目录迁移提交之后）：放锁并删掉旧目录里的锁文件，
  /// 旧目录随后能整个删掉。只用于最外层的换库；嵌套的租约什么都不做。
  void vacate() {
    final int? handle = _handle;
    if (handle == null) return;
    _release();
    try {
      File(databaseOpenLockPath(dbDirectory)).deleteSync();
    } on FileSystemException {
      // 已经不在了 / 删不掉：旧目录的清理是尽力而为的。
    }
  }

  void _release() {
    final int? handle = _handle;
    _handle = null;
    if (handle == null) return;
    try {
      // 清掉持锁者的名字再放锁：之后读到的名字只可能来自新的持锁者。
      File(databaseOpenLockPath(dbDirectory)).writeAsStringSync('');
    } on FileSystemException {
      // 目录已被搬走 / 删掉：锁文件随之不在，没有可清的名字。
    } finally {
      advisoryFileLocks.unlockAndClose(handle);
    }
  }
}

/// 换掉 / 挪走 [dbDirectory] 下库文件的**唯一**入口：持着排他锁跑 [body]，跑完放锁。
///
/// 调用前本进程自己的连接必须已经关掉（没关的连接本身就占着共享锁，换库照样被拒）。拿不到
/// 排他锁时先请登记的 [DatabaseHolderEviction] 让别的进程交出库、再试一次；还拿不到抛
/// [DatabaseSwapBusyException]，[body] 不跑、什么都不动。
///
/// 可嵌套：本 isolate 已在换同一个目录时直接跑 [body]（沿用外层租约）；本进程别的 isolate
/// 正持着时同样放行（外层等着它）。
Future<T> runDatabaseSwap<T>(
  String dbDirectory,
  Future<T> Function(DatabaseSwapLease lease) body,
) async {
  final String key = _key(dbDirectory);
  final DatabaseSwapLease? outer = _heldLeases[key];
  if (outer != null) return body(outer);
  Directory(dbDirectory).createSync(recursive: true);
  final String lockPath = databaseOpenLockPath(dbDirectory);
  int? handle = _tryExclusive(lockPath);
  if (handle == null && _heldByThisProcess(lockPath)) {
    return body(DatabaseSwapLease._(dbDirectory, null));
  }
  if (handle == null) {
    final DatabaseHolderEviction? evict = _holderEviction;
    if (evict != null) {
      await evict();
      handle = _tryExclusive(lockPath);
    }
  }
  if (handle == null) throw DatabaseSwapBusyException(dbDirectory);
  final DatabaseSwapLease lease = DatabaseSwapLease._(dbDirectory, handle);
  _heldLeases[key] = lease;
  try {
    return await body(lease);
  } finally {
    _heldLeases.remove(key);
    lease._release();
  }
}

/// 非阻塞拿排他锁；拿到后把本进程的名字写进锁文件。
int? _tryExclusive(String lockPath) {
  final int handle = advisoryFileLocks.open(lockPath);
  if (!advisoryFileLocks.tryLock(handle, exclusive: true)) {
    advisoryFileLocks.close(handle);
    return null;
  }
  try {
    File(lockPath).writeAsStringSync(_processToken(), flush: true);
  } on Object {
    advisoryFileLocks.unlockAndClose(handle);
    rethrow;
  }
  return handle;
}
