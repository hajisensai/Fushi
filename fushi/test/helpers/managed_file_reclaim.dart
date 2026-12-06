import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';

/// 受管文件回收的测试装配（第 3 批 D3）。
///
/// 删除路径不再自己删受管区域里的文件（封面、导入字幕副本、附加图、书的解压目录、有声书
/// 持久目录……）：属主行删除时库触发器释放账本引用，由唯一回收器 [ManagedFileKeeper] 删。
/// 套件里默认不起回收器（`flutter_test_config.dart` 的 `installNoManagedFileKeeper`），
/// 要验「删条目连文件一起回收」的用例经这里：
///
/// 1. 写路径列**之前**调 [installManagedFileReclaim]——按生产宿主登记 documents（及可选
///    support）根与 app 的受管区域表，路径列才落成 `fushi-root://` 形态、能被账本分类；
/// 2. 删完条目后 `await reclaim.runPass()`（组件测试里包在 `tester.runAsync` 内）跑一整轮
///    排空 + 回收，再断言文件没了。
///
/// 回收器不 `start`：没有定时器 / 表订阅，只在用例显式调 [ManagedFileKeeper.runPass] 时动。
/// 用例结束时停回收器、根表回到套件缺省（空根表）。
ManagedFileKeeper installManagedFileReclaim(
  FushiDatabase db, {
  required String documents,
  String? support,
}) {
  rootRegistry
    ..reset()
    ..registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: documents,
        StorageRootId.support: ?support,
      }, managedAreas: kAppStorageAreas.managedAreas),
    );
  final ManagedFileKeeper keeper = ManagedFileKeeper(
    db,
    // 账本时刻晚于用例写文件的墙钟：回收器拿 mtime 判「释放之后又被写过」（同名覆盖）。
    now: () => DateTime.now().millisecondsSinceEpoch + 60000,
  );
  addTearDown(() async {
    await keeper.stop();
    rootRegistry
      ..reset()
      ..registerRoots(StorageRootTable.none);
  });
  return keeper;
}
