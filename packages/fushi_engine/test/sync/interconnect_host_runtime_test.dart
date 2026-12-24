import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_v2_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

/// 架构重构 A4（审计 host-lifecycle-runtime-fork）：互联 host 周围那一圈只有
/// [InterconnectHostRuntime] 一份，app 与无头服务端共用。这里直接测它本身：配对落库 / 凭据 / 吊销，
/// 以及 P2P 的期望状态对账（开关在对账半途变了，那一趟作废、不留半截）。
class _FakePort implements InterconnectP2pHostPort {
  final List<String> calls = <String>[];

  /// 端点启动这一次 await 上插入的动作。
  FutureOr<void> Function()? onEnsure;
  bool ready = true;

  @override
  Future<bool> ensure() async {
    calls.add('ensure');
    await onEnsure?.call();
    return ready;
  }

  @override
  void hostListen(int port) => calls.add('hostListen');

  @override
  void hostStop() => calls.add('hostStop');

  @override
  String? hostPeer(int remotePort) => null;

  @override
  List<InterconnectHostAddress> hostAddresses({required bool tls}) =>
      const <InterconnectHostAddress>[];

  @override
  Future<void> restart() async => calls.add('restart');

  @override
  Future<void> release() async => calls.add('release');
}

/// 带 [password] 的 Basic 鉴权打一个要鉴权的端点（WebDAV 建目录），回状态码。
Future<int> _mkcol(FushiSyncServer server, String password) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(
      'MKCOL',
      Uri.parse(
        'http://127.0.0.1:${server.port}/fushi-data-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    req.headers.set(
      'Authorization',
      'Basic ${base64Encode(utf8.encode('hibiki:$password'))}',
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    return res.statusCode;
  } finally {
    client.close(force: true);
  }
}

typedef _Manifest = ({int status, String body, String? etag});

/// 带 [password] 拉合集清单（`GET /api/library/collections`），回状态码、正文、ETag。
Future<_Manifest> _collections(
  FushiSyncServer server,
  String password, {
  String? ifNoneMatch,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/api/library/collections'),
    );
    req.headers.set(
      'Authorization',
      'Basic ${base64Encode(utf8.encode('hibiki:$password'))}',
    );
    if (ifNoneMatch != null) req.headers.set('If-None-Match', ifNoneMatch);
    final HttpClientResponse res = await req.close();
    return (
      status: res.statusCode,
      body: await res.transform(utf8.decoder).join(),
      etag: res.headers.value('etag'),
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  late FushiDatabase db;
  late _FakePort port;
  late bool enabled;
  late int p2pChanged;
  late int peersChanged;
  late InterconnectHostRuntime runtime;
  late Directory tmp;

  FushiSyncServer newServer({bool allowLan = true}) => partialSyncServer(
    syncDataDir: tmp.path,
    port: 0,
    token: 'pairing-token',
    allowLan: allowLan,
    pairedPeerCredentialsProvider: runtime.loadPairedPeerCredentials,
    onPeerPaired: runtime.persistPairedPeer,
    extraAddressesProvider: runtime.extraAddresses,
  );

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('host_runtime');
    port = _FakePort();
    enabled = true;
    p2pChanged = 0;
    peersChanged = 0;
    runtime = InterconnectHostRuntime(
      database: () => db,
      p2p: port,
      p2pEnabled: () async => enabled,
      p2pEndpointFailureText: () => 'endpoint failed',
      onP2pChanged: () => p2pChanged++,
      onPairedPeersChanged: () => peersChanged++,
    );
  });

  tearDown(() async {
    await runtime.stop();
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('配对落库与凭据', () {
    test('轮换凭据只认该行的有效证明，旧会话与其他设备不互认', () async {
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: tmp.path,
        port: 0,
        token: 'shared',
        allowLan: true,
        pairedPeerCredentialsProvider: runtime.loadPairedPeerCredentials,
        onPeerPaired: runtime.persistPairedPeer,
        onPairRequest: (FushiPairRequest _) async => true,
        lanRequiresPinProvider: () async => false,
      );
      await runtime.start(server);
      final http.Client client = http.Client();
      addTearDown(client.close);
      Future<FushiPairV2Outcome> pair(String id, [String? previous]) =>
          FushiPairV2Client(
            baseUrl: 'http://127.0.0.1:${server.port}',
            expectedFingerprint: '',
            httpClient: client,
          ).pair(
            deviceName: 'phone',
            clientDeviceId: id,
            previousCredential: previous,
          );
      final String original = (await pair('phone') as FushiPairV2Success).token;
      final String other = (await pair('other') as FushiPairV2Success).token;
      for (final String? evidence in <String?>[null, 'shared', other]) {
        expect(
          await pair('phone', evidence),
          isA<FushiPairV2Failure>().having(
            (FushiPairV2Failure e) => e.reason,
            'reason',
            'declined',
          ),
        );
        expect((await runtime.loadPairedPeerCredentials())['phone'], original);
      }
      final FushiPairV2Success renewal =
          await pair('phone', original) as FushiPairV2Success;
      expect(renewal.previousCredentialProven, isTrue);
      expect(renewal.token, isNot(original));
      expect(await pair('phone', original), isA<FushiPairV2Failure>());
      expect(await runtime.loadPairedPeerCredentials(), <String, String>{
        'phone': renewal.token,
        'other': other,
      });
      expect(await runtime.revokePeer('phone'), isTrue);
      // 吊销后旧凭据不再证明任何事；没有设备钥匙的设备按全新配对走，仍要主机同意。
      final FushiPairV2Success again =
          await pair('phone', renewal.token) as FushiPairV2Success;
      expect(again.previousCredentialProven, isFalse);
      expect(again.token, isNot(renewal.token));
      expect(await runtime.loadPairedPeerCredentials(), <String, String>{
        'phone': again.token,
        'other': other,
      });
    });

    test('BUG-6445 旧版本为没有设备钥匙的设备留下的空退役记录不再挡重配，有钥匙的照挡', () async {
      await db.setPref(
        kRetiredInterconnectPeerKeysPref,
        '{"keyless":"","keyed":"original-key"}',
      );
      Future<void> register(String id, String? key) =>
          runtime.persistPairedPeer(
            FushiPairedPeerRegistration(
              peerId: id,
              token: 't-$id',
              deviceName: null,
              remoteAddress: null,
              deviceKeyFingerprint: key,
            ),
          );

      await register('keyless', null);
      for (final String? key in <String?>[null, '', 'other-key']) {
        await expectLater(
          register('keyed', key),
          throwsA(isA<FushiPairIdentityConflict>()),
        );
      }
      expect(await runtime.loadPairedPeerCredentials(), <String, String>{
        'keyless': 't-keyless',
      });

      await register('keyed', 'original-key');
      expect(
        await db.getPref(kRetiredInterconnectPeerKeysPref),
        isNull,
        reason: '空记录随下一次保存清掉',
      );
    });

    test('并发首次配对只有一个归属，吊销后重配仍需原设备钥匙', () async {
      Future<void> register(String key) => runtime.persistPairedPeer(
        FushiPairedPeerRegistration(
          peerId: 'phone',
          token: 't-$key',
          deviceName: null,
          remoteAddress: null,
          deviceKeyFingerprint: key,
        ),
      );
      Future<bool> attempt(String key) async {
        try {
          await register(key);
          return true;
        } on FushiPairIdentityConflict {
          return false;
        }
      }

      final List<bool> results = await Future.wait(<Future<bool>>[
        attempt('a'),
        attempt('b'),
      ]);
      expect(results.where((bool v) => v), hasLength(1));
      final String winner = results.first ? 'a' : 'b';
      final String other = results.first ? 'b' : 'a';
      expect(await attempt(other), isFalse);
      expect(peersChanged, 1);
      expect(await runtime.revokePeer('phone'), isTrue);
      expect(await attempt(other), isFalse);
      expect(await runtime.loadPairedPeerCredentials(), isEmpty);
      expect(await attempt(winner), isTrue);
      expect((await runtime.loadPairedPeerCredentials())['phone'], 't-$winner');
    });

    test('persist → 凭据表里有它；同一 peerId 再配对只轮换 token；吊销后没有', () async {
      await runtime.persistPairedPeer(
        const FushiPairedPeerRegistration(
          peerId: 'phone',
          token: 't1',
          deviceKeyFingerprint: 'original-key',
          deviceName: 'Pixel',
          remoteAddress: '192.168.1.5',
        ),
      );
      expect(await runtime.loadPairedPeerCredentials(), <String, String>{
        'phone': 't1',
      });
      expect(await runtime.peerDeviceNameForToken('t1'), 'Pixel');

      await runtime.persistPairedPeer(
        const FushiPairedPeerRegistration(
          peerId: 'phone',
          token: 't2',
          deviceKeyFingerprint: 'original-key',
          deviceName: 'Pixel',
          remoteAddress: null,
        ),
      );
      expect(await runtime.loadPairedPeerCredentials(), <String, String>{
        'phone': 't2',
      });
      // 名字缓存随配对失效：旧 token 认不得，新 token 认得。
      expect(await runtime.peerDeviceNameForToken('t1'), isNull);
      expect(await runtime.peerDeviceNameForToken('t2'), 'Pixel');
      expect(peersChanged, 2);

      expect(await runtime.revokePeer('phone'), isTrue);
      expect(await runtime.loadPairedPeerCredentials(), isEmpty);
      expect(await runtime.peerDeviceNameForToken('t2'), isNull);
      expect(peersChanged, 3);
      // 吊销一台不存在的：不报变更。
      expect(await runtime.revokePeer('phone'), isFalse);
      expect(peersChanged, 3);
    });

    test('库换代：经真 server，旧库的 token 401、新库的 token 通过，合集清单内容与 ETag 都换代；'
        '不靠换代通知', () async {
      final FushiDatabase second = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(second.close);
      FushiDatabase current = db;
      int changed = 0;
      final InterconnectHostRuntime swapping = InterconnectHostRuntime(
        database: () => current,
        p2p: port,
        p2pEnabled: () async => false,
        p2pEndpointFailureText: () => null,
        onP2pChanged: () {},
        onPairedPeersChanged: () => changed++,
      );
      addTearDown(swapping.stop);
      final LocalLibraryHostService library = partialLibraryHost(
        database: () => current,
        dictionaryResourceRoot: tmp,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      );
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: tmp.path,
        port: 0,
        token: 'pairing-token',
        libraryService: library,
        libraryModules: library.modules,
        pairedPeerCredentialsProvider: swapping.loadPairedPeerCredentials,
        onPeerPaired: swapping.persistPairedPeer,
      );
      await swapping.start(server);
      await db.createMediaCollection('只在旧库');
      await second.createMediaCollection('只在新库');

      await swapping.persistPairedPeer(
        const FushiPairedPeerRegistration(
          peerId: 'old-phone',
          token: 'old-token',
          deviceName: 'Old',
          remoteAddress: null,
        ),
      );
      // 配对回调由 server 调时它自己会作废快照；这里是直接落库，手动作废一次，之后快照里是旧库那一行。
      server.invalidatePeerTokenCache();
      expect(await _mkcol(server, 'old-token'), inInclusiveRange(200, 299));
      expect(await _mkcol(server, 'new-token'), 401);
      expect(await swapping.peerDeviceNameForToken('old-token'), 'Old');
      final _Manifest before = await _collections(server, 'old-token');
      expect(before.status, 200);
      expect(before.body, contains('只在旧库'));
      // 同一代里缓存命中：ETag 不变（证明下面的变化来自换代而不是每次现算）。
      expect((await _collections(server, 'old-token')).etag, before.etag);

      // 恢复了一份备份：配对表、合集完全不同。
      await second.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'new-phone',
          token: 'new-token',
          pairedAtMs: 1,
          deviceName: const Value<String?>('New'),
        ),
      );
      changed = 0;
      // 只换连接、**不发**换代通知：从库派生的状态按连接身份建，自己就跟上。
      current = second;

      expect(await _mkcol(server, 'old-token'), 401, reason: '旧库里的设备不该继续过鉴权');
      expect(
        await _mkcol(server, 'new-token'),
        inInclusiveRange(200, 299),
        reason: '新库里的设备不该等到下一次配对 / 吊销才认得',
      );
      expect(await swapping.peerDeviceNameForToken('old-token'), isNull);
      expect(await swapping.peerDeviceNameForToken('new-token'), 'New');
      final _Manifest after = await _collections(server, 'new-token');
      expect(after.status, 200);
      expect(after.body, contains('只在新库'));
      expect(after.body, isNot(contains('只在旧库')), reason: '回了旧库的合集清单');
      expect(
        after.etag,
        isNot(before.etag),
        reason: 'ETag 没换代：对端会拿旧 ETag 得 304',
      );
      expect(
        (await _collections(
          server,
          'new-token',
          ifNoneMatch: before.etag,
        )).status,
        200,
        reason: '带旧库的 ETag 来问不该命中 304',
      );

      // 换代通知只剩一件事：让宿主重拉已配对设备列表。
      swapping.databaseGenerationChanged();
      expect(changed, 1, reason: '已配对设备列表也要重拉');
      // 落库写的是新库。
      await swapping.persistPairedPeer(
        const FushiPairedPeerRegistration(
          peerId: 'tablet',
          token: 'tablet-token',
          deviceName: null,
          remoteAddress: null,
        ),
      );
      expect(await db.getPairedPeers(), hasLength(1));
      expect(await second.getPairedPeers(), hasLength(2));
    });

    test('设备名缓存记着读自哪条连接：连接换了即使没通知也重读', () async {
      final FushiDatabase second = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(second.close);
      FushiDatabase current = db;
      final InterconnectHostRuntime swapping = InterconnectHostRuntime(
        database: () => current,
        p2p: port,
        p2pEnabled: () async => false,
        p2pEndpointFailureText: () => null,
        onP2pChanged: () {},
        onPairedPeersChanged: () {},
      );
      await swapping.persistPairedPeer(
        const FushiPairedPeerRegistration(
          peerId: 'a',
          token: 'ta',
          deviceName: 'A',
          remoteAddress: null,
        ),
      );
      expect(await swapping.peerDeviceNameForToken('ta'), 'A');
      current = second;
      expect(await swapping.peerDeviceNameForToken('ta'), isNull);
      expect(await swapping.loadPairedPeerCredentials(), isEmpty);
    });
  });

  group('P2P 期望状态对账', () {
    test('开关开着：start 挂上；stop 卸下并交还端点', () async {
      await runtime.start(newServer());
      expect(runtime.p2pAttached, isTrue);
      expect(port.calls, <String>['ensure', 'hostListen']);
      expect(p2pChanged, 1);

      await runtime.stop();
      expect(runtime.p2pAttached, isFalse);
      expect(runtime.server, isNull);
      expect(port.calls, <String>[
        'ensure',
        'hostListen',
        'hostStop',
        'release',
      ]);
    });

    test('开关关着：不起端点，只交还', () async {
      enabled = false;
      await runtime.start(newServer());
      expect(runtime.p2pAttached, isFalse);
      expect(port.calls, <String>['release']);
    });

    test('只监听本机的 host 不开隧道（开关开着也不）', () async {
      await runtime.start(newServer(allowLan: false));
      expect(runtime.p2pAttached, isFalse);
      expect(port.calls, isNot(contains('ensure')));
      expect(port.calls, isNot(contains('hostListen')));
    });

    test('开关在端点启动半途关掉：这一趟作废，不 hostListen，后一趟交还端点', () async {
      enabled = false;
      await runtime.start(newServer());
      port.calls.clear();

      enabled = true;
      Future<void>? second;
      port.onEnsure = () {
        port.onEnsure = null;
        enabled = false;
        second = runtime.reconcileP2p();
      };
      await runtime.reconcileP2p();
      await second;
      expect(runtime.p2pAttached, isFalse);
      expect(port.calls, <String>['ensure', 'release']);
    });

    test('stop 落在端点启动半途：不留对公网开着却没有 host 的隧道', () async {
      enabled = false;
      await runtime.start(newServer());
      port.calls.clear();

      enabled = true;
      Future<void>? stopping;
      port.onEnsure = () {
        port.onEnsure = null;
        stopping = runtime.stop();
      };
      await runtime.reconcileP2p();
      await stopping;
      expect(runtime.p2pAttached, isFalse);
      expect(port.calls, isNot(contains('hostListen')));
      // 卸下一定排在那趟对账之后。
      expect(port.calls.last, 'release');
      expect(port.calls, contains('hostStop'));
    });

    test('端点起不来：记原因、通知宿主，host 本身照常', () async {
      port.ready = false;
      await runtime.start(newServer());
      expect(runtime.server, isNotNull);
      expect(runtime.p2pAttached, isFalse);
      expect(runtime.p2pLastError, 'endpoint failed');
      expect(p2pChanged, 1);

      // 下一趟成功就清掉。
      port.ready = true;
      await runtime.reconcileP2p();
      expect(runtime.p2pAttached, isTrue);
      expect(runtime.p2pLastError, isNull);
    });

    test('换中继：先卸下、重建端点，再按开关挂回去', () async {
      await runtime.start(newServer());
      port.calls.clear();
      await runtime.restartP2pEndpoint();
      expect(port.calls, <String>[
        'hostStop',
        'release',
        'restart',
        'ensure',
        'hostListen',
      ]);
      expect(runtime.p2pAttached, isTrue);
    });

    test('已经有一台在跑时再 start 直接拒绝', () async {
      await runtime.start(newServer());
      await expectLater(runtime.start(newServer()), throwsStateError);
    });
  });
}
