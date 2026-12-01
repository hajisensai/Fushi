/// app 的开库上下文（第 3 批 P0，设计 §2.3）：app 里每个 `FushiDatabase(...)` /
/// `FushiDatabase.atFile(...)` 的 `hostContext` 只从这里取，根表与偏好登记表不在调用点
/// 各拼一份。
///
/// 根表惰性解析（只有改写路径的 v183 段才调 [AppDatabaseHostContexts.liveRoots]），普通
/// 开库不碰 `path_provider`。旧根提示（iOS 容器、Android 包路径别名、沙盒重定位台账）由
/// D2-app 接进 [AppDatabaseHostContexts._legacyHints]；备份包的源设备根由
/// `BackupMeta.sourceRoots`（backup_service.dart）给。
library;

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';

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
  /// 本设备当前的根表（`AppPaths` 解析后）。每次现解析：数据根迁移会换根。
  static Future<StorageRootTable> liveRoots() async =>
      StorageRootTable(<StorageRootId, String>{
        for (final StorageRootId root in _kAppRoots)
          root: (await AppPaths.rootDirectory(root)).path,
      });

  /// 开本设备的库（主进程 / `:popup` / SRS 写入宿主 / 数据根迁移 / 导出副本）。
  static final DatabaseHostContext live = DatabaseHostContext(
    resolveRoots: liveRoots,
    prefRegistry: kFushiPrefRegistry,
    legacyHints: _legacyHints,
  );

  /// 开本设备库的**临时副本**（覆盖前快照、合并预览）：根是本设备的，但副本不做升级前
  /// 快照。
  static final DatabaseHostContext localCopy =
      DatabaseHostContext.forBackupBlob(
        resolveRoots: liveRoots,
        prefRegistry: kFushiPrefRegistry,
        legacyHints: _legacyHints,
      );

  /// 备份包内库：[sourceRoots] 是包里记录的源设备根（`BackupMeta.sourceRoots`；没有
  /// 元数据的旧包为 [StorageRootTable.none]）。
  static DatabaseHostContext backupBlob(StorageRootTable sourceRoots) =>
      DatabaseHostContext.forBackupBlob(
        resolveRoots: () async => sourceRoots,
        prefRegistry: kFushiPrefRegistry,
        legacyHints: _legacyHints,
      );

  static const LegacyRootHints _legacyHints = LegacyRootHints.none;
}
