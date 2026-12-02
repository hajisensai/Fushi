/// 无头服务端的开库上下文（第 3 批 P0，设计 §2.3）：根取 [ServerPaths]（当前
/// `data_dir`），偏好登记表是服务端自己的那张。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/server_paths.dart';

/// 服务端的偏好键登记表。服务端自己没有登记的键（按默认策略处理），只展开第 3 批
/// 已退役的键族——客户端经 host 写进服务端库的这些键由同一个 v183 段搬走，
/// `z99/verify` 照样要能断言它们零行。
final PrefKeyRegistry kFushiServerPrefRegistry = PrefKeyRegistry(<PrefKeyDef>[
  ...kV183RetiredPrefKeyFamilies,
]);

/// [paths] 上服务端有的根。v183 迁移（[serverDatabaseHostContext]）与运行期根注册表
/// （`rootRegistry.registerRoots`）用同一张。
StorageRootTable serverStorageRoots(ServerPaths paths) =>
    StorageRootTable(<StorageRootId, String>{
      StorageRootId.documents: paths.documents.path,
      StorageRootId.support: paths.support.path,
      StorageRootId.temp: paths.temp.path,
      StorageRootId.scratch: scratchRootDirectory().path,
      StorageRootId.hostData: paths.dataDir,
    }, managedAreas: kServerStorageAreas.managedAreas);

/// [paths] 上开服务端库的上下文（根表惰性解析，见 [DatabaseHostContext.resolveRoots]）。
DatabaseHostContext serverDatabaseHostContext(ServerPaths paths) =>
    DatabaseHostContext(
      resolveRoots: () async => serverStorageRoots(paths),
      prefRegistry: kFushiServerPrefRegistry,
      legacyHints: LegacyRootHints.none,
    );
