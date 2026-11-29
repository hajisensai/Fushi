import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:test/test.dart';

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

void main() {
  late FushiDatabase db;
  late _FakePort port;
  late bool enabled;
  late int p2pChanged;
  late int peersChanged;
  late InterconnectHostRuntime runtime;
  late Directory tmp;

  FushiSyncServer newServer({bool allowLan = true}) => FushiSyncServer.partial(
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
    test('persist → 凭据表里有它；同一 peerId 再配对只轮换 token；吊销后没有', () async {
      await runtime.persistPairedPeer(
        const FushiPairedPeerRegistration(
          peerId: 'phone',
          token: 't1',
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

    test('数据库连接每次现取：库换代之后读写落在新库', () async {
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
          deviceName: null,
          remoteAddress: null,
        ),
      );
      current = second;
      expect(await swapping.loadPairedPeerCredentials(), isEmpty);
      expect(await db.getPairedPeers(), hasLength(1));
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
