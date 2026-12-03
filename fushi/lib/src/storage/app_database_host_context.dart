/// app 的开库上下文（第 3 批 P0，设计 §2.3）：app 里每个 `FushiDatabase(...)` /
/// `FushiDatabase.atFile(...)` 的 `hostContext` 只从这里取，根表与偏好登记表不在调用点
/// 各拼一份。
///
/// 根表惰性解析（只有改写路径的 v183 段才调 [AppDatabaseHostContexts.liveRoots]），普通
/// 开库不碰 `path_provider`。根表带同一处的别名写法（Android `/data/user/0/<包名>` 与
/// `/data/data/<包名>`）；旧根提示按平台认旧容器（iOS 换容器 UUID，D2-core），并从被迁移的库里读
/// 沙盒重定位台账记的旧根（[AppDatabaseHostContexts.legacyHints]）；备份包的源设备根由
/// `BackupMeta.sourceRoots`（backup_service.dart）给。
///
/// 运行期解析逻辑路径用同一张根表（[AppDatabaseHostContexts.liveRoots]），由
/// `registerAppStorageRoots` 登记进引擎的 `rootRegistry`。
library;

import 'dart:io';

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/storage/android_stray_library_merge.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show kV182LocalAudioCopyRelocation;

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
  ///
  /// `downloads` 这里给的是**默认**下载根；用户在设置里选了下载目录时，库里的
  /// `download_save_root` 偏好覆盖它（fushi_core `buildStoredPathMapper`，迁移与运行期
  /// 同一个拼法）。
  ///
  /// 作用域（[StorageRootTable.scopeOf]，根只覆盖随它搬走的顶层项）：
  /// - documents 根是老安装扁平布局的共享平台目录时
  ///   （[AppPaths.documentsRootIsSharedPlatformDocuments]），只覆盖自有顶层项
  ///   [AppPaths.fushiOwnedDocumentsEntries]——数据根迁移只搬这些，用户自己放在那里的
  ///   文件留在原处，所以它们存成 `fushi-ext:`；
  /// - 落选书库根只覆盖散书合并会并回的顶层项（[AndroidStrayLibraryMerge.mergedTopLevelNames]）。
  static Future<StorageRootTable> liveRoots() async {
    final Directory? strayLibraryRoot = AppPaths.androidStrayLibraryRoot;
    return StorageRootTable(
      <StorageRootId, String>{
        for (final StorageRootId root in _kAppRoots)
          root: (await AppPaths.rootDirectory(root)).path,
        if (strayLibraryRoot != null)
          StorageRootId.androidAltDocuments: strayLibraryRoot.path,
        StorageRootId.downloads: await DownloadRoot.defaultRoot(),
      },
      pathAliases: pathAliases,
      scopes: <StorageRootId, Set<String>>{
        if (await AppPaths.documentsRootIsSharedPlatformDocuments())
          StorageRootId.documents: AppPaths.fushiOwnedDocumentsEntries,
        if (strayLibraryRoot != null)
          StorageRootId.androidAltDocuments:
              AndroidStrayLibraryMerge.mergedTopLevelNames,
      },
      managedAreas: kAppStorageAreas.managedAreas,
    );
  }

  /// 本设备上同一处的别名写法：Android 内部存储 `/data/data/<包名>` 与
  /// `/data/user/0/<包名>` 是同一个目录（宿主事实，迁移与运行期都认）。
  static final List<PathPrefixAlias> pathAliases = <PathPrefixAlias>[
    if (Platform.isAndroid)
      const PathPrefixAlias(
        '/data/data/$kAndroidApplicationId',
        '/data/user/0/$kAndroidApplicationId',
      ),
  ];

  /// 备份包内库的 `d2/*` 段直接指到新落点的 v182 顶层文件（本地发音库副本，与服务端同一份
  /// 声明）：恢复时副本直接解进库目录，值与文件一起落地。本机库与本机库副本不带——它们的
  /// 文件由宿主步骤 `d2/layout_app` 搬，值也由该步骤的 `apply` 与账本同一个事务改
  /// （`:popup` 可能先于主进程升级库却不跑宿主步骤，库段里先改值会让 popup 按新值找不到
  /// 还在旧处的文件；见 `V182TopLevelRelocation`）。
  static final List<V182TopLevelRelocation> backupBlobV182Relocations =
      <V182TopLevelRelocation>[kV182LocalAudioCopyRelocation];

  /// 开本设备的库（主进程 / `:popup` / SRS 写入宿主 / 数据根迁移 / 导出副本）。
  static final DatabaseHostContext live = DatabaseHostContext(
    resolveRoots: liveRoots,
    prefRegistry: kFushiPrefRegistry,
    legacyHints: legacyHints,
  );

  /// 开本设备库的**临时副本**（覆盖前快照、合并预览）：根是本设备的，但副本不做升级前
  /// 快照。v182 顶层文件与本机库一样由宿主步骤搬（值与账本都在库里，副本日后接回本机时由
  /// 宿主步骤改），库段不重定位。
  static final DatabaseHostContext localCopy =
      DatabaseHostContext.forBackupBlob(
        resolveRoots: liveRoots,
        prefRegistry: kFushiPrefRegistry,
        legacyHints: legacyHints,
        v182Relocations: const <V182TopLevelRelocation>[],
      );

  /// 备份包内库：[sourceRoots] 是包里记录的源设备根（`BackupMeta.sourceRoots`；没有
  /// 元数据的旧包为 [StorageRootTable.none]）。
  static DatabaseHostContext backupBlob(StorageRootTable sourceRoots) =>
      DatabaseHostContext.forBackupBlob(
        resolveRoots: () async => sourceRoots,
        prefRegistry: kFushiPrefRegistry,
        legacyHints: backupBlobLegacyHints,
        v182Relocations: backupBlobV182Relocations,
      );

  /// 备份包内库认旧容器的提示：包可能来自任何平台的设备，**不论本机是什么平台**都按 iOS
  /// 容器模式认（设计 §4.1：字段缺失的旧包只剩这一步能落到根）。宿主不在 iOS 容器里时
  /// 换算器按容器子目录兜底（`Documents` → documents、`Library/Application Support` →
  /// support……）；本机 iOS 上照常按当前容器换 UUID。
  static const LegacyRootHints backupBlobLegacyHints = LegacyRootHints(
    matchIosContainers: true,
  );

  /// 本设备库认旧容器的提示（设计 §3.1 改写规则第 4 步）：iOS 升级本身就会换容器 UUID，
  /// 不认就把整库路径落成 `fushi-ext:`。只给本机库（[live] / [localCopy]）；备份包内库用
  /// [backupBlobLegacyHints]。
  ///
  /// v182 的沙盒重定位台账（上次启动时的 documents / support 根，存在库里）由 v183 从被
  /// 迁移的库里现读、与当前根不同时当旧根认（[LegacyRootHints.ledgerPrefKeys]）：开库时根
  /// 已漂移的安装，旧根下的值照样落到对应的根，不落成 `fushi-ext:`。台账用完由
  /// `d2/legacy_root_ledger` 段删掉（库里存逻辑路径后不再有重基，也就不再记台账）。
  static final LegacyRootHints legacyHints = LegacyRootHints(
    matchIosContainers: Platform.isIOS,
    ledgerPrefKeys: sandboxLedgerRoots,
  );

  /// v182 沙盒重定位台账的偏好键 → 它记的根。
  static const Map<String, StorageRootId> sandboxLedgerRoots =
      <String, StorageRootId>{
        kV182SandboxLedgerDocumentsRootPrefKey: StorageRootId.documents,
        kV182SandboxLedgerSupportRootPrefKey: StorageRootId.support,
      };

  /// Android `applicationId`（`android/app/build.gradle`）：内部存储路径
  /// `/data/user/0/<它>` 与 `/data/data/<它>` 互为别名。
  static const String kAndroidApplicationId = 'app.fushi.reader';
}
