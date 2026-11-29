import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

/// 架构重构 A 的遗留项：互联 host 的库服务不在构造时绑死数据库连接。
///
/// host 服务在互联启动时构造一次、活到互联关掉；这期间库会换代（切档案、恢复备份、迁移数据目录）。
/// 以前构造参数是一条连接（`db:`），换代之后 host 还攥着旧的那条——要么已经关了（每个请求 500），要么
/// 是旧库（对端看到的是换代前的数据）。现在构造参数是「取当前连接」的函数，每个请求现取；资产包服务与
/// 在线书架信箱走的是同一个口。类型上已经传不进一条连接了，这里守的是「取到了又存起来」这种退化。
void main() {
  late Directory root;
  late FushiDatabase first;
  late FushiDatabase second;

  setUp(() {
    root = Directory.systemTemp.createTempSync('host_db_session');
    first = FushiDatabase.forTesting(NativeDatabase.memory());
    second = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await second.close();
    root.deleteSync(recursive: true);
  });

  test('库换代之后，host 读写的是当前这条连接，不是构造时的那条', () async {
    FushiDatabase current = first;
    final LocalLibraryHostService svc = partialLibraryHost(
      database: () => current,
      dictionaryResourceRoot: root,
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    );
    await first.writeSyncDeletionTombstone('book', 'only-in-first', 1);
    await second.writeSyncDeletionTombstone('book', 'only-in-second', 2);
    expect(
      <String>[
        for (final ({String mediaType, String itemKey, int deletedAt}) t
            in await svc.syncState.listDeletionTombstones())
          t.itemKey,
      ],
      <String>['only-in-first'],
    );

    // 换代：旧连接关掉，当前连接换成新的。
    current = second;
    await first.close();

    expect(
      <String>[
        for (final ({String mediaType, String itemKey, int deletedAt}) t
            in await svc.syncState.listDeletionTombstones())
          t.itemKey,
      ],
      <String>['only-in-second'],
      reason: '还在读构造时那条连接（已关 / 旧库）',
    );
    // 在线书架信箱（OnlineLibraryHostEndpoint）与资产包服务取的是同一个口。
    expect(await svc.onlineItems.getOnlineLibraryManifests(), isEmpty);
  });
}
