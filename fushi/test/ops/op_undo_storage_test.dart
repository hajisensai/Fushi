import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';

import '../support/app_host_test_assembly.dart';
import 'book_metadata_test_fixture.dart';

/// 保留 AppModel 的完成事件分派，记录发给追番服务的通知。测试没有外部服务会话。
class _StorageTestModel extends BookMetaTestModel {
  _StorageTestModel(super.db, super.prefs, super.thumbs);

  final List<String> finished = <String>[];

  @override
  void reportPagedBookTrackingProgress(String bookKey) {
    finished.add(bookKey);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase db;
  late Directory temp;
  late _StorageTestModel app;
  late OpCatalog catalog;
  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    temp = await Directory.systemTemp.createTemp('fushi_undo_storage_');
    app = _StorageTestModel(db, prefs, temp);
    MediaSource.setDatabase(db);
    final OpContext context = OpContext(ref: BookMetaRef(app));
    catalog = buildAppOpCatalog(context, buildDomainOpRoutes(context));
  });
  tearDown(() async {
    MediaSource.clearDatabase(db);
    await db.close();
    await temp.delete(recursive: true);
  });

  Map<String, Object?> recordBackup(File file) {
    final FushiOp op = catalog['backup.create']!;
    final FileStat stat = file.statSync();
    final OpUndoRecord record = op.undo!.record(
      OpInvoker(catalog).buildCall(op, <String, Object?>{'output': file.path}),
      <String, Object?>{},
      <String, Object?>{
        'path': file.path,
        'bytes': stat.size,
        'modifiedUs': stat.modified.microsecondsSinceEpoch,
        'digest': sha256.convert(file.readAsBytesSync()).toString(),
        'exportId': 42,
      },
    );
    return jsonDecode(jsonEncode(record.storagePayload))
        as Map<String, Object?>;
  }

  test('相同大小和修改时间的不同归档必须保留，旧凭据也不允许删除', () async {
    final OpUndo undo = catalog['backup.create']!.undo!;
    final File file = File(p.join(temp.path, 'backup.zip'))
      ..writeAsStringSync('before')
      ..setLastModifiedSync(DateTime.utc(2025, 5, 12));
    final FileStat stat = file.statSync();
    final Map<String, Object?> receipt = recordBackup(file);
    final Map<String, Object?> legacy = Map<String, Object?>.of(receipt)
      ..remove('digest')
      ..remove('_fushiUndoFields');
    expect((await undo.revert(legacy)).status, OpUndoStatus.superseded);
    expect(file.readAsStringSync(), 'before');
    file.setLastModifiedSync(stat.modified.subtract(const Duration(days: 1)));
    expect((await undo.revert(receipt)).status, OpUndoStatus.superseded);
    expect(file.readAsStringSync(), 'before');
    file.writeAsStringSync('edited');
    file.setLastModifiedSync(stat.modified);
    expect(file.statSync().modified, stat.modified);
    expect(file.lengthSync(), stat.size);
    expect((await undo.revert(receipt)).status, OpUndoStatus.superseded);
    expect(file.readAsStringSync(), 'edited');
    expect(app.backupExportActive, isFalse);
  });

  test('文件撤销只删除版本匹配的归档，锁被占用时不修改文件', () async {
    final OpUndo undo = catalog['backup.create']!.undo!;
    final File file = File(p.join(temp.path, 'backup.zip'))
      ..writeAsStringSync('before');
    final Map<String, Object?> receipt = recordBackup(file);
    final Object lock = app.beginBackupExport()!;
    try {
      expect((await undo.revert(receipt)).status, OpUndoStatus.failed);
      expect(file.existsSync(), isTrue);
    } finally {
      app.endBackupExport(lock);
    }
    expect((await undo.revert(receipt)).status, OpUndoStatus.done);
    expect((await undo.revert(receipt)).status, OpUndoStatus.superseded);
    expect(file.existsSync(), isFalse);
    expect(app.backupExportActive, isFalse);
  });

  test('主机起停会使原先的凭据失效，状态相同也不能撤销', () async {
    final FushiSyncServerController controller = FushiSyncServerController(
      navigatorKey: GlobalKey<NavigatorState>(),
      database: () => db,
      syncDataDir: () => temp.path,
      services: partialAppHostServices(
        remoteLookupServiceFactory: () => throw StateError('测试不启动网络服务'),
      ),
    );
    addTearDown(controller.dispose);
    final int version = controller.hostRevision;
    expect(controller.canRestoreHosting(version, false), isTrue);
    final Future<void> stopping = controller.stop();
    expect(
      controller.canRestoreHosting(controller.hostRevision, false),
      isFalse,
    );
    await stopping;
    expect(controller.canRestoreHosting(version, false), isFalse);
    expect(
      controller.canRestoreHosting(controller.hostRevision, false),
      isTrue,
    );
  });

  test('读完标记撤销还原原始时间，重复写入同一值后保留新的写入', () async {
    await seedBook(db, '书');
    final DateTime initial = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    await db.setEpubBookCompleted('书', initial);
    Future<Map<String, Object?>> clear() async {
      final OpInvocation invocation = await OpInvoker(catalog).invoke(
        'library.item.complete',
        <String, Object?>{'key': 'book:书', 'completed': false},
        captureUndo: true,
      );
      return invocation.undo!.storagePayload;
    }

    final OpUndo undo = catalog['library.item.complete']!.undo!;
    expect((await undo.revert(await clear())).status, OpUndoStatus.done);
    expect((await db.getEpubBook('书'))!.completedAt, initial);
    expect(app.finished, <String>['书']);
    final Map<String, Object?> second = await clear();
    await db.setEpubBookCompleted('书', null);
    expect((await undo.revert(second)).status, OpUndoStatus.superseded);
    expect((await db.getEpubBook('书'))!.completedAt, isNull);
    expect(app.finished, <String>['书'], reason: '冲突回滚不能再次通知追番');
  });
}
