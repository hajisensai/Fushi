/// 占用快照服务（架构重构 D4）：一个宿主一份长驻的 [StorageUsageSnapshot]，所有出口
/// （设置页、控制通道 `storage.cli.*`、管理接口 `GET /api/admin/storage/usage`）经它拿
/// 报告、经它删明细。
///
/// - [report]：把快照里缺的测量补齐后投影成报告。扫描**串行**：同时到的几个请求排队，
///   后到的直接用前一个刚补齐的快照，不会并发起两轮遍历。
/// - [deleteEntry]：删之前只对这一条的路径再 stat 一次（不为了「确认它还在」重扫整类），
///   删完只失效受影响的区域。
/// - [invalidate]：别的写入方（清缓存、导入、迁移）改了盘之后通知一声。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_scanner.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot.dart';

/// 列表型出口（控制通道 `ls`、管理接口）能接受的快照年龄：短时间内连续几次调用共用一轮
/// 遍历。设置页打开 / 手动刷新不用它（`maxAge: Duration.zero`，一定重扫）。
const Duration kStorageUsageSnapshotMaxAge = Duration(seconds: 30);

class StorageUsageSnapshotService {
  StorageUsageSnapshotService(this.host, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final StorageUsageHost host;
  final DateTime Function() _clock;

  final StorageUsageSnapshot _snapshot = StorageUsageSnapshot();
  Future<void> _tail = Future<void>.value();
  bool _scanning = false;
  final List<({List<String> paths, bool restatFiles})>
  _invalidatedWhileScanning = <({List<String> paths, bool restatFiles})>[];
  bool _clearAfterScan = false;

  /// 从空快照起扫过几轮。请求排队期间别的请求已经整份重扫过，它就不必再清一遍。
  int _fullScans = 0;
  StorageUsageReport? _latest;

  /// 最近一次产出的报告（先拿它画界面，再等 [report] 的新结果）；还没扫过为 null。
  StorageUsageReport? get latest => _latest;

  /// 当前的占用报告。
  ///
  /// [maxAge]：快照里最旧的测量超过这个年龄就整份重扫；null = 有什么用什么（只补缺的，
  /// 例如刚被 [invalidate] 掉的区域）。条目由 [owners] 枚举——所有者读库是每次都做的，
  /// 被缓存的只有磁盘测量。
  Future<StorageUsageReport> report({
    required StorageOwners owners,
    Duration? maxAge = kStorageUsageSnapshotMaxAge,
    void Function(Object error)? onEnumerateError,
  }) {
    final DateTime requestedAt = _clock();
    final int fullScansSeen = _fullScans;
    final Future<StorageUsageReport> next = _tail.then((_) async {
      final DateTime? startedAt = _snapshot.startedAt;
      if (maxAge != null &&
          startedAt != null &&
          _fullScans == fullScansSeen &&
          // 排队期间前一个请求刚重扫过：那份就够新，不再清。
          !startedAt.isAfter(requestedAt.subtract(maxAge))) {
        _snapshot.clear();
      }
      if (_snapshot.isEmpty) _fullScans++;
      _scanning = true;
      try {
        final StorageUsageReport report = await scanStorageUsage(
          host: host,
          owners: owners,
          snapshot: _snapshot,
          now: _clock(),
          onEnumerateError: onEnumerateError,
        );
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
