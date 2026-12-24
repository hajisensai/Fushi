/// `/api/torrent-engine` 的 shelf 路由（鉴权由 FushiSyncServer 先做：只认已配对
/// 设备的 per-peer 凭据，[owner] 是那台设备的稳定身份 peerId——重新配对只轮换口令，
/// 租约不易主）。
///
/// ```
/// GET    /api/torrent-engine/probe                     {version}
/// POST   /api/torrent-engine/categories                {category} → {ok}
/// GET    /api/torrent-engine/torrents[?category=][&hashes=h1|h2]
///                                                      {torrents: [...]（只含这台设备的租约）,
///                                                       heldElsewhere: [h...]（点名了 hashes
///                                                       时：引擎里有、但不归这台设备的）}
/// POST   /api/torrent-engine/torrents                  {magnet | torrent(base64)+fileName,
///                                                       category, savePath?, sequential?,
///                                                       firstLastPiecePrio?, paused?}
///                                                      → {ok, hash}
/// GET    /api/torrent-engine/torrents/<h>/files        {files: [...]}
/// POST   /api/torrent-engine/torrents/<h>/rename       {fileIndex, newPath} → 存储结果
/// POST   /api/torrent-engine/torrents/<h>/move         {savePath} → 存储结果
/// POST   /api/torrent-engine/torrents/<h>/pause|resume → {ok}
/// DELETE /api/torrent-engine/torrents/<h>[?deleteFiles=true]  → {ok}
/// POST   /api/torrent-engine/torrents/<h>/trackers     {urls: [...]} → {ok}
/// GET    /api/torrent-engine/torrents/<h>/peers|trackers|priorities|pieces
/// POST   /api/torrent-engine/torrents/<h>/priorities   {indexes: [...], priority} → {ok}
/// GET    /api/torrent-engine/session                   {session}
/// ```
///
/// 与 [TorrentBackend] 同一契约：后端层面的失败回 200 + `ok:false` / `null`，
/// 由 client 原样映射回 false / null；只有请求本身不合法（400）、种子不是这台设备的
/// 远程任务（404：引擎里没有这颗是 `error: unknown_remote_torrent`
/// [kUnknownRemoteTorrentError]，有、但属于别的设备或 host 自己是
/// `error: remote_torrent_held_elsewhere` [kRemoteTorrentHeldElsewhereError]）、host 没有
/// 可用引擎 / 后端此刻答不上来（503）才用状态码。
///
/// 「引擎里没有」与「有、但不归你」分开答，是 client 能把「没有」当确证的前提
/// （[TorrentEngineCapability.leaseOwnerByPeer]，由 [HostTorrentEngineInterconnectModule]
/// 宣告）：client 据此绕过引擎直接在磁盘上搬文件，搬的若是别人还在做种的文件，引擎续传 /
/// 校验会把它们重新下回原处。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:fushi_engine/media/torrent/magnet_utils.dart';
import 'package:fushi_engine/media/torrent/remote_torrent_wire.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:shelf/shelf.dart' as shelf;

/// add 的请求体上限：.torrent 的 base64 可能有几 MB（大合集）。
const int _kAddBodyMaxBytes = 32 * 1024 * 1024;

shelf.Response _json(Object? body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

shelf.Response _bad(String message) =>
    _json(<String, Object?>{'error': message}, status: 400);

shelf.Response _unavailable() => _json(const <String, Object?>{
  'error': 'no torrent engine is available on this host',
}, status: 503);

/// 「这颗种子不是这台设备的远程任务」的回包（404）。按引擎里有没有这颗分两个码：
/// - 没有 → [kUnknownRemoteTorrentError]：client 只凭这个码把它读成「后端里没有这颗」；
/// - 有（租约属于别的已配对设备 / 是 host 自己的种子）→ [kRemoteTorrentHeldElsewhereError]。
/// 别的 404（host 没借出引擎、路由不存在）两者都不是。
Future<shelf.Response> _notCallersTorrent(
  HostTorrentEngine engine,
  String hash,
) async {
  final bool? inEngine = await engine.withBackend<bool>(
    (TorrentBackend b) async => await findTorrentByHash(b, hash) != null,
  );
  if (inEngine == null) return _unavailable();
  return _json(<String, Object?>{
    'error': inEngine
        ? kRemoteTorrentHeldElsewhereError
        : kUnknownRemoteTorrentError,
  }, status: 404);
}

/// host 还没就绪（[HostTorrentEngine.leases] 交 null）：handler 统一回 503。
class _HostNotReady implements Exception {
  const _HostNotReady();
}

/// 取租约表；v1 文件的 owner 在这里（第一条远程请求）换算成 peerId，之后路由只按
/// peerId 判归属。
Future<PeerTorrentLeaseStore> _leasesOf(
  HostTorrentEngine engine,
  PairedPeerIdsByCredentialFingerprint peerIds,
) async {
  final PeerTorrentLeaseStore leases =
      await engine.leases() ?? (throw const _HostNotReady());
  await leases.resolveLegacyOwners(peerIds);
  return leases;
}

Future<Map<Object?, Object?>> _body(
  shelf.Request request, {
  int maxBytes = 1024 * 1024,
}) async {
  final String raw = await readBoundedBodyString(request, maxBytes: maxBytes);
  if (raw.trim().isEmpty) return const <Object?, Object?>{};
  final Object? decoded = jsonDecode(raw);
  if (decoded is! Map) {
    throw const FormatException('JSON object body required');
  }
  return decoded;
}

String? _optString(Map<Object?, Object?> body, String key) {
  final Object? v = body[key];
  if (v == null) return null;
  final String s = '$v'.trim();
  return s.isEmpty ? null : s;
}

Future<shelf.Response> handleHostTorrentEngineRequest(
  HostTorrentEngine engine,
  shelf.Request request,
  String method,
  String reqPath, {
  required String owner,
  required PairedPeerIdsByCredentialFingerprint peerIdsByCredentialFingerprint,
}) async {
  final List<String> seg = reqPath
      .substring(kTorrentEngineRoutePrefix.length)
      .split('/')
      .where((String s) => s.isNotEmpty)
      .map(Uri.decodeComponent)
      .toList(growable: false);
  try {
    if (seg.isEmpty) return shelf.Response.notFound('Unknown route');
    switch (seg.first) {
      case 'probe':
        if (method != 'GET' || seg.length != 1) return shelf.Response(405);
        final Object? version = await engine.withBackend<String?>(
          (TorrentBackend b) async => (await b.probeConnection()).version,
        );
        return _json(<String, Object?>{'version': version});
      case 'session':
        if (method != 'GET' || seg.length != 1) return shelf.Response(405);
        return await _withDetail(engine, (TorrentBackend b) async {
          final TorrentSessionStatusInfo? s = await b.sessionStatus();
          return <String, Object?>{
            'session': s == null ? null : torrentSessionStatusToWire(s),
          };
        });
      case 'categories':
        if (method != 'POST' || seg.length != 1) return shelf.Response(405);
        final String? category = _optString(await _body(request), 'category');
        if (category == null || !isSafeTorrentCategory(category)) {
          return _bad('category must be a plain directory name');
        }
        final bool? ok = await engine.withBackend<bool>(
          (TorrentBackend b) => b.prepareCategory(category),
        );
        if (ok == null) return _unavailable();
        return _json(<String, Object?>{'ok': ok});
      case 'torrents':
        if (seg.length == 1) {
          if (method != 'GET' && method != 'POST') return shelf.Response(405);
          final PeerTorrentLeaseStore leases = await _leasesOf(
            engine,
            peerIdsByCredentialFingerprint,
          );
          return method == 'GET'
              ? await _list(engine, request, leases, owner: owner)
              : await _add(engine, request, leases, owner: owner);
        }
        final String hash = seg[1].toLowerCase();
        if (!isTorrentInfoHashHex(hash)) return _bad('malformed torrent id');
        final PeerTorrentLeaseStore leases = await _leasesOf(
          engine,
          peerIdsByCredentialFingerprint,
        );
        // 租约归属是远程可操作性的唯一判据：host 自己的种子、别的已配对设备交来
        // 的种子，这台设备都动不了；但「引擎里有」要如实说（[_notCallersTorrent]），
        // client 才不会把它当成已不在引擎里、绕过引擎去动它的文件。无主租约（v1
        // 文件里旧凭据的）由点名它的这台设备认领。
        if (!await leases.ownedByOrClaim(hash, owner)) {
          return await _notCallersTorrent(engine, hash);
        }
        return await _onTorrent(
          engine,
          request,
          method,
          hash,
          seg.sublist(2),
          leases,
        );
    }
    return shelf.Response.notFound('Unknown torrent-engine route');
  } on FormatException catch (e) {
    return _bad(e.message);
  } on _HostNotReady {
    return _unavailable();
  } on TorrentBackendUnreachable {
    // host 自己的后端（例如服务端接的 qBittorrent）此刻列不出种子：对远程同样是
    // 「引擎此刻不可用」，不把它说成「没有种子」。
    return _unavailable();
  }
}

Future<shelf.Response> _withDetail(
  HostTorrentEngine engine,
  Future<Map<String, Object?>> Function(TorrentBackend backend) action,
) async {
  // 详情能力缺席时各查询按契约回 null，原样上 wire（对端显示「不支持」）。
  final Map<String, Object?>? body = await engine
      .withBackend<Map<String, Object?>>(action);
  if (body == null) return _unavailable();
  return _json(body);
}

Future<shelf.Response> _list(
  HostTorrentEngine engine,
  shelf.Request request,
  PeerTorrentLeaseStore leases, {
  required String owner,
}) async {
  final String? category = request.url.queryParameters['category'];
  final String? rawHashes = request.url.queryParameters['hashes'];
  // 只向后端要这台设备租着的（对端点名了 `hashes` 就只要点名里它租着的，点名到
  // 无主租约即认领）：后端在自己那一侧过滤，不把 host 的全量种子搬过来再挑。
  // 点名了却不归这台设备的（别的设备的租约 / host 自己的种子 / 引擎里根本没有）一并
  // 问后端：引擎里有的进 `heldElsewhere`，让 client 分清「没有」与「有、但不归你」。
  final bool named = rawHashes != null && rawHashes.isNotEmpty;
  final Set<String> wanted;
  final Set<String> others = <String>{};
  if (!named) {
    wanted = await leases.hashesOwnedBy(owner);
  } else {
    wanted = <String>{};
    for (final String raw in rawHashes.split('|')) {
      final String h = raw.trim().toLowerCase();
      if (h.isEmpty) continue;
      if (await leases.ownedByOrClaim(h, owner)) {
        wanted.add(h);
      } else {
        others.add(h);
      }
    }
  }
  final ({List<TorrentSnapshot> mine, List<String> held})? found = await engine
      .withBackend<({List<TorrentSnapshot> mine, List<String> held})>(
        (TorrentBackend b) async => (
          mine: await b.listTorrents(
            category: category == null || category.isEmpty ? null : category,
            hashes: wanted,
          ),
          // 「有没有」只问 TorrentBackend.torrentPresence 这一个判据（不看分类：别人的那颗
          // 在哪个分类下都是有）。host 自己的后端列的就是引擎本身，答 present / absent。
          held: <String>[
            for (final String h in others)
              if (await b.torrentPresence(h)
                  case TorrentPresence.present || TorrentPresence.heldElsewhere)
                h,
          ],
        ),
      );
  if (found == null) return _unavailable();
  return _json(<String, Object?>{
    'torrents': <Map<String, Object?>>[
      for (final TorrentSnapshot s in found.mine)
        if (wanted.contains(s.hash.toLowerCase())) torrentSnapshotToWire(s),
    ],
    if (named) kTorrentListHeldElsewhereKey: found.held..sort(),
  });
}

Future<shelf.Response> _add(
  HostTorrentEngine engine,
  shelf.Request request,
  PeerTorrentLeaseStore leases, {
  required String owner,
}) async {
  final Map<Object?, Object?> body = await _body(
    request,
    maxBytes: _kAddBodyMaxBytes,
  );
  final String? category = _optString(body, 'category');
  if (category == null || !isSafeTorrentCategory(category)) {
    return _bad('category must be a plain directory name');
  }
  final String? rawSavePath = _optString(body, 'savePath');
  String? savePath;
  if (rawSavePath != null) {
    savePath = (await engine.paths()).confine(rawSavePath);
    if (savePath == null) {
      return _bad('savePath is outside every directory this host allows');
    }
  }
  final bool sequential = body['sequential'] == true;
  final bool firstLast = body['firstLastPiecePrio'] == true;
  final bool paused = body['paused'] == true;
  final String? magnet = _optString(body, 'magnet');
  final String? torrent = _optString(body, 'torrent');
  if ((magnet == null) == (torrent == null)) {
    return _bad('give exactly one of magnet or torrent');
  }

  final String hash;
  final Future<bool> Function(TorrentBackend b) add;
  if (magnet != null) {
    if (paused) return _bad('paused add requires torrent metainfo');
    final String? parsed = parseMagnetInfoHash(magnet);
    if (parsed == null) return _bad('magnet has no BitTorrent info hash');
    hash = parsed;
    add = (TorrentBackend b) => b.addTorrent(
      magnet,
      category: category,
      savePath: savePath,
      sequential: sequential,
      firstLastPiecePrio: firstLast,
    );
  } else {
    final Uint8List bytes;
    try {
      bytes = base64Decode(torrent!);
    } on FormatException {
      return _bad('torrent must be the base64 of a .torrent file');
    }
    // hash 由 host 自己从字节算，不信 client 报的 id。
    final InspectedTorrentMetainfo inspected = inspectTorrentMetainfo(bytes);
    hash = inspected.torrentId.toLowerCase();
    final TorrentMetainfoPayload payload = inspected.toPayload(
      fileName: _optString(body, 'fileName') ?? '$hash.torrent',
    );
    add = (TorrentBackend b) async {
      if (paused) {
        return b.addTorrentMetainfoPaused(
          payload,
          category: category,
          savePath: savePath,
        );
      }
      return b.addTorrentMetainfo(
        payload,
        category: category,
        savePath: savePath,
        sequential: sequential,
        firstLastPiecePrio: firstLast,
      );
    };
  }

  // 别的设备已交来同一颗种子：和 host 自己的种子一样不让接管，回 ok:false。无主
  // 租约（v1 文件里旧凭据的）由再交这颗种子的设备认领。
  final bool alreadyLeased = await leases.contains(hash);
  if (alreadyLeased && !await leases.ownedByOrClaim(hash, owner)) {
    return _json(<String, Object?>{'ok': false, 'hash': hash});
  }
  // 租约的登记与回收对任何失败都成立：
  // - 「host 自己是否已有同一颗种子」在登记租约之前查（同管线「不接管已有同 hash
  //   任务」）。列不出来时 listTorrents 抛 [TorrentBackendUnreachable]，此刻什么都
  //   还没写，异常原样上抛成 503；查到已有就回 ok:false，同样不写租约。
  // - 查过之后、加之前登记租约：加成功、登记还没落盘时 host 崩溃，种子会在下次剪
  //   枝时被删；反过来最多留一条指向不存在种子的租约（无害，删除时一并清）。
  // - 这次新登记的租约，只要加的结果不是 true（含 add 抛异常）就在 finally 里回收，
  //   不留给下一次重试当成「已租过」去跳过存在检查。
  bool leasedNow = false;
  bool? ok;
  try {
    ok = await engine.withBackend<bool>((TorrentBackend b) async {
      if (!alreadyLeased) {
        if (await findTorrentByHash(b, hash) != null) return false;
        await leases.add(hash, owner: owner);
        leasedNow = true;
      }
      return add(b);
    });
  } finally {
    if (ok != true && leasedNow) await leases.remove(hash);
  }
  if (ok == null) return _unavailable();
  return _json(<String, Object?>{'ok': ok, 'hash': hash});
}

Future<shelf.Response> _onTorrent(
  HostTorrentEngine engine,
  shelf.Request request,
  String method,
  String hash,
  List<String> rest,
  PeerTorrentLeaseStore leases,
) async {
  if (rest.isEmpty) {
    if (method != 'DELETE') return shelf.Response(405);
    final String? raw = request.url.queryParameters['deleteFiles'];
    final bool deleteFiles = raw == 'true' || raw == '1';
    final bool? ok = await engine.withBackend<bool>(
      (TorrentBackend b) => b.removeTorrent(hash, deleteFiles: deleteFiles),
    );
    if (ok == null) return _unavailable();
    if (ok) await leases.remove(hash);
    return _json(<String, Object?>{'ok': ok});
  }
  if (rest.length != 1) return shelf.Response.notFound('Unknown route');
  final String action = rest.single;
  if (method == 'GET') {
    switch (action) {
      case 'files':
        final List<TorrentFileEntry>? files = await engine
            .withBackend<List<TorrentFileEntry>>(
              (TorrentBackend b) => b.listFiles(hash),
            );
        if (files == null) return _unavailable();
        return _json(<String, Object?>{
          'files': files.map(torrentFileEntryToWire).toList(growable: false),
        });
      case 'peers':
        return _withDetail(engine, (TorrentBackend b) async {
          final List<TorrentPeerDetail>? rows = await b.listPeers(hash);
          return <String, Object?>{
            'peers': rows?.map(torrentPeerDetailToWire).toList(growable: false),
          };
        });
      case 'trackers':
        return _withDetail(engine, (TorrentBackend b) async {
          final List<TorrentTrackerDetail>? rows = await b.listTrackers(hash);
          return <String, Object?>{
            'trackers': rows
                ?.map(torrentTrackerDetailToWire)
                .toList(growable: false),
          };
        });
      case 'priorities':
        return _withDetail(engine, (TorrentBackend b) async {
          final List<TorrentFilePriority>? rows = await b.filePriorities(hash);
          return <String, Object?>{
            'priorities': rows
                ?.map((TorrentFilePriority v) => v.name)
                .toList(growable: false),
          };
        });
      case 'pieces':
        return _withDetail(engine, (TorrentBackend b) async {
          final TorrentPieceStates? pieces = await b.pieceStates(hash);
          return <String, Object?>{'pieces': pieces?.states};
        });
    }
    return shelf.Response.notFound('Unknown route');
  }
  if (method != 'POST') return shelf.Response(405);
  switch (action) {
    case 'pause':
    case 'resume':
      final bool? ok = await engine.withBackend<bool>(
        (TorrentBackend b) =>
            action == 'pause' ? b.pauseTorrent(hash) : b.resumeTorrent(hash),
      );
      if (ok == null) return _unavailable();
      return _json(<String, Object?>{'ok': ok});
    case 'rename':
      final Map<Object?, Object?> body = await _body(request);
      final Object? index = body['fileIndex'];
      final String? newPath = _optString(body, 'newPath');
      if (index is! int || index < 0) return _bad('fileIndex is required');
      if (newPath == null || !isSafeTorrentRelativePath(newPath)) {
        return _bad('newPath must be a relative path inside the torrent');
      }
      final TorrentStorageResult? r = await engine
          .withBackend<TorrentStorageResult>(
            (TorrentBackend b) => b.renameFile(hash, index, newPath),
          );
      if (r == null) return _unavailable();
      return _json(torrentStorageResultToWire(r));
    case 'move':
      final String? raw = _optString(await _body(request), 'savePath');
      final String? target = raw == null
          ? null
          : (await engine.paths()).confine(raw);
      if (target == null) {
        return _bad('savePath is outside every directory this host allows');
      }
      final TorrentStorageResult? r = await engine
          .withBackend<TorrentStorageResult>(
            (TorrentBackend b) => b.moveStorage(hash, target),
          );
      if (r == null) return _unavailable();
      return _json(torrentStorageResultToWire(r));
    case 'trackers':
      final Object? urls = (await _body(request))['urls'];
      if (urls is! List) return _bad('urls must be a list');
      final List<String> list = <String>[
        for (final Object? u in urls)
          if ('$u'.trim().isNotEmpty) '$u'.trim(),
      ];
      // 私有种子的拒绝由后端（内置引擎原生 ht_add_trackers / qB 读 properties）
      // 给出，原样回传原因，调用方据此提示；`ok` 只在真加上时为 true。
      final TorrentTrackerAddResult? result = await engine
          .withBackend<TorrentTrackerAddResult>(
            (TorrentBackend b) => b.addTrackers(hash, list),
          );
      if (result == null) return _unavailable();
      return _json(<String, Object?>{
        'ok': result == TorrentTrackerAddResult.added,
        'result': result.toWire(),
      });
    case 'priorities':
      final Map<Object?, Object?> body = await _body(request);
      final TorrentFilePriority? priority = torrentFilePriorityFromWire(
        body['priority'],
      );
      final Object? indexes = body['indexes'];
      if (priority == null) return _bad('priority must be skip|normal|high');
      if (indexes is! List || indexes.isEmpty) {
        return _bad('indexes must be a non-empty list');
      }
      final List<int> idx = <int>[];
      for (final Object? i in indexes) {
        if (i is! int || i < 0) return _bad('file index out of range: $i');
        idx.add(i);
      }
      final bool? ok = await engine.withBackend<bool>((TorrentBackend b) async {
        if (b.capabilities.has(TorrentEngineFeature.bulkPriority)) {
          return b.setFilePriorities(hash, idx, priority);
        }
        for (final int i in idx) {
          if (!await b.setFilePriority(hash, i, priority)) {
            return false;
          }
        }
        return true;
      });
      if (ok == null) return _unavailable();
      return _json(<String, Object?>{'ok': ok});
  }
  return shelf.Response.notFound('Unknown route');
}

/// 把本机 BT 引擎借给已配对设备当下载后端的互联模块（`/api/torrent-engine*` + 能力位
/// `torrentEngine`）。
class HostTorrentEngineInterconnectModule extends InterconnectHostModule {
  HostTorrentEngineInterconnectModule(
    this.engine, {
    required this.pairedPeerIdsByCredentialFingerprint,
  });

  /// 出借 [engine] 的装配工厂：服务器建好配对表后带着它来取模块。
  static PeerTorrentEngineModuleFactory factoryFor(HostTorrentEngine engine) =>
      (PairedPeerIdsByCredentialFingerprint pairedPeerIds) =>
          HostTorrentEngineInterconnectModule(
            engine,
            pairedPeerIdsByCredentialFingerprint: pairedPeerIds,
          );

  final HostTorrentEngine? engine;

  /// host 配对表此刻的「凭据指纹 → peerId」（v1 租约文件换算 owner 用）。
  final PairedPeerIdsByCredentialFingerprint
  pairedPeerIdsByCredentialFingerprint;

  @override
  String get name => kTorrentEngineCapability;

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability(kTorrentEngineCapability, capability),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  ///
  /// [TorrentEngineCapability.leaseOwnerByPeer] 在这里盖：租约按 peerId 认主、点名查询
  /// 分清「没有」与「有、但不归你」的是本模块的路由，不是引擎。
  Future<Object?> capability() async =>
      (await engine?.capability())?.declaringLeaseOwnerByPeer().toJson();

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    // 操纵 host 的下载引擎与磁盘：只认已配对设备自己的凭据，共享 token / legacy 行都不行（与视频遥控
    // 同一种门）。
    InterconnectRoute.on<InterconnectPairedCaller, HostTorrentEngine>(
      const InterconnectPath.subtree(kTorrentEngineRoutePrefix),
      feature: feature,
      gate: InterconnectGate.pairedPeer(),
      handler: handle,
    ),
  ];

  /// 「装没装」只在这里声明一遍：没装由端点表回 404，[handle] 收到的引擎恒非空。
  late final InterconnectFeature<HostTorrentEngine> feature =
      InterconnectFeature<HostTorrentEngine>(
        kTorrentEngineCapability,
        () => engine,
      );

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectPairedCaller caller,
    HostTorrentEngine e,
  ) async {
    return handleHostTorrentEngineRequest(
      e,
      request.raw,
      request.method.toUpperCase(),
      request.path,
      owner: caller.peerIdentity,
      peerIdsByCredentialFingerprint: pairedPeerIdsByCredentialFingerprint,
    );
  }
}
