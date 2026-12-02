import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 按服务端生产装配把测试库 [db] 里定义的根（本地来源根、下载根偏好）绑定进根注册表：
/// `server_runtime.dart` 的 `_withInstalledRuntime` 开库后调 `bindDatabaseDefinedRoots`
/// （第 3 批 D2）。
///
/// 不绑定时，`FushiDatabase.insertMediaSource` 会把库里已有的路径收编成
/// `fushi-src://<来源>/…`，而写口与查找口（`rootRegistry.toStored`）不认识这个来源、仍判成
/// `fushi-ext:`——同一个文件在库里与查找键上是两种形态，按路径认旧行、purge 回收全部失配，
/// 测到的是生产不会出现的形态。凡在测试里登记来源（扫描器、admin 库根、直接
/// `insertMediaSource`）的服务端用例都要在开库后调本函数。本测试结束时解除绑定并清掉库定义的根。
Future<void> bindServerTestDatabaseRoots(FushiDatabase db) async {
  final DatabaseRootsBinding binding = await bindDatabaseDefinedRoots(db);
  addTearDown(() async {
    await binding.cancel();
    rootRegistry.registerDatabaseRoots(DatabaseDefinedRoots.none);
  });
}
