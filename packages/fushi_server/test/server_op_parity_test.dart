import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/admin/server_op_parity.dart';
import 'package:fushi_server/src/server_ai_route.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/shelf_admin_invoke.dart';

/// 操作的服务端对齐守卫（[serverOpParity] 库注释）：app 面每条 [OpSpec] 在服务端都要表态，「接了」的
/// 真在服务端操作目录里，文档的操作表从这张表生成。
///
/// 改了表要更新文档时：`FUSHI_UPDATE_PARITY_DOC=1 dart test test/server_op_parity_test.dart`。
const String _kDocPath = '../../docs/agent/server-parity-gaps.md';
const String _kBlock = 'server-app-op-parity';

bool _isAppSurface(String id) =>
    !id.startsWith('server.') && !id.startsWith('interconnect.');

/// 服务端真实的操作目录：每项能力都给了（现取为 null 只影响可用性，不影响登记）。
OpCatalog _serverCatalog(ServerAiRoute aiRoute) => buildServerAdminOpCatalog(
  () => shelfAdminInvoke(
    (shelf.Request request) async => shelf.Response.ok('{}'),
  ),
  downloads: () => null,
  jobs: () => null,
  database: () => throw StateError('unused'),
  dictionaries: () => null,
  srs: () => null,
  subscriptions: () => null,
  aiRoute: aiRoute,
);

void main() {
  test('表的键 = app 面的全部操作声明（不多不少、不重复）', () {
    final List<String> keys = <String>[
      for (final HostSlotEntry e in serverOpParity) e.name,
    ];
    expect(keys.toSet().length, keys.length, reason: '表里有重复的操作');
    final Set<String> appSurface = <String>{
      for (final OpSpec spec in kDeclaredOpSpecs.values)
        if (_isAppSurface(spec.id)) spec.id,
    };
    expect(
      appSurface.difference(keys.toSet()),
      isEmpty,
      reason:
          '新的 app 面操作要在 lib/src/admin/server_op_parity.dart 表态：'
          '服务端接了 / 不适用 / 未接',
    );
    expect(keys.toSet().difference(appSurface), isEmpty, reason: '表里有已经不存在的操作');
  });

  test('「接了」的服务端操作真在目录里；没接的 server.<id> 不在目录里', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final OpCatalog catalog = _serverCatalog(
      ServerAiRoute(
        prefs: await ServerPrefs.open(db),
        db: db,
        provider: () => null,
      ),
    );
    for (final HostSlotEntry e in serverOpParity) {
      switch (e.slot) {
        case HostProvided<Object>(:final Object value):
          expect(
            catalog[value as String],
            isNotNull,
            reason: '${e.name} 标成服务端接了 $value，但服务端操作目录里没有它',
          );
        case HostNotApplicable<Object>() || HostNotYetWired<Object>():
          expect(
            catalog['server.${e.name}'],
            isNull,
            reason: '服务端已经接了 server.${e.name}：把 ${e.name} 改成「接了」',
          );
      }
    }
  });

  test('server-parity-gaps.md 的操作表 = 这张表里没接的', () {
    final String table = renderHostSlotGapTable(
      serverOpParity,
      keyHeader: '操作',
    ).trim();
    final File doc = File(_kDocPath);
    final String current = doc.readAsStringSync().replaceAll('\r\n', '\n');
    if (Platform.environment['FUSHI_UPDATE_PARITY_DOC'] == '1') {
      doc.writeAsStringSync(replaceHostSlotDocBlock(current, _kBlock, table));
      return;
    }
    final String begin = hostSlotDocBegin(_kBlock);
    final String end = hostSlotDocEnd(_kBlock);
    final int from = current.indexOf(begin);
    final int to = current.indexOf(end);
    expect(from, isNonNegative, reason: '文档里缺生成段标记 $begin');
    expect(to, greaterThan(from), reason: '文档里缺生成段标记 $end');
    expect(
      current.substring(from + begin.length, to).trim(),
      table,
      reason:
          '表与文档不一致：FUSHI_UPDATE_PARITY_DOC=1 dart test '
          'test/server_op_parity_test.dart 重新生成',
    );
  });
}
