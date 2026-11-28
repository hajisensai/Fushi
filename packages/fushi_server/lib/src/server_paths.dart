/// 服务端数据根布局：`<data_dir>/documents` / `support` / `tmp` / `sync-data`。
///
/// 与 app 的三个根一一对应（`AppPaths` documents / support / temp）。子目录登记在
/// 受管存储区域上（fushi_engine `storage_area.dart`）：两个宿主落点相同的
/// [EngineStorageArea]、落点不同的 [HostSubsystemArea]（本文件的 [kServerHostAreas] 给
/// 服务端的落点）+ 服务端独有的 [ServerStorageArea]，合成 [kServerStorageAreas]。
library;

import 'dart:io';

import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show kInterconnectSyncDataDirName;
import 'package:path/path.dart' as p;

/// 服务端独有的区域。两个宿主都有的在引擎：落点相同的是 [EngineStorageArea]，落点不同的
/// 是 [HostSubsystemArea]（服务端的落点见 [kServerHostAreas]）。布局冻结：这些路径是现网
/// 服务端 `data_dir` 的磁盘布局，改名 / 换根要带搬迁（发版前那一次迁移）。
enum ServerStorageArea implements StorageArea {
  /// 互联 host 的基目录（`FushiSyncServer` 在里面拼 `sync-data`，TLS 身份、远程 OCR
  /// 任务也落在它下面）。
  interconnect(
    id: 'interconnect',
    root: StorageRootId.hostData,
    relativePath: 'interconnect',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    ensuredAtStartup: true,
  ),

  /// 服务端日志。
  logs(
    id: 'logs',
    root: StorageRootId.hostData,
    relativePath: 'logs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
    ensuredAtStartup: true,
  ),

  /// 已配对设备经互联「配置文件」端点推来寄存的配置方案（见 `ServerProfileHub`）。
  interconnectProfiles(
    id: 'interconnect_profiles',
    root: StorageRootId.support,
    relativePath: 'interconnect_profiles',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 内置 torrent 引擎的 fastResume 目录。
  torrentResume(
    id: 'torrent_resume',
    root: StorageRootId.support,
    relativePath: 'torrent/resume',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.control,
  ),

  /// 下载主机的落盘根 `<documents>/downloads`。
  downloads(
    id: 'downloads',
    root: StorageRootId.documents,
    relativePath: 'downloads',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 管理端上传的配额账本 `<support>/upload_ledger.json`（单个状态文件）。
  uploadLedger(
    id: 'upload_ledger',
    root: StorageRootId.support,
    relativePath: 'upload_ledger.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 媒体服务器（Plex…）的登录凭据 `<support>/media_server`。
  mediaServerCredentials(
    id: 'media_server_credentials',
    root: StorageRootId.support,
    relativePath: 'media_server',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 命令行自己的状态 `<support>/cli`（上一次字幕搜索结果等）。
  cliState(
    id: 'cli_state',
    root: StorageRootId.support,
    relativePath: 'cli',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 本机作为互联客户端时记下的对端凭据 `<support>/interconnect_client`。
  interconnectClient(
    id: 'interconnect_client',
    root: StorageRootId.support,
    relativePath: 'interconnect_client',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 截屏识字的工作目录 `<tmp>/screen_ocr`。
  screenOcr(
    id: 'screen_ocr',
    root: StorageRootId.temp,
    relativePath: 'screen_ocr',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 图形字幕轨导出的缓存 `<tmp>/graphic_sub_tracks`。
  graphicSubTracks(
    id: 'graphic_sub_tracks',
    root: StorageRootId.temp,
    relativePath: 'graphic_sub_tracks',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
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

  Directory _root(StorageRootId root) => switch (root) {
    StorageRootId.documents => documents,
    StorageRootId.support => support,
    StorageRootId.temp => temp,
    StorageRootId.hostData => Directory(dataDir),
    StorageRootId.platformSupport ||
    StorageRootId.appCache ||
    StorageRootId.userExports => throw StateError(
      'storage root ${root.name} is not available on the headless server',
    ),
  };

  /// 互联 host 的基目录（`FushiSyncServer` 内部再拼 `sync-data`，配对 / TLS 身份也在这里）。
  Directory get syncData => area(ServerStorageArea.interconnect);

  /// 远程 OCR 作业的上传页图（TTL 自清理）。
  Directory get mangaOcrJobs =>
      area(kServerHostAreas[HostSubsystemArea.mangaOcrJobs]);

  /// 通用任务（ASR 等）的输入/产物。
  Directory get hostJobs => area(EngineStorageArea.hostJobs);

  /// 词典资源根（第 0 期不装词典引擎，但 host 服务需要一个目录做包导入落点）。
  Directory get dictionaryResources =>
      area(kServerHostAreas[HostSubsystemArea.dictionaryResources]);

  Directory get logs => area(ServerStorageArea.logs);

  /// 已配对设备经互联「配置文件」端点推来寄存的配置方案（见 `ServerProfileHub`）。
  Directory get interconnectProfiles =>
      area(ServerStorageArea.interconnectProfiles);

  /// 内置 torrent 引擎的 fastResume 目录（与 app 的 `<support>/torrent/resume` 同义）。
  Directory get torrentResume => area(ServerStorageArea.torrentResume);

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
