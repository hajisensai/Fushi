import 'package:flutter_test/flutter_test.dart' show addTearDown;
import 'package:fushi_core/fushi_core.dart';

/// 按生产宿主的样子登记受管根（第 3 批 D2）：documents / support 两半数据根。开库写路径前
/// 登记旧根，库里落 `fushi-root://` 值；数据根迁移等换根操作之后按新根再登记一次（模拟重启
/// 后宿主按新位置登记），再按本机路径断言。
void registerTestStorageRoots({
  required String documents,
  required String support,
}) {
  rootRegistry.reset();
  rootRegistry.registerRoots(
    StorageRootTable(<StorageRootId, String>{
      StorageRootId.documents: documents,
      StorageRootId.support: support,
    }),
  );
}

/// 回到测试进程的缺省（空根表，`flutter_test_config.dart` 的 `installEmptyStorageRoots`）。
void restoreEmptyTestStorageRoots() {
  rootRegistry.reset();
  rootRegistry.registerRoots(StorageRootTable.none);
}

final Expando<bool> _boundTestDatabases = Expando<bool>('boundTestDatabases');

/// 按生产开库的样子把 [db] 里定义的根（本地来源根、下载根偏好）绑定进根注册表（宿主开库后
/// 调 `bindDatabaseDefinedRoots`；`FushiDatabase.insertMediaSource` 收编已有路径后，写口与
/// 查找口按同一张根表判）。同一个库重复调只绑一次；本测试结束时解除绑定并清掉库定义的根。
Future<void> bindTestDatabaseRoots(FushiDatabase db) async {
  if (_boundTestDatabases[db] ?? false) return;
  _boundTestDatabases[db] = true;
  final DatabaseRootsBinding binding = await bindDatabaseDefinedRoots(db);
  addTearDown(() async {
    await binding.cancel();
    rootRegistry.registerDatabaseRoots(DatabaseDefinedRoots.none);
  });
}
