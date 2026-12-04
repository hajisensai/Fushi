import 'package:fushi_core/fushi_core.dart';

/// 按生产宿主的样子登记受管根（第 3 批 D2）：documents / support 两半数据根。开库写路径前
/// 登记旧根，库里落 `fushi-root://` 值；数据根迁移等换根操作之后按新根再登记一次（模拟重启
/// 后宿主按新位置登记），再按本机路径断言。
///
/// 与生产的重新登记一样只换宿主根：测试库开库时绑定的库定义根（`FushiDatabase.forTesting*`
/// 默认绑定）原样保留。
void registerTestStorageRoots({
  required String documents,
  required String support,
}) {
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
