import 'dart:io';
import 'dart:isolate';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_scanner.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 「删除 = 删路径」的兜底所有者，记下被要求删了什么。
class _FilesOwner extends StorageEntryOwner {
  final List<String> deleted = <String>[];

  @override
  bool get deletesPlainFiles => true;

  @override
  String wireKindOf(StorageEntryUsage entry) => 'file';

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      const StorageDeletePrompt(body: '');

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    for (final String path in entry.paths) {
      deleted.add(path);
      final FileSystemEntityType type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.directory) {
        Directory(path).deleteSync(recursive: true);
      } else if (type == FileSystemEntityType.file) {
        File(path).deleteSync();
      }
    }
    return const StorageEntryDeleteOutcome.of(null);
  }
}

/// 只做一件事的区域所有者：在后台量一次自己的区域（不认领任何条目）。
class _MeasuringOwner extends StorageAreaOwner {
  _MeasuringOwner(this.root);

  final String root;
  int? measured;

  @override
  StorageCategoryId get category => StorageCategoryId.database;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String path = root;
    measured = await context.computedUnder(path, () => treeBytesSync(path));
    return const <StorageClaim>[];
  }
}

void main() {
  late Directory tmp;
  late Directory documents;
  late Directory support;
  late Directory cache;
  late _FilesOwner files;
  late StorageOwners owners;
  late DateTime now;
  int hops = 0;

  void write(Directory root, String relative, int bytes) {
    File(p.join(root.path, relative))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(bytes, 0));
  }

  StorageUsageSnapshotService service() => StorageUsageSnapshotService(
    StorageUsageHost(
      areas: StorageAreaRegistry(EngineStorageArea.values),
      documentsRoot: () async => documents,
      supportRoot: () async => support,
      platformSupportRoot: () async => support,
      cacheRoots: () async => <Directory>[cache],
      documentsRootIsOwned: () async => true,
      sharedDocumentsRoots: () async => const <Directory>[],
      run: <R>(R Function() computation) async {
        hops++;
        return computation();
      },
    ),
    clock: () => now,
  );

  int bytesOf(StorageUsageReport report, StorageCategoryId id) =>
      report.category(id).bytes;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('storage_snapshot_test_');
    documents = Directory(p.join(tmp.path, 'documents'))..createSync();
    support = Directory(p.join(tmp.path, 'support'))..createSync();
    cache = Directory(p.join(tmp.path, 'cache'))..createSync();
    files = _FilesOwner();
    owners = StorageOwners(
      areaOwners: const <StorageAreaOwner>[],
      files: files,
    );
    now = DateTime.utc(2026, 11, 29, 12);
    hops = 0;
    write(support, 'main.db', 10);
    write(support, 'blob/x.bin', 100);
    write(cache, 't1/f', 7);
    write(cache, 't2/f', 9);
    write(documents, 'stray/f', 3);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  group('遍历', () {
    test('子项之和 = 整树；已知子项不重新量', () {
      final List<StorageChild> first = listChildrenSync(cache.path);
      expect(
        first.fold<int>(0, (int s, StorageChild c) => s + c.bytes),
        treeBytesSync(cache.path),
      );
      write(cache, 't1/more', 50);
      final String t1 = first
          .firstWhere((StorageChild c) => c.label == 'cache/t1')
          .path;
      final List<StorageChild> again = listChildrenSync(
        cache.path,
        known: <String, StorageChild>{
          for (final StorageChild c in first)
            if (c.path == t1) c.path: c,
        },
      );
      // t1 用的是传进来的旧值（7），t2 是重新量的。
      expect(
        <String, int>{for (final StorageChild c in again) c.label: c.bytes},
        <String, int>{'cache/t1': 7, 'cache/t2': 9},
      );
    });

    test('分层明细：目录按层数与门槛，大文件按门槛与条数', () {
      write(support, 'blob/deep/y.bin', 40);
      final StorageTreeDetail detail = measureTreeDetailSync(
        support,
        dirDepth: 1,
        dirMinBytes: 100,
        bigFileBytes: 40,
        bigFileLimit: 1,
      );
      expect(detail.totalBytes, 150);
      expect(detail.fileCount, 3);
      expect(detail.dirs, <(String, int)>[('blob', 140)]);
      expect(detail.bigFiles, <(String, int)>[('blob/x.bin', 100)]);
    });
  });

  group('占用快照服务', () {
    test('一份报告里各类目与合计对得上，线上形状固定', () async {
      final StorageUsageReport report = await service().report(owners: owners);
      expect(bytesOf(report, StorageCategoryId.database), 110);
      expect(bytesOf(report, StorageCategoryId.cache), 16);
      expect(bytesOf(report, StorageCategoryId.other), 3);
      expect(report.totalBytes, 129);
      expect(
        report.categories.map((StorageCategoryUsage u) => u.id).toList(),
        StorageCategoryId.values,
      );
      final Map<String, Object?> wire = report.toWire();
      expect(wire.keys, <String>['totalBytes', 'scannedAt', 'categories']);
      expect(wire['totalBytes'], 129);
      expect(
        (wire['categories']! as List<Map<String, Object?>>).first.keys,
        <String>['id', 'bytes', 'entries'],
      );
    });

    test('年龄以内的第二次报告不碰盘；超龄整份重扫', () async {
      final StorageUsageSnapshotService s = service();
      await s.report(owners: owners);
      final int afterFirst = hops;
      expect(afterFirst, greaterThan(0));
      write(cache, 't1/more', 50);

      now = now.add(const Duration(seconds: 5));
      final StorageUsageReport cached = await s.report(owners: owners);
      expect(hops, afterFirst, reason: '快照还新：不应再起后台遍历');
      expect(bytesOf(cached, StorageCategoryId.cache), 16);

      now = now.add(kStorageUsageSnapshotMaxAge);
      final StorageUsageReport fresh = await s.report(owners: owners);
      expect(hops, greaterThan(afterFirst));
      expect(bytesOf(fresh, StorageCategoryId.cache), 66);
    });

    test('maxAge = 0 一定重扫（哪怕时钟没走）', () async {
      final StorageUsageSnapshotService s = service();
      await s.report(owners: owners);
      write(cache, 't1/more', 50);
      final StorageUsageReport fresh = await s.report(
        owners: owners,
        maxAge: Duration.zero,
      );
      expect(bytesOf(fresh, StorageCategoryId.cache), 66);
    });

    test('按区域失效：只有被失效的那个子项重新量，别的沿用快照', () async {
      final StorageUsageSnapshotService s = service();
      await s.report(owners: owners);
      // 两处都变了，只通知其中一处。
      write(cache, 't1/more', 50);
      write(cache, 't2/more', 1000);
      write(support, 'blob/more', 1000);
      s.invalidate(<String>[p.join(cache.path, 't1', 'more')]);

      final StorageUsageReport report = await s.report(
        owners: owners,
        maxAge: null,
      );
      final Map<String, int> cacheEntries = <String, int>{
        for (final StorageEntryUsage e
            in report.category(StorageCategoryId.cache).entries)
          e.label: e.bytes,
      };
      expect(cacheEntries, <String, int>{'cache/t1': 57, 'cache/t2': 9});
      expect(bytesOf(report, StorageCategoryId.database), 110);
    });

    test('并发的几次请求排队：后到的不再起一轮遍历', () async {
      final StorageUsageSnapshotService s = service();
      final List<StorageUsageReport> reports =
          await Future.wait(<Future<StorageUsageReport>>[
            s.report(owners: owners, maxAge: Duration.zero),
            s.report(owners: owners, maxAge: Duration.zero),
            s.report(owners: owners),
          ]);
      final int hopsForOne = hops;
      expect(reports.map((StorageUsageReport r) => r.totalBytes).toSet(), <int>{
        129,
      });
      hops = 0;
      await service().report(owners: owners);
      expect(hopsForOne, hops, reason: '三个并发请求只应花一轮遍历的后台调用');
    });

    test('删一条：只 stat 这一条的路径，删完只失效它', () async {
      final StorageUsageSnapshotService s = service();
      final StorageUsageReport before = await s.report(owners: owners);
      final StorageEntryUsage t1 = before
          .category(StorageCategoryId.cache)
          .entries
          .firstWhere((StorageEntryUsage e) => e.label == 'cache/t1');
      write(cache, 't2/more', 1000); // 没人通知：不应被这次删除带着重量。

      final StorageEntryDeleteOutcome outcome = await s.deleteEntry(t1);
      expect(outcome.failure, isNull);
      expect(files.deleted, <String>[t1.paths.single]);

      final StorageUsageReport after = await s.report(
        owners: owners,
        maxAge: null,
      );
      expect(
        <String, int>{
          for (final StorageEntryUsage e
              in after.category(StorageCategoryId.cache).entries)
            e.label: e.bytes,
        },
        <String, int>{'cache/t2': 9},
      );
    });

    test('要删的路径已经不在盘上：不调删除原语，按已删除处理并失效', () async {
      final StorageUsageSnapshotService s = service();
      final StorageUsageReport before = await s.report(owners: owners);
      final StorageEntryUsage t1 = before
          .category(StorageCategoryId.cache)
          .entries
          .firstWhere((StorageEntryUsage e) => e.label == 'cache/t1');
      Directory(t1.paths.single).deleteSync(recursive: true);

      final StorageEntryDeleteOutcome outcome = await s.deleteEntry(t1);
      expect(outcome.changed, isTrue);
      expect(outcome.failure, isNull);
      expect(files.deleted, isEmpty);
      final StorageUsageReport after = await s.report(
        owners: owners,
        maxAge: null,
      );
      expect(bytesOf(after, StorageCategoryId.cache), 9);
    });

    test('只读明细不许经服务删', () async {
      final StorageUsageSnapshotService s = service();
      final StorageUsageReport report = await s.report(owners: owners);
      final StorageEntryUsage db = report
          .category(StorageCategoryId.database)
          .entries
          .firstWhere((StorageEntryUsage e) => e.label.endsWith('main.db'));
      expect(db.deletable, isFalse);
      expect(() => s.deleteEntry(db), throwsStateError);
    });

    test('真 isolate：扫描、所有者的后台测量、删除前的 stat 发过去的东西都能跨 isolate', () async {
      // 别的用例注的是内联执行环境，闭包捕获了什么都能跑；生产用的是 `Isolate.run`，
      // 闭包连带捕获了扫描上下文 / 服务自己（里面有进行中的 Future）就直接抛 unsendable。
      final _MeasuringOwner measuring = _MeasuringOwner(
        p.join(support.path, 'blob'),
      );
      final StorageUsageSnapshotService s = StorageUsageSnapshotService(
        StorageUsageHost(
          areas: StorageAreaRegistry(EngineStorageArea.values),
          documentsRoot: () async => documents,
          supportRoot: () async => support,
          platformSupportRoot: () async => support,
          cacheRoots: () async => <Directory>[cache],
          documentsRootIsOwned: () async => true,
          sharedDocumentsRoots: () async => const <Directory>[],
          run: Isolate.run,
        ),
      );
      final StorageUsageReport report = await s.report(
        owners: StorageOwners(
          areaOwners: <StorageAreaOwner>[measuring],
          files: files,
        ),
      );
      expect(bytesOf(report, StorageCategoryId.cache), 16);
      expect(measuring.measured, 100);

      final StorageEntryUsage t1 = report
          .category(StorageCategoryId.cache)
          .entries
          .firstWhere((StorageEntryUsage e) => e.label == 'cache/t1');
      expect((await s.deleteEntry(t1)).failure, isNull);
      expect(files.deleted, <String>[t1.paths.single]);
    });

    test('所有者的区域测量记进快照，区域被失效才重量', () async {
      final StorageUsageSnapshot snapshot = StorageUsageSnapshot();
      snapshot.putMeasurement(p.join(support.path, 'blob'), 'kept');
      snapshot.putMeasurement(p.join(support.path, 'other'), 'kept');
      snapshot.invalidate(<String>[p.join(support.path, 'blob', 'x.bin')]);
      expect(snapshot.measurementOf(p.join(support.path, 'blob')), isNull);
      expect(snapshot.measurementOf(p.join(support.path, 'other')), 'kept');
    });
  });
}
