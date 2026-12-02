/// 受管文件账本的引擎侧（第 3 批 D3，设计 §3.2「回收」）：每个宿主一个，开库后由宿主起。
///
/// 三件事，都在这一个对象里，都只经 fushi_core 的 [ManagedFileLedger] 读写账本：
///
/// - **跟随者**：属主表一变（drift 的表更新通知），按 [ManagedFileLedger.uncoveredOwners]
///   找出有值还没登记的属主、补登记。释放由库触发器做（属主删除 / 改值），这里不管。
/// - **回收器**（`ManagedFileReclaimer`）：Fushi 里**唯一**删受管文件的地方。账本行进
///   `pending_delete` 后被唤醒，删之前对全部路径列做权威核对（仍被指着就复活、不删），
///   文件在释放之后又被写过（同名覆盖）就推迟；删不掉（被占用 / 权限）保持待删、
///   `attempts + 1`、记原因，**不原地重试**——等下一次有新回收工作的唤醒或下次启动。
/// - **对账**（低频）：按全部属主行重建引用（恢复备份后的首轮对账就是它）、没引用的行置待删、
///   核对磁盘（置 `missing` / 补 `bytes`）、扫「只放账本文件」的目录（[ManagedSweep]）把没
///   登记的孤儿交给回收器（取代旧的 `gcOrphanCovers` / 附加图目录扫描）。
///
/// 目录回收先在同一个库事务里把目录改名成墓碑（`<rel>.fushi-reclaim-<ms>`）并把账本行改记
/// 成墓碑名，事务外再递归删：大目录不在事务里删，中途崩溃账本也记着墓碑、下次接着删。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_platform_hooks.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';

/// 对账时扫描的目录：区域 [areaId] 下的 [subdir]（空串 = 区域本身）只放账本文件，里面
/// 没登记的文件（非递归、只认图片扩展名）是孤儿。
final class ManagedSweep {
  /// 见字段。
  const ManagedSweep(this.areaId, {this.subdir = ''});

  /// 区域 id（`StorageArea.id`）。
  final String areaId;

  /// 区域下的子目录（`/` 分隔）。
  final String subdir;
}

/// 引擎自己的「只放账本文件」的目录：视频封面目录顶层（各书封面）与合集封面、附加图、
/// 条目附加图三个子目录。字幕目录**不**扫（外挂字幕副本不全由路径列引用，见
/// `VideoStorage` 类文档）。
const List<ManagedSweep> kEngineManagedSweeps = <ManagedSweep>[
  ManagedSweep('video_covers'),
  ManagedSweep('video_covers', subdir: 'collections'),
  ManagedSweep('video_covers', subdir: 'images'),
  ManagedSweep('video_covers', subdir: 'items'),
];

/// 孤儿扫描只认的扩展名（封面 / 附加图）。
const Set<String> _kSweepExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
};

/// 墓碑名的标记（目录回收：先改名、后递归删）。
const String kManagedReclaimTombstoneMarker = '.fushi-reclaim-';

/// 一轮回收的结果。
final class ManagedReclaimReport {
  /// 删掉的（含磁盘上本来就不在的）。
  int reclaimed = 0;

  /// 核对发现仍被引用、复活的。
  int revived = 0;

  /// 删失败的。
  int failed = 0;

  /// 释放后又被写过、推迟的。
  int postponed = 0;
}

/// 一次对账的结果。
final class ManagedReconcileReport {
  /// 引用重建。
  ManagedLedgerSyncReport sync = ManagedLedgerSyncReport();

  /// 无引用置待删的行数。
  int released = 0;

  /// 磁盘上不在的（`missing`）。
  int missing = 0;

  /// 扫目录登记的孤儿。
  int orphans = 0;

  /// 随后那一轮回收。
  ManagedReclaimReport reclaim = ManagedReclaimReport();
}

/// 受管文件账本的引擎侧（见库文档）。
final class ManagedFileKeeper {
  /// [areas] 缺省取本 isolate 根注册表登记的区域表；[now] 只给测试。
  ManagedFileKeeper(
    this._db, {
    ManagedAreaTable? areas,
    this.sweeps = kEngineManagedSweeps,
    this.debounce = const Duration(milliseconds: 800),
    this.reconcileEvery = const Duration(hours: 12),
    this.firstReconcileAfter = const Duration(seconds: 30),
    this.orphanMinAge = const Duration(hours: 1),
    int Function()? now,
  }) : _now = now ?? _wallClockMs,
       _ledger = ManagedFileLedger(
         _db,
         areas ?? rootRegistry.hostRoots.managedAreas,
         now: now,
       );

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _db;
  final ManagedFileLedger _ledger;
  final int Function() _now;

  /// 对账扫描的目录。
  final List<ManagedSweep> sweeps;

  /// 表更新通知合并窗口。
  final Duration debounce;

  /// 对账间隔。
  final Duration reconcileEvery;

  /// 启动后第一次对账的延迟（不和启动抢 IO）。
  final Duration firstReconcileAfter;

  /// 孤儿扫描只收比这更旧的文件：刚写下、库里还没指过去的新封面不算孤儿。
  final Duration orphanMinAge;

  /// 本库的账本读写口。
  ManagedFileLedger get ledger => _ledger;

  StreamSubscription<Set<TableUpdate>>? _updates;
  Timer? _debounceTimer;
  Timer? _reconcileTimer;
  final Set<ManagedFileOwnerKind> _dirty = <ManagedFileOwnerKind>{};
  bool _ledgerDirty = false;
  Future<void>? _running;
  bool _again = false;
  bool _stopped = false;

  /// 本进程里删失败过的键：只有这些待删时不唤醒回收（自己记失败的那次写会再通知一次），
  /// 有新的待删工作时连同它们一起重试；下次启动清空（设计：等下一次唤醒或下次启动）。
  final Set<ManagedFileKey> _failedThisSession = <ManagedFileKey>{};

  /// 起跟随者 / 回收器、排对账。启动时把全部属主标脏：上次进程退出前没来得及补登记的
  /// 属主这一轮补上，遗留的待删接着回收。
  void start() {
    if (_updates != null || _stopped) return;
    if (_ledger.areas.areas.isEmpty) {
      // 宿主没给区域表：账本什么都登记不了，对账会把全部引用当过时释放。是装配错误。
      throw StateError(
        'ManagedFileKeeper: the host registered no managed storage areas',
      );
    }
    final Map<String, ManagedFileOwnerKind> byTable =
        <String, ManagedFileOwnerKind>{
          for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
            kind.ownerTable(_db).actualTableName: kind,
        };
    _updates = _db
        .tableUpdates(
          TableUpdateQuery.onAllTables(<
            ResultSetImplementation<dynamic, dynamic>
          >[
            for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
              kind.ownerTable(_db),
            _db.managedFiles,
            _db.managedFileRefs,
          ]),
        )
        .listen((Set<TableUpdate> updates) {
          for (final TableUpdate update in updates) {
            final ManagedFileOwnerKind? kind = byTable[update.table];
            if (kind != null) {
              _dirty.add(kind);
            } else {
              _ledgerDirty = true;
            }
          }
          _schedule();
        });
    _dirty.addAll(ManagedFileOwnerKind.values);
    _ledgerDirty = true;
    _schedule();
    _reconcileTimer = Timer(firstReconcileAfter, _reconcileTick);
  }

  /// 停止（宿主关库前）。进行中的一轮跑完才返回。
  Future<void> stop() async {
    _stopped = true;
    _debounceTimer?.cancel();
    _reconcileTimer?.cancel();
    await _updates?.cancel();
    _updates = null;
    await _running;
  }

  void _reconcileTick() {
    if (_stopped) return;
    unawaited(
      _serialized(() async {
        await _reconcileUnlocked();
      }).whenComplete(() {
        if (!_stopped) _reconcileTimer = Timer(reconcileEvery, _reconcileTick);
      }),
    );
  }

  void _schedule() {
    if (_stopped) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      debounce,
      () => unawaited(_serialized(_passUnlocked)),
    );
  }

  /// 立刻跑一整轮：全部属主种类补登记（按值判「未登记」，只捞出真缺的属主）、回收待删。
  /// 宿主「立刻收拾」（一次性命令退出前）与测试用；平时由表更新唤醒，只跑脏了的种类。
  /// 不依赖表更新通知，所以裸 SQL 写库（drift 不通知）之后也能补上。
  Future<void> runPass() => _serialized(() async {
    _dirty.addAll(ManagedFileOwnerKind.values);
    _ledgerDirty = true;
    await _passUnlocked();
  });

  /// 立刻对账一次（含随后的回收）。
  Future<ManagedReconcileReport> reconcile() async {
    late ManagedReconcileReport report;
    await _serialized(() async {
      report = await _reconcileUnlocked();
    });
    return report;
  }

  /// 同一时刻只跑一轮；跑的时候来的唤醒合并成跑完后的再一轮。
  Future<void> _serialized(Future<void> Function() body) async {
    while (_running != null) {
      _again = true;
      await _running;
    }
    final Completer<void> done = Completer<void>();
    _running = done.future;
    try {
      await body();
    } catch (e, stack) {
      engineLog.log('managedFiles.pass', e, stack);
    } finally {
      _running = null;
      done.complete();
    }
    if (_again && !_stopped) {
      _again = false;
      if (_dirty.isNotEmpty || _ledgerDirty) _schedule();
    }
  }

  Future<void> _passUnlocked() async {
    final List<ManagedFileOwnerKind> kinds = _dirty.toList(growable: false);
    _dirty.clear();
    final bool ledgerDirty = _ledgerDirty;
    _ledgerDirty = false;
    for (final ManagedFileOwnerKind kind in kinds) {
      final Set<String> owners = await _ledger.uncoveredOwners(kind);
      if (owners.isNotEmpty) {
        await _ledger.syncOwners(kind, ownerIds: owners);
      }
    }
    // 属主表的删除 / 改值经触发器释放引用，通知只落在属主表上：属主脏了也要看待删。
    if (ledgerDirty || kinds.isNotEmpty) await _reclaimUnlocked();
  }

  /// 回收待删（见库文档）。
  Future<ManagedReclaimReport> _reclaimUnlocked() async {
    final ManagedReclaimReport report = ManagedReclaimReport();
    while (!_stopped) {
      final List<ManagedFileRow> rows = await _ledger.pendingDeletions();
      final bool hasNewWork = rows.any(
        (ManagedFileRow r) => !_failedThisSession.contains(_keyOf(r)),
      );
      if (rows.isEmpty || !hasNewWork) break;
      final Set<ManagedFileKey> referenced = await _ledger
          .referencedAnywhere(<(ManagedFileKey, bool)>[
            for (final ManagedFileRow row in rows)
              if (_keyOf(row) case final ManagedFileKey key) (key, row.isDir),
          ]);
      if (referenced.isNotEmpty) {
        await _ledger.revive(referenced);
        report.revived += referenced.length;
      }
      for (final ManagedFileRow row in rows) {
        final ManagedFileKey? key = _keyOf(row);
        if (key == null || referenced.contains(key)) continue;
        await _reclaimOne(row, key, report);
      }
      if (rows.length < 200) break;
    }
    return report;
  }

  Future<void> _reclaimOne(
    ManagedFileRow row,
    ManagedFileKey key,
    ManagedReclaimReport report,
  ) async {
    final String? path = rootRegistry.tryResolve(key.stored);
    if (path == null) {
      await _fail(
        key,
        'storage root ${key.root.name} is not available',
        report,
      );
      return;
    }
    String? tombstone;
    ManagedFileKey? tombstoneKey;
    bool done = false;
    try {
      await _db.transaction(() async {
        if (!await _ledger.stillReclaimable(key, row.stateSince)) return;
        final FileSystemEntityType type = await FileSystemEntity.type(
          path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.notFound) {
          await _ledger.forgetReclaimed(key);
          done = true;
          return;
        }
        final FileStat stat = await FileStat.stat(path);
        if (stat.modified.millisecondsSinceEpoch > row.stateSince) {
          // 释放之后又被写过（同名覆盖、重新导入到同一目录）：不是被释放的那份内容。
          await _ledger.postpone(key);
          report.postponed++;
          return;
        }
        if (type == FileSystemEntityType.directory) {
          if (key.rel.contains(kManagedReclaimTombstoneMarker)) {
            tombstone = path;
            tombstoneKey = key;
            return;
          }
          final String tombRel =
              '${key.rel}$kManagedReclaimTombstoneMarker${_now()}';
          final String tombPath = rootRegistry.resolve(
            RootedPath(key.root, tombRel),
          );
          await Directory(path).rename(tombPath);
          await _ledger.retarget(key, tombRel);
          tombstone = tombPath;
          tombstoneKey = ManagedFileKey(key.root, tombRel);
          return;
        }
        await _releaseImageCache(File(path));
        await File(path).delete();
        await _ledger.forgetReclaimed(key);
        done = true;
      });
      if (tombstone case final String dir) {
        await Directory(dir).delete(recursive: true);
        await _ledger.forgetReclaimed(tombstoneKey!);
        done = true;
      }
    } on FileSystemException catch (e) {
      await _fail(tombstoneKey ?? key, e.toString(), report);
      return;
    }
    if (done) {
      _failedThisSession.remove(key);
      report.reclaimed++;
    }
  }

  Future<void> _fail(
    ManagedFileKey key,
    String error,
    ManagedReclaimReport report,
  ) async {
    _failedThisSession.add(key);
    report.failed++;
    await _ledger.recordReclaimFailure(key, error);
    engineLog.log('managedFiles.reclaim', '$key: $error');
  }

  static Future<void> _releaseImageCache(File file) async {
    try {
      await releaseImageCacheBeforeDelete(file);
    } catch (_) {
      // 只是释放句柄的提示：纯存储测试 / 无图片缓存的宿主没有它，不挡删除。
    }
  }

  Future<ManagedReconcileReport> _reconcileUnlocked() async {
    final ManagedReconcileReport report = ManagedReconcileReport();
    report.sync = await _ledger.syncAll();
    report.released = await _ledger.releaseUnreferenced();
    for (final ManagedFileRow row in await _ledger.referencedFiles()) {
      if (_stopped) return report;
      final ManagedFileKey? key = _keyOf(row);
      if (key == null) continue;
      final String? path = rootRegistry.tryResolve(key.stored);
      if (path == null) continue;
      final FileSystemEntityType type = await FileSystemEntity.type(
        path,
        followLinks: false,
      );
      final bool present = type != FileSystemEntityType.notFound;
      if (!present) report.missing++;
      final int? bytes = present && row.bytes == null
          ? await _sizeOf(path, type)
          : null;
      final bool stateChanged =
          row.state !=
          (present ? ManagedFileState.live : ManagedFileState.missing).sqlValue;
      if (stateChanged || bytes != null || row.lastVerifiedAt == null) {
        await _ledger.recordVerified(key, present: present, bytes: bytes);
      }
    }
    report.orphans = await _sweepOrphans();
    report.reclaim = await _reclaimUnlocked();
    return report;
  }

  static Future<int?> _sizeOf(String path, FileSystemEntityType type) async {
    try {
      if (type == FileSystemEntityType.file) return await File(path).length();
      if (type != FileSystemEntityType.directory) return null;
      return await measureTreeBytes(path);
    } on FileSystemException {
      return null;
    }
  }

  Future<int> _sweepOrphans() async {
    int adopted = 0;
    final int cutoff = _now() - orphanMinAge.inMilliseconds;
    for (final ManagedSweep sweep in sweeps) {
      final ManagedArea? area = _ledger.areas.byId[sweep.areaId];
      if (area == null) continue;
      final String baseRel = sweep.subdir.isEmpty
          ? area.relativePath
          : '${area.relativePath}/${sweep.subdir}';
      final String? dirPath = rootRegistry.tryResolve(
        RootedPath(area.root, baseRel),
      );
      if (dirPath == null) continue;
      final Directory dir = Directory(dirPath);
      if (!await dir.exists()) continue;
      final Set<String> known = await _ledger.knownRels(area.root, '$baseRel/');
      final List<(ManagedFileKey, String)> orphans =
          <(ManagedFileKey, String)>[];
      try {
        await for (final FileSystemEntity e in dir.list(followLinks: false)) {
          if (e is! File) continue;
          final String name = p.basename(e.path);
          final String lower = name.toLowerCase();
          if (!_kSweepExtensions.contains(p.extension(lower)) ||
              lower.contains('.tmp.') ||
              lower.contains('.fushi-scrape-cleanup')) {
            continue;
          }
          final String rel = '$baseRel/$name';
          if (known.contains(rel)) continue;
          final FileStat stat = await e.stat();
          if (stat.modified.millisecondsSinceEpoch > cutoff) continue;
          orphans.add((ManagedFileKey(area.root, rel), area.id));
        }
      } on FileSystemException catch (e) {
        engineLog.log('managedFiles.sweep', e);
        continue;
      }
      if (orphans.isNotEmpty) {
        await _ledger.adoptOrphans(orphans);
        adopted += orphans.length;
      }
    }
    return adopted;
  }

  static ManagedFileKey? _keyOf(ManagedFileRow row) {
    for (final StorageRootId root in StorageRootId.values) {
      if (root.name == row.rootId) return ManagedFileKey(root, row.relPath);
    }
    return null;
  }
}
