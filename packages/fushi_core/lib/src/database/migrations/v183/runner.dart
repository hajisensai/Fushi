/// v183 段执行器（设计 §2.2、§2.4、§2.5）。
///
/// drift 不给迁移包事务、`user_version` 在整个 `beforeOpen` 成功后才写，所以「中途崩溃
/// 可重入」靠段账本：每段一个事务，第一条语句认领账本行，崩溃回滚时账本行随事务消失，
/// 下次开库从第一个没完成的段接着跑。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqlite3/common.dart' show SqliteException;

import '../../database.dart';
import '../../database_host_context.dart';
import '../../drift_remote_cause.dart';
import 'i1_audiobook_identity_sql.dart';
import 'ledger.dart';
import 'managed_file_triggers.dart';
import 'segment.dart';
import 'segments.dart';

/// 升级前快照文件名后缀：`fushi.db` → `fushi.db.pre-v183`（设计 §2.4）。保留到下一个
/// 正式版，由那一版的启动步骤删除。
const String kV183SnapshotSuffix = '.pre-v183';

/// 升级前快照的跨进程锁文件后缀：`fushi.db.pre-v183.lock`（与快照同寿，下一个正式版
/// 的启动步骤一起删）。
const String kV183SnapshotLockSuffix = '.pre-v183.lock';

/// 快照这一步在 [V183UpgradeBusyException.segmentId] 里的名字（不是段，不进账本）。
const String kV183SnapshotStepId = 'snapshot';

/// 整条升级阶梯被另一个进程占着时 [V183UpgradeBusyException.segmentId] 里的名字（不是段）。
const String kV183UpgradeLockStepId = 'upgrade';

/// SQLite 主结果码 `SQLITE_BUSY`。
const int _kSqliteBusy = 5;

/// SQLite 主结果码 `SQLITE_FULL`。
const int _kSqliteFull = 13;

/// 升级前置门：还有未实现的库段（[PendingSegment]）或宿主文件步骤
/// （[V183HostStepId.implemented] 为 false）时拒绝升级真实旧库（测试上下文可放行）。
///
/// 必须在 `onUpgrade` 里**任何**迁移语句之前调用（含 182 以前的旧阶梯），库原样不动。
void checkV183Implemented(DatabaseHostContext host) {
  if (host.allowPendingV183Segments) return;
  final List<String> pending =
      host.pendingV183StepsOverride ?? pendingV183Segments();
  if (pending.isNotEmpty) throw Batch3IncompleteError(pending);
}

/// v183 台阶的前置步：[checkV183Implemented] → 升级前快照（设计 §2.2、§2.4）。
///
/// 必须在 `onUpgrade` 开头（降级 / 最低版本两道门之后、**任何**迁移语句之前，含 182 以前
/// 的旧阶梯）调用：这样快照就是用户原库的原样副本（含它原本的 `user_version`），按设计
/// §9 回滚时旧版照常从它自己的版本起跑。[dbFilePath] 是库文件路径（按文件开的库）；内存库
/// 为 null，不做快照。
Future<void> prepareV183Upgrade({
  required FushiDatabase db,
  required DatabaseHostContext host,
  required String? dbFilePath,
}) async {
  checkV183Implemented(host);
  if (host.snapshotBeforeV183 && dbFilePath != null) {
    await _snapshotBeforeV183(db, dbFilePath, host);
  }
}

/// 跑 v183 台阶：`s00/ledger` → 登记表里的各段（按序）。快照已由 [prepareV183Upgrade]
/// 在旧阶梯之前做完。
Future<void> runV183Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
}) async {
  checkV183Implemented(host);
  await _runSegment(
    db: db,
    migrator: migrator,
    host: host,
    segmentId: kV183LedgerSegmentId,
    body: null,
    createLedger: true,
  );
  for (final V183Step step in kV183Steps) {
    switch (step) {
      case PendingSegment():
        // 只有测试上下文能走到这里（[checkV183Implemented] 已放行）：空操作、不记账本。
        continue;
      case DbSegment():
        await _runSegment(
          db: db,
          migrator: migrator,
          host: host,
          segmentId: step.id,
          body: step.run,
        );
      case DbSegmentGroup():
        final List<DbSegment> segments = await step.expand(
          V183SegmentContext(
            db: db,
            migrator: migrator,
            host: host,
            segmentId: step.id,
          ),
        );
        for (final DbSegment segment in segments) {
          await _runSegment(
            db: db,
            migrator: migrator,
            host: host,
            segmentId: segment.id,
            body: segment.run,
          );
        }
        // 组内各段都提交后记组 id 本身：账本口径与新装库一致（登记项 id 都在账本里，
        // 见 segments.dart 库文档）。崩在这一步之前，下次开库重新展开、组内各段按账本
        // 跳过，再补记组 id。
        await _runSegment(
          db: db,
          migrator: migrator,
          host: host,
          segmentId: step.id,
          body: null,
        );
    }
  }
}

/// 新装库（`onCreate`）：建受管文件触发器，并把全部 v183 登记项记为完成（新库没有存量
/// 可搬，段组也展开不出段；口径见 segments.dart 库文档）。
Future<void> completeV183OnCreate(FushiDatabase db, Migrator migrator) async {
  await createManagedFileTriggers(db, migrator);
  await createAudiobookIdentityTriggers(migrator);
  final int now = DateTime.now().millisecondsSinceEpoch;
  await db.transaction(() async {
    for (final String id in <String>[
      kV183LedgerSegmentId,
      for (final V183Step step in kV183Steps) step.id,
    ]) {
      await MigrationSegmentLedger.claim(
        db,
        id,
        MigrationSegmentKind.db,
        nowMs: now,
      );
    }
  });
}

/// 一个段 = 一个事务：第一条语句认领账本行，0 行 = 已做过、整段跳过。
Future<void> _runSegment({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
  required String segmentId,
  required Future<void> Function(V183SegmentContext ctx)? body,
  bool createLedger = false,
}) async {
  bool claimed = false;
  try {
    await db.transaction(() async {
      if (createLedger) {
        // `s00/ledger`：账本表本身（drift 的 createTable 是 CREATE TABLE IF NOT EXISTS）。
        await migrator.createTable(db.schemaMigrationSegments);
      }
      claimed = await MigrationSegmentLedger.claim(
        db,
        segmentId,
        MigrationSegmentKind.db,
      );
      if (!claimed) return;
      final V183SegmentContext ctx = V183SegmentContext(
        db: db,
        migrator: migrator,
        host: host,
        segmentId: segmentId,
      );
      if (body != null) await body(ctx);
      if (ctx.detail.isNotEmpty) {
        await MigrationSegmentLedger.writeDetail(
          db,
          segmentId,
          jsonEncode(ctx.detail),
        );
      }
      host.faults?.reached(MigrationFaultPoint.beforeSegmentCommit, segmentId);
    });
  } on Object catch (error) {
    if (_isSqliteBusy(error)) throw V183UpgradeBusyException(segmentId);
    rethrow;
  }
  if (claimed) {
    host.faults?.reached(MigrationFaultPoint.afterSegmentCommit, segmentId);
  }
}

bool _isSqliteBusy(Object error) {
  final Object cause = driftRemoteRootCause(error);
  return cause is SqliteException && (cause.resultCode & 0xff) == _kSqliteBusy;
}

/// `VACUUM INTO '<库>.pre-v183'`：在升级锁（[runUnderV183UpgradeLock]）内先查「快照是否
/// 已存在」再写——主进程与 `:popup` 同时升级同一个旧库时只有拿到锁的一方写快照，另一方得到
/// 类型化的 [V183UpgradeBusyException]（设计 §7.4、§9），不会两边往同一个名字写。
///
/// 暂存件名带 pid、成功后改名，所以「快照已存在」只可能是完整的快照——上次升级中途
/// 崩溃时它是升级前的唯一可信副本，不重做。写失败时按 `VACUUM INTO` **自身**的错误分类：
/// `SQLITE_FULL` 就是卷写满了，抛 [V183SnapshotNoSpaceException]（拒绝升级，不跳过快照，
/// §10 Q7）。不能先删暂存件再探测卷：库比剩余空间大时，删掉写了一半的暂存件空间就回来了，
/// 探测必然判「没满」。
Future<void> _snapshotBeforeV183(
  FushiDatabase db,
  String dbFilePath,
  DatabaseHostContext host,
) async {
  final String snapshotPath = '$dbFilePath$kV183SnapshotSuffix';
  // 调用方（`onUpgrade`）已持有升级锁（[runUnderV183UpgradeLock]）：锁内再查「快照是否已存在」
  // 并写，不会有第二个升级方同时写快照；暂存件名带 pid、成功后改名。
  if (File(snapshotPath).existsSync()) return;
  _deleteStaleSnapshotStaging(snapshotPath);
  final File staging = File('$snapshotPath.$pid.tmp');
  try {
    host.faults?.reached(
      MigrationFaultPoint.beforeSnapshotWrite,
      kV183SnapshotStepId,
    );
    await db.customStatement(
      "VACUUM INTO '${staging.path.replaceAll("'", "''")}'",
    );
  } on Object catch (error) {
    _deleteQuietly(staging);
    if (_isSqliteFull(error)) {
      throw V183SnapshotNoSpaceException(snapshotPath);
    }
    rethrow;
  }
  staging.renameSync(snapshotPath);
}

/// 整条 `onUpgrade` 阶梯的跨进程排他（设计 §7.4「主进程 + `:popup`」）：先非阻塞地拿
/// [V183SnapshotLock]，拿不到抛类型化的 [V183UpgradeBusyException]（调用方显示「主程序正在
/// 升级数据」，不在原地重试），拿到后再读一次 `user_version`——别的进程在我们读到旧版本号之后
/// 已经把库升完时（`user_version` 比 [from] 高）整条阶梯跳过，不在已升好的库上重跑一遍
/// （重跑会重建触发器，改变 `sqlite_schema` 的对象顺序）。
///
/// 阶梯里 v184 以后的 DDL（`columnExists` 探测 + `ALTER TABLE ADD COLUMN`）不在 v183 的
/// 段事务里：两个进程交错就会各自探到「没有」、后加的一个撞「duplicate column name」；只靠
/// 段账本串行化不了它们。所以排他覆盖整条阶梯，不只快照那一步。
///
/// 内存库 / 无文件路径（[dbFilePath] 为 null）没有第二个进程，直接跑 [body]。
Future<void> runUnderV183UpgradeLock({
  required FushiDatabase db,
  required String? dbFilePath,
  required int from,
  required Future<void> Function() body,
}) async {
  if (dbFilePath == null) return body();
  final V183SnapshotLock? lock = V183SnapshotLock.tryAcquire(dbFilePath);
  if (lock == null) {
    throw const V183UpgradeBusyException(kV183UpgradeLockStepId);
  }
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

/// 删掉上次崩溃留下的暂存件（`<快照>.<pid>.tmp`）。只在持有 [V183SnapshotLock] 时调用：
/// 锁在手里就不可能有别的升级方正在写暂存件，名下剩下的都是已死进程的残骸（它们和库
/// 一样大，留着会把卷占满）。
void _deleteStaleSnapshotStaging(String snapshotPath) {
  final Directory dir = File(snapshotPath).parent;
  if (!dir.existsSync()) return;
  final String prefix = '${p.basename(snapshotPath)}.';
  for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
    final String name = p.basename(entity.path);
    if (entity is File && name.startsWith(prefix) && name.endsWith('.tmp')) {
      _deleteQuietly(entity);
    }
  }
}

void _deleteQuietly(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } on FileSystemException {
    // 删不掉的暂存件留给下次持锁时再清；不影响本次结论。
  }
}

/// `VACUUM INTO` 的写失败是不是「卷写满」：SQLite 的 VFS 把写入时的 `ENOSPC`（unix
/// `unixWrite`）与 `ERROR_DISK_FULL` / `ERROR_HANDLE_DISK_FULL`（`winWrite`）都报成主结果码
/// `SQLITE_FULL`，别的 I/O 失败才是 `SQLITE_IOERR_*`。后台 isolate 连接上的错误包在
/// `DriftRemoteException` 里，根因按 [driftRemoteRootCause] 剥。
bool _isSqliteFull(Object error) {
  final Object cause = driftRemoteRootCause(error);
  return cause is SqliteException && cause.resultCode == _kSqliteFull;
}

/// 升级的跨进程排他锁（`<库>.pre-v183.lock`，名字沿用 v183 的快照锁）：覆盖整条
/// `onUpgrade` 阶梯（含升级前快照），见 [runUnderV183UpgradeLock]。
///
/// 两层：本 isolate 内按锁文件规范路径登记（同一 isolate 里两条连接互斥），跨进程靠
/// [RandomAccessFile.lockSync]（Windows `LockFileEx` 按句柄互斥；POSIX `fcntl` 按进程互斥，
/// 进程死了锁自动释放，崩溃不会留下死锁）。锁文件本身不删：删锁文件会让「先打开旧 inode
/// 的一方」和「新建文件的一方」各拿一把锁。
final class V183SnapshotLock {
  V183SnapshotLock._(this._key, this._file);

  static final Set<String> _heldInIsolate = <String>{};

  final String _key;
  final RandomAccessFile _file;

  /// 非阻塞地拿 [dbFilePath] 的快照锁；别人持有时返回 null（调用方报「正在升级」，
  /// 不原地重试）。锁文件打不开（目录不存在、无权限）照常抛。
  @visibleForTesting
  static V183SnapshotLock? tryAcquire(String dbFilePath) {
    final String lockPath = '$dbFilePath$kV183SnapshotLockSuffix';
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
    return V183SnapshotLock._(key, file);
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
