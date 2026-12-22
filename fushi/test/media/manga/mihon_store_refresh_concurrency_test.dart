import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/online/host/online_write_gate.dart';
import 'package:fushi_core/fushi_core.dart';

const String _kStoreX = 'https://example.com/repo-x/index.min.json';
const String _kStoreY = 'https://example.com/repo-y/index.min.json';

MihonStore _storeFor(String url, String pkg) => MihonStore(
  indexUrl: url,
  name: 'Store $pkg',
  badgeLabel: '',
  signingKey: 'aabb',
  contact: const <String, String?>{},
  format: MihonStoreFormat.currentJson,
  extensionListUrl: null,
  embeddedExtensions: <MihonAvailableExtension>[
    MihonAvailableExtension(
      storeUrl: url,
      name: 'Ext $pkg',
      packageName: pkg,
      apkUrl: '$url/$pkg.apk',
      iconUrl: '',
      libVersion: '1.6',
      extensionVersionCode: 1,
      versionName: '1.6.1',
      language: 'ja',
      contentWarning: 0,
      sources: const <MihonAvailableSource>[],
    ),
  ],
);

class _ControlledStoreClient extends Fake implements MihonExtensionStoreClient {
  final Map<String, Completer<MihonStoreFetchResult>> pending =
      <String, Completer<MihonStoreFetchResult>>{};
  final Map<String, MihonStoreFetchResult Function()> responses =
      <String, MihonStoreFetchResult Function()>{};
  final List<String> fetchedUrls = <String>[];

  Completer<MihonStoreFetchResult> hold(String url) {
    final Completer<MihonStoreFetchResult> c =
        Completer<MihonStoreFetchResult>();
    pending[url] = c;
    return c;
  }

  @override
  Future<MihonStoreFetchResult> fetchStore(
    String rawUrl, {
    String? etag,
    String? lastModified,
    bool allowInsecure = false,
  }) {
    fetchedUrls.add(rawUrl);
    final Completer<MihonStoreFetchResult>? held = pending.remove(rawUrl);
    if (held != null) return held.future;
    final MihonStoreFetchResult Function()? factory = responses[rawUrl];
    if (factory != null) return Future<MihonStoreFetchResult>.value(factory());
    return Future<MihonStoreFetchResult>.value(
      MihonStoreFetchResult(
        store: _storeFor(rawUrl, 'org.example.default'),
        etag: null,
        lastModified: null,
      ),
    );
  }

  @override
  Future<List<MihonAvailableExtension>> fetchExtensions(
    MihonStore store, {
    bool allowInsecure = false,
  }) async => store.embeddedExtensions;

  @override
  void close() {}
}

class _NoopRuntime extends Fake implements MihonRuntime {
  @override
  Future<void> dispose() async {}
}

void main() {
  late Directory root;
  late FushiDatabase database;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-mihon-race-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> seedStore(String url, {int sortOrder = 0}) =>
      database.upsertMangaExtensionStore(
        MangaExtensionStoresCompanion.insert(
          indexUrl: url,
          mediaKind: const Value<String>('manga'),
          name: 'Seeded',
          format: MihonStoreFormat.currentJson.name,
          sortOrder: Value<int>(sortOrder),
        ),
      );

  MihonManager buildManager(MihonExtensionStoreClient client) => MihonManager(
    database: database,
    rootDirectory: root,
    runtime: _NoopRuntime(),
    storeClient: client,
  );

  group('BUG-6311 Mihon 仓库刷新与删改并发竞争', () {
    test('刷新途中 removeStore(X)：远端成功返回后绝不把 X 复活进库或目录', () async {
      await seedStore(_kStoreX);
      final _ControlledStoreClient client = _ControlledStoreClient();
      final MihonManager manager = buildManager(client);
      addTearDown(manager.dispose);
      await manager.ensureLocalReady();

      final Completer<MihonStoreFetchResult> gate = client.hold(_kStoreX);
      final Future<void> refreshing = manager.refreshStores();
      await pumpEventQueue();
      expect(client.fetchedUrls, <String>[_kStoreX]);
      expect(manager.loading, isTrue);

      await manager.removeStore(_kStoreX);
      expect(manager.stores, isEmpty);
      expect(manager.available, isEmpty);

      gate.complete(
        MihonStoreFetchResult(
          store: _storeFor(_kStoreX, 'org.example.x'),
          etag: 'etag-x',
          lastModified: null,
        ),
      );
      await refreshing;

      expect(manager.loading, isFalse);
      expect(manager.stores, isEmpty);
      expect(manager.available, isEmpty);
      expect(
        await database.getMangaExtensionStores(mediaKind: 'manga'),
        isEmpty,
      );
    });

    test('刷新途中 removeStore(X)：远端失败返回后同样不把 X 复活进库或目录', () async {
      await seedStore(_kStoreX);
      final _ControlledStoreClient client = _ControlledStoreClient();
      final MihonManager manager = buildManager(client);
      addTearDown(manager.dispose);
      await manager.ensureLocalReady();

      final Completer<MihonStoreFetchResult> gate = client.hold(_kStoreX);
      final Future<void> refreshing = manager.refreshStores();
      await pumpEventQueue();

      await manager.removeStore(_kStoreX);
      gate.completeError(const SocketException('network down'));
      await refreshing;

      expect(manager.loading, isFalse);
      expect(manager.stores, isEmpty);
      expect(manager.available, isEmpty);
      expect(
        await database.getMangaExtensionStores(mediaKind: 'manga'),
        isEmpty,
      );
    });

    test('刷新途中 editStore(X -> Y)：只留 Y 及其扩展，不复活 X 也不冲掉 Y', () async {
      await seedStore(_kStoreX);
      final _ControlledStoreClient client = _ControlledStoreClient();
      client.responses[_kStoreY] = () => MihonStoreFetchResult(
        store: _storeFor(_kStoreY, 'org.example.y'),
        etag: 'etag-y',
        lastModified: null,
      );
      final MihonManager manager = buildManager(client);
      addTearDown(manager.dispose);
      await manager.ensureLocalReady();

      final Completer<MihonStoreFetchResult> gate = client.hold(_kStoreX);
      final Future<void> refreshing = manager.refreshStores();
      await pumpEventQueue();

      await manager.editStore(_kStoreX, _kStoreY);
      expect(
        manager.stores.map((MangaExtensionStoreRow r) => r.indexUrl),
        <String>[_kStoreY],
      );
      expect(
        manager.available.map((MihonAvailableExtension e) => e.packageName),
        <String>['org.example.y'],
      );
      // editStore 完成但外层 refreshStores 仍在途：引用计数保持 loading 为真。
      expect(manager.loading, isTrue);

      gate.complete(
        MihonStoreFetchResult(
          store: _storeFor(_kStoreX, 'org.example.x'),
          etag: 'etag-x',
          lastModified: null,
        ),
      );
      await refreshing;

      expect(manager.loading, isFalse);
      expect(
        manager.stores.map((MangaExtensionStoreRow r) => r.indexUrl),
        <String>[_kStoreY],
      );
      expect(
        (await database.getMangaExtensionStores(
          mediaKind: 'manga',
        )).map((MangaExtensionStoreRow r) => r.indexUrl),
        <String>[_kStoreY],
      );
      expect(
        manager.available.map((MihonAvailableExtension e) => e.packageName),
        <String>['org.example.y'],
      );
    });

    test('刷新途中有人持着写闸等同一轮刷新：不互相等死', () async {
      await seedStore(_kStoreX);
      final _ControlledStoreClient client = _ControlledStoreClient();
      final MihonManager manager = buildManager(client);
      addTearDown(manager.dispose);
      await manager.ensureLocalReady();

      final Completer<MihonStoreFetchResult> gate = client.hold(_kStoreX);
      final Future<void> refreshing = manager.refreshStores();
      await pumpEventQueue();
      // ctl 撤销在写闸里经 `_mihon` 等 initialise，等到的就是在途这一轮。
      final Future<void> undo = onlineWriteGate.runReentrant(
        manager.kind.name,
        manager.refreshStores,
      );
      await pumpEventQueue();
      gate.complete(
        MihonStoreFetchResult(
          store: _storeFor(_kStoreX, 'org.example.x'),
          etag: null,
          lastModified: null,
        ),
      );
      await Future.wait<void>(<Future<void>>[
        refreshing,
        undo,
      ]).timeout(const Duration(seconds: 10));
      expect(manager.available.single.packageName, 'org.example.x');
    });

    test('刷新途中 addStore(Y)：两个仓库的目录都在', () async {
      await seedStore(_kStoreX);
      final _ControlledStoreClient client = _ControlledStoreClient();
      client.responses[_kStoreX] = () => MihonStoreFetchResult(
        store: _storeFor(_kStoreX, 'org.example.x'),
        etag: null,
        lastModified: null,
      );
      client.responses[_kStoreY] = () => MihonStoreFetchResult(
        store: _storeFor(_kStoreY, 'org.example.y'),
        etag: null,
        lastModified: null,
      );
      final MihonManager manager = buildManager(client);
      addTearDown(manager.dispose);
      await manager.ensureLocalReady();

      final Completer<MihonStoreFetchResult> gate = client.hold(_kStoreX);
      final Future<void> refreshing = manager.refreshStores();
      await pumpEventQueue();
      await manager.addStore(_kStoreY);
      gate.complete(client.responses[_kStoreX]!());
      await refreshing;

      expect(
        manager.available
            .map((MihonAvailableExtension e) => e.packageName)
            .toSet(),
        <String>{'org.example.x', 'org.example.y'},
      );
    });

    test('并发 refreshStores 合并为同一轮请求，不重复拉取仓库', () async {
      await seedStore(_kStoreX);
      final _ControlledStoreClient client = _ControlledStoreClient();
      final MihonManager manager = buildManager(client);
      addTearDown(manager.dispose);
      await manager.ensureLocalReady();

      final Completer<MihonStoreFetchResult> gate = client.hold(_kStoreX);
      final Future<void> r1 = manager.refreshStores();
      final Future<void> r2 = manager.refreshStores();
      await pumpEventQueue();
      expect(client.fetchedUrls, <String>[_kStoreX]);

      gate.complete(
        MihonStoreFetchResult(
          store: _storeFor(_kStoreX, 'org.example.x'),
          etag: null,
          lastModified: null,
        ),
      );
      await Future.wait<void>(<Future<void>>[r1, r2]);
      expect(client.fetchedUrls, <String>[_kStoreX]);
      expect(manager.loading, isFalse);
    });
  });
}
