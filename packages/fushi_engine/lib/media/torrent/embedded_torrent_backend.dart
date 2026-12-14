import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show scratchSessionDirectory;
import 'package:fushi_engine/media/torrent/download_save_root.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_task_display.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_torrent/fushi_torrent.dart';

/// [TorrentBackend] 的内置 libtorrent 实现（阶段1b：Windows 先行）。
///
/// 映射约定：
/// - 分类 = `<活动下载根>/<category>/` 子目录：add 落到活动根的分类目录，
///   listTorrents 按 [TorrentSaveRoots.ownsCategoryPath] 认**所有**根（活动 +
///   历史）—— 目录即真相，不另建分类账本。TODO-1961：用户改下载目录后，旧任务
///   的 savePath 仍指着旧根，只认单根会让它们整批从下载页消失。
/// - [addTorrent] 只接受 magnet 链接与本地 .torrent 文件路径；
///   http(s) .torrent URL 是外接 qb 的能力，内置引擎的选种链路
///   （Nyaa）本来就产 magnet，不为不存在的调用方加下载器。
/// - firstLastPiecePrio：libtorrent 无 add 期开关（元数据未就绪无从提优），
///   记入 [_pendingFirstLast]，在每次 [listTorrents] 轮询时补应用 ——
///   上层服务本就以 20s tick 轮询，无需额外定时器。
/// - close 只关本后端持有的 session；引擎（DLL）进程级共享不关。
class EmbeddedTorrentBackend implements TorrentBackend {
  EmbeddedTorrentBackend({
    required EmbeddedTorrentSession session,
    required TorrentSaveRoots saveRoots,
    bool closesSession = true,
    EmbeddedPauseControl? pauseControl,
    void Function()? beginNetworkWake,
    void Function()? endNetworkWake,
    void Function()? reconcileNetworkDiscovery,
    Directory? metainfoTempDirectory,
    TrackerSubscriptionService? trackerSubscriptionService,
    bool autoAddTrackerSubscription = false,
    String trackerSubscriptionUrl = '',
    List<String> Function()? extraTrackers,
  }) : _session = session,
       _saveRoots = saveRoots,
       _closesSession = closesSession,
       _pauseControl = pauseControl,
       _beginNetworkWake = beginNetworkWake,
       _endNetworkWake = endNetworkWake,
       _reconcileNetworkDiscovery = reconcileNetworkDiscovery,
       _metainfoTempDirectory = metainfoTempDirectory,
       _trackerSubscriptionService = trackerSubscriptionService,
       _autoAddTrackerSubscription = autoAddTrackerSubscription,
       _trackerSubscriptionUrl = trackerSubscriptionUrl,
       _extraTrackers = extraTrackers;

  final EmbeddedTorrentSession _session;

  /// TODO-2481：宿主注入的暂停控制通道；null = standalone（自持 session），
  /// 退化为直接调 session + 自持暂停集合（backend 与 session 同寿命）。
  final EmbeddedPauseControl? _pauseControl;

  /// standalone 形态下自持的「已知暂停」集合（infohash 小写）。
  final Set<String> _localPaused = <String>{};

  /// 宿主级网络发现协议的临时唤醒通道。standalone 后端不注入，沿用其
  /// session 自己的配置；共享宿主视图在同步 add 前持有 wake，避免新任务
  /// 尚未进入 session 时被空闲裁决关掉 DHT/LSD/端口映射。
  final void Function()? _beginNetworkWake;
  final void Function()? _endNetworkWake;

  /// 任务移除后让宿主按剩余 torrent 立即重算发现协议状态。
  final void Function()? _reconcileNetworkDiscovery;

  /// 活动根 + 历史根。写入只用活动根，列表认全部（见类注释）。
  final TorrentSaveRoots _saveRoots;

  /// close() 是否真的销毁底层 session。standalone/测试用途持有自己的
  /// session → true；app 侧 [EmbeddedTorrentHost] 派发的短命适配器共享
  /// 常驻 session → false（每 tick 建/关适配器不能连累会话）。
  final bool _closesSession;

  final Directory? _metainfoTempDirectory;
  final TrackerSubscriptionService? _trackerSubscriptionService;
  final bool _autoAddTrackerSubscription;
  final String _trackerSubscriptionUrl;

  /// BUG-2950：宿主级附加 tracker 的读取口（[EmbeddedTorrentHost.setExtraTrackers]
  /// 下发的 plain 字符串，fake-ip DNS 下是 DoH 解析出的真实 IP tracker）。
  /// 每次 add 现读，适配器建好之后宿主再更新也能生效；null = 无附加 tracker。
  final List<String> Function()? _extraTrackers;

  /// 已添加但 firstLastPiecePrio 尚未应用成功（等元数据）的种子。
  final Set<String> _pendingFirstLast = <String>{};

  /// 就绪测试 = 引擎版本串（如 `libtorrent 2.0.11.0`）；session 已关 = 失败。
  @override
  Future<TorrentProbeOutcome> probeConnection() async {
    if (_session.isClosed) {
      return const TorrentProbeOutcome.failed('the torrent session is closed');
    }
    final String version = _session.engine.libtorrentVersion();
    return version.isEmpty
        ? const TorrentProbeOutcome.failed()
        : TorrentProbeOutcome.ok('libtorrent $version');
  }

  /// 分类目录建好即可用（永远建在**活动**根下）。
  @override
  Future<bool> prepareCategory(String category) async {
    try {
      await Directory(_categoryPath(category)).create(recursive: true);
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async =>
      await addTorrentReturningId(
        magnetOrUrl,
        category: category,
        savePath: savePath,
        sequential: sequential,
        firstLastPiecePrio: firstLastPiecePrio,
      ) !=
      null;

  /// [addTorrent] 的形态之一：成功返回新种子的 infohash，失败返回 null。
  ///
  /// BUG-3577：工作 isolate 里的视图没有订阅服务（拉订阅要用 app 装配的代理感知
  /// http client，带不过 isolate 边界），UI isolate 的代理拿这个 id 在 add
  /// 之后补订阅 tracker——与本类自持订阅服务时的先 add 后拉订阅同序。
  Future<String?> addTorrentReturningId(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    // 显式落点优先（受管视频任务直落目标来源的暂存目录，BUG-2755）；
    // 没给才回退活动根下的分类目录。
    final String? targetPath = await _prepareSavePath(category, savePath);
    if (targetPath == null) return null;
    final bool isMagnet = magnetOrUrl.startsWith('magnet:');
    final bool isLocalTorrentFile =
        magnetOrUrl.toLowerCase().endsWith('.torrent') &&
        !magnetOrUrl.contains('://');
    if (!isMagnet && !isLocalTorrentFile) {
      // http(s) .torrent URL：内置引擎不支持（见类注释）。
      return null;
    }

    final FtAddResult result;
    // prepareCategory 是本方法最后一个 await。wake 到 native add 之间必须
    // 保持同步，否则并发 add 可能在任务真正进入 session 前提前收回发现协议。
    _beginNetworkWake?.call();
    try {
      result = isMagnet
          ? _session.addMagnet(
              magnetOrUrl,
              savePath: targetPath,
              sequential: sequential,
            )
          : _session.addTorrentFile(
              magnetOrUrl,
              savePath: targetPath,
              sequential: sequential,
            );
    } finally {
      _endNetworkWake?.call();
    }
    final String? id = result.id;
    if (!result.ok || id == null) return null;
    final List<String> trackers = await _trackersForNewTorrent();
    if (trackers.isNotEmpty) {
      _session.addTrackers(id, trackers);
    }
    if (firstLastPiecePrio) {
      // 立即试一次（.torrent 文件路径元数据现成）；不成留待轮询补。
      if (_session.applyFirstLastPriority(id) != 1) {
        _pendingFirstLast.add(id);
      }
    }
    return id;
  }

  /// 解析并建好本次添加的保存目录；失败返回 null（与 [prepareCategory] 同契约）。
  Future<String?> _prepareSavePath(String category, String? savePath) async {
    final String? explicit = savePath?.trim();
    if (explicit == null || explicit.isEmpty) {
      return await prepareCategory(category) ? _categoryPath(category) : null;
    }
    try {
      await Directory(explicit).create(recursive: true);
      return explicit;
    } on Object {
      return null;
    }
  }

  /// 新任务 add 后要追加的 tracker：订阅列表 + 宿主级附加 tracker（去重）。
  Future<List<String>> _trackersForNewTorrent() async {
    final List<String> subscribed = await _subscriptionTrackers();
    final List<String> extra = _extraTrackers?.call() ?? const <String>[];
    if (extra.isEmpty) return subscribed;
    return <String>{...subscribed, ...extra}.toList(growable: false);
  }

  Future<List<String>> _subscriptionTrackers() async {
    final TrackerSubscriptionService? service = _trackerSubscriptionService;
    if (!_autoAddTrackerSubscription ||
        service == null ||
        _trackerSubscriptionUrl.trim().isEmpty) {
      return const <String>[];
    }
    try {
      return await service.fetch(_trackerSubscriptionUrl);
    } on Object {
      return const <String>[];
    }
  }

  @override
  Future<TorrentTrackerAddResult> addTrackers(
    String torrentId,
    Iterable<String> trackerUrls,
  ) async => trackerAddResultOf(_session.addTrackers(torrentId, trackerUrls));

  @override
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async =>
      await addTorrentMetainfoReturningId(
        payload,
        category: category,
        savePath: savePath,
        sequential: sequential,
        firstLastPiecePrio: firstLastPiecePrio,
      ) !=
      null;

  /// [addTorrentMetainfo] 的返回 infohash 形态（理由见 [addTorrentReturningId]）。
  Future<String?> addTorrentMetainfoReturningId(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    Directory? temporaryDirectory;
    try {
      final Directory root =
          _metainfoTempDirectory ?? scratchSessionDirectory();
      await root.create(recursive: true);
      temporaryDirectory = await root.createTemp('fushi-metainfo-');
      final String fileName = _safeMetainfoFileName(payload.fileName);
      final File file = File(
        '${temporaryDirectory.path}${Platform.pathSeparator}$fileName',
      );
      await file.writeAsBytes(payload.bytes, flush: true);
      return await addTorrentReturningId(
        file.path,
        category: category,
        savePath: savePath,
        sequential: sequential,
        firstLastPiecePrio: firstLastPiecePrio,
      );
    } on FileSystemException {
      return null;
    } finally {
      if (temporaryDirectory != null) {
        try {
          await temporaryDirectory.delete(recursive: true);
        } on FileSystemException {
          // Best-effort cleanup. The OS temp directory remains the boundary.
        }
      }
    }
  }

  @override
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) async =>
      await addTorrentMetainfoPausedReturningId(
        payload,
        category: category,
        savePath: savePath,
      ) !=
      null;

  /// [addTorrentMetainfoPaused] 的返回 infohash 形态（理由见
  /// [addTorrentReturningId]）。
  Future<String?> addTorrentMetainfoPausedReturningId(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) async {
    if (!_pauseControlAvailable) return null;
    Directory? temporaryDirectory;
    String? addedTorrentId;
    try {
      final Directory root =
          _metainfoTempDirectory ?? scratchSessionDirectory();
      await root.create(recursive: true);
      temporaryDirectory = await root.createTemp('fushi-metainfo-');
      final String fileName = _safeMetainfoFileName(payload.fileName);
      final File file = File(
        '${temporaryDirectory.path}${Platform.pathSeparator}$fileName',
      );
      await file.writeAsBytes(payload.bytes, flush: true);
      final String? targetPath = await _prepareSavePath(category, savePath);
      if (targetPath == null) return null;
      _beginNetworkWake?.call();
      final FtAddResult result;
      try {
        result = _session.addTorrentFile(file.path, savePath: targetPath);
        if (!result.ok || result.id == null) return null;
        final bool paused =
            _pauseControl?.pause(result.id!) ??
            _session.pauseTorrent(result.id!, pause: true);
        if (!paused) {
          _session.removeTorrent(result.id!, deleteFiles: false);
          return null;
        }
        addedTorrentId = result.id!;
        _localPaused.add(addedTorrentId.toLowerCase());
      } finally {
        _endNetworkWake?.call();
      }
      final List<String> trackers = await _trackersForNewTorrent();
      if (trackers.isNotEmpty) {
        _session.addTrackers(addedTorrentId, trackers);
      }
      return addedTorrentId;
    } on FileSystemException {
      return null;
    } finally {
      if (temporaryDirectory != null) {
        try {
          await temporaryDirectory.delete(recursive: true);
        } on FileSystemException {
          // Best-effort cleanup. The OS temp directory remains the boundary.
        }
      }
    }
  }

  /// session 已关 / native 读取失败按 [TorrentBackend.listTorrents] 的契约抛
  /// [TorrentBackendUnreachable]，不折叠成空列表（[EmbeddedTorrentSession.tryListTorrents]）。
  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async {
    final List<FtTorrentStatus>? listed = _session.tryListTorrents();
    if (listed == null) {
      throw TorrentBackendUnreachable(
        _session.isClosed
            ? 'the torrent session is closed'
            : 'the torrent session could not list its torrents',
      );
    }
    _applyPendingFirstLast();
    return listed
        .where(
          (FtTorrentStatus t) =>
              torrentHashSelected(hashes, t.id) &&
              (category == null ||
                  _saveRoots.ownsCategoryPath(t.savePath, category)),
        )
        .map(_toSnapshot)
        .toList(growable: false);
  }

  /// 列的就是引擎本身：列表里没有即确证不在。
  @override
  Future<TorrentPresence> torrentPresence(String torrentId) =>
      torrentPresenceFromList(this, torrentId);

  /// session 已关按 [TorrentBackend.listFiles] 的契约抛 [TorrentBackendUnreachable]；
  /// session 开着而 native 答不出文件表（没有这颗 / 元数据未就绪）是空列表。
  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async {
    if (_session.isClosed) {
      throw const TorrentBackendUnreachable('the torrent session is closed');
    }
    final List<FtFileEntry>? files = _session.torrentFiles(torrentId);
    if (files == null) return const <TorrentFileEntry>[];
    return files
        .map(
          (FtFileEntry f) => TorrentFileEntry(
            name: f.path,
            size: f.size,
            progress: f.size <= 0 ? 1.0 : (f.done / f.size).clamp(0.0, 1.0),
            index: f.index,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    try {
      return _session.removeTorrent(torrentId, deleteFiles: deleteFiles);
    } finally {
      _reconcileNetworkDiscovery?.call();
    }
  }

  /// 暂停/恢复原语与上传策略同一组 DLL 符号；详情批次是另一组。老随包 DLL
  /// 缺哪组，对应能力就缺席（UI 显示「当前后端不支持」而不是按钮点了没反应）。
  @override
  TorrentBackendCapabilities get capabilities =>
      TorrentBackendCapabilities.probed(
        pauseControl: _pauseControlAvailable,
        detail: _session.supportsDetailInfo,
      );

  bool get _pauseControlAvailable =>
      _pauseControl?.available() ?? _session.supportsUploadControl;

  @override
  Future<bool> pauseTorrent(String torrentId) async {
    final EmbeddedPauseControl? control = _pauseControl;
    if (control != null) return control.pause(torrentId);
    final String id = torrentId.toLowerCase();
    if (!_session.pauseTorrent(id, pause: true)) return false;
    _localPaused.add(id);
    return true;
  }

  @override
  Future<bool> resumeTorrent(String torrentId) async {
    final EmbeddedPauseControl? control = _pauseControl;
    if (control != null) return control.resume(torrentId);
    final String id = torrentId.toLowerCase();
    if (!_session.pauseTorrent(id, pause: false)) return false;
    _localPaused.remove(id);
    return true;
  }

  /// 该种子是否已知处于暂停态（宿主真相优先；standalone 用自持集合）。
  bool _isPausedForDisplay(String infoHash) =>
      _pauseControl?.isPaused(infoHash) ??
      _localPaused.contains(infoHash.toLowerCase());

  // ── TODO-2482：TorrentDetailBackend（详情页数据面）──────────────────

  @override
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId) async {
    final List<FtPeerInfo>? peers = _session.torrentPeers(torrentId);
    if (peers == null) return null;
    return peers
        .map(
          (FtPeerInfo p) => TorrentPeerDetail(
            address: p.ip,
            port: p.port,
            client: p.client,
            progress: p.progress,
            downSpeedBps: p.downSpeed,
            upSpeedBps: p.upSpeed,
            // 语义对齐 qb：downloaded = 从该 peer 下到的字节（native
            // total_download 同义）、uploaded = 喂给该 peer 的字节。
            downloadedBytes: p.totalDownload,
            uploadedBytes: p.totalUpload,
            flags: formatTorrentPeerFlags(p.flagsBits),
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<List<TorrentTrackerDetail>?> listTrackers(String torrentId) async {
    final List<FtTrackerInfo>? trackers = _session.torrentTrackers(torrentId);
    if (trackers == null) return null;
    return trackers
        .map(
          (FtTrackerInfo t) => TorrentTrackerDetail(
            url: t.url,
            tier: t.tier,
            status: t.updating
                ? TorrentTrackerStatus.updating
                : t.working
                ? TorrentTrackerStatus.working
                : (t.fails > 0 || t.lastError.isNotEmpty)
                ? TorrentTrackerStatus.notWorking
                : TorrentTrackerStatus.notContacted,
            seeds: t.scrapeComplete,
            leeches: t.scrapeIncomplete,
            downloaded: t.scrapeDownloaded,
            message: t.message.isNotEmpty ? t.message : t.lastError,
          ),
        )
        .toList(growable: false);
  }

  /// libtorrent download_priority（0~7）→ 三态。1~5 归 normal、6~7 归
  /// high（与 qb 的 filePrio 值域折叠口径一致）。
  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) async {
    final List<int>? raw = _session.getFilePriorities(torrentId);
    if (raw == null) return null;
    return raw
        .map(
          (int p) => p <= 0
              ? TorrentFilePriority.skip
              : p >= 6
              ? TorrentFilePriority.high
              : TorrentFilePriority.normal,
        )
        .toList(growable: false);
  }

  @override
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  ) async {
    final int value = switch (priority) {
      TorrentFilePriority.skip => 0,
      TorrentFilePriority.normal => 4,
      TorrentFilePriority.high => 7,
    };
    return _session.setFilePriority(torrentId, fileIndex, value);
  }

  @override
  Future<bool> setFilePriorities(
    String torrentId,
    Iterable<int> fileIndexes,
    TorrentFilePriority priority,
  ) async {
    // 当前 native ABI 只有单文件原语；能力仍收口在 backend，管线无需知道
    // qB/embedded 的差异。后续 native 增加批量 ABI 时只替换这里。
    for (final int index in fileIndexes.toSet()) {
      if (!await setFilePriority(torrentId, index, priority)) return false;
    }
    return true;
  }

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async {
    final FtSessionStatus? status = _session.sessionStatus();
    if (status == null) return null;
    return TorrentSessionStatusInfo(
      dhtEnabled: status.dhtRunning,
      dhtNodes: status.dhtNodes,
      lsdEnabled: status.lsdEnabled,
      pexEnabled: status.pexEnabled,
      listenPort: status.listenPort,
      downRateBps: status.downRate,
      upRateBps: status.upRate,
      portMappings: status.portMappings
          .map(
            (FtPortMapping m) => TorrentPortMappingInfo(
              transport: m.transport,
              protocol: m.protocol,
              externalPort: m.externalPort,
              ok: m.ok,
              error: m.error,
            ),
          )
          .toList(growable: false),
    );
  }

  /// 内置引擎位图只有持有/未持有两态：'1' → 2（已持有）、'0' → 0（缺）。
  @override
  Future<TorrentPieceStates?> pieceStates(String torrentId) async {
    final FtPieceMap? map = _session.torrentPieces(torrentId);
    if (map == null) return null;
    return TorrentPieceStates(
      states: map.have.codeUnits
          .map((int c) => c == 0x31 ? 2 : 0)
          .toList(growable: false),
    );
  }

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async =>
      _toStorageResult(_session.renameFile(torrentId, fileIndex, newPath));

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async => _toStorageResult(_session.moveStorage(torrentId, newSavePath));

  static TorrentStorageResult _toStorageResult(FtStorageOpResult r) =>
      TorrentStorageResult(ok: r.ok, path: r.path, error: r.error);

  @override
  void close() {
    if (_closesSession) _session.close();
  }

  String _categoryPath(String category) => _saveRoots.categoryPathFor(category);

  /// 元数据未就绪时挂起的首尾块提优，随轮询补应用。
  void _applyPendingFirstLast() {
    if (_pendingFirstLast.isEmpty) return;
    _pendingFirstLast.removeWhere((String id) {
      final int result = _session.applyFirstLastPriority(id);
      // 1 = 应用成功；-1 = 种子已不存在 —— 两者都不必再试。
      return result != 0;
    });
  }

  TorrentSnapshot _toSnapshot(FtTorrentStatus t) {
    final TorrentStateWord word = torrentStateFromWord(t.state);
    return TorrentSnapshot(
      hash: t.id,
      name: t.name,
      progress: t.progress,
      // native 的 state_label 不导出 paused（libtorrent 里 paused 是 flag 不是
      // state）：已知暂停的种子在这里唯一一次归成 [TorrentPhase.paused]，原始
      // label 留在 rawState 作诊断。
      phase: _isPausedForDisplay(t.id) ? TorrentPhase.paused : word.phase,
      downloadDone: word.downloadDone,
      rawState: t.state,
      savePath: t.savePath,
      contentPath: t.contentPath,
      amountLeft: t.left,
      totalSizeBytes: t.total,
      // BUG-1294：native 一直导出速率/流量/peer 数，此前在这里被丢弃。
      downRateBps: t.downRate,
      upRateBps: t.upRate,
      downloadedBytes: t.downloaded,
      uploadedBytes: t.uploaded,
      numPeers: t.numPeers,
      // TODO-2482：详情拆分字段（老 DLL 缺键时 -1 原样透传 = 未提供）。
      numSeeds: t.numSeeds,
      numLeechs: t.numSeeds >= 0 ? t.numPeers - t.numSeeds : -1,
      swarmSeeds: t.numComplete,
      swarmLeechs: t.numIncomplete,
      numConnections: t.numConnections,
      activeDurationSeconds: t.activeDurationSeconds,
      seedingDurationSeconds: t.seedingDurationSeconds,
    );
  }
}

/// TODO-2481：宿主注入的暂停控制通道。暂停状态的真相在常驻
/// `EmbeddedTorrentHost`（短命适配器每 tick 重建，自持状态活不过一轮），
/// backend 只做转发；standalone 场景不传，backend 退化为直连 session。
class EmbeddedPauseControl {
  const EmbeddedPauseControl({
    required this.available,
    required this.pause,
    required this.resume,
    required this.isPaused,
  });

  /// 运行时能力位（老 DLL 缺 `ht_pause_torrent` 符号时 false）。
  final bool Function() available;

  /// 暂停一个种子（入参 infohash），返回是否成功。
  final bool Function(String infoHash) pause;

  /// 恢复一个种子，返回是否成功。
  final bool Function(String infoHash) resume;

  /// 该种子当前是否已知处于暂停态（用户或策略）。
  final bool Function(String infoHash) isPaused;
}

String _safeMetainfoFileName(String raw) {
  final String leaf = raw
      .replaceAll('\\', '/')
      .split('/')
      .last
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (leaf.isEmpty) return 'download.torrent';
  return leaf.toLowerCase().endsWith('.torrent') ? leaf : '$leaf.torrent';
}

/// 原生 `ht_add_trackers` 结果 → 后端无关结果（私有判据在原生层，见
/// [TorrentBackend.addTrackers]）。
TorrentTrackerAddResult trackerAddResultOf(FtAddTrackersResult r) =>
    switch (r) {
      FtAddTrackersResult.added => TorrentTrackerAddResult.added,
      FtAddTrackersResult.privateTorrent =>
        TorrentTrackerAddResult.privateTorrent,
      FtAddTrackersResult.deferredUntilMetadata =>
        TorrentTrackerAddResult.pendingMetadata,
      FtAddTrackersResult.failed => TorrentTrackerAddResult.failed,
    };
