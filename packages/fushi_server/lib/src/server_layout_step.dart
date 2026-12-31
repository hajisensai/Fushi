/// v183 宿主步骤 `d2/layout_server`：把 v182 服务端的数据目录布局搬到与 app 相同的布局
/// （第 3 批 D2-server，设计 §2.5 H2、§10 Q9「服务端搬到 app 的布局」）。
///
/// 搬什么（全部在 `<data_dir>` 之内，同盘改名，不复制大文件）：
///
/// | v182 落点 | 现在（与 app 同） |
/// |---|---|
/// | `<data_dir>/interconnect/*`（互联基目录：`sync-data`、`sync-tls`、指纹表、远程 OCR 任务…） | `<support>/*`（互联基目录就是 support 根） |
/// | `<support>/dictionaries/*` | `<documents>/dictionaryResources/*` |
/// | `<support>/manual_torrents/*` | `<documents>/manual_torrents/*` |
/// | `<support>/torrent/*`（`resume/`、`peer_leases.json`） | `<documents>/anime_downloads/*` |
/// | `<documents>/downloads/*`（下载落盘根） | `<documents>/anime_downloads/content/*` |
/// | `<support>/local_audio_<n>.db`（及 `-wal` / `-shm`） | `<support>/local_audio/` |
/// | `<tmp>/content_hash_cache.json` | `<cache>/content_hash_cache.json` |
/// | `<tmp>/fushidicts`、`<tmp>/graphic_sub_tracks`、`<tmp>/screen_ocr`（可重建缓存 / 临时工作目录） | 删除 |
///
/// 库里要跟着改的值（[ServerLayoutStep.apply]，与账本同一个事务）：
///
/// - `local_audio_dbs` 偏好里 v182 语义的内部副本（文件名是 `local_audio_<n>.db` 的条目；v182
///   按文件名把它重挂到库目录）改成 `fushi-root://support/local_audio/<文件名>`（引擎
///   `relocateV182LocalAudioCopy`，与 app 同一份规则：support 顶层的副本直接指库目录，别处记的
///   同名副本按 v182 语义重挂）。v183 `d2/*` 库段不碰它们：值与搬文件在本步骤同一个提交点，
///   中途崩溃时源还在、账本没写。
/// - 落在被搬目录里的本地来源根（`media_sources.root_path`：服务端自己的下载来源就在
///   `<documents>/downloads`）改成新位置。根的**定义**是绝对路径（设计 §3.1），根一挪定义
///   就得跟着改；来源里的文件存的是相对来源根 / 下载根的逻辑路径，一个字节不用动。
///
/// 下载下来的文件本身在 v183 `d2/*` 段里已经按 v182 布局的下载根（[serverV182MigrationRoots]）
/// 存成 `fushi-root://downloads/…`，搬目录只换 `downloads` 根的落点。
///
/// 库外跟着改的：内置引擎 resume 文件（`<infohash>.resume`）里记的是**绝对** `save_path`
/// （BUG-3541）。下载落盘根改名后不改写，`ht_load_resume_dir` 恢复的种子就指向搬空的旧目录：
/// 下载列表按新根认种子时它们消失、libtorrent 在旧路径下从零重下。[finish] 搬完目录后用
/// 与 app 数据根迁移同一个 [rebaseFastResumeDirectory] 把落在旧落点里的 `save_path` 改到新
/// 落点（已改过的不在旧落点里，原样跳过，可重入）。
///
/// 外接 qBittorrent 的种子：qBittorrent 自己记着每个种子的绝对保存路径，本步骤够不着（也
/// 不在服务启动前联网改它）。判「旧下载落盘根里有没有归 qBittorrent 的种子」看的是 **v182
/// 留下的记录**，不是本次启动解析出的后端（`torrent.engine: auto` 下 v182 缺内置库时用的是
/// qBittorrent、新版带上内置库就解析成内置引擎，按本次解析会把 qBittorrent 的种子搬走）：
///
/// - 下载任务行 `backend_kind = qbittorrent`、已交给后端（有 infohash）：有文件行时，种子
///   载荷（保存根 + 种子内原始相对路径）还有任何一个在旧根里就算；还没有文件行（下载中）时，
///   保存根在旧根里（或没观察到，v182 的 qBittorrent 任务一律投到旧根）就算。
/// - 远程引擎租约（v182 `<support>/torrent/peer_leases.json`）里没有对应内置引擎 resume
///   （`<support>/torrent/resume/<infohash>.resume`）的种子，**且本服务端的配置可能用过
///   外接 qBittorrent**（`ServerConfig.mayUseExternalQbittorrent`：没显式选内置引擎、配了
///   qB 地址）：这时它可能是经 qBittorrent 加的，落盘位置服务端没记，旧根里还有文件就算。
///
///   租约只记 infohash、不记后端，「有租约、没 resume」本身不证明种子在 qBittorrent 里：
///   摘种失败没撤销的租约、管理员手动挪走 / 删掉的 resume、写 resume 前崩溃，都会留下
///   同样的悬空租约（BUG-6280）。配置里根本不可能用 qB 时，内置引擎就是唯一后端，
///   没有 resume 的租约只是内置引擎里已经不存在的种子的残留记录，不拦（也不在这里删：
///   租约文件归运行期的租约存储管，本步骤只搬它）。
///
/// 有这样的种子、而旧下载落盘根里还有文件时，[prepare] 拒绝搬
/// （[ServerLayoutExternalTorrentClientException]，点名是哪些种子、各凭什么判的），由管理员
/// 先在 qBittorrent 里把这些种子「设置保存位置」到新落点（连文件一起移）；qBittorrent 里
/// 没有的租约是悬空租约，从租约文件里删掉即可。处理完再重启——不静默把正在做种的目录
/// 从 qBittorrent 脚下搬走。
///
/// 崩溃纪律（`host_steps.dart`）：[prepare] 只做冲突检查（目标里已有同名的不同东西就在改库
/// 之前拒绝，宿主中止启动、管理员处理后重启）；[apply] 在账本事务里改值；[finish] 按磁盘
/// 现状搬（每个子项一次改名，已搬的源不在了就跳过），任何时候崩溃下次启动都从剩下的
/// 接着搬——[finish] 对已完成的步骤每次启动都会再调，所以它只看磁盘，不依赖 [prepare] 的
/// 状态。数据目录里的东西搬到一半时任何服务都还没起（宿主步骤在服务之前跑）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart'
    show QbConnectionConfig;
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi_engine/models/audio_source_config.dart'
    show kAudioSourceConfigsPathShape;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show
        LocalAudioLibraryStore,
        kLocalAudioCopyFileName,
        kLocalAudioDbsPathShape,
        relocateV182LocalAudioCopy;
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart'
    show PeerTorrentLease, decodePeerTorrentLeases, kPeerTorrentLeaseFileName;
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;

/// 目标里已有同名的不同东西：不覆盖、不合并成谁也说不清的样子，交给管理员处理。
final class ServerLayoutConflictException implements Exception {
  /// 见字段。
  const ServerLayoutConflictException(this.source, this.target);

  /// 要搬的旧位置。
  final String source;

  /// 已被占用的新位置。
  final String target;

  @override
  String toString() =>
      'ServerLayoutConflictException: cannot move $source to $target: the '
      'target already exists. Merge or remove one of them by hand, then '
      'restart fushi_server (layout step ${V183HostStepId.d2LayoutServer.id}).';
}

/// 旧下载落盘根里还有文件、而 v182 的记录表明其中可能有归外接 qBittorrent 的种子：
/// qBittorrent 记着这些种子的绝对保存路径，搬了它就找不到文件。交给管理员在 qBittorrent 里
/// 移走（或清掉悬空租约）后重启。
final class ServerLayoutExternalTorrentClientException implements Exception {
  /// 见字段。
  const ServerLayoutExternalTorrentClientException(
    this.source,
    this.target, {
    this.jobTorrents = const <String>[],
    this.leaseTorrents = const <String>[],
    this.leaseFile,
  });

  /// v182 的下载落盘根。
  final String source;

  /// 新的下载落盘根。
  final String target;

  /// 下载任务行记着 `backend_kind = qbittorrent`、载荷还在 [source] 里的种子（infohash）。
  final List<String> jobTorrents;

  /// 远程租约里没有内置引擎 resume 的种子（infohash）：要么在 qBittorrent 里，要么是悬空
  /// 租约（摘种失败没撤销、resume 被挪走等）。
  final List<String> leaseTorrents;

  /// v182 的租约文件（[leaseTorrents] 非空时给出，管理员清悬空租约用）。
  final String? leaseFile;

  @override
  String toString() {
    final StringBuffer b = StringBuffer(
      'ServerLayoutExternalTorrentClientException: $source still holds '
      'downloads, and this server is configured with an external qBittorrent '
      '(torrent.engine is not "embedded" and qbittorrent.url is set), which '
      'keeps absolute save paths for its torrents. Moving the directory would '
      'break them.',
    );
    if (jobTorrents.isNotEmpty) {
      b.write(
        ' Download jobs recorded as qBittorrent torrents with files still '
        'there: ${jobTorrents.join(', ')}. In qBittorrent, use "Set location" '
        'to move them (with their files) to $target, or move the files out if '
        'qBittorrent no longer has them.',
      );
    }
    if (leaseTorrents.isNotEmpty) {
      b.write(
        ' Remote-engine leases in $leaseFile with no built-in engine resume '
        'data: ${leaseTorrents.join(', ')}. Those still in qBittorrent: use '
        '"Set location" to move them to $target. Those qBittorrent does not '
        'have are stale leases (left behind by a failed removal or a '
        'removed resume file): delete their entries from $leaseFile.',
      );
    }
    b.write(
      ' Then restart fushi_server (layout step '
      '${V183HostStepId.d2LayoutServer.id}).',
    );
    return b.toString();
  }
}

/// 一项搬迁：把 [source] 目录的每个子项挪进 [target] 目录（[source] 本身挪完删掉）；或者
/// [file] 为 true 时把 [source] 这个文件改名成 [target]。
final class _Move {
  const _Move.children(this.source, this.target) : file = false;
  const _Move.file(this.source, this.target) : file = true;

  final String source;
  final String target;
  final bool file;
}

/// `d2/layout_server` 的实现（见库文档）。
final class ServerLayoutStep extends FileHostStep {
  /// [paths] 是当前（新布局）的数据目录；[db] 是刚升到 v183 的库（[prepare] 只读其中 v182
  /// 留下的下载任务记录，判旧下载落盘根里的种子归哪个后端）；
  /// [externalQbittorrentConfigured] 是 `ServerConfig.mayUseExternalQbittorrent`。
  ServerLayoutStep(
    this.paths,
    FushiDatabase db, {
    required this.externalQbittorrentConfigured,
  }) : _db = db,
       super(V183HostStepId.d2LayoutServer);

  /// 数据目录。
  final ServerPaths paths;

  /// 本服务端的配置可能用过外接 qBittorrent。false 时内置引擎是唯一可能的后端，没有
  /// resume 的远程租约只是悬空租约，不当 qB 的种子（见库文档）。
  final bool externalQbittorrentConfigured;

  final FushiDatabase _db;

  /// [area] 的新落点目录 / 文件（[ServerV182Area.interconnect] 搬进 support 根本身，
  /// [ServerV182Area.torrent] 搬进下载数据根）。
  String _targetOf(ServerV182Area area) => switch (area) {
    ServerV182Area.interconnect => paths.syncData.path,
    ServerV182Area.torrent => paths.torrentResume.parent.path,
    _ => paths.area(area.successor).path,
  };

  /// 目录 / 文件级搬迁（按 [ServerV182Area] 的声明顺序）。本地音频库副本是按文件名挑的一组
  /// 文件，另算（[_localAudioMoves]）。
  List<_Move> get _directoryMoves => <_Move?>[
    for (final ServerV182Area area in ServerV182Area.values)
      switch (area.disposition) {
        ServerV182Disposition.moveChildren => _Move.children(
          paths.area(area).path,
          _targetOf(area),
        ),
        ServerV182Disposition.moveFile => _Move.file(
          paths.area(area).path,
          _targetOf(area),
        ),
        ServerV182Disposition.delete => null,
      },
  ].nonNulls.toList();

  /// 要删的旧缓存 / 临时工作目录。
  List<String> get _v182Caches => <String>[
    for (final ServerV182Area area in ServerV182Area.values)
      if (area.disposition == ServerV182Disposition.delete)
        paths.area(area).path,
  ];

  /// `<support>` 顶层的本地音频库副本（`local_audio_<n>.db` 与 `-wal` / `-shm`）→
  /// `<support>/local_audio/`。
  List<_Move> _localAudioMoves() {
    final Directory support = paths.support;
    if (!support.existsSync()) return const <_Move>[];
    return <_Move>[
      for (final FileSystemEntity e in support.listSync(followLinks: false))
        if (e is File && kLocalAudioCopyFileName.hasMatch(p.basename(e.path)))
          _Move.file(
            e.path,
            p.join(paths.localAudioLibraries.path, p.basename(e.path)),
          ),
    ];
  }

  List<_Move> _allMoves() => <_Move>[..._directoryMoves, ..._localAudioMoves()];

  @override
  Future<void> prepare() async {
    await _checkExternalTorrentClient();
    for (final _Move move in _allMoves()) {
      _checkConflicts(move);
    }
  }

  /// 见 [ServerLayoutExternalTorrentClientException] 与库文档。旧下载落盘根里只剩空目录（管理员
  /// 已在 qBittorrent 里移走了文件）时放行。
  Future<void> _checkExternalTorrentClient() async {
    final Directory source = paths.area(ServerV182Area.downloads);
    if (!source.existsSync()) return;
    final bool holdsFiles = listTreeSync(
      source.path,
    ).any((FileSystemEntity e) => e is! Directory);
    if (!holdsFiles) return;
    final List<String> jobTorrents = await _qbittorrentJobsInOldRoot(
      source.path,
    );
    final List<String> leaseTorrents = externalQbittorrentConfigured
        ? _leasesWithoutResume()
        : const <String>[];
    if (jobTorrents.isEmpty && leaseTorrents.isEmpty) return;
    throw ServerLayoutExternalTorrentClientException(
      source.path,
      paths.downloads.path,
      jobTorrents: jobTorrents,
      leaseTorrents: leaseTorrents,
      leaseFile: leaseTorrents.isEmpty ? null : _v182LeaseFile.path,
    );
  }

  File get _v182LeaseFile => File(
    p.join(paths.area(ServerV182Area.torrent).path, kPeerTorrentLeaseFileName),
  );

  /// v182 的下载任务行里记着交给外接 qBittorrent、载荷落在旧下载落盘根 [oldRoot]（已知其中
  /// 还有文件）里的种子（infohash；判据见库文档）。任务行的 `backend_kind` 是加种子时记下的
  /// 实际后端，本身就是归属证据，与配置无关。逻辑路径按 **v182 布局**的根表与库里（还没被
  /// [apply] 改写的）来源根解析成 v182 时的绝对路径。
  Future<List<String>> _qbittorrentJobsInOldRoot(String oldRoot) async {
    final List<String> held = <String>[];
    final StoredPathMapper v182 = buildStoredPathMapper(
      serverV182MigrationRoots(paths.dataDir),
      await readDatabaseDefinedRoots(_db),
    );
    bool inOldRoot(String path) =>
        p.equals(oldRoot, path) || p.isWithin(oldRoot, path);
    for (final VideoDownloadJobRow job in await _db.getVideoDownloadJobs()) {
      if (job.backendKind != QbConnectionConfig.backendQbittorrent) continue;
      final String? hash = job.torrentHash;
      if (hash == null) continue;
      final StoredPath? observed = job.observedSavePath;
      final String saveRoot =
          (observed == null ? null : v182.tryResolve(observed)) ?? oldRoot;
      final List<VideoDownloadJobFileRow> files = await _db
          .getVideoDownloadJobFiles(job.jobId);
      final bool holds = files.isEmpty
          ? inOldRoot(saveRoot)
          : files.any((VideoDownloadJobFileRow file) {
              final String payload = p.joinAll(<String>[
                saveRoot,
                ...file.originalRelativePath.split(RegExp(r'[\\/]')),
              ]);
              return inOldRoot(payload) &&
                  FileSystemEntity.typeSync(payload, followLinks: false) !=
                      FileSystemEntityType.notFound;
            });
      if (holds) held.add(hash);
    }
    return held;
  }

  /// v182 远程租约里没有对应内置引擎 resume 的种子（infohash）。只在配置可能用过外接
  /// qBittorrent 时有意义：那时它们可能在 qBittorrent 里，也可能是悬空租约，服务端分不清。
  List<String> _leasesWithoutResume() {
    final File leases = _v182LeaseFile;
    if (!leases.existsSync()) return const <String>[];
    final Object? decoded;
    try {
      decoded = jsonDecode(leases.readAsStringSync());
    } on FormatException {
      // v182 读到坏租约文件时同样当作没有租约（挪开留证、从空集开始）。
      return const <String>[];
    }
    final String resumeDir = p.join(leases.parent.path, 'resume');
    return <String>[
      for (final PeerTorrentLease lease in decodePeerTorrentLeases(decoded))
        if (!File(p.join(resumeDir, '${lease.hash}.resume')).existsSync())
          lease.hash,
    ];
  }

  /// [path] 落在某个被搬目录里时，它在新落点的位置；否则 null。
  String? _relocated(String path) {
    for (final _Move move in _directoryMoves) {
      if (move.file) continue;
      if (!p.equals(move.source, path) && !p.isWithin(move.source, path)) {
        continue;
      }
      return p.normalize(
        p.join(move.target, p.relative(path, from: move.source)),
      );
    }
    return null;
  }

  /// [move] 会不会撞上目标里已有的东西（同名目录两边都是目录时往下比）。
  void _checkConflicts(_Move move) {
    if (move.file) {
      if (File(move.source).existsSync() &&
          FileSystemEntity.typeSync(move.target, followLinks: false) !=
              FileSystemEntityType.notFound) {
        throw ServerLayoutConflictException(move.source, move.target);
      }
      return;
    }
    final Directory source = Directory(move.source);
    if (!source.existsSync()) return;
    for (final FileSystemEntity child in source.listSync(followLinks: false)) {
      final String target = p.join(move.target, p.basename(child.path));
      final FileSystemEntityType existing = FileSystemEntity.typeSync(
        target,
        followLinks: false,
      );
      if (existing == FileSystemEntityType.notFound) continue;
      if (child is Directory && existing == FileSystemEntityType.directory) {
        _checkConflicts(_Move.children(child.path, target));
        continue;
      }
      throw ServerLayoutConflictException(child.path, target);
    }
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    final ({int rewritten, int undecodable}) localAudio =
        await _rewriteLocalAudioEntries(db);
    final List<Map<String, Object?>> sources = await _rewriteSourceRoots(db);
    return <String, Object?>{
      'moves': <Map<String, String>>[
        for (final _Move m in _directoryMoves)
          <String, String>{'from': m.source, 'to': m.target},
        <String, String>{
          'from': 'support/local_audio_<n>.db',
          'to': paths.localAudioLibraries.path,
        },
      ],
      'localAudioEntriesRewritten': localAudio.rewritten,
      // 解不开的登记行原样留着，只留计数（设计 §2.2）。
      'localAudioEntriesUndecodable': localAudio.undecodable,
      'sourceRootsRewritten': sources,
    };
  }

  /// `local_audio_dbs` 与 `audio_source_configs` 里 v182 的内部副本 → 新库目录下的逻辑路径（v182 → v183 唯一一份规则
  /// [relocateV182LocalAudioCopy]，与 app 的布局步骤同一份）：support 顶层的副本直接指库
  /// 目录；别处记的同名副本——v182 服务端不论记的绝对前缀是什么都按文件名在库目录里找它，
  /// 所以 [hasCopy] 恒真。两张偏好表都改。返回改了几行、几行解不开（[rewritePathPrefTables]）。
  Future<({int rewritten, int undecodable})> _rewriteLocalAudioEntries(
    FushiDatabase db,
  ) async {
    final PathElementMapper elements = MappingStoredPathElements(
      (StoredPath stored) => relocateV182LocalAudioCopy(
        stored,
        hasCopy: (String _) => true,
        existsInPlace: (StoredPath _) => false,
      ),
    );
    return rewritePathPrefTables(
      db,
      const <String, PathValueShape>{
        LocalAudioLibraryStore.entriesPrefKey: kLocalAudioDbsPathShape,
        LocalAudioReferenceKeys.sources: kAudioSourceConfigsPathShape,
      },
      elementsFor: (PathValueShape _) => elements,
      live: true,
    );
  }

  /// 落在被搬目录里的本地来源根改到新位置。返回改了哪些（id、旧、新）。
  Future<List<Map<String, Object?>>> _rewriteSourceRoots(
    FushiDatabase db,
  ) async {
    final List<Map<String, Object?>> changed = <Map<String, Object?>>[];
    for (final MediaSourceRow row in await db.getAllMediaSources()) {
      if (row.transport != 'local' || row.rootPath.isEmpty) continue;
      final String? moved = _relocated(row.rootPath);
      if (moved == null) continue;
      await db.relocateMediaSourceRoot(row.id, moved);
      changed.add(<String, Object?>{
        'id': row.id,
        'from': row.rootPath,
        'to': moved,
      });
    }
    return changed;
  }

  @override
  Future<void> finish() async {
    for (final _Move move in _allMoves()) {
      if (move.file) {
        await _moveFile(move.source, move.target);
      } else {
        await _moveChildren(Directory(move.source), move.target);
      }
    }
    // resume 已在新落点（上面刚搬过来，或上次启动就搬好了）：落在旧落点里的 save_path 改到
    // 新落点。改过的不再落在旧落点里，重跑原样跳过；搬到一半崩溃时下次启动先补完搬迁再改。
    await rebaseFastResumeDirectory(
      paths.torrentResume.path,
      (String savePath) => _relocated(savePath) ?? savePath,
    );
    for (final String cache in _v182Caches) {
      final FileSystemEntityType type = FileSystemEntity.typeSync(
        cache,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) continue;
      await (type == FileSystemEntityType.directory
              ? Directory(cache)
              : File(cache))
          .delete(recursive: true);
    }
  }

  static Future<void> _moveFile(String source, String target) async {
    final File file = File(source);
    if (!file.existsSync()) return;
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ServerLayoutConflictException(source, target);
    }
    await Directory(p.dirname(target)).create(recursive: true);
    await _rename(file, target);
  }

  /// 把 [source] 的每个子项挪进 [target]（同名目录两边都在时往下合并），挪空后删掉 [source]。
  static Future<void> _moveChildren(Directory source, String target) async {
    if (!source.existsSync()) return;
    await Directory(target).create(recursive: true);
    for (final FileSystemEntity child in source.listSync(followLinks: false)) {
      final String to = p.join(target, p.basename(child.path));
      final FileSystemEntityType existing = FileSystemEntity.typeSync(
        to,
        followLinks: false,
      );
      if (existing == FileSystemEntityType.notFound) {
        await _rename(child, to);
      } else if (child is Directory &&
          existing == FileSystemEntityType.directory) {
        await _moveChildren(child, to);
      } else {
        throw ServerLayoutConflictException(child.path, to);
      }
    }
    await source.delete();
  }

  /// 同盘改名。改不动（典型：旧目录是单独挂载的卷，跨文件系统不能改名）时报出两边路径与
  /// 原因、中止启动，由管理员把挂载点换到新位置后重启——不退回「复制再删」：大目录复制要
  /// 双倍空间、半途崩溃会留下两份，且挂载点本身也删不掉。
  static Future<void> _rename(FileSystemEntity entity, String target) async {
    try {
      await entity.rename(target);
    } on FileSystemException catch (e) {
      throw ServerLayoutMoveException(entity.path, target, e);
    }
  }
}

/// 旧落点改名到新落点失败（见 [ServerLayoutStep] 的 `_rename`）。
final class ServerLayoutMoveException implements Exception {
  /// 见字段。
  const ServerLayoutMoveException(this.source, this.target, this.cause);

  /// 要搬的旧位置。
  final String source;

  /// 新位置。
  final String target;

  /// 改名失败的原因（原样）。
  final FileSystemException cause;

  @override
  String toString() =>
      'ServerLayoutMoveException: cannot move $source to $target ($cause). '
      'If the old directory is a separately mounted volume, mount it at the '
      'new location instead, then restart fushi_server (layout step '
      '${V183HostStepId.d2LayoutServer.id}).';
}
