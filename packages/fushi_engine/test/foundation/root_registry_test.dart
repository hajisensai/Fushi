import 'dart:async';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/root_registry.dart';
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
    final StreamSubscription<List<MediaSourceRow>> sub =
        await bindMediaSourceRoots(db);
    addTearDown(sub.cancel);
    final StoredPath inSource = StoredPath.inSource(1, 'ep1.mkv');
    expect(rootRegistry.tryResolve(inSource), isNull);

    await db.customStatement(
      'INSERT INTO media_sources (id, label, media_kind, transport, root_path, '
      "created_at) VALUES (1, 'a', 'video', 'local', '/mnt/anime', 1), "
      "(2, 'b', 'video', 'sftp', 'sftp://h/x', 1)",
    );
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
}
