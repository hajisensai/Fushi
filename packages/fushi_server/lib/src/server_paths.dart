/// 服务端数据根布局：`<data_dir>/documents` / `support` / `tmp` / `sync-data`。
///
/// 与 app 的三个根一一对应（`AppPaths` documents / support / temp）。子目录登记在
/// 受管存储区域上（fushi_engine `storage_area.dart`）：两个宿主落点相同的
/// [EngineStorageArea]、落点不同的 [HostSubsystemArea]（本文件的 [kServerHostAreas] 给
/// 服务端的落点）+ 服务端独有的 [ServerStorageArea]，合成 [kServerStorageAreas]。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show scratchRootDirectory;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show kInterconnectSyncDataDirName, kInterconnectVideoFingerprintsFileName;
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart'
    show kInterconnectTlsDirName;
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:path/path.dart' as p;

/// 服务端数据目录下单实例锁文件的名字（`ServerDataLock`，[ServerStorageArea.dataLock]）。
const String kServerLockFileName = 'fushi_server.lock';

/// 数据目录下存放 admin API 生成的备份的子目录（[ServerStorageArea.backups]）。
const String kServerBackupDirName = 'backups';

/// 服务端独有的区域：app 没有对应的子系统，或者 app 把同样的东西放在数据库 / 偏好里而
/// 不是磁盘目录（逐项写在各自的注释里）。两个宿主都有的在引擎：落点相同的是
/// [EngineStorageArea]，落点不同的是 [HostSubsystemArea]（服务端的落点见
/// [kServerHostAreas]）。布局冻结：这些路径是现网服务端 `data_dir` 的磁盘布局，改名 /
/// 换根要带搬迁（发版前那一次迁移）。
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

  /// 互联 host 的基目录（`FushiSyncServer` 在里面拼 `sync-data`，TLS 身份、视频指纹表、
  /// 远程 OCR 任务也落在它下面）。app 当 host 时基目录就是 support 根本身，没有这一层。
  interconnect(
    id: 'interconnect',
    root: StorageRootId.hostData,
    relativePath: 'interconnect',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    ensuredAtStartup: true,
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

/// 两个宿主都有、落点不同的区域在**服务端**上落在哪（声明在引擎的 [HostSubsystemArea]，
/// 这里只给落点；app 的落点见 fushi `app_storage_areas.dart`）。
final HostStorageLayout kServerHostAreas = HostStorageLayout(
  (HostSubsystemArea area) => switch (area) {
    HostSubsystemArea.interconnectSyncData => const StoragePlacement(
      StorageRootId.hostData,
      'interconnect/$kInterconnectSyncDataDirName',
    ),
    HostSubsystemArea.mangaOcrJobs => const StoragePlacement(
      StorageRootId.hostData,
      'interconnect/manga_ocr_jobs',
    ),
    HostSubsystemArea.manualTorrents => const StoragePlacement(
      StorageRootId.support,
      'manual_torrents',
    ),
    HostSubsystemArea.dictionaryResources => const StoragePlacement(
      StorageRootId.support,
      'dictionaries',
    ),
    HostSubsystemArea.dictionaryFilterCache => const StoragePlacement(
      StorageRootId.temp,
      'fushidicts',
    ),
    HostSubsystemArea.interconnectTlsIdentity => const StoragePlacement(
      StorageRootId.hostData,
      'interconnect/$kInterconnectTlsDirName',
    ),
    HostSubsystemArea.videoFingerprints => const StoragePlacement(
      StorageRootId.hostData,
      'interconnect/$kInterconnectVideoFingerprintsFileName',
    ),
    HostSubsystemArea.screenOcr => const StoragePlacement(
      StorageRootId.temp,
      'screen_ocr',
    ),
    HostSubsystemArea.graphicSubTracks => const StoragePlacement(
      StorageRootId.temp,
      'graphic_sub_tracks',
    ),
    HostSubsystemArea.contentHashCache => const StoragePlacement(
      StorageRootId.temp,
      'content_hash_cache.json',
    ),
    HostSubsystemArea.downloadSaveRoot => const StoragePlacement(
      StorageRootId.documents,
      'downloads',
    ),
    HostSubsystemArea.torrentFastResume => const StoragePlacement(
      StorageRootId.support,
      'torrent/resume',
    ),
  },
);

/// 服务端进程的区域登记表（引擎区域 + 两个宿主共有的区域在服务端上的落点 + 服务端区域）。
final StorageAreaRegistry kServerStorageAreas =
    StorageAreaRegistry(<StorageArea>[
      ...EngineStorageArea.values,
      ...kServerHostAreas.areas,
      ...ServerStorageArea.values,
    ]);

class ServerPaths extends EnginePaths {
  ServerPaths(this.dataDir);

  final String dataDir;

  Directory get documents => Directory(p.join(dataDir, 'documents'));
  Directory get support => Directory(p.join(dataDir, 'support'));
  Directory get temp => Directory(p.join(dataDir, 'tmp'));

  /// [area] 的绝对路径（同步解析：服务端的根都由 [dataDir] 直接给出）。
  Directory area(StorageArea area) =>
      Directory(area.pathUnder(_root(area.root).path));

  /// 两个宿主都有的子系统区域 [area] 在服务端上的绝对路径。
  Directory hostArea(HostSubsystemArea area) =>
      this.area(kServerHostAreas[area]);

  Directory _root(StorageRootId root) => switch (root) {
    StorageRootId.documents => documents,
    StorageRootId.support => support,
    StorageRootId.temp => temp,
    StorageRootId.scratch => scratchRootDirectory(),
    StorageRootId.hostData => Directory(dataDir),
    StorageRootId.platformSupport ||
    StorageRootId.appCache ||
    StorageRootId.userExports => throw StateError(
      'storage root ${root.name} is not available on the headless server',
    ),
  };

  /// 互联 host 的基目录（`FushiSyncServer` 内部再拼 `sync-data`，配对 / TLS 身份也在这里）。
  Directory get syncData => area(ServerStorageArea.interconnect);

  /// 互联 WebDAV 下的同步根 `<syncData>/sync-data/fushi-data`：`FushiSyncServer` 的数据目录
  /// （[HostSubsystemArea.interconnectSyncData]）下的 [kSyncRootFolderName]。设备备份收件箱
  /// （`DeviceBackupInbox`）就在它下面。
  String get interconnectSyncRoot => p.join(
    hostArea(HostSubsystemArea.interconnectSyncData).path,
    kSyncRootFolderName,
  );

  /// 远程 OCR 作业的上传页图（TTL 自清理）。
  Directory get mangaOcrJobs => hostArea(HostSubsystemArea.mangaOcrJobs);

  /// 通用任务（ASR 等）的输入/产物。
  Directory get hostJobs => area(EngineStorageArea.hostJobs);

  /// 词典资源根（第 0 期不装词典引擎，但 host 服务需要一个目录做包导入落点）。
  Directory get dictionaryResources =>
      hostArea(HostSubsystemArea.dictionaryResources);

  Directory get logs => area(ServerStorageArea.logs);

  /// 已配对设备经互联「配置文件」端点推来寄存的配置方案（见 `ServerProfileHub`）。
  Directory get interconnectProfiles =>
      area(ServerStorageArea.interconnectProfiles);

  /// 内置 torrent 引擎的 fastResume 目录（与 app 的 `<support>/torrent/resume` 同义）。
  Directory get torrentResume => hostArea(HostSubsystemArea.torrentFastResume);

  Future<void> ensureLayout() async {
    for (final Directory d in <Directory>[
      documents,
      support,
      temp,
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
