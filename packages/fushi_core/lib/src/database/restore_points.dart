/// 还原点存储（设计 `docs/specs/2026-11-25-auto-backup-restore-points.md` 第一层）。
///
/// 布局：`<库目录>/restore_points/<id>/`，一个目录一个还原点：
/// - 快照文件与活库同名（主库 `fushi.db`、复习库 `srs4.db`）；
/// - `restore_point.json` **最后**写（临时名 + 改名），它在 = 这个还原点完整；没有它的目录
///   是写到一半的残留，下次建点时清掉；
/// - id = `<UTC yyyyMMdd-HHmmss-SSS>-<database>-<kind>`（撞名补 `-2`、`-3`…），按字典序即按时间。
///
/// **升级前还原点只有一套**：主库每次升级（不只 v183）都在 `onUpgrade` 开头、升级锁
/// （`upgrade_lock.dart`）内、任何迁移语句之前由 [takePreUpgradeRestorePoint] 拍一份；拍不成
/// （空间不足或任何写失败）就拒绝升级，库原样不动（batch3 设计 §10 Q7 的口径，对每次升级成立）。
/// v183 时期写在库旁的 `fushi.db.pre-v183` 已并进这里：开库前 / 升级前收编成一个 `pre_update`
/// 还原点（[RestorePointStore.settleBeforeOpen]）。复习库由 Rust（`native/fushi_fsrs`
/// `store/gen4/restore_point.rs`）按同一格式、在写锁内拍，失败同样拒绝升级。
///
/// 回滚（降级屏 / 主库损坏屏的「恢复更新前的数据」）在库关着时、持升级锁做：快照先复制到临时名，
/// 当前文件再挪进新的 `pre_rollback` 还原点（回滚本身可撤销），最后副本改名就位；中途文件操作
/// 失败就退回原样。进度记在
/// `rollback_pending.json`，崩在中途由下次开库前的 [RestorePointStore.settleBeforeOpen]
/// 按记下的步骤补完。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../storage/root_registry.dart' show computeWithRoots;
import '../utils/fushi_debug_print.dart';
import 'database.dart'
    show FushiDatabase, fushiDatabaseFileName, kMinSupportedSchemaVersion;
import 'database_host_context.dart';
import 'db_disk_space.dart' show isOutOfSpaceError;
import 'db_schema_version.dart';
import 'drift_remote_cause.dart' show driftRemoteRootCause;
import 'migrations/v183/ledger.dart' show kBatch3SchemaVersion;
import 'migrations/v183/segment.dart' show PreUpgradeSnapshotNoSpaceException;
import 'database_swap.dart' show runDatabaseSwap;
import 'upgrade_lock.dart';

/// 还原点根目录名（库目录的直接子目录）。
const String kRestorePointsDirName = 'restore_points';

/// 还原点元数据文件名；它的存在就是「这个还原点完整」的标记。
const String kRestorePointMetaFileName = 'restore_point.json';

/// 元数据 / 状态文件的格式版本。
const int kRestorePointFormat = 1;

/// 每个库保留的更新前还原点数（D3）。迁移成功后**不删**：那正是需要回滚的时候。
const int kRestorePointKeepPreUpdate = 3;

/// 每个库保留的回滚前还原点数。
const int kRestorePointKeepPreRollback = 3;

/// 回滚进度日志（崩溃恢复用）。
const String kRestorePointRollbackJournalFileName = 'rollback_pending.json';

/// v183 时期写在主库旁的升级前快照后缀（`fushi.db.pre-v183`）。**冻结**的旧磁盘名：只用来
/// 认出并收编成还原点（[RestorePointStore.settleBeforeOpen]），新代码不再写它。
const String kLegacyV183SnapshotSuffix = '.pre-v183';

/// 更新前还原点这一步在故障注入（[MigrationFaultPoint.beforeSnapshotWrite]）里的步骤名。
const String kPreUpgradeSnapshotStepId = 'snapshot';

const String _kTmpSuffix = '.tmp';
const String _kRollbackTmpSuffix = '.rollback-tmp';

/// 活库的侧车；回滚时随活库一起挪走（先挪侧车、最后挪主文件）。
const List<String> _kSidecarSuffixes = <String>['-wal', '-shm', '-journal'];

/// 还原点的种类（`scheduled` / `forced` 留给第二期）。
enum RestorePointKind {
  preUpdate('pre_update'),
  preRollback('pre_rollback'),
  scheduled('scheduled'),
  forced('forced');

  const RestorePointKind(this.wire);

  /// 写进 id 与元数据的名字。
  final String wire;

  static RestorePointKind? fromWire(Object? raw) {
    for (final RestorePointKind k in values) {
      if (k.wire == raw) return k;
    }
    return null;
  }
}

/// 还原点属于哪个库。
enum RestorePointDatabase {
  /// 主库 `fushi.db`（drift，本包）。
  fushi('fushi', 'fushi.db'),

  /// 复习库 `srs4.db`（Rust 内核独占）。
  srs('srs', 'srs4.db');

  const RestorePointDatabase(this.wire, this.fileName);

  /// 写进 id 与元数据的名字。
  final String wire;

  /// 活库（也是快照）的文件名。
  final String fileName;

  static RestorePointDatabase? fromWire(Object? raw) {
    for (final RestorePointDatabase d in values) {
      if (d.wire == raw) return d;
    }
    return null;
  }
}

/// 还原点里的一个文件。
class RestorePointFile {
  const RestorePointFile({required this.name, required this.size});

  final String name;
  final int size;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'size': size,
  };
}

/// 还原点目录 [directory] 里写入方放进去的文件 [names] 的清单（按名字排序，不在盘上的跳过）。
///
/// 清单只认写入方自己写的那几个名字、逐个取大小，不列目录：点目录里的文件是写入方定的，
/// 点的总大小（[RestorePoint.totalBytes]，保留规则的预算口径）不该把别的东西算进来；求目录
/// 占用只有存储页那一份遍历实现。
List<RestorePointFile> _restorePointManifestOf(
  String directory,
  Iterable<String> names,
) {
  final List<RestorePointFile> files = <RestorePointFile>[
    for (final String name in names.toSet())
      if (FileStat.statSync(p.join(directory, name)) case final FileStat st
          when st.type == FileSystemEntityType.file)
        RestorePointFile(name: name, size: st.size),
  ];
  files.sort(
    (RestorePointFile a, RestorePointFile b) => a.name.compareTo(b.name),
  );
  return files;
}

/// 一个完整的还原点（目录里有可解析的元数据）。
class RestorePoint {
  const RestorePoint({
    required this.id,
    required this.directory,
    required this.kind,
    required this.database,
    required this.createdAtMs,
    required this.fromSchema,
    required this.toSchema,
    required this.files,
    this.appVersion,
  });

  /// 目录名。
  final String id;

  /// 还原点目录的绝对路径。
  final String directory;
  final RestorePointKind kind;
  final RestorePointDatabase database;
  final int createdAtMs;

  /// 快照里那份库的 schema（更新前快照 = 升级前的版本；0 = 未知，例如损坏的库）。
  final int fromSchema;

  /// 触发快照的那次升级要升到的 schema（回滚前还原点与 [fromSchema] 相同）。
  final int toSchema;

  /// 写下它的 app 版本（宿主没注入时为 null）。
  final String? appVersion;
  final List<RestorePointFile> files;

  DateTime get createdAt =>
      DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true);

  /// 全部文件的字节数。
  int get totalBytes =>
      files.fold<int>(0, (int sum, RestorePointFile f) => sum + f.size);

  /// 快照主文件的路径（与活库同名）。
  String get snapshotPath => p.join(directory, database.fileName);

  Map<String, Object?> toJson() => <String, Object?>{
    'format': kRestorePointFormat,
    'kind': kind.wire,
    'database': database.wire,
    'createdAtMs': createdAtMs,
    'fromSchema': fromSchema,
    'toSchema': toSchema,
    'appVersion': appVersion,
    'files': <Map<String, Object?>>[
      for (final RestorePointFile f in files) f.toJson(),
    ],
  };

  /// 解析 [directory] 里的元数据；缺字段 / 不认识的种类 / 读不了返回 null（当作不完整）。
  static RestorePoint? tryRead(String directory) {
    try {
      final File meta = File(p.join(directory, kRestorePointMetaFileName));
      if (!meta.existsSync()) return null;
      final Object? raw = jsonDecode(meta.readAsStringSync());
      if (raw is! Map<String, Object?>) return null;
      final RestorePointKind? kind = RestorePointKind.fromWire(raw['kind']);
      final RestorePointDatabase? db = RestorePointDatabase.fromWire(
        raw['database'],
      );
      final Object? created = raw['createdAtMs'];
      final Object? from = raw['fromSchema'];
      final Object? to = raw['toSchema'];
      final Object? files = raw['files'];
      if (kind == null ||
          db == null ||
          created is! int ||
          from is! int ||
          to is! int ||
          files is! List<Object?>) {
        return null;
      }
      final Object? app = raw['appVersion'];
      return RestorePoint(
        id: p.basename(directory),
        directory: directory,
        kind: kind,
        database: db,
        createdAtMs: created,
        fromSchema: from,
        toSchema: to,
        appVersion: app is String ? app : null,
        files: <RestorePointFile>[
          for (final Object? f in files)
            if (f is Map<String, Object?> &&
                f['name'] is String &&
                f['size'] is int)
              RestorePointFile(
                name: f['name']! as String,
                size: f['size']! as int,
              ),
        ],
      );
    } on Object {
      return null;
    }
  }
}

/// 一次回滚要换的库：[target] 换回来，当前活库挪进新的回滚前还原点。
class RestorePointRollbackPlan {
  const RestorePointRollbackPlan({required this.target});

  final RestorePoint target;
}

/// 仅供测试：回滚的每一步完成之后调用（步骤名），抛异常即模拟「崩在这一步之后」。
/// 生产代码从不设置它。
void Function(String step)? debugRestorePointRollbackStepForTesting;

/// 一个库目录下的还原点存储。
class RestorePointStore {
  RestorePointStore(this.dbDirectory);

  /// 活库所在目录（`fushi.db` / `srs4.db` 都在这里）。
  final String dbDirectory;

  /// 宿主注入的 app 版本，写进新建还原点的元数据。fushi_core 自己不知道版本号，由 app /
  /// 服务端在开库前设置；没设置时元数据里为 null。
  static String? appVersion;

  /// 还原点根目录。
  String get root => p.join(dbDirectory, kRestorePointsDirName);

  /// 「升级拍了还原点、还没成功开库」标记：升级崩在中途时，下次升级认出这份还原点才是
  /// 升级前的原样副本，不再对升到一半的库重拍（见 [pendingUpgradePoint]）。
  String _pendingUpgradePath(RestorePointDatabase db) =>
      p.join(root, 'upgrade_pending.${db.wire}.json');

  String get _journalPath => p.join(root, kRestorePointRollbackJournalFileName);

  /// 有没有没做完的回滚。
  bool get hasPendingRollback => File(_journalPath).existsSync();

  /// 完整的还原点，新的在前；[database] 非空时只列那个库的。
  List<RestorePoint> list({RestorePointDatabase? database}) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) return const <RestorePoint>[];
    final List<RestorePoint> out = <RestorePoint>[];
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      if (e is! Directory) continue;
      final RestorePoint? point = RestorePoint.tryRead(e.path);
      if (point == null) continue;
      if (database != null && point.database != database) continue;
      out.add(point);
    }
    out.sort(_newestFirst);
    return out;
  }

  static int _newestFirst(RestorePoint a, RestorePoint b) {
    final int byTime = b.createdAtMs.compareTo(a.createdAtMs);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  }

  /// 本版本能直接打开的 [database] 还原点（快照 schema 在 `[minSchema, maxSchema]` 内、
  /// 快照文件还在），新的在前。降级屏 / 损坏屏据此列出可回滚的点。
  List<RestorePoint> compatible({
    required RestorePointDatabase database,
    required int maxSchema,
    int minSchema = 1,
  }) => <RestorePoint>[
    for (final RestorePoint point in list(database: database))
      if (point.fromSchema >= minSchema &&
          point.fromSchema <= maxSchema &&
          File(point.snapshotPath).existsSync())
        point,
  ];

  /// 主库版的 [compatible]：本构建的 schema 区间。
  List<RestorePoint> compatibleMainDatabasePoints() => compatible(
    database: RestorePointDatabase.fushi,
    maxSchema: kFushiDbSchemaVersion,
    minSchema: kMinSupportedSchemaVersion,
  );

  /// 与主库还原点 [mainPoint] 出自同一次更新的复习库还原点：复习库的更新前快照建在
  /// [mainPoint] 之后、下一个主库更新前还原点之前，且当前 `srs4.db` 还停在那次升级升到的
  /// schema（之后没再被别的版本升过）。满足时回滚主库要把复习库一起换回去，否则旧版本会
  /// 因为复习库比它新而打不开复习；不满足返回 null（复习库原样保留）。
  ///
  /// 复习库的更新前还原点由 Rust 在就地升级（`ADDITIVE_FROM` 里的旧号 → 当前号）前拍
  /// （`native/fushi_fsrs` `store/gen4/restore_point.rs`）。
  RestorePoint? companionSrsPoint(RestorePoint mainPoint) {
    // 只有「更新前」点有配对：别的种类（回滚前、以后的定时 / 操作前点）不是某次更新拍的，
    // 拿时间窗去配一份复习库更新前快照，会把那次更新以来的复习记录悄悄换掉。
    if (mainPoint.database != RestorePointDatabase.fushi ||
        mainPoint.kind != RestorePointKind.preUpdate) {
      return null;
    }
    final List<RestorePoint> srsPoints = <RestorePoint>[
      for (final RestorePoint point in list(database: RestorePointDatabase.srs))
        if (point.kind == RestorePointKind.preUpdate) point,
    ];
    if (srsPoints.isEmpty) return null;
    int? nextMainMs;
    for (final RestorePoint point in list(
      database: RestorePointDatabase.fushi,
    )) {
      if (point.kind == RestorePointKind.preUpdate &&
          point.createdAtMs > mainPoint.createdAtMs &&
          (nextMainMs == null || point.createdAtMs < nextMainMs)) {
        nextMainMs = point.createdAtMs;
      }
    }
    final int? liveSchema = readSrsLibrarySchema(
      p.join(dbDirectory, RestorePointDatabase.srs.fileName),
    );
    if (liveSchema == null) return null;
    final List<RestorePoint> candidates = <RestorePoint>[
      for (final RestorePoint point in srsPoints)
        if (point.createdAtMs >= mainPoint.createdAtMs &&
            (nextMainMs == null || point.createdAtMs < nextMainMs) &&
            point.toSchema == liveSchema &&
            File(point.snapshotPath).existsSync())
          point,
    ];
    // [list] 新的在前：同一窗口里取最早的那个（最接近更新前的状态）。
    return candidates.isEmpty ? null : candidates.last;
  }

  // ── 更新前快照 ──────────────────────────────────────────────────────────────

  /// 建一个更新前还原点：[writeSnapshot] 把库的一致副本写到给定路径（主库在升级锁内用迁移
  /// 连接的 `VACUUM INTO`，见 [takePreUpgradeRestorePoint]），再对副本 `PRAGMA quick_check`，
  /// 最后写元数据。任何一步失败：删掉半截目录、原样抛出（调用方据此拒绝升级）。
  Future<RestorePoint> createPreUpdatePoint({
    required RestorePointDatabase database,
    required int fromSchema,
    required int toSchema,
    required Future<void> Function(String dest) writeSnapshot,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    Directory(root).createSync(recursive: true);
    final String id = _uniqueId(now, database, RestorePointKind.preUpdate);
    final String pointDir = p.join(root, id);
    try {
      Directory(pointDir).createSync();
      final String dest = p.join(pointDir, database.fileName);
      await writeSnapshot(dest);
      await computeWithRoots(_quickCheckSync, dest);
      final RestorePoint point = RestorePoint(
        id: id,
        directory: pointDir,
        kind: RestorePointKind.preUpdate,
        database: database,
        createdAtMs: now,
        fromSchema: fromSchema,
        toSchema: toSchema,
        appVersion: appVersion,
        files: _restorePointManifestOf(pointDir, <String>[database.fileName]),
      );
      _writeAtomicSync(
        p.join(pointDir, kRestorePointMetaFileName),
        jsonEncode(point.toJson()),
      );
      fushiDebugPrint(
        '[restore-points] ${database.wire} v$fromSchema → v$toSchema: $id',
      );
      prune(database);
      return point;
    } on Object {
      _deleteDirQuietly(pointDir);
      rethrow;
    }
  }

  /// 上次升级拍下、但那次升级没走到成功开库的还原点（库仍停在 [fromSchema]）：升级崩在中途
  /// 时库里已有升到一半的改动，这份还原点才是升级前的原样副本，重试升级时沿用它、不重拍。
  /// 标记指向的点没了 / 版本对不上就当没有（并删掉标记）。
  RestorePoint? pendingUpgradePoint(
    RestorePointDatabase database, {
    required int fromSchema,
  }) {
    final File marker = File(_pendingUpgradePath(database));
    if (!marker.existsSync()) return null;
    try {
      final Object? raw = jsonDecode(marker.readAsStringSync());
      if (raw is Map<String, Object?> && raw['pointId'] is String) {
        final RestorePoint? point = RestorePoint.tryRead(
          p.join(root, raw['pointId']! as String),
        );
        if (point != null &&
            point.database == database &&
            point.kind == RestorePointKind.preUpdate &&
            point.fromSchema == fromSchema &&
            File(point.snapshotPath).existsSync()) {
          return point;
        }
      }
    } on Object catch (e) {
      fushiDebugPrint('[restore-points] unreadable upgrade marker: $e');
    }
    _deleteFileQuietly(marker.path);
    return null;
  }

  /// 记下「[point] 是这次升级的升级前副本、升级还没成功」（见 [pendingUpgradePoint]）。
  void markUpgradePending(RestorePoint point) {
    _writeAtomicSync(
      _pendingUpgradePath(point.database),
      jsonEncode(<String, Object?>{
        'format': kRestorePointFormat,
        'pointId': point.id,
        'fromSchema': point.fromSchema,
      }),
    );
  }

  /// 库已按当前版本成功打开（没有升级要做）：上次升级的标记作废。
  void clearPendingUpgrade(RestorePointDatabase database) {
    final String path = _pendingUpgradePath(database);
    if (File(path).existsSync()) _deleteFileQuietly(path);
  }

  // ── 开库前收尾 ──────────────────────────────────────────────────────────────

  /// 开主库之前（只在会动文件的主进程）调用：补完上次没做完的回滚、把 v183 时期的
  /// `fushi.db.pre-v183` 收编成还原点。都没有时只是两次文件存在性检查、不拿锁；有活要做时
  /// 持升级锁做，另一个进程正持锁（在升级）就抛 `V183UpgradeBusyException`——补完回滚之前
  /// 绝不能放行开库（活库可能正挪在回滚前还原点里，开库会在原处建一个空库）。
  Future<void> settleBeforeOpen() async {
    final String dbFilePath = p.join(dbDirectory, fushiDatabaseFileName);
    if (!hasPendingRollback &&
        !File('$dbFilePath$kLegacyV183SnapshotSuffix').existsSync()) {
      return;
    }
    // 补完回滚 / 收编旧快照都会换 / 挪库文件：走换库的唯一入口（别的进程这时还开着库就先请
    // 它交出，交不出就拒绝开库，见 `database_swap.dart`）。
    await runDatabaseSwap<void>(dbDirectory, (_) async {
      final DatabaseUpgradeLock lock = DatabaseUpgradeLock.acquireOrThrow(
        dbFilePath,
      );
      try {
        await _recoverPendingRollbackLocked();
        _adoptLegacyV183SnapshotLocked(dbFilePath);
      } finally {
        lock.release();
      }
    });
  }

  /// 把 v183 时期的 `<库>.pre-v183` 挪进还原点目录（调用方持升级锁）。它是 v183 升级前的原样
  /// 副本：库还停在它的版本时（v183 升级崩在中途），同时记成「待完成升级」的副本，重试升级
  /// 沿用它而不是对升到一半的库重拍。上次崩溃留下的 `<快照>.<pid>.tmp` 暂存件一并删掉。
  void _adoptLegacyV183SnapshotLocked(String dbFilePath) {
    final String legacyPath = '$dbFilePath$kLegacyV183SnapshotSuffix';
    _deleteLegacyStaging(legacyPath);
    final File legacy = File(legacyPath);
    if (!legacy.existsSync()) return;
    int fromSchema = 0;
    try {
      fromSchema = readSqliteUserVersionSync(legacyPath);
    } on Object catch (e) {
      fushiDebugPrint('[restore-points] legacy snapshot unreadable: $e');
    }
    final int createdAtMs = legacy.lastModifiedSync().millisecondsSinceEpoch;
    final RestorePoint point;
    String? pointDir;
    final String fileName = RestorePointDatabase.fushi.fileName;
    try {
      Directory(root).createSync(recursive: true);
      final String id = _uniqueId(
        createdAtMs,
        RestorePointDatabase.fushi,
        RestorePointKind.preUpdate,
      );
      pointDir = p.join(root, id);
      Directory(pointDir).createSync();
      legacy.renameSync(p.join(pointDir, fileName));
      point = RestorePoint(
        id: id,
        directory: pointDir,
        kind: RestorePointKind.preUpdate,
        database: RestorePointDatabase.fushi,
        createdAtMs: createdAtMs,
        fromSchema: fromSchema,
        toSchema: kBatch3SchemaVersion,
        appVersion: null,
        files: _restorePointManifestOf(pointDir, <String>[fileName]),
      );
      _writeAtomicSync(
        p.join(pointDir, kRestorePointMetaFileName),
        jsonEncode(point.toJson()),
      );
    } on Object catch (e) {
      // 收编不成（目录建不出来、改名失败……）：旧快照放回原处、不留半截目录，下次再试；
      // 不能因为它挡住开库或升级——它只是一份旧副本。
      fushiDebugPrint('[restore-points] could not adopt legacy snapshot: $e');
      if (pointDir != null) {
        final File moved = File(p.join(pointDir, fileName));
        if (moved.existsSync() && !legacy.existsSync()) {
          try {
            moved.renameSync(legacyPath);
          } on Object catch (e) {
            fushiDebugPrint(
              '[restore-points] could not restore $legacyPath: $e',
            );
            return;
          }
        }
        _deleteDirQuietly(pointDir);
      }
      return;
    }
    int liveSchema = -1;
    try {
      if (File(dbFilePath).existsSync()) {
        liveSchema = readSqliteUserVersionSync(dbFilePath);
      }
    } on Object catch (e) {
      fushiDebugPrint('[restore-points] live user_version probe failed: $e');
    }
    if (fromSchema > 0 && liveSchema == fromSchema) markUpgradePending(point);
    fushiDebugPrint(
      '[restore-points] adopted legacy pre-v183 snapshot: ${point.id}',
    );
    prune(RestorePointDatabase.fushi);
  }

  /// 删 `<快照>.<pid>.tmp`（旧 v183 快照写到一半的暂存件，和库一样大）。不碰锁文件。
  static void _deleteLegacyStaging(String legacyPath) {
    final Directory dir = File(legacyPath).parent;
    if (!dir.existsSync()) return;
    final String prefix = '${p.basename(legacyPath)}.';
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      final String name = p.basename(e.path);
      if (e is File && name.startsWith(prefix) && name.endsWith(_kTmpSuffix)) {
        _deleteFileQuietly(e.path);
      }
    }
  }

  /// 保留策略：[database] 的更新前还原点留最新 [kRestorePointKeepPreUpdate] 份、回滚前还原点
  /// 留最新 [kRestorePointKeepPreRollback] 份；属于 [database]、没有元数据的残留目录删掉
  /// （有没做完的回滚时不删：它的回滚前还原点要到最后才写元数据）。别的库、不认识的目录不碰。
  void prune(RestorePointDatabase database) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) return;
    final bool rollbackPending = hasPendingRollback;
    final String marker = '-${database.wire}-';
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      if (e is! Directory) continue;
      final String id = p.basename(e.path);
      if (!rollbackPending &&
          id.contains(marker) &&
          !File(p.join(e.path, kRestorePointMetaFileName)).existsSync()) {
        _deleteDirQuietly(e.path);
      }
    }
    final List<RestorePoint> points = list(database: database);
    for (final (RestorePointKind kind, int keep) in <(RestorePointKind, int)>[
      (RestorePointKind.preUpdate, kRestorePointKeepPreUpdate),
      (RestorePointKind.preRollback, kRestorePointKeepPreRollback),
    ]) {
      final List<RestorePoint> ofKind = <RestorePoint>[
        for (final RestorePoint point in points)
          if (point.kind == kind) point,
      ];
      for (final RestorePoint stale in ofKind.skip(keep)) {
        _deleteDirQuietly(stale.directory);
      }
    }
  }

  String _uniqueId(int ms, RestorePointDatabase db, RestorePointKind kind) {
    final String base = '${restorePointTimestamp(ms)}-${db.wire}-${kind.wire}';
    String id = base;
    for (int n = 2; Directory(p.join(root, id)).existsSync(); n++) {
      id = '$base-$n';
    }
    return id;
  }

  // ── 回滚 ────────────────────────────────────────────────────────────────────

  /// 把 [plans] 里每个库换回它的目标还原点。调用方保证这些库**都关着**（没有任何连接）。
  ///
  /// 每个库：快照先复制到活库旁的临时名，当前活库（连同 `-wal` / `-shm` / `-journal`）再挪进新的
  /// `pre_rollback` 还原点，最后临时副本改名成活库（步骤见 [_runRollback]）。动手前先校验目标快照
  /// （`quick_check`），坏了就什么都不动、抛出；中途某个文件操作失败（如空间不够复制）就退回原样
  /// 再抛出。进度逐步记进 [kRestorePointRollbackJournalFileName]，崩在中途由 [settleBeforeOpen]
  /// 补完。经 `runDatabaseSwap` 持换库排他锁、再持升级锁做（另一进程开着库且交不出时抛
  /// `DatabaseSwapBusyException`，在升级时抛 `V183UpgradeBusyException`）。
  /// 返回新建的回滚前还原点。
  Future<List<RestorePoint>> rollback(
    List<RestorePointRollbackPlan> plans,
  ) async {
    if (plans.isEmpty) return const <RestorePoint>[];
    // 换库的唯一入口：别的进程（`:popup` 等）还开着库就先请它交出，交不出整体拒绝
    // （`DatabaseSwapBusyException`，什么都不动）。
    return runDatabaseSwap<List<RestorePoint>>(dbDirectory, (_) async {
      // 与升级同一把锁：回滚不会和另一个进程（`:popup`）的升级交错。
      final DatabaseUpgradeLock lock = DatabaseUpgradeLock.acquireOrThrow(
        p.join(dbDirectory, fushiDatabaseFileName),
      );
      try {
        return await _rollbackLocked(plans);
      } finally {
        lock.release();
      }
    });
  }

  Future<List<RestorePoint>> _rollbackLocked(
    List<RestorePointRollbackPlan> plans,
  ) async {
    if (hasPendingRollback) await _recoverPendingRollbackLocked();
    for (final RestorePointRollbackPlan plan in plans) {
      final String snapshot = plan.target.snapshotPath;
      await computeWithRoots(_quickCheckSync, snapshot);
    }
    // 活库还被别的句柄占着（Windows 上改不了名）时在写日志之前就失败：否则日志落了盘，
    // 下次启动会把一次用户以为失败了的回滚补完。
    for (final RestorePointRollbackPlan plan in plans) {
      _probeMovable(p.join(dbDirectory, plan.target.database.fileName));
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    Directory(root).createSync(recursive: true);
    final List<_RollbackEntry> entries = <_RollbackEntry>[];
    for (final RestorePointRollbackPlan plan in plans) {
      final RestorePointDatabase db = plan.target.database;
      final String live = p.join(dbDirectory, db.fileName);
      int liveSchema = 0;
      if (File(live).existsSync()) {
        try {
          liveSchema = await computeWithRoots(readSqliteUserVersionSync, live);
        } on Object {
          liveSchema = 0; // 损坏的库读不出版本，照样整份留进回滚前还原点。
        }
      }
      final String backupId = _uniqueId(now, db, RestorePointKind.preRollback);
      // 先占住目录名，同一次回滚里两个库的 id 不会撞。
      Directory(p.join(root, backupId)).createSync();
      entries.add(
        _RollbackEntry(
          database: db,
          targetId: plan.target.id,
          backupId: backupId,
          liveSchema: liveSchema,
          createdAtMs: now,
        ),
      );
    }
    _writeJournal(entries);
    debugRestorePointRollbackStepForTesting?.call('journaled');
    try {
      await _runRollback(entries);
    } on _RollbackStepFailure catch (failure) {
      // 真的写 / 改名失败（不是崩溃）：先退回回滚前的样子再报错——用户看到「没换成」，库原样在原处。
      // 退不回去时 [_undoRollbackLocked] 抛出、日志留着，由下次启动接着处理。
      _undoRollbackLocked(entries);
      Error.throwWithStackTrace(failure.cause, failure.stack);
    }
    return <RestorePoint>[
      for (final _RollbackEntry e in entries)
        if (RestorePoint.tryRead(p.join(root, e.backupId))
            case final RestorePoint point)
          point,
    ];
  }

  /// 补完上次没做完的回滚（调用方持升级锁）。没有就什么都不做；返回是否补了。
  ///
  /// 走不下去（目标快照没了、空间不够复制、临时副本丢了……）时**退回**回滚前的样子
  /// （[_undoRollbackLocked]）、删日志，开库按原来的库继续；连退都退不回去就原样抛出、日志
  /// 留着——活库这时可能还躺在回滚前还原点里，放行开库会在原处建一个空库，没有元数据的回滚前
  /// 目录随后还会被保留策略当残留删掉（用户的库就没了）。日志读不了时只能删掉它、按原有路径继续。
  Future<bool> _recoverPendingRollbackLocked() async {
    final File journal = File(_journalPath);
    if (!journal.existsSync()) return false;
    List<_RollbackEntry> entries;
    try {
      entries = _readJournal(journal.readAsStringSync());
    } on Object catch (e) {
      fushiDebugPrint('[restore-points] unreadable rollback journal: $e');
      _deleteFileQuietly(journal.path);
      return false;
    }
    try {
      await _runRollback(entries);
    } on _RollbackStepFailure catch (failure) {
      fushiDebugPrint(
        '[restore-points] rollback recovery failed, undoing: ${failure.cause}',
      );
      _undoRollbackLocked(entries);
      return false;
    }
    return true;
  }

  /// 按日志推进回滚，每一步全部库做完再做下一步，步骤之间记日志（崩溃后从记下的那步接着做）：
  ///
  /// 1. 快照复制到活库旁的临时名（`<活库>.rollback-tmp`）并落盘——唯一要占新空间、会因空间不足 /
  ///    快照没了而失败的一步，放在任何活库被挪动**之前**：失败时所有活库都还在原处；
  /// 2. 活库（先侧车、后主文件）挪进回滚前还原点；
  /// 3. 临时副本改名成活库（2、3 都是同目录改名）；
  /// 4. 回滚前还原点写元数据、删日志、作废「待完成升级」标记、跑保留策略。
  ///
  /// 文件操作本身的失败包成 [_RollbackStepFailure]（调用方据此退回）；别的异常原样上抛。
  Future<void> _runRollback(List<_RollbackEntry> entries) async {
    for (final _RollbackEntry entry in entries) {
      if (entry.state != _RollbackState.pending) continue;
      final String live = _livePathOf(entry);
      final String tmp = '$live$_kRollbackTmpSuffix';
      final String source = p.join(
        root,
        entry.targetId,
        entry.database.fileName,
      );
      await _rollbackStep(() async {
        _deleteIfExists(tmp);
        await File(source).copy(tmp);
        _flushToDiskSync(tmp);
      });
      entry.state = _RollbackState.staged;
      _writeJournal(entries);
      debugRestorePointRollbackStepForTesting?.call('staged');
    }
    for (final _RollbackEntry entry in entries) {
      if (entry.state != _RollbackState.staged) continue;
      final String live = _livePathOf(entry);
      final String backupDir = p.join(root, entry.backupId);
      await _rollbackStep(() async {
        // 重跑时只挪还在原处的。
        Directory(backupDir).createSync(recursive: true);
        for (final String suffix in _kSidecarSuffixes) {
          _moveIfExists(
            '$live$suffix',
            p.join(backupDir, '${entry.database.fileName}$suffix'),
          );
        }
        _moveIfExists(live, p.join(backupDir, entry.database.fileName));
      });
      entry.state = _RollbackState.moved;
      _writeJournal(entries);
      debugRestorePointRollbackStepForTesting?.call('moved');
    }
    for (final _RollbackEntry entry in entries) {
      if (entry.state != _RollbackState.moved) continue;
      final String live = _livePathOf(entry);
      final String tmp = '$live$_kRollbackTmpSuffix';
      await _rollbackStep(() async {
        final bool staged = File(tmp).existsSync();
        // 崩在「改名完成、日志还没记」之后重跑：临时副本已经是活库了（第 2 步之后原处只可能是它）。
        if (!staged && File(live).existsSync()) return;
        await File(tmp).rename(live);
      });
      entry.state = _RollbackState.copied;
      _writeJournal(entries);
      debugRestorePointRollbackStepForTesting?.call('copied');
    }
    for (final _RollbackEntry entry in entries) {
      _finishBackupPoint(entry, p.join(root, entry.backupId));
    }
    _deleteFileQuietly(_journalPath);
    for (final RestorePointDatabase db in <RestorePointDatabase>{
      for (final _RollbackEntry e in entries) e.database,
    }) {
      // 活库换掉了：上次升级的「待完成」标记说的是换走的那份库，作废。
      clearPendingUpgrade(db);
      prune(db);
    }
  }

  /// 把回滚退回动手之前的样子（调用方持升级锁）：删临时副本；挪进回滚前还原点的活库与侧车挪回
  /// 原处（原处若有文件，只能是换进来的快照副本，先删掉）；删掉回滚前还原点目录与日志。
  /// 任何一步失败原样抛出、日志留着（见 [_recoverPendingRollbackLocked]）。
  void _undoRollbackLocked(List<_RollbackEntry> entries) {
    for (final _RollbackEntry entry in entries.reversed) {
      final String live = _livePathOf(entry);
      final String name = entry.database.fileName;
      final String backupDir = p.join(root, entry.backupId);
      _deleteIfExists('$live$_kRollbackTmpSuffix');
      final bool liveWasMoved = File(p.join(backupDir, name)).existsSync();
      if (liveWasMoved || entry.state.index >= _RollbackState.moved.index) {
        _deleteIfExists(live);
      }
      for (final String suffix in _kSidecarSuffixes) {
        _moveIfExists(p.join(backupDir, '$name$suffix'), '$live$suffix');
      }
      _moveIfExists(p.join(backupDir, name), live);
      _deleteDirQuietly(backupDir);
    }
    _deleteIfExists(_journalPath);
  }

  String _livePathOf(_RollbackEntry entry) =>
      p.join(dbDirectory, entry.database.fileName);

  void _finishBackupPoint(_RollbackEntry entry, String backupDir) {
    final Directory dir = Directory(backupDir);
    if (!dir.existsSync()) return;
    if (File(p.join(backupDir, kRestorePointMetaFileName)).existsSync()) return;
    // 第 2 步搬进来的只有活库与它的旁路文件：清单按这几个名字取，不列目录。
    final List<RestorePointFile> files =
        _restorePointManifestOf(backupDir, <String>[
          entry.database.fileName,
          for (final String suffix in _kSidecarSuffixes)
            '${entry.database.fileName}$suffix',
        ]);
    if (files.isEmpty) {
      _deleteDirQuietly(backupDir);
      return;
    }
    final RestorePoint point = RestorePoint(
      id: entry.backupId,
      directory: backupDir,
      kind: RestorePointKind.preRollback,
      database: entry.database,
      createdAtMs: entry.createdAtMs,
      fromSchema: entry.liveSchema,
      toSchema: entry.liveSchema,
      appVersion: appVersion,
      files: files,
    );
    _writeAtomicSync(
      p.join(backupDir, kRestorePointMetaFileName),
      jsonEncode(point.toJson()),
    );
  }

  void _writeJournal(List<_RollbackEntry> entries) {
    _writeAtomicSync(
      _journalPath,
      jsonEncode(<String, Object?>{
        'format': kRestorePointFormat,
        'entries': <Map<String, Object?>>[
          for (final _RollbackEntry e in entries) e.toJson(),
        ],
      }),
    );
  }

  static List<_RollbackEntry> _readJournal(String text) {
    final Object? raw = jsonDecode(text);
    if (raw is! Map<String, Object?> || raw['entries'] is! List<Object?>) {
      throw const FormatException('rollback journal without entries');
    }
    return <_RollbackEntry>[
      for (final Object? e in raw['entries']! as List<Object?>)
        _RollbackEntry.fromJson(e),
    ];
  }
}

/// 回滚日志里一个库的进度。
///
/// `pending`（日志已落、还没动文件）→ `staged`（快照副本已在临时名落盘）→ `moved`（活库已挪进
/// 回滚前还原点）→ `copied`（副本已改名成活库）。顺序有意义（[_undoRollbackLocked] 按序号比）。
enum _RollbackState { pending, staged, moved, copied }

/// 回滚里一个文件操作（复制 / 改名 / 删除）本身失败了：与「崩在中途」区分开，调用方据此把回滚退回去。
final class _RollbackStepFailure implements Exception {
  const _RollbackStepFailure(this.cause, this.stack);

  final Object cause;
  final StackTrace stack;

  @override
  String toString() => 'rollback step failed: $cause';
}

Future<void> _rollbackStep(Future<void> Function() op) async {
  try {
    await op();
  } on Object catch (e, stack) {
    throw _RollbackStepFailure(e, stack);
  }
}

class _RollbackEntry {
  _RollbackEntry({
    required this.database,
    required this.targetId,
    required this.backupId,
    required this.liveSchema,
    required this.createdAtMs,
    this.state = _RollbackState.pending,
  });

  factory _RollbackEntry.fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) {
      throw const FormatException('rollback journal entry is not an object');
    }
    final RestorePointDatabase? db = RestorePointDatabase.fromWire(
      raw['database'],
    );
    final Object? target = raw['targetId'];
    final Object? backup = raw['backupId'];
    final _RollbackState? state = _RollbackState.values
        .where((_RollbackState s) => s.name == raw['state'])
        .firstOrNull;
    if (db == null || target is! String || backup is! String || state == null) {
      throw const FormatException('malformed rollback journal entry');
    }
    final Object? schema = raw['liveSchema'];
    final Object? created = raw['createdAtMs'];
    return _RollbackEntry(
      database: db,
      targetId: target,
      backupId: backup,
      liveSchema: schema is int ? schema : 0,
      createdAtMs: created is int ? created : 0,
      state: state,
    );
  }

  final RestorePointDatabase database;
  final String targetId;
  final String backupId;
  final int liveSchema;
  final int createdAtMs;
  _RollbackState state;

  Map<String, Object?> toJson() => <String, Object?>{
    'database': database.wire,
    'targetId': targetId,
    'backupId': backupId,
    'liveSchema': liveSchema,
    'createdAtMs': createdAtMs,
    'state': state.name,
  };
}

/// UTC 时间戳 `yyyyMMdd-HHmmss-SSS`（还原点 id 的前缀，按字典序即按时间）。
String restorePointTimestamp(int ms) {
  final DateTime t = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}-'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}-'
      '${t.millisecond.toString().padLeft(3, '0')}';
}

/// 用一条原始连接读 `PRAGMA user_version`（只读、同步；后台 isolate 里调用）。
int readSqliteUserVersionSync(String path) {
  final sqlite3.Database db = sqlite3.sqlite3.open(
    path,
    mode: sqlite3.OpenMode.readOnly,
  );
  try {
    return db.select('PRAGMA user_version').first.columnAt(0) as int;
  } finally {
    db.close();
  }
}

/// 复习库文件里记的 schema（`srs_meta.schema`）；文件不在 / 读不了返回 null。只读。
int? readSrsLibrarySchema(String path) {
  if (!File(path).existsSync()) return null;
  try {
    final sqlite3.Database db = sqlite3.sqlite3.open(
      path,
      mode: sqlite3.OpenMode.readOnly,
    );
    try {
      final sqlite3.ResultSet rows = db.select(
        "SELECT value FROM srs_meta WHERE key = 'schema'",
      );
      if (rows.isEmpty) return null;
      return int.tryParse('${rows.first.columnAt(0)}');
    } finally {
      db.close();
    }
  } on Object {
    return null;
  }
}

void _quickCheckSync(String path) {
  if (!File(path).existsSync()) {
    throw FileSystemException('snapshot missing', path);
  }
  final sqlite3.Database db = sqlite3.sqlite3.open(
    path,
    mode: sqlite3.OpenMode.readOnly,
  );
  try {
    final List<Object?> rows = <Object?>[
      for (final sqlite3.Row r in db.select('PRAGMA quick_check'))
        r.columnAt(0),
    ];
    if (rows.length != 1 || rows.single != 'ok') {
      throw FileSystemException(
        'quick_check failed: ${rows.take(5).join('; ')}',
        path,
      );
    }
  } finally {
    db.close();
  }
}

void _writeAtomicSync(String path, String body) {
  final File tmp = File('$path$_kTmpSuffix');
  tmp.writeAsStringSync(body, flush: true);
  tmp.renameSync(path);
}

/// [path] 能不能改名（存在时原地改名再改回来）；被占用时抛 [FileSystemException]。
void _probeMovable(String path) {
  final File f = File(path);
  if (!f.existsSync()) return;
  final String probe = '$path.rollback-probe';
  f.renameSync(probe);
  File(probe).renameSync(path);
}

/// 把 [path] 的内容刷到盘上（`fsync` / `FlushFileBuffers`）：回滚副本改名成活库之前必须落盘，
/// 否则断电后活库可能是半截。
void _flushToDiskSync(String path) {
  final RandomAccessFile file = File(path).openSync(mode: FileMode.append);
  try {
    file.flushSync();
  } finally {
    file.closeSync();
  }
}

void _deleteIfExists(String path) {
  final File f = File(path);
  if (f.existsSync()) f.deleteSync();
}

void _moveIfExists(String from, String to) {
  final File f = File(from);
  if (!f.existsSync()) return;
  if (File(to).existsSync()) File(to).deleteSync();
  f.renameSync(to);
}

void _deleteDirQuietly(String path) {
  try {
    final Directory d = Directory(path);
    if (d.existsSync()) d.deleteSync(recursive: true);
  } on Object catch (e) {
    fushiDebugPrint('[restore-points] could not delete $path: $e');
  }
}

void _deleteFileQuietly(String path) {
  try {
    final File f = File(path);
    if (f.existsSync()) f.deleteSync();
  } on Object catch (e) {
    fushiDebugPrint('[restore-points] could not delete $path: $e');
  }
}

// ── 主库升级前还原点 ──────────────────────────────────────────────────────────

/// 主库升级前拍更新前还原点（`onUpgrade` 开头调用：降级 / 最低版本 / v183 未实现三道门之后、
/// **任何**迁移语句之前，含 182 以前的旧阶梯；调用方已持升级锁，见 `runUnderUpgradeLock`）。
///
/// 快照用正在升级的这条连接 `VACUUM INTO`：锁在手里，没有第二个升级方，拍到的就是用户原库
/// 的原样副本（带它原本的 `user_version`，按它回滚时旧版照常从自己的版本起跑）。
///
/// 上次升级崩在中途（[RestorePointStore.pendingUpgradePoint] 认得出那份副本）时沿用它、不重拍：
/// 这时库里已有升到一半的改动。写失败：`SQLITE_FULL` / ENOSPC 抛
/// [PreUpgradeSnapshotNoSpaceException]，别的原样上抛——都拒绝升级、库原样不动，绝不跳过快照
/// 照常升级（batch3 设计 §10 Q7）。不能先删暂存件再探测卷：库比剩余空间大时，删掉写了一半的
/// 副本空间就回来了，探测必然判「没满」，所以按写失败**自身**的错误分类。
Future<void> takePreUpgradeRestorePoint({
  required FushiDatabase db,
  required DatabaseHostContext host,
  required String dbFilePath,
  required int from,
  required int to,
}) async {
  final RestorePointStore store = RestorePointStore(p.dirname(dbFilePath));
  store._adoptLegacyV183SnapshotLocked(dbFilePath);
  if (store.pendingUpgradePoint(RestorePointDatabase.fushi, fromSchema: from) !=
      null) {
    return;
  }
  String? dest;
  final RestorePoint point;
  try {
    point = await store.createPreUpdatePoint(
      database: RestorePointDatabase.fushi,
      fromSchema: from,
      toSchema: to,
      writeSnapshot: (String path) async {
        dest = path;
        host.faults?.reached(
          MigrationFaultPoint.beforeSnapshotWrite,
          kPreUpgradeSnapshotStepId,
        );
        await db.customStatement("VACUUM INTO '${path.replaceAll("'", "''")}'");
      },
    );
  } on Object catch (error) {
    if (_isOutOfSpace(error)) {
      throw PreUpgradeSnapshotNoSpaceException(
        dbFilePath: dbFilePath,
        snapshotPath: dest ?? store.root,
      );
    }
    rethrow;
  }
  store.markUpgradePending(point);
}

/// SQLite 主结果码 `SQLITE_FULL`。
const int _kSqliteFull = 13;

/// 写失败是不是「卷写满」：SQLite 的 VFS 把写入时的 `ENOSPC`（unix `unixWrite`）与
/// `ERROR_DISK_FULL` / `ERROR_HANDLE_DISK_FULL`（`winWrite`）都报成主结果码 `SQLITE_FULL`；
/// 复制 / 写元数据的文件系统异常按 OS 错误码判。后台 isolate 连接上的错误包在
/// `DriftRemoteException` 里，根因按 [driftRemoteRootCause] 剥。
bool _isOutOfSpace(Object error) {
  final Object cause = driftRemoteRootCause(error);
  if (cause is sqlite3.SqliteException) {
    return (cause.resultCode & 0xff) == _kSqliteFull;
  }
  return isOutOfSpaceError(cause);
}
