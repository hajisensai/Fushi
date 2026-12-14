/// 「远程 Fushi 下载引擎」（`/api/torrent-engine`）的 wire 形状。
///
/// 一台 Fushi 把另一台已配对 Fushi 的 BT 引擎当作自己的下载后端用（与外接
/// qBittorrent 同一层：后端回答「用什么引擎下」，不是「在哪台设备入库」）。
/// 两端共用本文件的编解码：host 侧路由把 [TorrentBackend] 的返回值编成 JSON，
/// client 侧的远程后端再解回同一组中性数据类，上层管线看不出差别。
///
/// 解码一律容错（缺字段取数据类的缺省值），与 [TorrentBackend]「绝不抛」的契约
/// 同姿态：对端版本不齐时少几个字段只会让 UI 少显示几项，不会把轮询打断。
library;

import 'package:fushi_engine/media/torrent/torrent_backend.dart';

/// `/api/capabilities` 里本能力的键。
const String kTorrentEngineCapability = 'torrentEngine';

/// 路由前缀。
const String kTorrentEngineRoutePrefix = '/api/torrent-engine';

/// 逐种子路由的 404 回包里的 `error` 码：这颗种子不是发请求这台设备的远程任务（没有
/// 租约 / 租约属于别的设备 / 是 host 自己的种子）。client 只凭这个码把 404 读成「后端
/// 里没有这颗」；其余失败一律是「此刻答不上来」。
const String kUnknownRemoteTorrentError = 'unknown_remote_torrent';

/// 宣告了 [TorrentEngineCapability.leaseOwnerByPeer] 的 host 把「不是你的远程任务」再分出
/// 一种：引擎里**有**这颗，但它属于别的已配对设备的租约或是 host 自己的种子（404 + 这个
/// 码）。此时 [kUnknownRemoteTorrentError] 只剩「引擎里确实没有这颗」一个意思。
const String kRemoteTorrentHeldElsewhereError = 'remote_torrent_held_elsewhere';

/// 列表应答（`GET /torrents?hashes=`）里的键：点名的 hash 中「引擎里有、但不归这台设备」
/// 的那几颗（只出现在宣告了 [TorrentEngineCapability.leaseOwnerByPeer] 的 host 上）。
const String kTorrentListHeldElsewhereKey = 'heldElsewhere';

/// host 宣告的引擎能力（`capabilities.torrentEngine`）。
///
/// wire 形状只增不改：`features`（[TorrentEngineFeature] 名字列表）+ 旧对端认的
/// `pauseControlAvailable` / `detailAvailable` 两个键，都由 [capabilities] 序列化。
class TorrentEngineCapability {
  const TorrentEngineCapability({
    required this.supported,
    required this.backend,
    this.capabilities,
    this.allowedRoots = const <String>[],
    this.leaseOwnerByPeer = false,
  });

  /// 解析能力位；不是 map / 没宣告 supported → null（= host 不提供）。
  ///
  /// 旧 host 的 `features` 按类型推导、恒为全套，真实的运行期缺席只体现在
  /// `pauseControlAvailable` / `detailAvailable` 为 false 上：这里统一折进
  /// [capabilities]（暂停原语缺席连带暂停态添加；详情原语缺席连带批量优先级，
  /// 与 [TorrentBackendCapabilities.probed] 同一口径）。两个键都缺 = 未知。
  static TorrentEngineCapability? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? features = raw['features'];
    final Object? roots = raw['allowedRoots'];
    final bool? pause = _optionalBool(raw['pauseControlAvailable']);
    final bool? detail = _optionalBool(raw['detailAvailable']);
    // 只认能上 wire 的能力名：本机事实（如本机会话诊断）对端说了也不算。
    final Map<String, TorrentEngineFeature> byName =
        <String, TorrentEngineFeature>{
          for (final TorrentEngineFeature f in TorrentEngineFeature.values)
            if (f.onWire) f.name: f,
        };
    final Set<TorrentEngineFeature> declared = features is List
        ? <TorrentEngineFeature>{
            for (final Object? f in features)
              if (byName['$f'] case final TorrentEngineFeature feature) feature,
          }
        : <TorrentEngineFeature>{};
    if (pause == false) {
      declared
        ..remove(TorrentEngineFeature.pause)
        ..remove(TorrentEngineFeature.pausedMetainfo);
    }
    if (detail == false) {
      declared
        ..remove(TorrentEngineFeature.detail)
        ..remove(TorrentEngineFeature.bulkPriority);
    }
    return TorrentEngineCapability(
      supported: raw['supported'] == true,
      backend: (raw['backend'] ?? '').toString(),
      capabilities: pause == null && detail == null
          ? null
          : TorrentBackendCapabilities(declared),
      allowedRoots: roots is List
          ? <String>[for (final Object? r in roots) '$r']
          : const <String>[],
      leaseOwnerByPeer: raw[_kLeaseOwnerByPeerKey] == true,
    );
  }

  /// 后端已起、能接命令。false = host 懂本协议但此刻没有可用引擎。
  final bool supported;

  /// host 实际用的引擎（`embedded` / `qbittorrent`）。
  final String backend;

  /// host 后端此刻的能力；null = 未知（host 的内置引擎还没起，探测不为了回答它
  /// 去拉起引擎）。client 对未知乐观按全齐处理，真不支持时命令如实回失败。
  final TorrentBackendCapabilities? capabilities;

  /// host 允许远程任务落盘的根目录（host 视角路径）。保存目录与移动目标必须在
  /// 其中之一下面；client 配路径映射时据此提示「对端那一侧的根」。
  final List<String> allowedRoots;

  /// host 的远程任务租约按已配对设备的稳定身份（peerId）认主，且对点名的种子如实区分
  /// 「引擎里没有」与「有、但不归你」：列表应答带 [kTorrentListHeldElsewhereKey]，逐种子
  /// 路由的 404 分 [kUnknownRemoteTorrentError] / [kRemoteTorrentHeldElsewhereError]。
  ///
  /// 只有宣告了它的 host，「点名查询时列表里没有、也不在 heldElsewhere 里」才是「引擎里
  /// 确实没有这颗」的确证（[TorrentPresence.absent]）。旧 host 只露出它认得的租约（重新
  /// 配对后旧口令的租约一颗都不列，BUG-5589），它的「没有」什么也证明不了。与
  /// [capabilities] 无关：这是 host 路由层的协议事实，不随后端引擎变，未知时也不乐观。
  final bool leaseOwnerByPeer;

  /// 由 host 路由层（`HostTorrentEngineInterconnectModule`）盖上
  /// [leaseOwnerByPeer]：只有实现了那套应答的路由才宣告它。
  TorrentEngineCapability declaringLeaseOwnerByPeer() =>
      TorrentEngineCapability(
        supported: supported,
        backend: backend,
        capabilities: capabilities,
        allowedRoots: allowedRoots,
        leaseOwnerByPeer: true,
      );

  /// client 侧采用的能力：未知按全齐。
  TorrentBackendCapabilities get effectiveCapabilities =>
      capabilities ?? TorrentBackendCapabilities.all;

  Map<String, Object?> toJson() => <String, Object?>{
    'supported': supported,
    'backend': backend,
    // 没有可用引擎的 host 不宣告任何能力（与旧 wire 一致）。
    'features': <String>[
      if (supported)
        for (final TorrentEngineFeature f
            in effectiveCapabilities.onWire.features)
          f.name,
    ]..sort(),
    'pauseControlAvailable': capabilities?.has(TorrentEngineFeature.pause),
    'detailAvailable': capabilities?.has(TorrentEngineFeature.detail),
    'allowedRoots': allowedRoots,
    // 只增不改：不宣告的 host 不出这个键（旧 host 本来就没有）。
    if (leaseOwnerByPeer) _kLeaseOwnerByPeerKey: true,
  };
}

/// [TorrentEngineCapability.leaseOwnerByPeer] 的 wire 键。
const String _kLeaseOwnerByPeerKey = 'leaseOwnerByPeer';

bool? _optionalBool(Object? v) => v is bool ? v : null;

int _int(Object? v, int fallback) => v is num ? v.toInt() : fallback;

double _double(Object? v, double fallback) =>
    v is num && v.isFinite ? v.toDouble() : fallback;

String _str(Object? v) => v == null ? '' : '$v';

bool? _boolOrNull(Object? v) => v is bool ? v : null;

Map<String, Object?> torrentSnapshotToWire(TorrentSnapshot s) =>
    <String, Object?>{
      'hash': s.hash,
      'name': s.name,
      'progress': s.progress,
      // 旧对端只认 `state` 并按词表解读：继续发它能懂的词（暂停态发 qB 的
      // paused* 词），新对端读 `phase`。
      'state': torrentLegacyStateWord(s),
      'phase': s.phase.name,
      'savePath': s.savePath,
      'contentPath': s.contentPath,
      'amountLeft': s.amountLeft,
      'totalSize': s.totalSizeBytes,
      'downRate': s.downRateBps,
      'upRate': s.upRateBps,
      'downloaded': s.downloadedBytes,
      'uploaded': s.uploadedBytes,
      'numPeers': s.numPeers,
      'numSeeds': s.numSeeds,
      'numLeechs': s.numLeechs,
      'swarmSeeds': s.swarmSeeds,
      'swarmLeechs': s.swarmLeechs,
      'numConnections': s.numConnections,
      'activeSeconds': s.activeDurationSeconds,
      'seedingSeconds': s.seedingDurationSeconds,
    };

TorrentSnapshot? torrentSnapshotFromWire(Object? raw) {
  if (raw is! Map) return null;
  final String hash = _str(raw['hash']).trim().toLowerCase();
  if (hash.isEmpty) return null;
  final String state = _str(raw['state']);
  final TorrentStateWord word = torrentStateFromWord(state);
  return TorrentSnapshot(
    hash: hash,
    name: _str(raw['name']),
    progress: _double(raw['progress'], 0),
    // 旧对端不发 `phase`：按全局唯一的词表从 `state` 兜底。
    phase: TorrentPhase.values.asNameMap()[_str(raw['phase'])] ?? word.phase,
    // 下载侧是否完成随 `state` 词走（暂停态发的是 pausedUP / pausedDL）。
    downloadDone: word.downloadDone,
    rawState: state,
    savePath: _str(raw['savePath']),
    contentPath: _str(raw['contentPath']),
    amountLeft: _int(raw['amountLeft'], -1),
    totalSizeBytes: _int(raw['totalSize'], -1),
    downRateBps: _int(raw['downRate'], 0),
    upRateBps: _int(raw['upRate'], 0),
    downloadedBytes: _int(raw['downloaded'], 0),
    uploadedBytes: _int(raw['uploaded'], 0),
    numPeers: _int(raw['numPeers'], 0),
    numSeeds: _int(raw['numSeeds'], -1),
    numLeechs: _int(raw['numLeechs'], -1),
    swarmSeeds: _int(raw['swarmSeeds'], -1),
    swarmLeechs: _int(raw['swarmLeechs'], -1),
    numConnections: _int(raw['numConnections'], -1),
    activeDurationSeconds: _int(raw['activeSeconds'], -1),
    seedingDurationSeconds: _int(raw['seedingSeconds'], -1),
  );
}

Map<String, Object?> torrentFileEntryToWire(TorrentFileEntry f) =>
    <String, Object?>{
      'name': f.name,
      'size': f.size,
      'progress': f.progress,
      'index': f.index,
    };

TorrentFileEntry? torrentFileEntryFromWire(Object? raw) {
  if (raw is! Map) return null;
  return TorrentFileEntry(
    name: _str(raw['name']),
    size: _int(raw['size'], 0),
    progress: _double(raw['progress'], 0),
    index: _int(raw['index'], -1),
  );
}

Map<String, Object?> torrentStorageResultToWire(TorrentStorageResult r) =>
    <String, Object?>{
      'ok': r.ok,
      if (r.path != null) 'path': r.path,
      if (r.error != null) 'error': r.error,
    };

TorrentStorageResult torrentStorageResultFromWire(Object? raw) {
  if (raw is! Map) {
    return const TorrentStorageResult.failure('malformed host response');
  }
  if (raw['ok'] == true) {
    return TorrentStorageResult(ok: true, path: raw['path']?.toString());
  }
  final String error = _str(raw['error']);
  return TorrentStorageResult.failure(
    error.isEmpty ? 'the host rejected the request' : error,
  );
}

Map<String, Object?> torrentPeerDetailToWire(TorrentPeerDetail p) =>
    <String, Object?>{
      'address': p.address,
      'port': p.port,
      'client': p.client,
      'progress': p.progress,
      'downSpeed': p.downSpeedBps,
      'upSpeed': p.upSpeedBps,
      'downloaded': p.downloadedBytes,
      'uploaded': p.uploadedBytes,
      'flags': p.flags,
    };

TorrentPeerDetail? torrentPeerDetailFromWire(Object? raw) {
  if (raw is! Map) return null;
  return TorrentPeerDetail(
    address: _str(raw['address']),
    port: _int(raw['port'], 0),
    client: _str(raw['client']),
    progress: _double(raw['progress'], 0),
    downSpeedBps: _int(raw['downSpeed'], 0),
    upSpeedBps: _int(raw['upSpeed'], 0),
    downloadedBytes: _int(raw['downloaded'], 0),
    uploadedBytes: _int(raw['uploaded'], 0),
    flags: _str(raw['flags']),
  );
}

Map<String, Object?> torrentTrackerDetailToWire(TorrentTrackerDetail t) =>
    <String, Object?>{
      'url': t.url,
      'tier': t.tier,
      'status': t.status.name,
      'seeds': t.seeds,
      'leeches': t.leeches,
      'downloaded': t.downloaded,
      'message': t.message,
    };

TorrentTrackerDetail? torrentTrackerDetailFromWire(Object? raw) {
  if (raw is! Map) return null;
  return TorrentTrackerDetail(
    url: _str(raw['url']),
    tier: _int(raw['tier'], 0),
    status:
        TorrentTrackerStatus.values.asNameMap()[_str(raw['status'])] ??
        TorrentTrackerStatus.notContacted,
    seeds: _int(raw['seeds'], -1),
    leeches: _int(raw['leeches'], -1),
    downloaded: _int(raw['downloaded'], -1),
    message: _str(raw['message']),
  );
}

/// [TorrentFilePriority] 按名字上线（两端的 libtorrent / qb 数值映射各管各的）。
TorrentFilePriority? torrentFilePriorityFromWire(Object? raw) =>
    TorrentFilePriority.values.asNameMap()[_str(raw)];

Map<String, Object?> torrentSessionStatusToWire(TorrentSessionStatusInfo s) =>
    <String, Object?>{
      if (s.dhtEnabled != null) 'dhtEnabled': s.dhtEnabled,
      'dhtNodes': s.dhtNodes,
      if (s.lsdEnabled != null) 'lsdEnabled': s.lsdEnabled,
      if (s.pexEnabled != null) 'pexEnabled': s.pexEnabled,
      'listenPort': s.listenPort,
      'downRate': s.downRateBps,
      'upRate': s.upRateBps,
      'portMappings': <Map<String, Object?>>[
        for (final TorrentPortMappingInfo m in s.portMappings)
          <String, Object?>{
            'transport': m.transport,
            'protocol': m.protocol,
            'externalPort': m.externalPort,
            'ok': m.ok,
            'error': m.error,
          },
      ],
    };

TorrentSessionStatusInfo? torrentSessionStatusFromWire(Object? raw) {
  if (raw is! Map) return null;
  final Object? mappings = raw['portMappings'];
  return TorrentSessionStatusInfo(
    dhtEnabled: _boolOrNull(raw['dhtEnabled']),
    dhtNodes: _int(raw['dhtNodes'], -1),
    lsdEnabled: _boolOrNull(raw['lsdEnabled']),
    pexEnabled: _boolOrNull(raw['pexEnabled']),
    listenPort: _int(raw['listenPort'], 0),
    downRateBps: _int(raw['downRate'], -1),
    upRateBps: _int(raw['upRate'], -1),
    portMappings: mappings is List
        ? <TorrentPortMappingInfo>[
            for (final Object? m in mappings)
              if (m is Map)
                TorrentPortMappingInfo(
                  transport: _str(m['transport']),
                  protocol: _str(m['protocol']),
                  externalPort: _int(m['externalPort'], 0),
                  ok: m['ok'] == true,
                  error: _str(m['error']),
                ),
          ]
        : const <TorrentPortMappingInfo>[],
  );
}

/// [raw] 是对端 `{"key": [...]}` 里的列表；不是列表 → 空表。
List<T> decodeTorrentWireList<T>(Object? raw, T? Function(Object?) decode) =>
    raw is List
    ? <T>[
        for (final Object? item in raw)
          if (decode(item) case final T value) value,
      ]
    : <T>[];
