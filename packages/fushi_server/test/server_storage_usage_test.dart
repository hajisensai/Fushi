import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        debugScratchRootOverride,
        kScratchSessionsDirectoryName,
        scratchSessionDirectory;
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_storage_usage.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/shelf_admin_invoke.dart';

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
    // 专属临时根里：本进程会话目录下的在途文件算；同机别的 Fushi 进程（桌面 app、
    // 另一个服务端实例）的固定名缓存与会话不是这个服务端的占用，不报。
    File(p.join(scratchSessionDirectory().path, 'job', 'x'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(11, 0));
    File(p.join(debugScratchRootOverride!.path, 'fushi_word_audio', 'a.mp3'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(500, 0));
    File(
        p.join(
          debugScratchRootOverride!.path,
          kScratchSessionsDirectoryName,
          'p999999961',
          'y',
        ),
      )
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(900, 0));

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

  test('server.storage.usage 是 OpSpec 声明的只读操作，转给管理接口的同名路由', () async {
    write('support/fushi.db', 100);
    final StorageUsageSnapshotService s = service();
    final List<String> requests = <String>[];
    final OpInvoker invoker = OpInvoker(
      buildServerAdminOpCatalog(
        () => shelfAdminInvoke((shelf.Request request) async {
          requests.add('${request.method} /${request.url.path}');
          return shelf.Response.ok(
            jsonEncode((await s.report(owners: kServerStorageOwners)).toWire()),
            headers: const <String, String>{'Content-Type': 'application/json'},
          );
        }),
        downloads: () => null,
        jobs: () => null,
        database: () => throw StateError('unused'),
        dictionaries: () => null,
      ),
    );
    final FushiOp op = invoker.catalog['server.storage.usage']!;
    expect(op.risk, OpRisk.read);
    expect(op.declared, isTrue);
    final OpInvocation got = await invoker.invoke(
      'server.storage.usage',
      const <String, Object?>{},
      caller: OpCaller.model,
    );
    expect((got.result! as Map<Object?, Object?>)['totalBytes'], 100);
    expect(requests, <String>['GET ${ServerStorageOps.usagePath}']);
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
