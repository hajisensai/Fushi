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
    show
        ContractError,
        ManagedAreaTable,
        StorageRootTable,
        scratchRootDirectory;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:path/path.dart' as p;

/// 服务端数据目录下单实例锁文件的名字（`ServerDataLock`，[ServerStorageArea.dataLock]）。
const String kServerLockFileName = 'fushi_server.lock';

/// POSIX 目录锁持有者提示，避免读取兼容锁时放掉本进程的 fcntl 锁。
const String kServerLockHolderName = 'fushi_server.lock.owner';

/// 数据目录下存放 admin API 生成的备份的子目录（[ServerStorageArea.backups]）。
const String kServerBackupDirName = 'backups';

/// 还原时解包暂存与搬移记录所在的子目录（[ServerStorageArea.restoreStaging]）。
const String kServerRestoreStagingDirName = 'restore-staging';

/// 还原换下来的旧数据的子目录，每次还原一个 `<时间>/`（[ServerStorageArea.preRestore]）。
const String kServerPreRestoreDirName = 'pre-restore';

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

  /// 目录锁持有者提示（BUG-5634），不参与互斥。
  lockHolder(
    id: 'data_lock_holder',
    root: StorageRootId.hostData,
    relativePath: kServerLockHolderName,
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

  /// 还原整机备份时的暂存（`backup/server_restore_swap.dart`）：平时不存在，还原中断后由
  /// 下一个拿到数据目录锁的进程按里面的记录收尾。
  restoreStaging(
    id: 'restore_staging',
    root: StorageRootId.hostData,
    relativePath: kServerRestoreStagingDirName,
    category: StorageCategoryId.backups,
    lifecycle: StorageLifecycle.control,
  ),

  /// 历次还原换下来的旧数据。与数据目录同在一个卷上才能改名搬移；只由用户自己删。
  preRestore(
    id: 'pre_restore',
    root: StorageRootId.hostData,
    relativePath: kServerPreRestoreDirName,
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

  /// WebUI 的登录会话 `<support>/admin_sessions.json`（只存 HMAC，见 `AdminSessions`）。管理端
  /// 只有服务端有。
  adminSessions(
    id: 'admin_sessions',
    root: StorageRootId.support,
    relativePath: 'admin_sessions.json',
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

class ServerPaths extends EnginePaths {
  ServerPaths(this.dataDir);

  final String dataDir;

  Directory get documents => Directory(p.join(dataDir, 'documents'));
  Directory get support => Directory(p.join(dataDir, 'support'));
  Directory get temp => Directory(p.join(dataDir, 'tmp'));

  /// 可重建缓存的根（词典过滤器、内容哈希缓存；对应 app 的 appCache）。
  Directory get appCache => Directory(p.join(dataDir, 'cache'));

  /// 本机临时根（跨进程共享层，与 app 同一个，不在 [dataDir] 下）。
  Directory get scratch => scratchRootDirectory();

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
    StorageRootId.scratch => scratch,
    StorageRootId.hostData => Directory(dataDir),
    StorageRootId.appCache => appCache,
    StorageRootId.downloads => downloads,
    StorageRootId.platformSupport ||
    StorageRootId.userExports ||
    StorageRootId.androidAltDocuments => throw ContractError(
      'storage root ${root.name} is not available on the headless server',
    ),
  };

  /// 互联 host 的基目录（`FushiSyncServer` 内部再拼 `sync-data`，配对 / TLS 身份也在这里）。
  /// 与 app 当 host 时相同：就是 support 根本身。
  Directory get syncData => support;

  /// 互联 WebDAV 下的同步根 `<support>/sync-data/fushi-data`：`FushiSyncServer` 的数据目录
  /// （[EngineStorageArea.interconnectSyncData]）下的 [kSyncRootFolderName]。设备备份收件箱
  /// （`DeviceBackupInbox`）就在它下面。
  String get interconnectSyncRoot => p.join(
    area(EngineStorageArea.interconnectSyncData).path,
    kSyncRootFolderName,
  );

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
///
/// [managedAreas] 给 v183 的受管文件账本回填（D3）判区域：开本机库升级时传
/// [kServerStorageAreas] 的受管区域；读备份包内库时留空（不登记账本）。这张表含受管根上
/// 的全部区域，其中有些（词典资源、手动种子、下载保存根等）`d2/layout_server` 会搬；回填只
/// 认账本声明的区域（`managedLedgerAreaIds()`：书 / 有声书 / 视频封面与字幕 / 游戏封面），
/// 这些在 v182 与当前布局里落点相同、`d2/layout_server` 不搬，所以按当前布局判区域是对的
/// （`storage_area_derivation_guard_test` 守着账本区域不是搬迁源或目标）。
StorageRootTable serverV182MigrationRoots(
  String dataDir, {
  ManagedAreaTable? managedAreas,
}) {
  final p.Context ctx = dataDirPathContext(dataDir);
  final Map<StorageRootId, String> roots = <StorageRootId, String>{
    StorageRootId.documents: ctx.join(dataDir, 'documents'),
    StorageRootId.support: ctx.join(dataDir, 'support'),
    StorageRootId.temp: ctx.join(dataDir, 'tmp'),
    StorageRootId.hostData: dataDir,
  };
  roots[StorageRootId.downloads] = ctx.joinAll(<String>[
    roots[ServerV182Area.downloads.root]!,
    ...ServerV182Area.downloads.segments,
  ]);
  return StorageRootTable(roots, managedAreas: managedAreas);
}

/// v182 服务端的旧落点（第 3 批 D2-server 收拢到 app 布局之前）。旧布局只在这里声明一次：
/// v183 宿主步骤 `d2/layout_server`（`server_layout_step.dart`）按它搬，迁移根表
/// [serverV182MigrationRoots] 按它认旧下载根。**不进**登记表 [kServerStorageAreas]：它们是要被
/// 搬走的存量，不是运行期落点（存储页、清理、证据探测都不该认它们）。类目与性质随
/// [successor]（搬到哪）。
enum ServerV182Area implements StorageArea {
  /// 互联基目录 `<data_dir>/interconnect`（`sync-data`、`sync-tls`、指纹表、远程 OCR 任务…）
  /// → support 根本身（子项逐个搬过去）。
  interconnect(
    StorageRootId.hostData,
    'interconnect',
    EngineStorageArea.interconnectSyncData,
    ServerV182Disposition.moveChildren,
  ),

  /// `<support>/dictionaries` → [EngineStorageArea.dictionaryResources]。
  dictionaries(
    StorageRootId.support,
    'dictionaries',
    EngineStorageArea.dictionaryResources,
    ServerV182Disposition.moveChildren,
  ),

  /// `<support>/manual_torrents` → [EngineStorageArea.manualTorrents]。
  manualTorrents(
    StorageRootId.support,
    'manual_torrents',
    EngineStorageArea.manualTorrents,
    ServerV182Disposition.moveChildren,
  ),

  /// `<support>/torrent`（`resume/`、`peer_leases.json`）→ 下载数据根
  /// `<documents>/anime_downloads`（[EngineStorageArea.torrentFastResume] 的上一级）。
  torrent(
    StorageRootId.support,
    'torrent',
    EngineStorageArea.torrentFastResume,
    ServerV182Disposition.moveChildren,
  ),

  /// 下载落盘根 `<documents>/downloads` → [EngineStorageArea.downloadSaveRoot]。
  downloads(
    StorageRootId.documents,
    'downloads',
    EngineStorageArea.downloadSaveRoot,
    ServerV182Disposition.moveChildren,
  ),

  /// `<tmp>/content_hash_cache.json` → [EngineStorageArea.contentHashCache]（重算要把文件读一遍，
  /// 搬过去而不是删）。
  contentHashCache(
    StorageRootId.temp,
    'content_hash_cache.json',
    EngineStorageArea.contentHashCache,
    ServerV182Disposition.moveFile,
  ),

  /// `<tmp>/fushidicts`（缺了重建）：删。
  dictionaryFilterCache(
    StorageRootId.temp,
    'fushidicts',
    EngineStorageArea.dictionaryFilterCache,
    ServerV182Disposition.delete,
  ),

  /// `<tmp>/graphic_sub_tracks`（缺了重抽）：删。
  graphicSubTracks(
    StorageRootId.temp,
    'graphic_sub_tracks',
    EngineStorageArea.graphicSubTracks,
    ServerV182Disposition.delete,
  ),

  /// `<tmp>/screen_ocr`（请求期间的临时工作目录）：删。
  screenOcr(
    StorageRootId.temp,
    'screen_ocr',
    EngineStorageArea.screenOcr,
    ServerV182Disposition.delete,
  );

  const ServerV182Area(
    this.root,
    this.relativePath,
    this.successor,
    this.disposition,
  );

  @override
  final StorageRootId root;
  @override
  final String relativePath;

  /// 现在的落点（类目与性质随它）。
  final EngineStorageArea successor;

  /// 怎么处理旧落点。
  final ServerV182Disposition disposition;

  @override
  String get id => 'v182_$name';
  @override
  List<String> get legacyNames => const <String>[];
  @override
  StorageCategoryId get category => successor.category;
  @override
  StorageLifecycle get lifecycle => successor.lifecycle;
  @override
  StorageEntryDeletability? get deletabilityOverride =>
      successor.deletabilityOverride;
  @override
  bool get countsAsLibraryEvidence => successor.countsAsLibraryEvidence;
  @override
  bool get staysBehindOnDataRootMove => false;
}

/// [ServerV182Area] 的旧落点怎么处理。
enum ServerV182Disposition {
  /// 目录：每个子项改名进新落点目录，挪空后删掉旧目录。
  moveChildren,

  /// 单个文件：改名成新落点。
  moveFile,

  /// 可重建的缓存 / 临时工作目录：删。
  delete,
}

/// [path] 自己的路径形态（盘符 / UNC 判 Windows，否则 POSIX）：备份包里记的源 `data_dir` 可能
/// 来自另一种系统，拼 / 比它的路径不能用本机的 `path` 上下文。
p.Context dataDirPathContext(String path) =>
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) || path.startsWith(r'\\')
    ? p.windows
    : p.posix;
