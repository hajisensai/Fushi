/// app 的开库上下文（第 3 批 P0，设计 §2.3）：app 里每个 `FushiDatabase(...)` /
/// `FushiDatabase.atFile(...)` 的 `hostContext` 只从这里取，根表与偏好登记表不在调用点
/// 各拼一份。
///
/// 根表惰性解析（只有改写路径的 v183 段才调 [AppDatabaseHostContexts.liveRoots]），普通
/// 开库不碰 `path_provider`。旧根提示按平台认旧容器（iOS 换容器 UUID、Android
/// `/data/user/0/<包名>` 与 `/data/data/<包名>` 互为别名，D2-core）；沙盒重定位台账里的
/// 旧根由 D2-app 接进 [AppDatabaseHostContexts.legacyHints]；备份包的源设备根由
/// `BackupMeta.sourceRoots`（backup_service.dart）给。
///
/// 运行期解析逻辑路径用同一张根表（[AppDatabaseHostContexts.liveRoots]），由
/// `registerAppStorageRoots` 登记进引擎的 `rootRegistry`。
library;

import 'dart:io';

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/root_registry.dart';

/// 把本设备当前的根表登记进引擎的根注册表（运行期解析逻辑路径用，第 3 批 D2）。
/// 启动解析完数据根后调；数据根迁移换根后再调一次。
Future<void> registerAppStorageRoots() async =>
    rootRegistry.registerRoots(await AppDatabaseHostContexts.liveRoots());

/// app 进程上有的根（`hostData` 只有无头服务端有）。
const List<StorageRootId> _kAppRoots = <StorageRootId>[
  StorageRootId.documents,
  StorageRootId.support,
  StorageRootId.platformSupport,
  StorageRootId.temp,
  StorageRootId.scratch,
  StorageRootId.appCache,
  StorageRootId.userExports,
];

/// app 的开库上下文（见库文档）。
abstract final class AppDatabaseHostContexts {
  /// 本设备当前的根表（`AppPaths` 解析后）。每次现解析：数据根迁移会换根。Android 上
  /// 启动期判出落选书库根时，它登记为 [StorageRootId.androidAltDocuments]。
  static Future<StorageRootTable> liveRoots() async {
    final Directory? strayLibraryRoot = AppPaths.androidStrayLibraryRoot;
    return StorageRootTable(<StorageRootId, String>{
      for (final StorageRootId root in _kAppRoots)
        root: (await AppPaths.rootDirectory(root)).path,
      if (strayLibraryRoot != null)
        StorageRootId.androidAltDocuments: strayLibraryRoot.path,
    });
  }

  /// 开本设备的库（主进程 / `:popup` / SRS 写入宿主 / 数据根迁移 / 导出副本）。
  static final DatabaseHostContext live = DatabaseHostContext(
    resolveRoots: liveRoots,
    prefRegistry: kFushiPrefRegistry,
    legacyHints: legacyHints,
  );

  /// 开本设备库的**临时副本**（覆盖前快照、合并预览）：根是本设备的，但副本不做升级前
  /// 快照。
  static final DatabaseHostContext localCopy =
      DatabaseHostContext.forBackupBlob(
        resolveRoots: liveRoots,
        prefRegistry: kFushiPrefRegistry,
        legacyHints: legacyHints,
      );

  /// 备份包内库：[sourceRoots] 是包里记录的源设备根（`BackupMeta.sourceRoots`；没有
  /// 元数据的旧包为 [StorageRootTable.none]）。
  static DatabaseHostContext backupBlob(StorageRootTable sourceRoots) =>
      DatabaseHostContext.forBackupBlob(
        resolveRoots: () async => sourceRoots,
        prefRegistry: kFushiPrefRegistry,
        legacyHints: legacyHints,
      );

  /// 本设备认旧容器的提示（设计 §3.1 改写规则第 4 步）：iOS 升级本身就会换容器 UUID，
  /// 不认就把整库路径落成 `fushi-ext:`；Android 内部存储有两种等价写法。
  static final LegacyRootHints legacyHints = LegacyRootHints(
    matchIosContainers: Platform.isIOS,
    androidPackageName: Platform.isAndroid ? kAndroidApplicationId : null,
  );

  /// Android `applicationId`（`android/app/build.gradle`）：内部存储路径
  /// `/data/user/0/<它>` 与 `/data/data/<它>` 互为别名。
  static const String kAndroidApplicationId = 'app.fushi.reader';
}
