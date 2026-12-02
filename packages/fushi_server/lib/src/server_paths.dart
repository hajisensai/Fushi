/// 服务端数据根布局：`<data_dir>/documents` / `support` / `tmp` / `cache`。
///
/// 与 app 的根一一对应（`AppPaths` documents / support / temp / appCache；下载根
/// `downloads` 默认指 [EngineStorageArea.downloadSaveRoot]）。子目录登记在受管存储区域上
/// （fushi_engine `storage_area.dart`）：两个宿主共有的 [EngineStorageArea]（落点与 app
/// 逐字节同形）+ 服务端独有的 [ServerStorageArea]，合成 [kServerStorageAreas]。
///
/// v182 及更早的服务端把一部分共有子系统放在别处（互联基目录 `<data_dir>/interconnect`、
/// 词典 `<support>/dictionaries`、下载 `<documents>/downloads` …）；v183 宿主步骤
/// `d2/layout_server`（`server_layout_step.dart`）一次搬到这里的布局，旧落点只在那一步与
/// [serverV182MigrationRoots] 里出现。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show StorageRootTable, scratchRootDirectory;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:path/path.dart' as p;

/// 服务端数据目录下单实例锁文件的名字（`ServerDataLock`，[ServerStorageArea.dataLock]）。
const String kServerLockFileName = 'fushi_server.lock';

/// 数据目录下存放 admin API 生成的备份的子目录（[ServerStorageArea.backups]）。
const String kServerBackupDirName = 'backups';

/// 服务端独有的区域：app 没有对应的子系统，或者 app 把同样的东西放在数据库 / 偏好里而
/// 不是磁盘目录（逐项写在各自的注释里）。两个宿主都有的在引擎（[EngineStorageArea]）。
/// 布局冻结：这些路径是现网服务端 `data_dir` 的磁盘布局，改名 / 换根要带搬迁。
enum ServerStorageArea implements StorageArea {
  /// 单实例锁文件 `<data_dir>/fushi_server.lock`（`ServerDataLock`；app 的单实例由平台
  /// 机制保证，没有这个文件）。
  dataLock(
    id: 'data_lock',
    root: StorageRootId.hostData,
    relativePath: kServerLockFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 管理端生成的备份包 `<data_dir>/backups`（`admin_backups.dart`；app 的备份在用户
  /// 可见的导出目录，是另一条链路）。
  backups(
    id: 'backups',
    root: StorageRootId.hostData,
    relativePath: kServerBackupDirName,
    category: StorageCategoryId.backups,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 服务端进程自己的运行日志。app 的诊断日志是另一个子系统（`ErrorLogService`，登记在
  /// app 的 `diagnosticsLogs`）。
  logs(
    id: 'logs',
    root: StorageRootId.hostData,
    relativePath: 'logs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    ensuredAtStartup: true,
  ),

  /// 已配对设备经互联「配置文件」端点推来寄存的配置方案（见 `ServerProfileHub`）。
  /// app 当 host 时配置方案在主库里，不落目录。
  interconnectProfiles(
    id: 'interconnect_profiles',
    root: StorageRootId.support,
    relativePath: 'interconnect_profiles',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 管理端上传的配额账本 `<support>/upload_ledger.json`（单个状态文件）。管理端只有
  /// 服务端有。
  uploadLedger(
    id: 'upload_ledger',
    root: StorageRootId.support,
    relativePath: 'upload_ledger.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 媒体服务器（Plex…）的登录凭据 `<support>/media_server`（命令行登录时写）。
  mediaServerCredentials(
    id: 'media_server_credentials',
    root: StorageRootId.support,
    relativePath: 'media_server',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 命令行自己的状态 `<support>/cli`（上一次字幕搜索结果等）。命令行只有服务端有。
  cliState(
    id: 'cli_state',
    root: StorageRootId.support,
    relativePath: 'cli',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 本机作为互联客户端时记下的对端凭据 `<support>/interconnect_client`（命令行配对时写）。
  interconnectClient(
    id: 'interconnect_client',
    root: StorageRootId.support,
    relativePath: 'interconnect_client',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  );

  const ServerStorageArea({
    required this.id,
    required this.root,
    required this.relativePath,
    required this.category,
    required this.lifecycle,
    this.ensuredAtStartup = false,
  });

  @override
  final String id;
  @override
  final StorageRootId root;
  @override
  final String relativePath;
  @override
  List<String> get legacyNames => const <String>[];
  @override
  final StorageCategoryId category;
  @override
  final StorageLifecycle lifecycle;
  @override
  StorageEntryDeletability? get deletabilityOverride => null;
  @override
  bool get countsAsLibraryEvidence => true;
  @override
  bool get staysBehindOnDataRootMove => false;

  /// [ServerPaths.ensureLayout] 启动时就建好它。
  final bool ensuredAtStartup;
}

/// 服务端进程的区域登记表（两个宿主共有的引擎区域 + 服务端区域）。
final StorageAreaRegistry kServerStorageAreas = StorageAreaRegistry(
  <StorageArea>[...EngineStorageArea.values, ...ServerStorageArea.values],
);

/// 服务端数据目录下各根的目录名（[ServerPaths] 与 v182 布局的迁移根表共用）。
const String _kDocumentsDirName = 'documents';
const String _kSupportDirName = 'support';
const String _kTempDirName = 'tmp';
const String _kAppCacheDirName = 'cache';

class ServerPaths extends EnginePaths {
  ServerPaths(this.dataDir);

  final String dataDir;

  Directory get documents => Directory(p.join(dataDir, _kDocumentsDirName));
  Directory get support => Directory(p.join(dataDir, _kSupportDirName));
  Directory get temp => Directory(p.join(dataDir, _kTempDirName));

  /// 可重建缓存的根（词典过滤器、内容哈希缓存；对应 app 的 appCache）。
  Directory get appCache => Directory(p.join(dataDir, _kAppCacheDirName));

  /// 内置下载引擎的落盘根（`fushi-root://downloads/…` 的根）。服务端没有「换下载目录」
  /// 的设置，恒为 [EngineStorageArea.downloadSaveRoot]。
  Directory get downloads => area(EngineStorageArea.downloadSaveRoot);

  /// [area] 的绝对路径（同步解析：服务端的根都由 [dataDir] 直接给出）。
  Directory area(StorageArea area) =>
      Directory(area.pathUnder(_root(area.root).path));

  Directory _root(StorageRootId root) => switch (root) {
    StorageRootId.documents => documents,
    StorageRootId.support => support,
    StorageRootId.temp => temp,
    StorageRootId.scratch => scratchRootDirectory(),
    StorageRootId.hostData => Directory(dataDir),
    StorageRootId.appCache => appCache,
    StorageRootId.downloads => downloads,
    StorageRootId.platformSupport ||
    StorageRootId.userExports ||
    StorageRootId.androidAltDocuments => throw StateError(
      'storage root ${root.name} is not available on the headless server',
    ),
  };

  /// 互联 host 的基目录（`FushiSyncServer` 内部再拼 `sync-data`，配对 / TLS 身份也在这里）。
  /// 与 app 当 host 时相同：就是 support 根本身。
  Directory get syncData => support;

  /// 远程 OCR 作业的上传页图（TTL 自清理）。
  Directory get mangaOcrJobs => area(EngineStorageArea.mangaOcrJobs);

  /// 通用任务（ASR 等）的输入/产物。
  Directory get hostJobs => area(EngineStorageArea.hostJobs);

  /// 词典资源根（每部词典一个子目录；与 app 同落点）。
  Directory get dictionaryResources =>
      area(EngineStorageArea.dictionaryResources);

  /// 本地音频库副本目录（客户端推来的 `local_audio_<n>.db`，与 app 同落点）。
  Directory get localAudioLibraries =>
      area(EngineStorageArea.localAudioLibraries);

  Directory get logs => area(ServerStorageArea.logs);

  /// 已配对设备经互联「配置文件」端点推来寄存的配置方案（见 `ServerProfileHub`）。
  Directory get interconnectProfiles =>
      area(ServerStorageArea.interconnectProfiles);

  /// 内置 torrent 引擎的 fastResume 目录（与 app 同落点）。
  Directory get torrentResume => area(EngineStorageArea.torrentFastResume);

  Future<void> ensureLayout() async {
    for (final Directory d in <Directory>[
      documents,
      support,
      temp,
      appCache,
      // 经登记表取：启动时顺带触发它的构造期校验（区域冲突是编程错误，进程起来前就炸）。
      for (final ServerStorageArea a
          in kServerStorageAreas.areas.whereType<ServerStorageArea>())
        if (a.ensuredAtStartup) area(a),
      hostJobs,
      dictionaryResources,
    ]) {
      await d.create(recursive: true);
    }
  }

  @override
  Future<Directory> documentsRootDirectory() async => documents;

  @override
  Future<Directory> supportRootDirectory() async => support;

  @override
  Future<Directory> tempRootDirectory() async => temp;

  @override
  Future<Directory> hostRootDirectory(StorageRootId root) async => _root(root);
}

/// v182 及更早的服务端在 [dataDir] 上的根表：v183 迁移判「库里一个绝对路径属于哪个根」时
/// 用它，而不是运行期的 [serverStorageRoots]——要升级的库只可能是旧版写的，它记的路径指向
/// 旧布局（下载在 `<documents>/downloads`），宿主步骤 `d2/layout_server` 在开库之后才把
/// 目录搬到新布局。
///
/// [dataDir] 可以是别的机器上的路径（读 v2 备份包时是包里配置记的源 `data_dir`），所以按它
/// 自己的形态（盘符 / UNC 判 Windows，否则 POSIX）拼路径，不用本机的 `path` 上下文。
/// 本机临时根（`scratch`）不进表：那里的东西不该被持久引用，旧值落 `fushi-ext:` 原样保留。
StorageRootTable serverV182MigrationRoots(String dataDir) {
  final p.Context ctx = dataDirPathContext(dataDir);
  final String documents = ctx.join(dataDir, _kDocumentsDirName);
  return StorageRootTable(<StorageRootId, String>{
    StorageRootId.documents: documents,
    StorageRootId.support: ctx.join(dataDir, _kSupportDirName),
    StorageRootId.temp: ctx.join(dataDir, _kTempDirName),
    StorageRootId.hostData: dataDir,
    StorageRootId.downloads: ctx.join(documents, kServerV182DownloadsDirName),
  });
}

/// v182 服务端下载落盘目录（`<documents>/downloads`）的名字：只给迁移根表与布局搬迁用。
const String kServerV182DownloadsDirName = 'downloads';

/// [path] 自己的路径形态（盘符 / UNC 判 Windows，否则 POSIX）：备份包里记的源 `data_dir` 可能
/// 来自另一种系统，拼 / 比它的路径不能用本机的 `path` 上下文。
p.Context dataDirPathContext(String path) =>
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) || path.startsWith(r'\\')
    ? p.windows
    : p.posix;
