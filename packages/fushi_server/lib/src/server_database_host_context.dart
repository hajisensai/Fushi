/// 无头服务端的开库上下文（第 3 批 P0，设计 §2.3）：偏好登记表是服务端自己的那张；
/// v183 迁移判根用 v182 布局的根表（[serverV182MigrationRoots]），运行期解析用当前布局的
/// 根表（[serverStorageRoots]）。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/anki_sync/server_external_anki_prefs.dart'
    show serverExternalAnkiPrefDefs;
import 'package:fushi_engine/models/audio_source_config.dart'
    show kAudioSourceConfigsPrefKey;
import 'package:fushi_engine/sync/interconnect_owner_devices.dart'
    show interconnectOwnershipPrefDefs;
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show kLocalAudioDbsPrefKey;
import 'package:fushi_engine/sync/pairing/interconnect_device_key.dart'
    show kInterconnectDevicePrivateKeyPrefKey;
import 'package:fushi_server/src/server_paths.dart';

/// 服务端的偏好键登记表：服务端自己存的路径类键（本地音频库清单、单词发音来源——与 app 同一份声明）、
/// 视频归档标记的同步账本（设备本地）、互联配对的设备归属与本机设备钥匙、另一台 Anki 的地址与密钥，
/// 加第 3 批已退役的键族——客户端经 host 写进服务端库的这些键由同一个 v183 段搬走，
/// `z99/verify` 照样要能断言它们零行。其余键服务端按默认策略处理。
final PrefKeyRegistry kFushiServerPrefRegistry = PrefKeyRegistry(<PrefKeyDef>[
  kLocalAudioDbsPrefKey,
  kAudioSourceConfigsPrefKey,
  kVideoArchiveMarksPrefKey,
  ...interconnectOwnershipPrefDefs,
  ...serverExternalAnkiPrefDefs,
  kInterconnectDevicePrivateKeyPrefKey,
  ...kV183RetiredPrefKeyFamilies,
]);

/// [paths] 上服务端有的根（当前布局）。运行期根注册表（`rootRegistry.registerRoots`）用它。
///
/// `downloads` 是服务端的下载落盘根（[ServerPaths.downloads]）：下载下来的文件在库里存成
/// `fushi-root://downloads/…`，与 app 同一口径。
StorageRootTable serverStorageRoots(ServerPaths paths) =>
    StorageRootTable(<StorageRootId, String>{
      StorageRootId.documents: paths.documents.path,
      StorageRootId.support: paths.support.path,
      StorageRootId.temp: paths.temp.path,
      StorageRootId.appCache: paths.appCache.path,
      StorageRootId.scratch: paths.scratch.path,
      StorageRootId.hostData: paths.dataDir,
      StorageRootId.downloads: paths.downloads.path,
    }, managedAreas: kServerStorageAreas.managedAreas);

/// [paths] 上开服务端库的上下文。
///
/// 根表惰性解析（[DatabaseHostContext.resolveRoots]，只有 v183 改写路径的段才调），给的是
/// **v182 布局**的根（[serverV182MigrationRoots]）：要升级的库只可能是旧版写的，路径指向
/// 旧布局；宿主步骤 `d2/layout_server` 在开库之后才把目录搬到当前布局。support 顶层的本地
/// 发音库副本同样由该步骤连值（`apply`，与账本同一个事务）带文件（`finish`）一起搬。
DatabaseHostContext serverDatabaseHostContext(ServerPaths paths) =>
    DatabaseHostContext(
      resolveRoots: () async => serverV182MigrationRoots(
        paths.dataDir,
        managedAreas: kServerStorageAreas.managedAreas,
      ),
      prefRegistry: kFushiServerPrefRegistry,
      legacyHints: LegacyRootHints.none,
    );

/// 还原格式 2 的服务端备份时打开包内库的上下文：根是包里配置记的**源** `data_dir` 上的
/// v182 布局（设计 §4.2），库里的绝对路径按备份那台机器的布局换成逻辑路径，之后在本机
/// 自然解析。包内库是临时副本，不做升级前快照（[DatabaseHostContext.forBackupBlob]）。
DatabaseHostContext serverBackupBlobHostContext(String sourceDataDir) =>
    DatabaseHostContext.forBackupBlob(
      resolveRoots: () async => serverV182MigrationRoots(sourceDataDir),
      prefRegistry: kFushiServerPrefRegistry,
      legacyHints: LegacyRootHints.none,
    );
