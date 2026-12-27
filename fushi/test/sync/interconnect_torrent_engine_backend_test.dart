/// 「下载后端 = 互联设备」端到端：真实 [FushiSyncServer] 挂一个假引擎，客户端用
/// 真实的 [RemoteFushiTorrentBackend] 经 [InterconnectHostChannel] 打过去。
///
/// 守的是 host 侧两道边界与 wire 往返：
/// * 只有已配对设备自己的凭据能用（共享 token → 403，客户端得到失败值而不是抛）；
/// * 远程只看得见、改得了自己经本路由加进去的种子（租约），host 自己的种子不可见；
/// * 保存目录 / 移动目标越出白名单根一律拒绝；改名不许 `..`；
/// * 租约落盘、换实例读得回（host 重启后 resume 剪枝不会删远程任务）；
/// * 租约按配对记录的 peerId 认主：同一台设备重新配对（换口令）后照旧是它的；v1 文件
///   里按凭据指纹记主的租约换算成 peerId，认不出主的由点名它的已配对设备认领；
/// * 文件表列不出来（连不上 / 403 / 503）是类型化失败，不是「种子里没文件」。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/app_peer_torrent_engine.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/interconnect_torrent_engine_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/remote_torrent_wire.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import '../support/app_host_test_assembly.dart';

const String _hostId = 'vm-host-1';
const String _sharedToken = 'shared-token';
const String _peerToken = 'peer-token-of-pc';
const String _otherPeerToken = 'peer-token-of-phone';
const String _hashA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String _hostOwnHash = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const String _hashC = 'cccccccccccccccccccccccccccccccccccccccc';
const String _hashD = 'dddddddddddddddddddddddddddddddddddddddd';

/// host 配对表（peerId → 口令）。每个测试开头恢复成两台设备；测试改它 + 调
/// `server.invalidatePeerTokenCache()` 模拟重新配对。
final Map<String, String> _pairedPeers = <String, String>{};

String _fingerprint(String token) =>
    sha256.convert(utf8.encode(token)).toString();

class _FakeTorrent {
  _FakeTorrent(this.hash, this.savePath, {this.paused = false});
  final String hash;
  String savePath;
  bool paused;
  final List<TorrentFilePriority> priorities = <TorrentFilePriority>[
    TorrentFilePriority.normal,
    TorrentFilePriority.normal,
  ];
  final List<String> trackers = <String>[];

  /// 模拟私有种子：后端（真实环境是原生 ht_add_trackers）拒绝追加。
  bool isPrivate = false;
}

/// 把真实（新）host 的应答改写成不宣告 [TorrentEngineCapability.leaseOwnerByPeer] 的旧
/// host 的 wire：能力位里没有该键、列表应答没有 `heldElsewhere`、逐种子路由的「有、但不
/// 归你」也只是 [kUnknownRemoteTorrentError]。
final class _OldHostWire extends http.BaseClient {
  final http.Client _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.StreamedResponse response = await _inner.send(request);
    final String path = request.url.path;
    final bool capabilities = path == '/api/capabilities';
    final bool torrentEngine = path.startsWith(kTorrentEngineRoutePrefix);
    if (!capabilities && !torrentEngine) return response;
    final List<int> bytes = await response.stream.toBytes();
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      json = null;
    }
    if (json is Map) {
      final Object? engine = json[kTorrentEngineCapability];
      if (capabilities && engine is Map) engine.remove('leaseOwnerByPeer');
      json.remove(kTorrentListHeldElsewhereKey);
      if (json['error'] == kRemoteTorrentHeldElsewhereError) {
        json['error'] = kUnknownRemoteTorrentError;
      }
    }
    final List<int> body = json is Map ? utf8.encode(jsonEncode(json)) : bytes;
    return http.StreamedResponse(
      Stream<List<int>>.value(body),
      response.statusCode,
      contentLength: body.length,
      request: request,
      headers: <String, String>{
        ...response.headers,
        'content-length': '${body.length}',
      },
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}

class _FakeBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  final Map<String, _FakeTorrent> torrents = <String, _FakeTorrent>{};
  int addCalls = 0;
  int closeCalls = 0;

  /// 非 null 时 [listTorrents] 抛它（host 自己的后端此刻列不出种子）。
  TorrentBackendUnreachable? listFailure;

  /// 非 null 时 [addTorrent] 抛它（host 自己的后端在加种子这一步失败）。
  TorrentBackendUnreachable? addFailure;

  @override
  TorrentBackendCapabilities get capabilities => TorrentBackendCapabilities.all;

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      const TorrentProbeOutcome.ok('libtorrent 2.0-test');
  @override
  Future<bool> prepareCategory(String category) async => true;

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    addCalls++;
    if (addFailure != null) throw addFailure!;
    final String hash = RegExp(
      r'btih:([0-9a-f]{40})',
    ).firstMatch(magnetOrUrl)!.group(1)!;
    if (torrents.containsKey(hash)) return false;
    torrents[hash] = _FakeTorrent(hash, savePath ?? '/default/$category');
    return true;
  }

  @override
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    addCalls++;
    torrents[payload.torrentId!] = _FakeTorrent(
      payload.torrentId!,
      savePath ?? '/default/$category',
    );
    return true;
  }

  @override
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) async {
    addCalls++;
    torrents[payload.torrentId!] = _FakeTorrent(
      payload.torrentId!,
      savePath ?? '/default/$category',
      paused: true,
    );
    return true;
  }

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => listFailure != null
      ? throw listFailure!
      : <TorrentSnapshot>[
          for (final _FakeTorrent t in torrents.values)
            TorrentSnapshot(
              hash: t.hash,
              name: 'name-${t.hash.substring(0, 4)}',
              progress: 0.5,
              phase: t.paused ? TorrentPhase.paused : TorrentPhase.downloading,
              savePath: t.savePath,
              contentPath: '${t.savePath}/x',
              amountLeft: 10,
              totalSizeBytes: 20,
              downRateBps: 7,
              numSeeds: 3,
            ),
        ];

  /// 非 null 时 [listFiles] 抛它（host 自己的后端此刻列不出文件表）。
  TorrentBackendUnreachable? filesFailure;

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async =>
      filesFailure != null
      ? throw filesFailure!
      : <TorrentFileEntry>[
          const TorrentFileEntry(
            name: 'a.mkv',
            size: 10,
            progress: 1,
            index: 0,
          ),
          const TorrentFileEntry(
            name: 'b.mkv',
            size: 10,
            progress: 0,
            index: 1,
          ),
        ];

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async => TorrentStorageResult(ok: true, path: newPath);

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    torrents[torrentId]!.savePath = newSavePath;
    return TorrentStorageResult(ok: true, path: newSavePath);
  }

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async => torrents.remove(torrentId) != null;

  @override
  Future<bool> pauseTorrent(String torrentId) async {
    torrents[torrentId]!.paused = true;
    return true;
  }

  @override
  Future<bool> resumeTorrent(String torrentId) async {
    torrents[torrentId]!.paused = false;
    return true;
  }

  @override
  Future<TorrentTrackerAddResult> addTrackers(
    String torrentId,
    Iterable<String> trackerUrls,
  ) async {
    final _FakeTorrent t = torrents[torrentId]!;
    if (t.isPrivate) return TorrentTrackerAddResult.privateTorrent;
    t.trackers.addAll(trackerUrls);
    return TorrentTrackerAddResult.added;
  }

  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) async =>
      torrents[torrentId]?.priorities;

  @override
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  ) => setFilePriorities(torrentId, <int>[fileIndex], priority);

  @override
  Future<bool> setFilePriorities(
    String torrentId,
    Iterable<int> fileIndexes,
    TorrentFilePriority priority,
  ) async {
    for (final int i in fileIndexes) {
      torrents[torrentId]!.priorities[i] = priority;
    }
    return true;
  }

  @override
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId) async =>
      const <TorrentPeerDetail>[
        TorrentPeerDetail(address: '1.2.3.4', port: 6881, client: 'qB'),
      ];

  @override
  Future<List<TorrentTrackerDetail>?> listTrackers(
    String torrentId,
  ) async => const <TorrentTrackerDetail>[
    TorrentTrackerDetail(url: 'udp://t', status: TorrentTrackerStatus.working),
  ];

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async =>
      const TorrentSessionStatusInfo(dhtEnabled: true, listenPort: 6881);

  @override
  Future<TorrentPieceStates?> pieceStates(String torrentId) async =>
      const TorrentPieceStates(states: <int>[2, 0, 1]);

  @override
  void close() => closeCalls++;
}

class _FakeEngine implements HostTorrentEngine {
  _FakeEngine(this.backend, this._leases, this._paths);

  final _FakeBackend backend;
  final PeerTorrentLeaseStore _leases;
  final HostTorrentPathPolicy _paths;

  @override
  Future<PeerTorrentLeaseStore?> leases() async => _leases;

  @override
  Future<HostTorrentPathPolicy> paths() async => _paths;

  @override
  Future<TorrentEngineCapability> capability() async => TorrentEngineCapability(
    supported: true,
    backend: 'embedded',
    capabilities: backend.capabilities,
    allowedRoots: _paths.roots,
  );

  @override
  Future<R?> withBackend<R>(
    Future<R> Function(TorrentBackend backend) action,
  ) => action(backend);
}

/// 最小合法 v1 .torrent：单文件 `a.txt`。
Uint8List _torrentBytes() {
  final List<int> pieces = List<int>.filled(20, 7);
  final BytesBuilder info = BytesBuilder()
    ..add(
      utf8.encode('d6:lengthi5e4:name5:a.txt12:piece lengthi16384e6:pieces20:'),
    )
    ..add(pieces)
    ..add(utf8.encode('e'));
  return (BytesBuilder()
        ..add(utf8.encode('d4:info'))
        ..add(info.toBytes())
        ..add(utf8.encode('e')))
      .toBytes();
}

String _infoHashOf(Uint8List torrent) {
  // info 字典紧跟在 `d4:info` 之后、到最后一个 `e` 之前。
  final Uint8List info = Uint8List.sublistView(torrent, 7, torrent.length - 1);
  return sha1.convert(info).toString();
}

FushiSyncServer buildServer(HostTorrentEngine engine, String syncDir) =>
    partialSyncServer(
      syncDataDir: syncDir,
      port: 0,
      token: _sharedToken,
      torrentEngine: engine,
      deviceName: 'VM',

      hostId: _hostId,
      pairedPeerCredentialsProvider: (() async =>
          Map<String, String>.of(_pairedPeers)),
    );

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late SyncRepository repo;
  late _FakeBackend backend;
  late PeerTorrentLeaseStore leases;
  late String allowedRoot;
  late FushiSyncServer server;

  setUp(() async {
    _pairedPeers
      ..clear()
      ..addAll(<String, String>{
        'pc-device': _peerToken,
        'phone-device': _otherPeerToken,
      });
    resetRemoteTorrentEngineCapabilityCache();
    tmp = Directory.systemTemp.createTempSync('fushi-torrent-engine-');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    backend = _FakeBackend();
    // host 自己管线的种子：远程不可见。
    backend.torrents[_hostOwnHash] = _FakeTorrent(_hostOwnHash, '/host/own');
    allowedRoot = p.join(tmp.path, 'peer-library');
    leases = PeerTorrentLeaseStore(File(p.join(tmp.path, 'leases.json')));
    server = buildServer(
      _FakeEngine(
        backend,
        leases,
        HostTorrentPathPolicy(<String>[allowedRoot]),
      ),
      p.join(tmp.path, 'sync'),
    );
    await server.start();
  });

  /// 换一个引擎实现重起 host（端口重新分配；客户端按新端口登记）。
  Future<void> restartWith(HostTorrentEngine engine) async {
    await server.stop();
    server = buildServer(engine, p.join(tmp.path, 'sync'));
    await server.start();
    resetRemoteTorrentEngineCapabilityCache();
  }

  tearDown(() async {
    await server.stop();
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<RemoteFushiTorrentBackend> client({
    String token = _peerToken,
    http.Client? plainClient,
  }) async {
    final String url = 'http://127.0.0.1:${server.port}';
    await repo.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: url, deviceName: 'VM', hostId: _hostId, token: token),
    ]);
    final RemoteFushiTorrentBackend b = RemoteFushiTorrentBackend(
      repo: repo,
      host: InterconnectHostRef.persisted(hostId: _hostId, anchorUrl: url),
      plainClient: plainClient,
    );
    addTearDown(b.close);
    return b;
  }

  String magnet(String hash) => 'magnet:?xt=urn:btih:$hash&dn=x';

  test('probe 拿到对端引擎版本，能力位进缓存', () async {
    final RemoteFushiTorrentBackend b = await client();
    expect(
      (await b.probeConnection()).version,
      'Fushi embedded libtorrent 2.0-test',
    );
    expect(b.capability?.allowedRoots, <String>[p.normalize(allowedRoot)]);
    expect(
      b.capability?.effectiveCapabilities.has(
        TorrentEngineFeature.bulkPriority,
      ),
      isTrue,
    );
    expect(b.capabilities.has(TorrentEngineFeature.pause), isTrue);
  });

  test('加种子落进白名单根 → 登记租约；列表只含远程任务', () async {
    final RemoteFushiTorrentBackend b = await client();
    final String save = p.join(allowedRoot, '.fushi-incoming', 'fushi');
    expect(
      await b.addTorrent(magnet(_hashA), category: 'fushi', savePath: save),
      isTrue,
    );
    expect(await leases.contains(_hashA), isTrue);
    expect(
      await PeerTorrentLeaseStore(
        File(p.join(tmp.path, 'leases.json')),
      ).hashes(),
      <String>{_hashA},
      reason: '租约落盘：host 重启后 resume 保留集合里还有它',
    );

    final List<TorrentSnapshot> listed = await b.listTorrents();
    expect(listed.map((TorrentSnapshot s) => s.hash), <String>[_hashA]);
    expect(listed.single.savePath, p.normalize(save));
    expect(listed.single.totalSizeBytes, 20);
    expect(listed.single.numSeeds, 3);
  });

  test('host 自己的后端列不出种子 → 503，远程拿到类型化失败而不是空列表', () async {
    final RemoteFushiTorrentBackend b = await client();
    backend.listFailure = const TorrentBackendUnreachable('qb offline');
    await expectLater(
      b.listTorrents(),
      throwsA(
        isA<TorrentBackendUnreachable>().having(
          (TorrentBackendUnreachable e) => e.reason,
          'reason',
          contains('503'),
        ),
      ),
    );
  });

  test('加种子时 host 列不出种子 → 不登记租约；恢复后重试照样不让接管 host 自己的种子', () async {
    final RemoteFushiTorrentBackend b = await client();
    backend.listFailure = const TorrentBackendUnreachable('qb offline');
    expect(
      await b.addTorrent(magnet(_hostOwnHash), category: 'fushi'),
      isFalse,
    );
    expect(await leases.hashes(), isEmpty, reason: '存在检查在登记租约之前');
    expect(backend.addCalls, 0);

    // 租约没残留，重试时「host 已有同一颗种子」的检查不会被「已租过」跳过。
    backend.listFailure = null;
    expect(
      await b.addTorrent(magnet(_hostOwnHash), category: 'fushi'),
      isFalse,
    );
    expect(await leases.hashes(), isEmpty);
    expect(await b.removeTorrent(_hostOwnHash, deleteFiles: true), isFalse);
    expect(backend.torrents.containsKey(_hostOwnHash), isTrue);
  });

  test('加种子这一步抛错 → 这次新登记的租约回收', () async {
    final RemoteFushiTorrentBackend b = await client();
    backend.addFailure = const TorrentBackendUnreachable('qb offline');
    expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isFalse);
    expect(backend.addCalls, 1);
    expect(await leases.hashes(), isEmpty);

    backend.addFailure = null;
    expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isTrue);
    expect(await leases.contains(_hashA), isTrue);
  });

  test('host 自己的种子远程读不到、删不掉、改不了（但如实答「有、不归你」）', () async {
    final RemoteFushiTorrentBackend b = await client();
    await expectLater(
      b.listFiles(_hostOwnHash),
      throwsA(
        isA<TorrentBackendUnreachable>().having(
          (TorrentBackendUnreachable e) => e.reason,
          'reason',
          contains(kRemoteTorrentHeldElsewhereError),
        ),
      ),
      reason: '不归这台设备，也不能读成「种子里没文件」',
    );
    expect(await b.removeTorrent(_hostOwnHash, deleteFiles: true), isFalse);
    expect(await b.pauseTorrent(_hostOwnHash), isFalse);
    final TorrentStorageResult moved = await b.moveStorage(
      _hostOwnHash,
      allowedRoot,
    );
    expect(moved.ok, isFalse);
    expect(backend.torrents[_hostOwnHash]!.savePath, '/host/own');
  });

  test('host 已有同一颗种子：不让远程接管，不登记租约', () async {
    final RemoteFushiTorrentBackend b = await client();
    expect(
      await b.addTorrent(magnet(_hostOwnHash), category: 'fushi'),
      isFalse,
    );
    expect(await leases.contains(_hostOwnHash), isFalse);
  });

  test('租约按设备隔离：别的已配对设备看不到、改不了、删不掉、也接管不了', () async {
    final RemoteFushiTorrentBackend pc = await client();
    final String save = p.join(allowedRoot, 'pc');
    expect(
      await pc.addTorrent(magnet(_hashA), category: 'fushi', savePath: save),
      isTrue,
    );

    final RemoteFushiTorrentBackend phone = await client(
      token: _otherPeerToken,
    );
    expect(await phone.listTorrents(), isEmpty);
    await expectLater(
      phone.listFiles(_hashA),
      throwsA(isA<TorrentBackendUnreachable>()),
    );
    expect(await phone.torrentPresence(_hashA), TorrentPresence.heldElsewhere);
    expect(await phone.pauseTorrent(_hashA), isFalse);
    expect(
      (await phone.moveStorage(_hashA, p.join(allowedRoot, 'x'))).ok,
      isFalse,
    );
    expect(await phone.removeTorrent(_hashA, deleteFiles: true), isFalse);
    // 同一颗种子再交一次：不接管，不改登记。
    expect(await phone.addTorrent(magnet(_hashA), category: 'fushi'), isFalse);
    expect(backend.torrents[_hashA]!.paused, isFalse);
    expect(backend.torrents[_hashA]!.savePath, p.normalize(save));
    expect(await leases.contains(_hashA), isTrue);

    final RemoteFushiTorrentBackend pcAgain = await client();
    expect(
      (await pcAgain.listTorrents()).map((TorrentSnapshot s) => s.hash),
      <String>[_hashA],
    );
    expect(await pcAgain.pauseTorrent(_hashA), isTrue);
  });

  test('保存目录越出白名单根 → 拒绝，引擎没被调用', () async {
    final RemoteFushiTorrentBackend b = await client();
    expect(
      await b.addTorrent(
        magnet(_hashA),
        category: 'fushi',
        savePath: p.join(tmp.path, 'elsewhere'),
      ),
      isFalse,
    );
    expect(
      await b.addTorrent(
        magnet(_hashA),
        category: 'fushi',
        savePath: p.join(allowedRoot, '..', 'escape'),
      ),
      isFalse,
    );
    expect(backend.addCalls, 0);
    expect(await leases.hashes(), isEmpty);
  });

  test('分类名不能带路径分隔符', () async {
    final RemoteFushiTorrentBackend b = await client();
    expect(await b.prepareCategory('../etc'), isFalse);
    expect(await b.addTorrent(magnet(_hashA), category: 'a/b'), isFalse);
  });

  test('移动越界报原因；白名单内照常移动；改名不许 ..', () async {
    final RemoteFushiTorrentBackend b = await client();
    await b.addTorrent(magnet(_hashA), category: 'fushi');
    final TorrentStorageResult bad = await b.moveStorage(
      _hashA,
      p.join(tmp.path, 'outside'),
    );
    expect(bad.ok, isFalse);
    expect(bad.error, contains('outside'));

    final String target = p.join(allowedRoot, 'Show');
    final TorrentStorageResult ok = await b.moveStorage(_hashA, target);
    expect(ok.ok, isTrue);
    expect(backend.torrents[_hashA]!.savePath, p.normalize(target));

    final TorrentStorageResult escape = await b.renameFile(
      _hashA,
      0,
      '../../evil.mkv',
    );
    expect(escape.ok, isFalse);
    final TorrentStorageResult renamed = await b.renameFile(
      _hashA,
      0,
      'Season 01/E01.mkv',
    );
    expect(renamed.ok, isTrue);
    expect(renamed.path, 'Season 01/E01.mkv');
  });

  test('删除释放租约；暂停 / 恢复 / 优先级 / 详情往返', () async {
    final RemoteFushiTorrentBackend b = await client();
    await b.addTorrent(magnet(_hashA), category: 'fushi');

    expect(await b.pauseTorrent(_hashA), isTrue);
    expect(backend.torrents[_hashA]!.paused, isTrue);
    expect(await b.resumeTorrent(_hashA), isTrue);

    expect(
      await b.setFilePriorities(_hashA, <int>[1], TorrentFilePriority.skip),
      isTrue,
    );
    expect(await b.filePriorities(_hashA), <TorrentFilePriority>[
      TorrentFilePriority.normal,
      TorrentFilePriority.skip,
    ]);
    expect(
      (await b.listFiles(_hashA)).map((TorrentFileEntry f) => f.name),
      <String>['a.mkv', 'b.mkv'],
    );
    expect((await b.listPeers(_hashA))!.single.address, '1.2.3.4');
    expect(
      (await b.listTrackers(_hashA))!.single.status,
      TorrentTrackerStatus.working,
    );
    expect((await b.pieceStates(_hashA))!.states, <int>[2, 0, 1]);
    expect((await b.sessionStatus())!.listenPort, 6881);
    expect(
      await b.addTrackers(_hashA, <String>['udp://x']),
      TorrentTrackerAddResult.added,
    );
    expect(backend.torrents[_hashA]!.trackers, <String>['udp://x']);

    // BUG（私有种子 tracker 注入）：host 端后端拒绝私有种子时，拒绝原因经
    // POST .../trackers 原样回到本机，不会被折成「成功」。
    backend.torrents[_hashA]!.isPrivate = true;
    expect(
      await b.addTrackers(_hashA, <String>['udp://leak']),
      TorrentTrackerAddResult.privateTorrent,
    );
    expect(backend.torrents[_hashA]!.trackers, isNot(contains('udp://leak')));

    expect(await b.removeTorrent(_hashA), isTrue);
    expect(await leases.contains(_hashA), isFalse);
    expect(await b.listTorrents(), isEmpty);
  });

  test('.torrent 以暂停态交给对端：hash 由 host 自己从字节算', () async {
    final RemoteFushiTorrentBackend b = await client();
    final Uint8List bytes = _torrentBytes();
    final String hash = _infoHashOf(bytes);
    final bool ok = await b.addTorrentMetainfoPaused(
      TorrentMetainfoPayload(
        bytes: bytes,
        fileName: 'a.torrent',
        // client 报一个假 id：host 不信它。
        torrentId: 'c' * 40,
      ),
      category: 'fushi',
    );
    expect(ok, isTrue);
    expect(await leases.hashes(), <String>{hash});
    expect(backend.torrents[hash]!.paused, isTrue);
  });

  test('共享 token（非已配对设备凭据）→ 403，客户端只得到失败值', () async {
    final RemoteFushiTorrentBackend b = await client(token: _sharedToken);
    expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isFalse);
    await expectLater(
      b.listTorrents(),
      throwsA(
        isA<TorrentBackendUnreachable>().having(
          (TorrentBackendUnreachable e) => e.reason,
          'reason',
          contains('403'),
        ),
      ),
    );
    expect(backend.addCalls, 0);
  });

  group('app 当 host（AppPeerTorrentEngine）', () {
    test('下载中心没起（租约位置未定）→ 503、能力报不支持、不建后端', () async {
      int built = 0;
      await restartWith(
        AppPeerTorrentEngine(
          leases: () => null,
          roots: () async => <String>[allowedRoot],
          backend: () {
            built++;
            return backend;
          },
          traits: () => (
            backend: 'embedded',
            capabilities: TorrentBackendCapabilities.all,
          ),
        ),
      );
      final RemoteFushiTorrentBackend b = await client();
      final TorrentEngineCapability? cap = await b.refreshCapability();
      expect(cap?.supported, isFalse);
      expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isFalse);
      await expectLater(
        b.listTorrents(),
        throwsA(
          isA<TorrentBackendUnreachable>().having(
            (TorrentBackendUnreachable e) => e.reason,
            'reason',
            contains('503'),
          ),
        ),
      );
      expect(built, 0);
      expect(backend.addCalls, 0);
    });

    test('就绪：与服务端同契约，落盘根取本机根，后端每次用完即关', () async {
      await restartWith(
        AppPeerTorrentEngine(
          leases: () => leases,
          roots: () async => <String>[allowedRoot],
          backend: () => backend,
          // 内置引擎没起 session 时能力未知：如实报 null。
          traits: () => (backend: 'embedded', capabilities: null),
        ),
      );
      final RemoteFushiTorrentBackend b = await client();
      final TorrentEngineCapability? cap = await b.refreshCapability();
      expect(cap?.supported, isTrue);
      expect(cap?.backend, 'embedded');
      expect(cap?.capabilities, isNull);
      expect(cap?.effectiveCapabilities, TorrentBackendCapabilities.all);
      // 未知按乐观处理
      expect(b.capabilities.has(TorrentEngineFeature.detail), isTrue);
      expect(cap?.allowedRoots, <String>[p.normalize(allowedRoot)]);

      final String save = p.join(allowedRoot, 'Show');
      expect(
        await b.addTorrent(magnet(_hashA), category: 'fushi', savePath: save),
        isTrue,
      );
      expect(await leases.contains(_hashA), isTrue);
      expect(backend.closeCalls, greaterThan(0));
      expect(
        await b.addTorrent(
          magnet('c' * 40),
          category: 'fushi',
          savePath: p.join(tmp.path, 'outside'),
        ),
        isFalse,
      );
      expect(
        (await b.listTorrents()).map((TorrentSnapshot t) => t.hash),
        <String>[_hashA],
      );
    });

    test('本机没有可借的后端（例如自己也在借别人的）→ 不支持', () async {
      await restartWith(
        AppPeerTorrentEngine(
          leases: () => leases,
          roots: () async => <String>[allowedRoot],
          backend: () => null,
          traits: () => null,
        ),
      );
      final RemoteFushiTorrentBackend b = await client();
      expect((await b.refreshCapability())?.supported, isFalse);
      expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isFalse);
    });
  });

  group('租约认主（peerId，不随口令轮换）', () {
    test('同一台设备重新配对换了口令：租约照旧是它的，全部远程操作照常', () async {
      final RemoteFushiTorrentBackend before = await client();
      expect(
        await before.addTorrent(magnet(_hashA), category: 'fushi'),
        isTrue,
      );
      expect(
        (await leases.all()).single.owner,
        'pc-device',
        reason: 'owner 是配对记录的 peerId，不是口令指纹',
      );

      // 重新配对：peerId 不变，口令轮换（旧口令作废）。
      const String rotated = 'peer-token-of-pc-after-repair';
      _pairedPeers['pc-device'] = rotated;
      server.invalidatePeerTokenCache();

      final RemoteFushiTorrentBackend after = await client(token: rotated);
      expect(
        (await after.listTorrents()).map((TorrentSnapshot s) => s.hash),
        <String>[_hashA],
      );
      expect(await after.listFiles(_hashA), hasLength(2));
      expect(await after.pauseTorrent(_hashA), isTrue);
      expect(await after.removeTorrent(_hashA), isTrue);
      expect(await leases.hashes(), isEmpty);
    });

    test('v1 文件（owner = 凭据指纹）：仍配对着的换算成 peerId；旧口令已作废的成无主，'
        '由点名它的已配对设备认领，之后别的设备看不到', () async {
      final File file = File(p.join(tmp.path, 'v1.json'));
      // A：pc 现在这枚口令加的；C：pc 重新配对前的旧口令加的（BUG-5589 的 134 颗）；
      // D：phone 现在这枚口令加的。
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'leases': <Map<String, Object?>>[
            <String, Object?>{
              'hash': _hashA,
              'owner': _fingerprint(_peerToken),
              'createdAt': 1,
            },
            <String, Object?>{
              'hash': _hashC,
              'owner': _fingerprint('peer-token-of-pc-before-repair'),
              'createdAt': 2,
            },
            <String, Object?>{
              'hash': _hashD,
              'owner': _fingerprint(_otherPeerToken),
              'createdAt': 3,
            },
          ],
        }),
      );
      for (final String h in <String>[_hashA, _hashC, _hashD]) {
        backend.torrents[h] = _FakeTorrent(h, '/peer/$h');
      }
      final PeerTorrentLeaseStore v1 = PeerTorrentLeaseStore(file);
      expect(await v1.hashes(), <String>{
        _hashA,
        _hashC,
        _hashD,
      }, reason: 'resume 保留集合不分设备，换算前就读得到全集');
      await expectLater(
        v1.ownedBy(_hashA, 'pc-device'),
        throwsStateError,
        reason: '换算前不拿指纹和 peerId 互相比',
      );
      await restartWith(
        _FakeEngine(backend, v1, HostTorrentPathPolicy(<String>[allowedRoot])),
      );

      final RemoteFushiTorrentBackend pc = await client();
      // 不点名的列表只有已经认定是它的；无主的不出现。
      expect(
        (await pc.listTorrents()).map((TorrentSnapshot s) => s.hash),
        <String>[_hashA],
      );
      Map<String, String?> owners(Iterable<PeerTorrentLease> all) =>
          <String, String?>{
            for (final PeerTorrentLease l in all) l.hash: l.owner,
          };
      expect(owners(await v1.all()), <String, String?>{
        _hashA: 'pc-device',
        _hashC: null,
        _hashD: 'phone-device',
      });
      final Object? onDisk = jsonDecode(await file.readAsString());
      expect((onDisk! as Map<String, Object?>)['version'], 2);
      expect(
        owners(decodePeerTorrentLeases(onDisk)),
        owners(await v1.all()),
        reason: '换算结果落盘成 v2，只做一次',
      );

      // pc 的任务行还记着 C：按 infohash 点名 → 认领，文件表 / 改动全部恢复。
      expect(await pc.listFiles(_hashC), hasLength(2));
      expect((await v1.all())[1].owner, 'pc-device');
      expect(
        (await pc.listTorrents(hashes: <String>{_hashC})).single.hash,
        _hashC,
      );
      expect(await pc.pauseTorrent(_hashC), isTrue);
      // 别的设备的租约点名也认领不走；host 如实答「有、但不归你」。
      await expectLater(
        pc.listFiles(_hashD),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
      expect(await pc.torrentPresence(_hashD), TorrentPresence.heldElsewhere);
      expect(await pc.pauseTorrent(_hashD), isFalse);

      final RemoteFushiTorrentBackend phone = await client(
        token: _otherPeerToken,
      );
      // 无主租约已被 pc 认领走：对 phone 是「有、但不归你」，不是「不在」——phone 的
      // 补搬 / 摘种子不能据此绕过引擎动这颗的文件。
      await expectLater(
        phone.listFiles(_hashC),
        throwsA(isA<TorrentBackendUnreachable>()),
        reason: '已被 pc 认领',
      );
      expect(
        await phone.torrentPresence(_hashC),
        TorrentPresence.heldElsewhere,
      );
      expect(
        (await phone.listTorrents()).map((TorrentSnapshot s) => s.hash),
        <String>[_hashD],
      );
      expect(owners(await PeerTorrentLeaseStore(file).all()), <String, String?>{
        _hashA: 'pc-device',
        _hashC: 'pc-device',
        _hashD: 'phone-device',
      }, reason: '认领落盘');
    });

    test('无主租约：按 hashes 点名的列表、再交同一颗种子都认领', () async {
      final File file = File(p.join(tmp.path, 'v1-claim.json'));
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'leases': <Map<String, Object?>>[
            for (final String h in <String>[_hashC, _hashD])
              <String, Object?>{
                'hash': h,
                'owner': _fingerprint('revoked-credential'),
                'createdAt': 1,
              },
          ],
        }),
      );
      for (final String h in <String>[_hashC, _hashD]) {
        backend.torrents[h] = _FakeTorrent(h, '/peer/$h');
      }
      final PeerTorrentLeaseStore v1 = PeerTorrentLeaseStore(file);
      await restartWith(
        _FakeEngine(backend, v1, HostTorrentPathPolicy(<String>[allowedRoot])),
      );
      final RemoteFushiTorrentBackend pc = await client();
      expect(await pc.listTorrents(), isEmpty);
      expect(
        (await pc.listTorrents(hashes: <String>{_hashC})).single.hash,
        _hashC,
      );
      expect(await v1.ownedBy(_hashC, 'pc-device'), isTrue);
      // 再交 D：种子已在 host 上、租约无主 → 认领后按「已租过」走到后端（不是按
      // 「别的设备的种子」提前拒掉），结果是后端自己对重复添加的回答。
      await pc.addTorrent(magnet(_hashD), category: 'fushi');
      expect(backend.addCalls, 1);
      expect(await v1.ownedBy(_hashD, 'pc-device'), isTrue);
      expect(await v1.hashes(), <String>{_hashC, _hashD});
    });

    test('读配对表失败：换算不落盘，下一次请求再来', () async {
      final File file = File(p.join(tmp.path, 'v1-retry.json'));
      final String v1Text = jsonEncode(<String, Object?>{
        'version': 1,
        'leases': <Map<String, Object?>>[
          <String, Object?>{'hash': _hashA, 'owner': 'fp-pc', 'createdAt': 1},
        ],
      });
      await file.writeAsString(v1Text);
      final PeerTorrentLeaseStore store = PeerTorrentLeaseStore(file);
      await expectLater(
        store.resolveLegacyOwners(() async => throw StateError('db closed')),
        throwsStateError,
      );
      expect(await file.readAsString(), v1Text);
      await expectLater(store.add(_hashC, owner: 'pc'), throwsStateError);

      int reads = 0;
      Future<Map<String, String>> peerIds() async {
        reads++;
        return <String, String>{'fp-pc': 'pc-device'};
      }

      await store.resolveLegacyOwners(peerIds);
      await store.resolveLegacyOwners(peerIds);
      expect(reads, 1, reason: '换算只做一次');
      expect(await store.ownedBy(_hashA, 'pc-device'), isTrue);
      expect(
        await PeerTorrentLeaseStore(file).ownedBy(_hashA, 'pc-device'),
        isTrue,
        reason: 'v2 文件重开后不需要再换算',
      );
    });
  });

  group('种子在不在（torrentPresence）：只有宣告了 leaseOwnerByPeer 的 host 的「没有」是确证', () {
    test('新 host 宣告该特性：自己的 → present；引擎里没有 → absent；host 自己的 / '
        '被别的已配对设备认领走的 → heldElsewhere', () async {
      final RemoteFushiTorrentBackend pc = await client();
      expect((await pc.refreshCapability())?.leaseOwnerByPeer, isTrue);
      expect(await pc.addTorrent(magnet(_hashA), category: 'fushi'), isTrue);
      expect(await pc.torrentPresence(_hashA), TorrentPresence.present);
      expect(await pc.torrentPresence(_hashC), TorrentPresence.absent);
      expect(
        await pc.torrentPresence(_hostOwnHash),
        TorrentPresence.heldElsewhere,
      );

      // 这颗归 phone（它交来的，或无主租约被它先点名认领走）：对 pc 是「有、不归你」，
      // 不是「不在」。
      final RemoteFushiTorrentBackend phone = await client(
        token: _otherPeerToken,
      );
      expect(await phone.addTorrent(magnet(_hashD), category: 'fushi'), isTrue);
      expect(await phone.torrentPresence(_hashD), TorrentPresence.present);
      // client() 换的是本机登记的凭据：重建一次 pc 的连接再问。
      final RemoteFushiTorrentBackend pcAgain = await client();
      expect(
        await pcAgain.torrentPresence(_hashD),
        TorrentPresence.heldElsewhere,
      );
      expect(
        (await pcAgain.listTorrents(hashes: <String>{_hashD})),
        isEmpty,
        reason: '列表照旧只含自己的租约',
      );
    });

    test('新客户端 + 不宣告该特性的旧 host：列表里没有只能答 unconfirmed', () async {
      final _OldHostWire oldHost = _OldHostWire();
      addTearDown(oldHost.close);
      final RemoteFushiTorrentBackend b = await client(plainClient: oldHost);
      expect((await b.refreshCapability())?.leaseOwnerByPeer, isFalse);
      expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isTrue);
      expect(await b.torrentPresence(_hashA), TorrentPresence.present);
      expect(
        await b.torrentPresence(_hashC),
        TorrentPresence.unconfirmed,
        reason: '旧 host 的「没有」不能当确证',
      );
      expect(
        await b.torrentPresence(_hostOwnHash),
        TorrentPresence.unconfirmed,
        reason: '旧 host 对引擎里有的别人的种子同样只答「列表里没有」',
      );
    });

    test('host 列不出种子 → 抛，不是 absent', () async {
      final RemoteFushiTorrentBackend b = await client();
      backend.listFailure = const TorrentBackendUnreachable('qb offline');
      await expectLater(
        b.torrentPresence(_hashC),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
    });
  });

  group('文件表列不出来是失败，不是「种子里没文件」', () {
    test('host 连不上 → 抛 TorrentBackendUnreachable', () async {
      final RemoteFushiTorrentBackend b = await client();
      expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isTrue);
      await server.stop();
      await expectLater(
        b.listFiles(_hashA),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
    });

    test('凭据不够（共享 token → 403）→ 抛，不折成空列表', () async {
      final RemoteFushiTorrentBackend b = await client(token: _sharedToken);
      await expectLater(
        b.listFiles(_hashA),
        throwsA(
          isA<TorrentBackendUnreachable>().having(
            (TorrentBackendUnreachable e) => e.reason,
            'reason',
            contains('403'),
          ),
        ),
      );
    });

    test('host 自己的后端列不出文件表 → 503 → 抛', () async {
      final RemoteFushiTorrentBackend b = await client();
      expect(await b.addTorrent(magnet(_hashA), category: 'fushi'), isTrue);
      backend.filesFailure = const TorrentBackendUnreachable('qb offline');
      await expectLater(
        b.listFiles(_hashA),
        throwsA(
          isA<TorrentBackendUnreachable>().having(
            (TorrentBackendUnreachable e) => e.reason,
            'reason',
            contains('503'),
          ),
        ),
      );
    });

    test('引擎里没有这颗 → 空列表（连上了，确实没有）；有、但不归这台设备 → 抛', () async {
      final RemoteFushiTorrentBackend b = await client();
      expect(await b.listFiles(_hashC), isEmpty);
      await expectLater(
        b.listFiles(_hostOwnHash),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
    });
  });

  test('租约变更回调带着全部 hash（宿主据此即时更新 resume 保留集合）', () async {
    final List<Set<String>> seen = <Set<String>>[];
    final PeerTorrentLeaseStore store = PeerTorrentLeaseStore(
      File(p.join(tmp.path, 'cb.json')),
      onChanged: seen.add,
    );
    await store.add(_hashA, owner: 'o');
    await store.add(_hostOwnHash, owner: 'o');
    await store.remove(_hashA);
    expect(seen, <Set<String>>[
      <String>{_hashA},
      <String>{_hashA, _hostOwnHash},
      <String>{_hostOwnHash},
    ]);
  });
}
