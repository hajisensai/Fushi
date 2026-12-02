import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 第 3 批 D2-core：引擎根注册表——运行期把逻辑路径解析成本机路径的唯一入口。
void main() {
  tearDown(rootRegistry.reset);

  test('没登记根就解析是编程错误：直接抛 StateError', () {
    expect(
      () => rootRegistry.resolve(StoredPath.external('/x')),
      throwsStateError,
    );
  });

  test('登记根后 toStored / resolve 往返；空值换成 null', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final StoredPath stored = rootRegistry.toStored('/d/a/b.jpg');
    expect(stored, StoredPath.inRoot(StorageRootId.documents, 'a/b.jpg'));
    expect(rootRegistry.resolve(stored), '/d/a/b.jpg');
    expect(rootRegistry.toStoredNullable(''), isNull);
    expect(rootRegistry.resolveNullable(null), isNull);
  });

  test('来源根跟着 media_sources 变化', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final StreamSubscription<DatabaseDefinedRoots> sub =
        await bindDatabaseDefinedRoots(db);
    addTearDown(sub.cancel);
    final StoredPath inSource = StoredPath.inSource(1, 'ep1.mkv');
    expect(rootRegistry.tryResolve(inSource), isNull);

    // 经 drift 写入（原生 SQL 不通知 watch），与生产的来源写入口同一条路。
    for (final (int id, String transport, String root)
        in <(int, String, String)>[
          (1, 'local', '/mnt/anime'),
          (2, 'sftp', 'sftp://h/x'),
        ]) {
      await db
          .into(db.mediaSources)
          .insert(
            MediaSourcesCompanion.insert(
              id: Value<int>(id),
              label: 'src$id',
              mediaKind: 'video',
              transport: Value<String>(transport),
              rootPath: root,
              createdAt: 1,
            ),
          );
    }
    await expectLater(
      Stream<String?>.periodic(
        const Duration(milliseconds: 10),
        (_) => rootRegistry.tryResolve(inSource),
      ).firstWhere((String? v) => v != null),
      completion('/mnt/anime/ep1.mkv'),
    );
    expect(rootRegistry.tryResolve(StoredPath.inSource(2, 'x')), isNull);
    expect(
      rootRegistry.toStored('/mnt/anime/s2/e.mkv'),
      StoredPath.inSource(1, 's2/e.mkv'),
    );
  });

  test('下载根跟着 download_save_root 偏好变化；偏好本身按不含 downloads 的根表换算', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: '/d',
        StorageRootId.downloads: '/d/anime_downloads/content',
      }),
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final StreamSubscription<DatabaseDefinedRoots> sub =
        await bindDatabaseDefinedRoots(db);
    addTearDown(sub.cancel);
    final StoredPath episode = StoredPath.inRoot(
      StorageRootId.downloads,
      'show/ep1.mkv',
    );
    // 没设偏好：宿主给的默认下载根（比 documents 长，最长前缀优先）。
    expect(
      rootRegistry.resolve(episode),
      '/d/anime_downloads/content/show/ep1.mkv',
    );
    expect(
      rootRegistry.toStored('/d/anime_downloads/content/show/ep1.mkv'),
      episode,
    );

    await db
        .into(db.preferences)
        .insert(
          PreferencesCompanion.insert(
            key: kDownloadSaveRootPrefKey,
            value: PrefCodec.encode('fushi-ext:/mnt/sd/dl'),
          ),
        );
    await expectLater(
      Stream<String?>.periodic(
        const Duration(milliseconds: 10),
        (_) => rootRegistry.tryResolve(episode),
      ).firstWhere(
        (String? v) => v != '/d/anime_downloads/content/show/ep1.mkv',
      ),
      completion('/mnt/sd/dl/show/ep1.mkv'),
    );
    expect(
      rootRegistry.toStored('/mnt/sd/dl/a.mkv'),
      StoredPath.inRoot(StorageRootId.downloads, 'a.mkv'),
    );
  });

  test('同一处的别名写法（Android 两种包路径）运行期与迁移同样归一', () {
    rootRegistry.registerRoots(
      StorageRootTable(
        <StorageRootId, String>{
          StorageRootId.documents: '/data/user/0/app.fushi.reader/app_flutter',
        },
        pathAliases: const <PathPrefixAlias>[
          PathPrefixAlias(
            '/data/data/app.fushi.reader',
            '/data/user/0/app.fushi.reader',
          ),
        ],
      ),
    );
    expect(
      rootRegistry.toStored('/data/data/app.fushi.reader/app_flutter/b/x.epub'),
      StoredPath.inRoot(StorageRootId.documents, 'b/x.epub'),
    );
  });

  test('写入边界解不开的值抛 UnstorablePathValueException，不把未换算的值写进库', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    const PathValueShape list = JsonPathShape(JsonListOf(JsonPathString()));
    expect(
      storePathValue(list, '["/d/a.ttf"]'),
      '["fushi-root://documents/a.ttf"]',
    );
    expect(
      () => storePathValue(list, 'not json'),
      throwsA(isA<UnstorablePathValueException>()),
    );
    expect(
      () => storePrefPathValue(list, 's:not json'),
      throwsA(isA<UnstorablePathValueException>()),
    );
  });

  test('读出边界解不开的值原值交回并计数（不静默）', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    PathValueReadDiagnostics.reset();
    const PathValueShape list = JsonPathShape(JsonListOf(JsonPathString()));
    expect(resolvePathValue(list, 'not json'), 'not json');
    expect(resolvePrefPathValue(list, 's:{'), 's:{');
    expect(PathValueReadDiagnostics.undecodable, 2);
    expect(
      resolvePathValue(list, '["fushi-root://documents/a.ttf"]'),
      '["/d/a.ttf"]',
    );
    expect(PathValueReadDiagnostics.undecodable, 2);
  });
}
