// `backup.received.export`（把收到的一份设备备份复制到本机给定位置）的条件撤销：撤销删掉
// 那次写出的文件，凭据是写出那一刻的内容摘要。文件之后被改过 / 已不在 → superseded，
// 用户的文件一律保留。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('撤销这条操作不应访问 ref');
}

void main() {
  late OpUndo undo;
  late Directory dir;

  setUpAll(() {
    final OpContext context = OpContext(ref: _UnusedRef());
    final OpCatalog catalog = buildAppOpCatalog(
      context,
      buildDomainOpRoutes(context),
    );
    undo = catalog.ops
        .firstWhere((FushiOp op) => op.id == 'backup.received.export')
        .undo!;
  });

  setUp(() => dir = Directory.systemTemp.createTempSync('fushi_rx_export_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<(File, String)> exported(String content) async {
    final File file = File('${dir.path}/backup.zip');
    final List<int> bytes = utf8.encode(content);
    await file.writeAsBytes(bytes);
    return (file, sha256.convert(bytes).toString());
  }

  test('文件仍是那次写出的内容 → 撤销删掉它', () async {
    final (File file, String digest) = await exported('zip bytes');
    final OpUndoOutcome outcome = await undo.revert(<String, Object?>{
      'path': file.path,
      'digest': digest,
    });
    expect(outcome.status, OpUndoStatus.done);
    expect(file.existsSync(), isFalse);
  });

  test('写出后被改过 → superseded，保留用户的文件', () async {
    final (File file, String digest) = await exported('zip bytes');
    await file.writeAsString('replaced by the user');
    final OpUndoOutcome outcome = await undo.revert(<String, Object?>{
      'path': file.path,
      'digest': digest,
    });
    expect(outcome.status, OpUndoStatus.superseded);
    expect(file.readAsStringSync(), 'replaced by the user');
    expect(
      dir.listSync().map((FileSystemEntity e) => e.uri.pathSegments.last),
      <String>['backup.zip'],
      reason: '不留下撤销用的临时目录',
    );
  });

  test('文件已不在 → superseded；没有摘要凭据 → failed', () async {
    final (File file, String digest) = await exported('zip bytes');
    await file.delete();
    expect(
      (await undo.revert(<String, Object?>{
        'path': file.path,
        'digest': digest,
      })).status,
      OpUndoStatus.superseded,
    );
    expect(
      (await undo.revert(<String, Object?>{'path': file.path})).status,
      OpUndoStatus.failed,
    );
  });
}
