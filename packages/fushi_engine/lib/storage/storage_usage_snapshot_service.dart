/// 占用快照服务（架构重构 D4）：一个宿主一份长驻的 [StorageUsageSnapshot]，所有出口
/// （设置页、控制通道 `storage.cli.*`、管理接口 `GET /api/admin/storage/usage`）经它拿
/// 报告、经它删明细。
///
/// - [report]：把快照里缺的测量补齐后投影成报告，量完一个类目就经 `onCategory` 交出
///   一个。扫描**串行**：同时到的几个请求排队，后到的直接用前一个刚补齐的快照，不会
///   并发起两轮遍历。
/// - 快照里的测量留多久不靠时间窗口，按**谁负责失效**分两种（[track]）：
///   有所有者盯着改动的区域（库一有写入就通知）留到被通知为止；其余的没人能保证它没变，
///   每次 [report] 重新量。
/// - [deleteEntry]：删之前只对这一条的路径再 stat 一次（不为了「确认它还在」重扫整类），
///   删完只失效受影响的区域。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_scanner.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot.dart';

/// [StorageUsageSnapshotService.report] 沿用快照里多少测量。
enum StorageUsageFreshness {
  /// 有什么用什么，只补缺的。刚经本服务删过东西（受影响的区域已被失效）之后的重读用。
  reuse,

  /// 默认：有所有者负责失效的区域（[StorageUsageSnapshotService.track]）沿用，其余
  /// 重新量。
  remeasureUntracked,

  /// 整份清空重扫（用户手动刷新）。
  rescan,
}

class StorageUsageSnapshotService {
  StorageUsageSnapshotService(this.host);

  final StorageUsageHost host;

  final StorageUsageSnapshot _snapshot = StorageUsageSnapshot();
  Future<void> _tail = Future<void>.value();
  bool _scanning = false;
  final List<({List<String> paths, bool restatFiles})>
  _invalidatedWhileScanning = <({List<String> paths, bool restatFiles})>[];
  bool _clearAfterScan = false;

  /// 有所有者负责失效的区域，与各自的改动通知订阅。
  final Set<StorageArea> _tracked = <StorageArea>{};
  final List<StreamSubscription<Object?>> _trackers =
      <StreamSubscription<Object?>>[];

  /// 上次扫描之后被通知改动过的区域：下一轮连同没人盯的一起重量。
  final Set<StorageArea> _dirty = <StorageArea>{};

  /// 做完了几轮扫描。请求排队期间别的请求刚扫过，它就直接用那一份。
  int _scans = 0;
  StorageUsageReport? _latest;

  /// 最近一次产出的报告（先拿它画界面，再等 [report] 的新结果）；还没扫过为 null。
  StorageUsageReport? get latest => _latest;

  /// 声明 [areas] 的磁盘测量由 [changes] 负责失效：它每发一个事件 = 这些区域在盘上可能
  /// 变了（书 / 词典的导入与删除都要写库，宿主把库的更新流接过来）。之后默认的
  /// [report] 不再重量它们，直到下一个事件。
  ///
  /// 没声明的区域一律「每次重量」：没人能保证它没变，宁可多走一遍盘也不报旧数字。
  ///
  /// 声明这一刻快照里已有的测量不在 [changes] 的担保范围内（订阅之前——比如上一代库关着
  /// 的那段时间——盘上的变化没人通知），所以这些区域先标脏：下一轮重量一次，之后才沿用。
  void track(Set<StorageArea> areas, Stream<Object?> changes) {
    _tracked.addAll(areas);
    _dirty.addAll(areas);
    _trackers.add(changes.listen((_) => _dirty.addAll(areas)));
  }

  /// 撤掉全部 [track]（换库 / 测试收尾）：回到「全部每次重量」。
  Future<void> untrackAll() async {
    _tracked.clear();
    _dirty.clear();
    final List<StreamSubscription<Object?>> trackers = _trackers.toList();
    _trackers.clear();
    for (final StreamSubscription<Object?> t in trackers) {
      await t.cancel();
    }
  }

  /// 当前的占用报告。条目由 [owners] 枚举——所有者读库是每次都做的，被缓存的只有磁盘
  /// 测量。[onCategory]：量完一个类目就交出一个（页面逐类目出数字，不必等整份）。
  Future<StorageUsageReport> report({
    required StorageOwners owners,
    StorageUsageFreshness freshness = StorageUsageFreshness.remeasureUntracked,
    void Function(StorageCategoryUsage category)? onCategory,
    void Function(Object error)? onEnumerateError,
  }) {
    final int scansSeen = _scans;
    final Future<StorageUsageReport> next = _tail.then((_) async {
      // 排队期间前一个请求刚扫过：那份就是现状，只补它之后被通知改动的区域。
      final StorageUsageFreshness effective = _scans == scansSeen
          ? freshness
          : StorageUsageFreshness.reuse;
      // 取走这一轮要重量的脏区域；扫描途中再来的通知留在 [_dirty] 里给下一轮。扫描失败
      // （解析根目录就抛了，drop 还没执行）就把取走的并回去，通知不丢。
      final Set<StorageArea> dirty = _dirty.toSet();
      _dirty.clear();
      if (effective == StorageUsageFreshness.rescan) _snapshot.clear();
      _scanning = true;
      try {
        final StorageUsageReport report;
        try {
          report = await scanStorageUsage(
            host: host,
            owners: owners,
            snapshot: _snapshot,
            now: DateTime.now(),
            retain: effective == StorageUsageFreshness.remeasureUntracked
                ? _tracked.difference(dirty)
                : null,
            drop: dirty,
            onCategory: onCategory,
            onEnumerateError: onEnumerateError,
          );
        } on Object {
          _dirty.addAll(dirty);
          rethrow;
        }
        _scans++;
        return _latest = report;
      } finally {
        _scanning = false;
        // 扫描途中有人改了盘：这一轮写进快照的相关测量可能是改之前的，重新丢一遍。
        for (final ({List<String> paths, bool restatFiles}) i
            in _invalidatedWhileScanning) {
          _snapshot.invalidate(i.paths, restatFiles: i.restatFiles);
        }
        _invalidatedWhileScanning.clear();
        if (_clearAfterScan) {
          _clearAfterScan = false;
          _snapshot.clear();
        }
      }
    });
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// [paths] 在盘上变了：丢掉受影响区域的测量（见 [StorageUsageSnapshot.invalidate]）。
  void invalidate(Iterable<String> paths, {bool restatFiles = false}) {
    final List<String> list = paths.toList(growable: false);
    _snapshot.invalidate(list, restatFiles: restatFiles);
    if (_scanning) {
      _invalidatedWhileScanning.add((paths: list, restatFiles: restatFiles));
    }
  }

  /// 整份快照作废（清缓存、数据根迁移这类大范围改动之后）。
  void invalidateAll() {
    _snapshot.clear();
    if (_scanning) _clearAfterScan = true;
  }

  /// 删一条明细（确认由调用方负责）。
  ///
  /// 「删除 = 删路径」的明细先对它的路径 stat 一次：已经全不在盘上（别处删过了、系统
  /// 清了缓存）就不再调删除原语，直接按已删除处理。别的明细（书 / 词典 / 视频）还有
  /// 库行要清，照常交给所有者。删完只失效这一条的路径所在的区域。
  Future<StorageEntryDeleteOutcome> deleteEntry(StorageEntryUsage entry) async {
    if (!entry.deletable) throw StateError('read-only entry');
    final List<String> paths = entry.paths;
    final bool plainFiles = entry.owner.deletesPlainFiles;
    if (plainFiles && paths.isNotEmpty) {
      final bool anyLeft = await host.run(_anyPathExistsJob(paths));
      if (!anyLeft) {
        invalidate(paths);
        return const StorageEntryDeleteOutcome(failure: null, changed: true);
      }
    }
    final StorageEntryDeleteOutcome outcome = await deleteStorageEntry(entry);
    if (outcome.changed) invalidate(paths, restatFiles: !plainFiles);
    return outcome;
  }
}

/// [StorageUsageSnapshotService.deleteEntry] 删除前的那一次 stat。在顶层函数里造闭包，
/// 捕获上下文里只有路径表（发给后台 isolate 的东西不带服务自己）。
bool Function() _anyPathExistsJob(final List<String> paths) =>
    () => paths.any(
      (String path) =>
          FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.notFound,
    );
