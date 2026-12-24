/// `fushi_server sync …`：服务端**作为互联 client** 去同步另一台 host。
///
/// 范围：只做聚合维度（学习统计 + 收藏词 / 收藏句，`/api/library/aggregate`）。
/// 书 / 视频 / 合集 / 标签等维度的 client 侧编排（`InterconnectSyncBackend` +
/// `SyncOrchestrator`，含合集基线 `SyncRepository`）全在 `fushi/` 里，无头服务端
/// 用不了；聚合维度的通道无关核心 `AggregateSyncService` 在引擎里，这里只补传输。
///
/// 凭据（服务端此前没有「作为 client 已配对」的存储）：
/// - `sync pair <url> --fingerprint <sha256>`：走引擎的 v2 配对（`FushiPairV2Client`，
///   指纹钉扎、PIN 只过 HMAC proof，需要 host 上的人点同意），拿到的 per-peer token
///   落 `<support>/interconnect_client/peers.json`（0600，**不进偏好表**——偏好表会被
///   备份 / Profile 迁移带出机器）；
/// - 或者跳过配对，用环境变量 `FUSHI_SYNC_TOKEN` 直接给 token（不进 argv）。
///
/// TLS：https 端点一律钉扎证书指纹（`createPinnedHttpClient`），没有指纹就拒绝，
/// 不做盲 TOFU。明文 http 必须显式 `--allow-http`（token 会明文过线）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart'
    show SyncKindId, syncLiveEndpointPath;
import 'package:fushi_engine/sync/pairing/fushi_pair_v2_client.dart';
import 'package:fushi_engine/sync/pairing/interconnect_device_key.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_server/src/credential_http_proxy.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_server/src/server_paths.dart';

/// 直接给 token 的环境变量（优先于已配对记录）。
const String kSyncTokenEnv = 'FUSHI_SYNC_TOKEN';

/// 互联 Basic 鉴权的固定用户名（与 app `InterconnectSyncBackend` 同值）。
const String _interconnectUser = 'hibiki';

const Duration _requestTimeout = Duration(seconds: 60);

/// 归一化 host 根地址：只收 http / https、有 host、无 path / query；去尾斜杠。
/// 不合法返回 null。
Uri? normalizeSyncPeerUrl(String raw) {
  final Uri? uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  if (uri.query.isNotEmpty || uri.fragment.isNotEmpty) return null;
  final String path = uri.path.replaceAll(RegExp(r'/+$'), '');
  if (path.isNotEmpty) return null;
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  );
}

/// 一台已配对 host 的凭据。
class SyncPeerCredential {
  const SyncPeerCredential({
    required this.url,
    required this.token,
    this.fingerprint,
    this.pairedAt = 0,
  });

  factory SyncPeerCredential.fromJson(Map<String, Object?> j) =>
      SyncPeerCredential(
        url: j['url']! as String,
        token: j['token']! as String,
        fingerprint: j['fingerprint'] as String?,
        pairedAt: (j['pairedAt'] as num?)?.toInt() ?? 0,
      );

  final String url;
  final String token;
  final String? fingerprint;
  final int pairedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'token': token,
    if (fingerprint != null) 'fingerprint': fingerprint,
    'pairedAt': pairedAt,
  };
}

/// `<support>/interconnect_client/peers.json`：服务端作为 client 的配对凭据。
class SyncPeerCredentialStore {
  SyncPeerCredentialStore(this.file);

  factory SyncPeerCredentialStore.under(Directory support) =>
      SyncPeerCredentialStore(
        File(
          p.join(
            ServerStorageArea.interconnectClient.pathUnder(support.path),
            'peers.json',
          ),
        ),
      );

  final File file;

  /// 文件坏了抛 [FormatException]（不静默当空——那会让下一次 [save] 抹掉其余凭据）。
  Future<List<SyncPeerCredential>> load() async {
    if (!await file.exists()) return <SyncPeerCredential>[];
    final Object? decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map || decoded['peers'] is! List) {
      throw FormatException(
        tr(
          '凭据文件形状不对: ${file.path}',
          'Malformed credentials file: ${file.path}',
        ),
      );
    }
    return <SyncPeerCredential>[
      for (final Object? row in decoded['peers'] as List<Object?>)
        if (row is Map)
          SyncPeerCredential.fromJson(row.cast<String, Object?>()),
    ];
  }

  Future<SyncPeerCredential?> find(String url) async {
    for (final SyncPeerCredential c in await load()) {
      if (c.url == url) return c;
    }
    return null;
  }

  Future<void> save(List<SyncPeerCredential> peers) async {
    await file.parent.create(recursive: true);
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'peers': <Object?>[
          for (final SyncPeerCredential c in peers) c.toJson(),
        ],
      }),
      flush: true,
    );
    if (!Platform.isWindows) {
      // token 等同密码：只给属主读写。chmod 失败就不落盘（宁可报错也不留可读的凭据）。
      final ProcessResult r = await Process.run('chmod', <String>[
        '600',
        tmp.path,
      ]);
      if (r.exitCode != 0) {
        await tmp.delete();
        throw FileSystemException(
          tr('chmod 600 失败: ${r.stderr}', 'chmod 600 failed: ${r.stderr}'),
          tmp.path,
        );
      }
    }
    await tmp.rename(file.path);
  }

  Future<void> upsert(SyncPeerCredential credential) async {
    final List<SyncPeerCredential> peers =
        (await load())
            .where((SyncPeerCredential c) => c.url != credential.url)
            .toList()
          ..add(credential);
    await save(peers);
  }

  Future<bool> remove(String url) async {
    final List<SyncPeerCredential> peers = await load();
    final List<SyncPeerCredential> kept = peers
        .where((SyncPeerCredential c) => c.url != url)
        .toList();
    if (kept.length == peers.length) return false;
    await save(kept);
    return true;
  }
}

/// 传输层失败，带建议退出码。
class SyncRemoteException implements Exception {
  const SyncRemoteException(this.exitCode, this.message);

  final ExitCode exitCode;
  final String message;

  @override
  String toString() => message;
}

/// host 聚合端点的路径：取自同步种类登记表，不在 CLI 里另写一份。
final String _aggregatePath = syncLiveEndpointPath(SyncKindId.aggregate);

/// host 聚合端点的读写。只搬报文体字节（UTF-8 JSON），编解码见
/// `aggregate_wire_codec.dart`——与 app 互联通道同一契约（HBK-AUDIT-028）。
abstract class AggregateRemote {
  /// host 的聚合快照报文体；老 host 无端点（404）= [AggregateRemoteEndpointMissing]。
  Future<AggregateRemoteRead> fetch();

  /// 推合并结果，返回 host 的回执；老 host 没有 = null。
  Future<AggregatePushReceipt?> push(Uint8List body);

  void close();
}

/// 经 dart:io 直连 host：https 用钉扎客户端，http（已显式允许）用裸客户端。
class HttpAggregateRemote implements AggregateRemote {
  HttpAggregateRemote({
    required this.baseUrl,
    required String token,
    String? fingerprint,
  }) : _auth =
           'Basic ${base64Encode(utf8.encode('$_interconnectUser:$token'))}',
       // 每个请求都带 host token：明文 / 回环目标恒直连，https 才跟随环境代理（CONNECT
       // 隧道 + 指纹钉扎，代理读不到 token），见 credential_http_proxy.dart。
       _client = withCredentialProxyPolicy(
         fingerprint == null
             ? (createTrustedHttpClient()
                 ..connectionTimeout = const Duration(seconds: 15))
             : createPinnedHttpClient(
                 expectedFingerprint: fingerprint,
                 connectionTimeout: const Duration(seconds: 15),
               ),
       );

  final Uri baseUrl;
  final String _auth;
  final HttpClient _client;

  Uri get _endpoint => baseUrl.replace(path: _aggregatePath);

  Future<HttpClientResponse> _send(String method, {Uint8List? body}) async {
    try {
      final HttpClientRequest req = await _client
          .openUrl(method, _endpoint)
          .timeout(_requestTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, _auth);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.headers.set(kAggregateReceiptRequestHeader, '1');
        req.contentLength = body.length;
        req.add(body);
      }
      return await req.close().timeout(_requestTimeout);
    } on TlsException catch (e) {
      throw SyncRemoteException(
        kExitUnavailable,
        tr(
          'TLS 握手失败（证书指纹不符或链路被拦）: ${e.message}',
          'TLS handshake failed (certificate fingerprint mismatch or the connection was intercepted): ${e.message}',
        ),
      );
    } on SocketException catch (e) {
      throw SyncRemoteException(
        kExitUnavailable,
        tr('连不上 $baseUrl: ${e.message}', 'Cannot reach $baseUrl: ${e.message}'),
      );
    } on TimeoutException {
      throw SyncRemoteException(
        kExitUnavailable,
        tr('请求 $baseUrl 超时', 'Request to $baseUrl timed out'),
      );
    }
  }

  void _checkStatus(HttpClientResponse res, String what) {
    if (res.statusCode == HttpStatus.unauthorized ||
        res.statusCode == HttpStatus.forbidden) {
      throw SyncRemoteException(
        kExitUnavailable,
        tr(
          '$what 被拒（${res.statusCode}）：token 无效或已被吊销，重新 sync pair',
          '$what was rejected (${res.statusCode}): the token is invalid or revoked, run sync pair again',
        ),
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SyncRemoteException(
        kExitFailure,
        tr(
          '$what 失败: HTTP ${res.statusCode}',
          '$what failed: HTTP ${res.statusCode}',
        ),
      );
    }
  }

  @override
  Future<AggregateRemoteRead> fetch() async {
    final HttpClientResponse res = await _send('GET');
    if (res.statusCode == HttpStatus.notFound) {
      await res.drain<void>();
      return const AggregateRemoteEndpointMissing();
    }
    _checkStatus(res, 'GET $_aggregatePath');
    final BytesBuilder body = await res.fold<BytesBuilder>(
      BytesBuilder(copy: false),
      (BytesBuilder b, List<int> chunk) => b..add(chunk),
    );
    return AggregateRemoteSnapshot(
      body.takeBytes(),
      etag: res.headers.value(HttpHeaders.etagHeader),
      acceptance: res.headers.value(kAggregateAcceptanceHeader),
    );
  }

  @override
  Future<AggregatePushReceipt?> push(Uint8List body) async {
    final HttpClientResponse res = await _send('PUT', body: body);
    final String reply = await utf8.decodeStream(res);
    _checkStatus(res, 'PUT $_aggregatePath');
    return reply.isEmpty
        ? null
        : parseRemoteJson(
            'PUT $_aggregatePath',
            jsonDecode(reply),
            AggregatePushReceipt.fromJson,
          );
  }

  @override
  void close() => _client.close(force: true);
}

/// 一份快照里各家族的条数（输出用）。
Map<String, int> aggregateSnapshotCounts(AggregateSnapshot s) => <String, int>{
  'studySegments': s.studySegments.length,
  'studySegmentTombstones': s.studySegmentTombstones.length,
  'readingStats': s.readingStats.length,
  'videoStats': s.videoStats.length,
  'miningStats': s.miningStats.length,
  'lookupMiningCounters': s.lookupMiningCounters.length,
  'favoriteWords': s.favoriteWords.length,
  'favoriteSentences': s.favoriteSentences.length,
};

/// 跑一次聚合同步。默认只拉（host 快照折进本机 DB，只增不减、幂等，不写 host）；
/// [push] 时走与 app 互联通道同一个 [AggregateSyncService.syncOverClient]
/// （拉 → 并集 → 写回本机 → host 缺的行推回去，不缺就不推）。
///
/// 老 host 无聚合端点时两种模式都抛 [SyncRemoteException]（69）：host 上 GET 与 PUT
/// 是同一个处理器，GET 404 时 PUT 也必然 404，没有可退化的路径。
Future<Map<String, Object?>> runAggregatePull(
  FushiDatabase db,
  AggregateRemote remote, {
  bool push = false,
  bool stats = true,
  bool favorites = true,
  bool webHistory = false,
}) async {
  final AggregateSyncService service = AggregateSyncService(db);
  if (push) {
    Uint8List? fetched;
    bool pushed = false;
    final AggregateLiveSyncOutcome outcome = await service.syncOverClient(
      fetchRemote: ({String? ifNoneMatch}) async {
        final AggregateRemoteRead read = await remote.fetch();
        if (read is AggregateRemoteSnapshot) fetched = read.body;
        return read;
      },
      pushMerged: (Uint8List body, {String? heldEtag}) async {
        final AggregatePushReceipt? receipt = await remote.push(body);
        pushed = true;
        return receipt;
      },
      shareStats: stats,
      shareFavorites: favorites,
      shareWebHistory: webHistory,
    );
    if (outcome == AggregateLiveSyncOutcome.endpointMissing) {
      throw _aggregateEndpointMissing();
    }
    final Uint8List? pulled = fetched;
    return <String, Object?>{
      'mode': 'push',
      'hostHasEndpoint': true,
      'pulled': pulled == null
          ? null
          : aggregateSnapshotCounts(
              (decodeAggregateWireSnapshot(pulled) ?? const AggregateSnapshot())
                  .select(
                    stats: stats,
                    favorites: favorites,
                    webHistory: webHistory,
                  ),
            ),
      'pushed': pushed,
    };
  }
  final Uint8List body = switch (await remote.fetch()) {
    AggregateRemoteSnapshot(:final Uint8List body) => body,
    AggregateRemoteEndpointMissing() => throw _aggregateEndpointMissing(),
    AggregateRemoteNotModified() ||
    AggregateRemoteDelta() => throw const FormatException(
      'aggregate: no snapshot for an unconditional request',
    ),
  };
  // 顶层非 object 的报文体按 fromJson 同律当空快照；非法 JSON 抛 FormatException。
  final AggregateSnapshot incoming =
      (decodeAggregateWireSnapshot(body) ?? const AggregateSnapshot()).select(
        stats: stats,
        favorites: favorites,
        webHistory: webHistory,
      );
  await service.foldIntoLocal(incoming);
  return <String, Object?>{
    'mode': 'pull',
    'hostHasEndpoint': true,
    'pulled': aggregateSnapshotCounts(incoming),
    'pushed': false,
  };
}

SyncRemoteException _aggregateEndpointMissing() => SyncRemoteException(
  kExitUnavailable,
  tr(
    'host 没有 $_aggregatePath 端点（版本过旧），无法同步',
    'The host has no $_aggregatePath endpoint (version too old), cannot sync',
  ),
);

/// 解析出的同步目标。
typedef SyncTarget = ({Uri url, String token, String? fingerprint});

/// 由命令行 + 环境变量 + 已配对记录解出目标；失败返回 (null, 退出码, 原因)。
Future<(SyncTarget?, ExitCode, String)> resolveSyncTarget({
  required String rawUrl,
  required String? fingerprintArg,
  required bool allowHttp,
  required String? envToken,
  required SyncPeerCredentialStore store,
}) async {
  final Uri? url = normalizeSyncPeerUrl(rawUrl);
  if (url == null) {
    return (
      null,
      kExitUsage,
      tr(
        '不是合法的 host 根地址: $rawUrl（形如 https://192.168.1.5:38765）',
        'Not a valid host root URL: $rawUrl (expected something like https://192.168.1.5:38765)',
      ),
    );
  }
  final SyncPeerCredential? saved = await store.find(url.toString());
  final String? fingerprint =
      (fingerprintArg != null && fingerprintArg.trim().isNotEmpty)
      ? fingerprintArg.trim()
      : saved?.fingerprint;
  if (url.scheme == 'https') {
    if (fingerprint == null || fingerprint.isEmpty) {
      return (
        null,
        kExitUsage,
        tr(
          'https 互联端点是自签证书，必须用 --fingerprint <sha256> 钉扎（host 的配对页 / status 里有）',
          'The https interconnect endpoint uses a self-signed certificate, so it must be pinned with --fingerprint <sha256> (shown on the host pairing page / in status)',
        ),
      );
    }
    final String? savedFp = saved?.fingerprint;
    if (savedFp != null && !fingerprintEquals(savedFp, fingerprint)) {
      return (
        null,
        kExitFailure,
        tr(
          '--fingerprint 与已配对记录的指纹不符；确认 host 换过证书后先 sync forget 再重新配对',
          '--fingerprint does not match the paired record; if the host changed its certificate, run sync forget first and pair again',
        ),
      );
    }
  } else {
    if (!allowHttp) {
      return (
        null,
        kExitUsage,
        tr(
          '明文 http 会让 token 明文过线；确认在可信网络里再加 --allow-http',
          'Plain http sends the token in cleartext; add --allow-http only on a trusted network',
        ),
      );
    }
    if (fingerprintArg != null) {
      return (
        null,
        kExitUsage,
        tr(
          'http 端点没有证书，--fingerprint 无意义',
          'An http endpoint has no certificate, so --fingerprint is meaningless',
        ),
      );
    }
  }
  final String? token = (envToken != null && envToken.isNotEmpty)
      ? envToken
      : saved?.token;
  if (token == null || token.isEmpty) {
    return (
      null,
      kExitUnavailable,
      tr(
        '没有 $url 的凭据：先 sync pair $url --fingerprint …，或设置环境变量 $kSyncTokenEnv',
        'No credentials for $url: run sync pair $url --fingerprint … first, or set the environment variable $kSyncTokenEnv',
      ),
    );
  }
  return (
    (
      url: url,
      token: token,
      fingerprint: url.scheme == 'https' ? fingerprint : null,
    ),
    kExitOk,
    '',
  );
}

/// 配对失败原因 → (退出码, 说明)。
(ExitCode, String) describePairFailure(String reason) => switch (reason) {
  'pin' => (kExitFailure, tr('PIN 不对', 'Wrong PIN')),
  'declined' => (
    kExitFailure,
    tr('host 上拒绝了配对', 'The host declined the pairing'),
  ),
  'cancelled' => (kExitFailure, tr('已取消', 'Cancelled')),
  'unavailable' => (
    kExitUnavailable,
    tr(
      'host 没有配对审批界面（无头 host / 旧版本），无法配对',
      'The host has no pairing approval UI (headless host / old version), cannot pair',
    ),
  ),
  'rate_limited' => (
    kExitUnavailable,
    tr(
      'PIN 连错太多次，host 暂时锁定了这个来源，稍后再试',
      'Too many wrong PINs; the host has temporarily locked this source, try again later',
    ),
  ),
  'tls' => (
    kExitUnavailable,
    tr(
      'TLS 握手失败：证书指纹不符或链路被拦',
      'TLS handshake failed: certificate fingerprint mismatch or the connection was intercepted',
    ),
  ),
  'timeout' => (
    kExitUnavailable,
    tr(
      '等待 host 应答超时（host 上的人没点同意？）',
      'Timed out waiting for the host to answer (did nobody approve on the host?)',
    ),
  ),
  _ => (kExitUnavailable, tr('配对失败（$reason）', 'Pairing failed ($reason)')),
};

class SyncModule extends CliModule {
  const SyncModule({this.env, this.remoteFactory, this.readPin});

  /// 测试注入点：环境变量表 / 传输 / PIN 输入。
  final Map<String, String>? env;
  final AggregateRemote Function(SyncTarget target)? remoteFactory;
  final Future<String?> Function()? readPin;

  @override
  List<String> get commands => const <String>['sync'];

  @override
  void register(ArgParser parser) {
    final ArgParser sync = parser.addCommand('sync');
    addJsonFlag(sync.addCommand('pull'))
      ..addOption(
        'fingerprint',
        help: tr(
          'host 证书 SHA-256 指纹（https 必填，已配对时可省）',
          'Host certificate SHA-256 fingerprint (required for https, optional once paired)',
        ),
      )
      ..addFlag(
        'allow-http',
        negatable: false,
        help: tr('允许明文 http 端点', 'Allow plain http endpoints'),
      )
      ..addFlag(
        'push',
        negatable: false,
        help: tr(
          '双向：合并结果再推回 host（缺省只拉）',
          'Two-way: push the merged result back to the host (default is pull only)',
        ),
      )
      ..addFlag(
        'stats',
        defaultsTo: true,
        help: tr('同步学习统计', 'Sync learning stats'),
      )
      ..addFlag(
        'favorites',
        defaultsTo: true,
        help: tr(
          '同步收藏词 / 收藏句 / 浏览器书签',
          'Sync favorite words / sentences / browser bookmarks',
        ),
      )
      ..addFlag(
        'web-history',
        defaultsTo: false,
        help: tr(
          '同步浏览器历史（默认关：浏览轨迹须显式开启）',
          'Sync browser history (off by default: browsing traces must be enabled explicitly)',
        ),
      );
    addJsonFlag(sync.addCommand('pair')).addOption(
      'fingerprint',
      help: tr(
        'host 证书 SHA-256 指纹（必填，从 host 的配对页抄）',
        'Host certificate SHA-256 fingerprint (required, copy it from the host pairing page)',
      ),
    );
    addJsonFlag(sync.addCommand('peers'));
    sync
        .addCommand('forget')
        .addFlag(
          'yes',
          abbr: 'y',
          negatable: false,
          help: tr('确认删除这份配对凭据', 'confirm deleting this pairing'),
        );
  }

  @override
  String get usage => tr(
    '''
sync pair <https://host:port> --fingerprint <sha256>
    以本服务端身份向另一台 host 配对（host 上需点同意；要 PIN 时从 stdin 读）
sync pull <url> [--fingerprint <sha256>] [--allow-http] [--push] [--no-stats] [--no-favorites] [--web-history] [--json]
    拉取 host 的学习统计 + 收藏并折进本机（只增不减）；--push 时把合并结果推回 host。
    凭据取已配对记录，或环境变量 $kSyncTokenEnv。只覆盖聚合维度（书 / 视频 / 合集
    的互联同步编排在 app 侧，服务端没有）。serve 也在跑且本机同时是该 host 的对端时，
    两个进程会并发写统计表，建议先停 serve 或改在 app 侧发起。
sync peers [--json] | sync forget <url> --yes''',
    '''
sync pair <https://host:port> --fingerprint <sha256>
    Pair with another host as this server (approve on the host; when a PIN is needed it is read from stdin)
sync pull <url> [--fingerprint <sha256>] [--allow-http] [--push] [--no-stats] [--no-favorites] [--web-history] [--json]
    Pull the host's learning stats + favorites and fold them into this machine (additive only); with --push the merged result is pushed back to the host.
    Credentials come from the paired record or the environment variable $kSyncTokenEnv. Only the aggregate dimensions are covered (books / videos / collections:
    their interconnect sync orchestration lives in the app, not in the server). If serve is also running and this machine is also a peer of that host,
    the two processes write the stats table concurrently; stop serve first or run it from the app side.
sync peers [--json] | sync forget <url> --yes''',
  );

  @override
  Future<ExitCode> run(String name, ArgResults command, CliContext ctx) async {
    final CommandIo io = ctx.io;
    final ArgResults? sub = command.command;
    switch (sub?.name) {
      case 'pull':
        return _pull(sub!, ctx, io);
      case 'pair':
        return _pair(sub!, ctx, io);
      case 'peers':
        return ctx.withRuntime((ServerRuntime rt) async {
          final List<SyncPeerCredential> peers =
              await SyncPeerCredentialStore.under(rt.paths.support).load();
          if (io.json) {
            io.writeJson(<Object?>[
              for (final SyncPeerCredential c in peers)
                <String, Object?>{
                  'url': c.url,
                  'fingerprint': c.fingerprint,
                  'pairedAt': c.pairedAt,
                },
            ]);
          } else if (peers.isEmpty) {
            io.out.writeln(
              tr(
                '（尚未以 client 身份配对任何 host）',
                '(Not paired with any host as a client yet)',
              ),
            );
          } else {
            for (final SyncPeerCredential c in peers) {
              io.out.writeln(
                '${c.url}  ${c.fingerprint ?? '-'}  '
                'paired ${DateTime.fromMillisecondsSinceEpoch(c.pairedAt).toIso8601String()}',
              );
            }
          }
          return kExitOk;
        });
      case 'forget':
        if (sub!.rest.length != 1) {
          return io.fail(
            kExitUsage,
            tr('用法: sync forget <url> --yes', 'Usage: sync forget <url> --yes'),
          );
        }
        final Uri? url = normalizeSyncPeerUrl(sub.rest.single);
        if (url == null) {
          return io.fail(
            kExitUsage,
            tr(
              '不是合法的 host 根地址: ${sub.rest.single}',
              'Not a valid host root URL: ${sub.rest.single}',
            ),
          );
        }
        if (!sub.flag('yes')) {
          return io.fail(kExitUsage, irreversibleDeleteRefusal(tr));
        }
        return ctx.withRuntime((ServerRuntime rt) async {
          final bool removed = await SyncPeerCredentialStore.under(
            rt.paths.support,
          ).remove(url.toString());
          if (!removed) {
            return io.fail(
              kExitFailure,
              tr('没有 $url 的凭据', 'No credentials for $url'),
            );
          }
          io.out.writeln(
            tr('已删除 $url 的凭据', 'Deleted the credentials for $url'),
          );
          return kExitOk;
        });
    }
    return io.fail(
      kExitUsage,
      tr(
        '用法: sync pair|pull|peers|forget …',
        'Usage: sync pair|pull|peers|forget …',
      ),
    );
  }

  Future<ExitCode> _pull(ArgResults sub, CliContext ctx, CommandIo io) async {
    if (sub.rest.length != 1) {
      return io.fail(
        kExitUsage,
        tr(
          '用法: sync pull <url> [--fingerprint <sha256>] [--push] [--json]',
          'Usage: sync pull <url> [--fingerprint <sha256>] [--push] [--json]',
        ),
      );
    }
    final bool stats = sub['stats'] as bool;
    final bool favorites = sub['favorites'] as bool;
    final bool webHistory = sub['web-history'] as bool;
    if (!stats && !favorites && !webHistory) {
      return io.fail(
        kExitUsage,
        tr(
          '--no-stats 与 --no-favorites 同时给出：没有要同步的东西',
          '--no-stats and --no-favorites were both given: nothing to sync',
        ),
      );
    }
    return ctx.withRuntime((ServerRuntime rt) async {
      final (
        SyncTarget? target,
        ExitCode code,
        String why,
      ) = await resolveSyncTarget(
        rawUrl: sub.rest.single,
        fingerprintArg: sub['fingerprint'] as String?,
        allowHttp: sub['allow-http'] as bool,
        envToken: (env ?? Platform.environment)[kSyncTokenEnv],
        store: SyncPeerCredentialStore.under(rt.paths.support),
      );
      if (target == null) {
        return io.fail(code, why);
      }
      final AggregateRemote remote =
          (remoteFactory ??
          (SyncTarget t) => HttpAggregateRemote(
            baseUrl: t.url,
            token: t.token,
            fingerprint: t.fingerprint,
          ))(target);
      try {
        io.err.writeln(tr('同步 ${target.url} …', 'Syncing ${target.url} …'));
        final Map<String, Object?> result = await runAggregatePull(
          rt.db,
          remote,
          push: sub['push'] as bool,
          stats: stats,
          favorites: favorites,
          webHistory: webHistory,
        );
        final Map<String, Object?> report = <String, Object?>{
          'host': target.url.toString(),
          ...result,
        };
        if (io.json) {
          io.writeJson(report);
        } else {
          final Object? pulled = result['pulled'];
          io.out.writeln(
            pulled == null
                ? tr(
                    'host 无聚合端点，只推了本机快照',
                    'The host has no aggregate endpoint; only the local snapshot was pushed',
                  )
                : tr(
                    '已拉取并折进本机: $pulled',
                    'Pulled and merged into this machine: $pulled',
                  ),
          );
          if (result['pushed'] == true) {
            io.out.writeln(
              tr('合并结果已推回 host', 'Merged result pushed back to the host'),
            );
          }
        }
        return kExitOk;
      } on SyncRemoteException catch (x) {
        return io.fail(x.exitCode, x.message);
      } finally {
        remote.close();
      }
    });
  }

  Future<ExitCode> _pair(ArgResults sub, CliContext ctx, CommandIo io) async {
    if (sub.rest.length != 1) {
      return io.fail(
        kExitUsage,
        tr(
          '用法: sync pair <https://host:port> --fingerprint <sha256>',
          'Usage: sync pair <https://host:port> --fingerprint <sha256>',
        ),
      );
    }
    final Uri? url = normalizeSyncPeerUrl(sub.rest.single);
    if (url == null || url.scheme != 'https') {
      return io.fail(
        kExitUsage,
        tr(
          '配对只走 https（v2 配对协议靠证书钉扎防中间人）: ${sub.rest.single}',
          'Pairing only works over https (the v2 pairing protocol relies on certificate pinning against man-in-the-middle): ${sub.rest.single}',
        ),
      );
    }
    final String? fingerprint = (sub['fingerprint'] as String?)?.trim();
    if (fingerprint == null || fingerprint.isEmpty) {
      return io.fail(
        kExitUsage,
        tr(
          '必须给 --fingerprint（从 host 的配对页抄写证书指纹；不做盲 TOFU）',
          '--fingerprint is required (copy the certificate fingerprint from the host pairing page; blind TOFU is not done)',
        ),
      );
    }
    return ctx.withRuntime((ServerRuntime rt) async {
      io.err.writeln(
        tr(
          '向 $url 发起配对，请在 host 上点同意 …',
          'Pairing with $url, please approve on the host …',
        ),
      );
      final SyncPeerCredentialStore store = SyncPeerCredentialStore.under(
        rt.paths.support,
      );
      final SyncPeerCredential? saved = await store.find(url.toString());
      final FushiPairV2Outcome outcome =
          await FushiPairV2Client(
            baseUrl: url.toString(),
            expectedFingerprint: fingerprint,
          ).pair(
            deviceName: rt.config.deviceName,
            clientDeviceId: rt.identity.deviceId,
            // host 上这个 deviceId 已有配对行时，重配要证明是同一台：旧凭据或设备钥匙。
            deviceKey: await loadOrCreateInterconnectDeviceKey(rt.db),
            // 证书换了的地址不再是签发旧凭据的那台，不把旧凭据交给它。
            previousCredential:
                saved != null &&
                    fingerprintEquals(saved.fingerprint ?? '', fingerprint)
                ? saved.token
                : null,
            pinProvider:
                readPin ??
                () async {
                  io.err.write(
                    tr(
                      'host 要求 PIN，输入 host 上显示的 6 位 PIN: ',
                      'The host requires a PIN, enter the 6-digit PIN shown on the host: ',
                    ),
                  );
                  return stdin.readLineSync()?.trim();
                },
          );
      switch (outcome) {
        case FushiPairV2Failure(:final String reason):
          final (ExitCode code, String why) = describePairFailure(reason);
          return io.fail(code, why);
        case FushiPairV2Success(
          :final String token,
          :final String? hostFingerprint,
        ):
          if (hostFingerprint != null &&
              !fingerprintEquals(hostFingerprint, fingerprint)) {
            return io.fail(
              kExitFailure,
              tr(
                'host 回执的证书指纹与钉扎值不符，拒绝保存凭据',
                'The certificate fingerprint reported by the host does not match the pinned value; refusing to save credentials',
              ),
            );
          }
          await store.upsert(
            SyncPeerCredential(
              url: url.toString(),
              token: token,
              fingerprint: fingerprint,
              pairedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          );
          if (io.json) {
            io.writeJson(<String, Object?>{
              'url': url.toString(),
              'paired': true,
            });
          } else {
            io.out.writeln(
              tr(
                '已配对 $url（凭据存在本机，可直接 sync pull $url）',
                'Paired with $url (credentials stored locally, you can run sync pull $url directly)',
              ),
            );
          }
          return kExitOk;
      }
    });
  }
}
