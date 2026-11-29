import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:http/http.dart' as http;
import '../support/app_host_test_assembly.dart';

/// 反馈 Pp8XPyve0N：`/api/host/update` 的鉴权 / 开关 / 平台门 / 信任区 / nonce 行为。
class _FakeUpdater implements HostSelfUpdater {
  _FakeUpdater();

  @override
  bool platformSupported = true;
  bool allowed = true;
  int starts = 0;
  bool refreshed = false;
  HostUpdateDenial? startRejection;

  HostUpdateStatus get _base => HostUpdateStatus(
    currentVersion: '2.10.0',
    platform: 'windows',
    supported: platformSupported,
    remoteUpdateAllowed: allowed,
    latestVersion: '2.11.0',
  );

  @override
  Future<bool> isRemoteUpdateAllowed() async => allowed;

  @override
  Future<HostUpdateStatus> status({bool refresh = false}) async {
    refreshed = refreshed || refresh;
    return _base;
  }

  @override
  Future<HostUpdateStatus> startUpdate() async {
    final HostUpdateDenial? rejection = startRejection;
    if (rejection != null) throw HostUpdateRejected(rejection);
    starts++;
    return _base.copyWith(phase: HostUpdatePhase.downloading, progress: 0);
  }
}

void main() {
  late Directory tempDir;
  late FushiSyncServer server;
  late _FakeUpdater updater;
  const String peerToken = 'peer-token-a';
  const String otherPeerToken = 'peer-token-b';

  Future<void> startServer({bool wireUpdater = true}) async {
    tempDir = Directory.systemTemp.createTempSync('fushi_host_update_test');
    updater = _FakeUpdater();
    server = partialSyncServer(
      syncDataDir: tempDir.path,
      port: 0,
      token: 'shared-token',
      allowLan: true,

      pairedPeerTokensProvider: (() async => <String>{
        peerToken,
        otherPeerToken,
      }),
      hostSelfUpdater: wireUpdater ? updater : null,
    );
    await server.start();
  }

  tearDown(() async {
    await server.stop();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Map<String, String> auth(String token) => <String, String>{
    'Authorization': 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
  };

  Uri uri({int? port, bool refresh = false}) => Uri.parse(
    'http://127.0.0.1:${port ?? server.port}$kHostUpdatePath'
    '${refresh ? '?refresh=1' : ''}',
  );

  Future<http.Response> getStatus(
    String token, {
    int? port,
    bool refresh = false,
  }) => http.get(
    uri(port: port, refresh: refresh),
    headers: auth(token),
  );

  Future<String> issueNonce(String token, {int? port}) async {
    final http.Response resp = await getStatus(token, port: port);
    expect(resp.statusCode, 200);
    final HostUpdateStatus status = HostUpdateStatus.fromJson(
      (jsonDecode(resp.body) as Map).cast<String, Object?>(),
    );
    return status.nonce!;
  }

  Future<http.Response> trigger(String token, String? nonce, {int? port}) =>
      http.post(
        uri(port: port),
        headers: <String, String>{
          ...auth(token),
          'Content-Type': 'application/json',
        },
        body: jsonEncode(<String, Object?>{'nonce': nonce}),
      );

  HostUpdateDenial? denialOf(http.Response resp) =>
      parseHostUpdateDenialBody(resp.body);

  test(
    'host without updater answers 404 and advertises no capability',
    () async {
      await startServer(wireUpdater: false);
      expect((await getStatus(peerToken)).statusCode, 404);
      final http.Response caps = await http.get(
        Uri.parse('http://127.0.0.1:${server.port}/api/capabilities'),
        headers: auth(peerToken),
      );
      expect((jsonDecode(caps.body) as Map)['hostUpdate'], isFalse);
    },
  );

  test(
    'GET returns version, refresh flag and a nonce for a paired peer',
    () async {
      await startServer();
      final http.Response resp = await getStatus(peerToken, refresh: true);
      expect(resp.statusCode, 200);
      final HostUpdateStatus status = HostUpdateStatus.fromJson(
        (jsonDecode(resp.body) as Map).cast<String, Object?>(),
      );
      expect(status.currentVersion, '2.10.0');
      expect(status.latestVersion, '2.11.0');
      expect(status.nonce, isNotEmpty);
      expect(updater.refreshed, isTrue);
    },
  );

  test(
    'shared server token is refused (paired-device token required)',
    () async {
      await startServer();
      final http.Response resp = await getStatus('shared-token');
      expect(resp.statusCode, 403);
      expect(denialOf(resp), HostUpdateDenial.peerTokenRequired);
      expect((await getStatus('bogus')).statusCode, 401);
    },
  );

  test('valid nonce triggers exactly once; replay is refused', () async {
    await startServer();
    final String nonce = await issueNonce(peerToken);
    final http.Response first = await trigger(peerToken, nonce);
    expect(first.statusCode, 200);
    expect(updater.starts, 1);
    final http.Response replay = await trigger(peerToken, nonce);
    expect(replay.statusCode, 400);
    expect(denialOf(replay), HostUpdateDenial.invalidNonce);
    expect(updater.starts, 1);
  });

  test('missing nonce or a nonce issued to another peer is refused', () async {
    await startServer();
    expect(
      denialOf(await trigger(peerToken, null)),
      HostUpdateDenial.invalidNonce,
    );
    final String foreign = await issueNonce(otherPeerToken);
    expect(
      denialOf(await trigger(peerToken, foreign)),
      HostUpdateDenial.invalidNonce,
    );
    expect(updater.starts, 0);
  });

  test('non-JSON body is refused even with a valid nonce', () async {
    await startServer();
    final String nonce = await issueNonce(peerToken);
    final http.Response resp = await http.post(
      uri(),
      headers: <String, String>{
        ...auth(peerToken),
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: 'nonce=$nonce',
    );
    expect(denialOf(resp), HostUpdateDenial.invalidNonce);
    expect(updater.starts, 0);
  });

  test('host switch off refuses with remote_update_disabled', () async {
    await startServer();
    updater.allowed = false;
    final String nonce = await issueNonce(peerToken);
    final http.Response resp = await trigger(peerToken, nonce);
    expect(resp.statusCode, 403);
    expect(denialOf(resp), HostUpdateDenial.disabled);
    expect(updater.starts, 0);
  });

  test('platform gate refuses with platform_unsupported', () async {
    await startServer();
    updater.platformSupported = false;
    final String nonce = await issueNonce(peerToken);
    final http.Response resp = await trigger(peerToken, nonce);
    expect(resp.statusCode, 403);
    expect(denialOf(resp), HostUpdateDenial.unsupported);
  });

  // 反馈 d639PMD5mS：已配对设备从异地（P2P 隧道 / 公网）也能让主机更新，不再按
  // 信任区拒；鉴权仍是专属 token + 主机开关 + 一次性 nonce。
  test('P2P tunnel peer with its own token can trigger the update', () async {
    await startServer();
    final int p2pPort = await server.startP2pListener(
      peerResolver: (int _) => null,
    );
    final String nonce = await issueNonce(peerToken, port: p2pPort);
    final http.Response resp = await trigger(peerToken, nonce, port: p2pPort);
    expect(resp.statusCode, 200);
    expect(updater.starts, 1);
  });

  test('P2P tunnel peer is still bound by the host switch', () async {
    await startServer();
    final int p2pPort = await server.startP2pListener(
      peerResolver: (int _) => null,
    );
    updater.allowed = false;
    final String nonce = await issueNonce(peerToken, port: p2pPort);
    final http.Response off = await trigger(peerToken, nonce, port: p2pPort);
    expect(denialOf(off), HostUpdateDenial.disabled);
    expect(updater.starts, 0);
  });

  test('updater rejection (busy) is reported as 409', () async {
    await startServer();
    updater.startRejection = HostUpdateDenial.busy;
    final String nonce = await issueNonce(peerToken);
    final http.Response resp = await trigger(peerToken, nonce);
    expect(resp.statusCode, 409);
    expect(denialOf(resp), HostUpdateDenial.busy);
  });

  group('HostUpdateNonceStore', () {
    test('expired nonces are refused', () {
      DateTime now = DateTime(2026, 10, 13, 12);
      final HostUpdateNonceStore store = HostUpdateNonceStore(now: () => now);
      final String nonce = store.issue('peer');
      now = now.add(const Duration(minutes: 3));
      expect(store.consume(nonce, 'peer'), isFalse);
    });

    test('capacity evicts the oldest peer\'s nonce', () {
      final HostUpdateNonceStore store = HostUpdateNonceStore(capacity: 2);
      final String oldest = store.issue('a');
      final String middle = store.issue('b');
      final String newest = store.issue('c');
      expect(store.consume(oldest, 'a'), isFalse);
      expect(store.consume(middle, 'b'), isTrue);
      expect(store.consume(newest, 'c'), isTrue);
    });

    test('each peer holds only its latest nonce; others are untouched', () {
      final HostUpdateNonceStore store = HostUpdateNonceStore(capacity: 2);
      final String other = store.issue('other');
      final String stale = store.issue('peer');
      // 同一 peer 反复 GET 不占容量、也挤不掉别的 peer 的票。
      for (int i = 0; i < 5; i++) {
        store.issue('peer');
      }
      final String latest = store.issue('peer');
      expect(store.consume(stale, 'peer'), isFalse);
      expect(store.consume(latest, 'peer'), isTrue);
      expect(store.consume(other, 'other'), isTrue);
    });
  });
}
