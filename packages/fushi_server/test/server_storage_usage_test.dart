import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show debugScratchRootOverride;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_storage_usage.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 无头服务端的 `GET /api/admin/storage/usage` 用的装配：与 app 同一个扫描器，根与登记表
/// 换成服务端的。
void main() {
  late Directory tmp;
  late ServerPaths paths;

  void write(String relative, int bytes) {
    File(p.join(paths.dataDir, relative))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(bytes, 0));
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('server_storage_usage_');
    paths = ServerPaths(p.join(tmp.path, 'data'));
    debugScratchRootOverride = Directory(p.join(tmp.path, 'scratch'))
      ..createSync();
  });

  tearDown(() {
    debugScratchRootOverride = null;
    tmp.deleteSync(recursive: true);
  });

  StorageUsageSnapshotService service() => serverStorageUsageService(
    paths,
    run: <R>(R Function() computation) async => computation(),
  );

  test('各个根各归各的类目：support、数据目录顶层的登记区域、临时根', () async {
    write('support/fushi.db', 100);
    write('logs/server.log', 20);
    write('backups/a.fushibackup', 300);
    write('tmp/upload.part', 7);
    write('documents/stray.bin', 5);
    // 数据目录顶层没登记成区域的东西（配置文件）不归存储统计。
    write('fushi_server.yaml', 1000);
    File(p.join(debugScratchRootOverride!.path, 'job', 'x'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(11, 0));

    final StorageUsageReport report = await service().report(
      owners: kServerStorageOwners,
    );
    expect(report.category(StorageCategoryId.database).bytes, 120);
    expect(report.category(StorageCategoryId.backups).bytes, 300);
    expect(report.category(StorageCategoryId.cache).bytes, 18);
    expect(report.category(StorageCategoryId.other).bytes, 5);
    expect(report.totalBytes, 443);

    final Map<String, Object?> wire = report.toWire();
    expect(wire['totalBytes'], 443);
    expect(
      <Object?>[
        for (final Map<String, Object?> row
            in wire['categories']! as List<Map<String, Object?>>)
          row['id'],
      ],
      <String>[
        for (final StorageCategoryId id in StorageCategoryId.values) id.name,
      ],
      reason: '与 app 的 storage.usage 同一个形状：每个类目一行',
    );
  });

  test('服务端只读：报告里的明细经所有者删不掉', () async {
    write('tmp/upload.part', 7);
    final StorageUsageSnapshotService s = service();
    final StorageUsageReport report = await s.report(
      owners: kServerStorageOwners,
    );
    final StorageEntryUsage entry = report
        .category(StorageCategoryId.cache)
        .entries
        .single;
    final StorageEntryDeleteOutcome outcome = await deleteStorageEntry(entry);
    expect(outcome.changed, isFalse);
    expect(outcome.failure, isNotNull);
    expect(File(entry.paths.single).existsSync(), isTrue);
  });
}
