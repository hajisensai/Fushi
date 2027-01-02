// tests-for-changes: fushi/lib/src/sync/interconnect_settings_cli.dart

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/interconnect_host_update_tile.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart'
    show setInterconnectP2pResolver;
import 'package:fushi/src/sync/interconnect_settings_cli.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/pairing/discovered_pairing_probe.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_engine/sync/pairing/fushi_ping_client.dart';

/// 互联页几行自绘设置的控制通道入口（BUG-6161）：与设置页共用的变换 / 执行函数。
class _FakeRemote implements HostUpdateRemote {
  _FakeRemote(this.answers, {this.paired = true});

  final List<HostUpdateAnswer> answers;
  final bool paired;
  final List<String?> statusOnlyHost = <String?>[];
  final List<(String, String)> triggered = <(String, String)>[];

  @override
  Future<bool> isPaired() async => paired;

  @override
  Future<HostUpdateAnswer> status({
    bool refresh = false,
    String? onlyHost,
  }) async {
    statusOnlyHost.add(onlyHost);
    return answers.length > 1 ? answers.removeAt(0) : answers.single;
  }

  @override
  Future<HostUpdateStatus> trigger(
    String nonce, {
    required String onlyHost,
  }) async {
    triggered.add((nonce, onlyHost));
    return const HostUpdateStatus(
      currentVersion: '1.0.0',
      platform: 'windows',
      supported: true,
      remoteUpdateAllowed: true,
      latestVersion: '1.1.0',
      phase: HostUpdatePhase.downloading,
    );
  }
}

class _Rejecting implements HostUpdateRemote {
  @override
  Future<bool> isPaired() async => true;

  @override
  Future<HostUpdateAnswer> status({bool refresh = false, String? onlyHost}) =>
      throw const HostUpdateRejected(HostUpdateDenial.peerTokenRequired);

  @override
  Future<HostUpdateStatus> trigger(String nonce, {required String onlyHost}) =>
      throw UnimplementedError();
}

class _UnusedRepo implements SyncRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该碰库：${invocation.memberName}');
}

class _UnusedController implements FushiSyncServerController {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该碰 controller：${invocation.memberName}');
}

/// 主机控制器替身：只实现 `sync.server_mode` 这条路径碰到的几个口子。
class _FakeHostController implements FushiSyncServerController {
  _FakeHostController({required this.running, required this.restartOutcome});

  final bool running;
  final FushiServerStartOutcome restartOutcome;
  int restarts = 0;

  @override
  bool get isRunning => running;

  @override
  int? get boundPort => null;

  @override
  String? get p2pLastError => null;

  @override
  Future<FushiServerStartOutcome> restart() async {
    restarts++;
    return restartOutcome;
  }

  @override
  Future<Set<String>> ownerDevicePeerIds() async => <String>{};

  @override
  Future<Set<String>> deviceKeyVerifiedPeerIds() async => <String>{};

  @override
  Future<List<FushiPairedPeerRow>> pairedPeers() async =>
      <FushiPairedPeerRow>[];

  @override
  Future<void> setP2pEnabled(bool enabled) async {}

  @override
  Future<void> setP2pRelayUrls(List<String> urls) async {}

  /// 这条路径不碰的口子：碰到就是测试替身漏了，直接报出是哪个成员。
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('主机控制器替身没实现：${invocation.memberName}');
}

class _UnusedAppModel implements AppModel {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该碰 AppModel：${invocation.memberName}');
}

final AppModel _unusedAppModel = _UnusedAppModel();

HostUpdateStatus _status({String? latest, String? nonce}) => HostUpdateStatus(
  currentVersion: '1.0.0',
  platform: 'windows',
  supported: true,
  remoteUpdateAllowed: true,
  latestVersion: latest,
  nonce: nonce,
);

DiscoveredPairingProbeResult _probe({
  String baseUrl = 'https://192.168.1.5:38765',
  String? fingerprint = 'AA:BB',
  String? hostId = 'host-1',
  bool v2 = true,
}) => DiscoveredPairingProbeResult(
  baseUrl: baseUrl,
  fingerprint: fingerprint,
  ping: FushiPingResult(
    isFushi: true,
    supportsPairV2: v2,
    tlsEnabled: baseUrl.startsWith('https'),
    fingerprint: fingerprint,
    deviceName: 'Desk',
    hostId: hostId,
  ),
);

void _noPort(int _) {}

void _noRunning(bool _) {}

void main() {
  group('主机版本（interconnect.host_update）', () {
    test('只查询：不触发、不回 nonce', () async {
      final _FakeRemote remote = _FakeRemote(<HostUpdateAnswer>[
        (host: 'h1', status: _status(latest: '1.1.0', nonce: 'n0')),
      ]);
      final Map<String, Object?> out = await interconnectHostUpdateForCli(
        remote,
        update: false,
      );
      expect(out['host'], 'h1');
      expect(out['latestVersion'], '1.1.0');
      expect(out.containsKey('nonce'), isFalse);
      expect(remote.triggered, isEmpty);
    });

    test('update=true：现取 nonce 且只认同一台 host 再触发', () async {
      final _FakeRemote remote = _FakeRemote(<HostUpdateAnswer>[
        (host: 'h1', status: _status(latest: '1.1.0', nonce: 'old')),
        (host: 'h1', status: _status(latest: '1.1.0', nonce: 'fresh')),
      ]);
      final Map<String, Object?> out = await interconnectHostUpdateForCli(
        remote,
        update: true,
      );
      expect(out['started'], isTrue);
      expect(remote.statusOnlyHost, <String?>[null, 'h1']);
      expect(remote.triggered, <(String, String)>[('fresh', 'h1')]);
    });

    test('已是最新 / 不提供远程更新 / host 拒绝 → StateError', () async {
      await expectLater(
        interconnectHostUpdateForCli(
          _FakeRemote(<HostUpdateAnswer>[(host: 'h1', status: _status())]),
          update: true,
        ),
        throwsStateError,
      );
      await expectLater(
        interconnectHostUpdateForCli(
          _FakeRemote(<HostUpdateAnswer>[(host: 'h1', status: null)]),
          update: true,
        ),
        throwsStateError,
      );
      expect(
        (await interconnectHostUpdateForCli(
          _FakeRemote(<HostUpdateAnswer>[(host: 'h1', status: null)]),
          update: false,
        ))['available'],
        isFalse,
      );
      await expectLater(
        interconnectHostUpdateForCli(_Rejecting(), update: false),
        throwsStateError,
      );
    });

    test('未配对时直接报错提示配对，不调用 status', () async {
      final _FakeRemote remote = _FakeRemote(
        const <HostUpdateAnswer>[],
        paired: false,
      );
      await expectLater(
        interconnectHostUpdateForCli(remote, update: false),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            t.sync_err_not_paired,
          ),
        ),
      );
      expect(remote.statusOnlyHost, isEmpty);
      expect(remote.triggered, isEmpty);
    });
  });

  group('连别的 Fushi 的地址列表（sync.fushi_server_config）', () {
    late FushiDatabase db;
    late SyncRepository repo;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      repo = SyncRepository(db);
    });
    tearDown(() => db.close());

    test('add / set / rm 走同一个串行写口，记录不带令牌', () async {
      final Map<String, Object?> a = await addInterconnectClientUrlForCli(
        repo,
        <String, String>{'url': 'http://10.0.0.2:38765'},
      );
      expect(a['id'], 'http://10.0.0.2:38765');
      expect(a['paired'], isFalse);
      await addInterconnectClientUrlForCli(repo, <String, String>{
        'url': 'https://10.0.0.3:38765',
        'position': '0',
        'enabled': 'false',
      });
      List<Map<String, Object?>> ls = await listInterconnectClientUrlsForCli(
        repo,
      );
      expect(ls.map((Map<String, Object?> r) => r['id']), <String>[
        'https://10.0.0.3:38765',
        'http://10.0.0.2:38765',
      ]);
      expect(ls.first['enabled'], isFalse);
      expect(
        ls.any((Map<String, Object?> r) => r.containsKey('token')),
        isFalse,
      );

      await expectLater(
        addInterconnectClientUrlForCli(repo, <String, String>{
          'url': 'http://10.0.0.2:38765',
        }),
        throwsArgumentError,
      );

      final Map<String, Object?> edited =
          await updateInterconnectClientUrlForCli(
            repo,
            'http://10.0.0.2:38765',
            <String, String>{'url': 'http://10.0.0.9:38765', 'position': '0'},
          );
      expect(edited['id'], 'http://10.0.0.9:38765');
      expect(edited['position'], 0);

      await updateInterconnectClientUrlForCli(
        repo,
        'https://10.0.0.3:38765',
        <String, String>{'enabled': 'true'},
      );
      ls = await listInterconnectClientUrlsForCli(repo);
      expect(
        ls.every((Map<String, Object?> r) => r['enabled'] == true),
        isTrue,
      );

      // 没配对的地址认不出 host，不能设查词开关。
      await expectLater(
        updateInterconnectClientUrlForCli(
          repo,
          'https://10.0.0.3:38765',
          <String, String>{'lookup': 'false'},
        ),
        throwsStateError,
      );

      await removeInterconnectClientUrlForCli(repo, 'https://10.0.0.3:38765');
      ls = await listInterconnectClientUrlsForCli(repo);
      expect(ls.map((Map<String, Object?> r) => r['id']), <String>[
        'http://10.0.0.9:38765',
      ]);
      await expectLater(
        removeInterconnectClientUrlForCli(repo, 'nope'),
        throwsArgumentError,
      );
    });

    test('set 先校验后写入：任何一项不合法都不留半截改动', () async {
      await repo.updateFushiClientUrls(
        (List<FushiClientUrl> _) => <FushiClientUrl>[
          const FushiClientUrl(url: 'http://10.0.0.2:38765'),
          const FushiClientUrl(url: 'http://10.0.0.3:38765'),
        ],
      );
      // FushiClientUrl 没有值相等：按落盘形状（toJson）比，逐字段都算。
      List<Map<String, dynamic>> stored(List<FushiClientUrl> rows) =>
          <Map<String, dynamic>>[
            for (final FushiClientUrl r in rows) r.toJson(),
          ];
      final List<Map<String, dynamic>> before = stored(
        await repo.getFushiClientUrls(),
      );

      Future<void> expectUntouched(Future<Object?> call, Matcher thrown) async {
        await expectLater(call, thrown);
        expect(stored(await repo.getFushiClientUrls()), before);
      }

      // url / enabled 都合法，但 lookup 不是 bool。
      await expectUntouched(
        updateInterconnectClientUrlForCli(
          repo,
          'http://10.0.0.2:38765',
          <String, String>{
            'url': 'http://10.0.0.9:38765',
            'enabled': 'false',
            'lookup': 'maybe',
          },
        ),
        throwsArgumentError,
      );
      // 未配对的行设 lookup：url / enabled 也不能先落库。
      await expectUntouched(
        updateInterconnectClientUrlForCli(
          repo,
          'http://10.0.0.2:38765',
          <String, String>{
            'url': 'http://10.0.0.9:38765',
            'enabled': 'false',
            'lookup': 'true',
          },
        ),
        throwsStateError,
      );
      // 新地址与别行重复。
      await expectUntouched(
        updateInterconnectClientUrlForCli(
          repo,
          'http://10.0.0.2:38765',
          <String, String>{'enabled': 'false', 'url': 'http://10.0.0.3:38765'},
        ),
        throwsArgumentError,
      );
      // position 不合法 / 未知字段。
      await expectUntouched(
        updateInterconnectClientUrlForCli(
          repo,
          'http://10.0.0.2:38765',
          <String, String>{'enabled': 'false', 'position': '-1'},
        ),
        throwsArgumentError,
      );
      await expectUntouched(
        updateInterconnectClientUrlForCli(
          repo,
          'http://10.0.0.2:38765',
          <String, String>{'enabled': 'false', 'nope': '1'},
        ),
        throwsArgumentError,
      );
      // 全部合法：一次落库。
      final Map<String, Object?> ok = await updateInterconnectClientUrlForCli(
        repo,
        'http://10.0.0.2:38765',
        <String, String>{
          'url': 'http://10.0.0.9:38765',
          'enabled': 'false',
          'position': '1',
        },
      );
      expect(ok['id'], 'http://10.0.0.9:38765');
      expect(ok['enabled'], isFalse);
      expect(ok['position'], 1);
    });

    test('不带 scheme 的地址按探测结果落 https', () async {
      final Map<String, Object?> added = await addInterconnectClientUrlForCli(
        repo,
        <String, String>{'url': '10.0.0.7:38765'},
        probe: (List<FushiPairingCandidate> c) async =>
            const DiscoveredPairingProbeOutcome.failed(
              FushiPingFailure.timeout,
              peerSpeaksTls: true,
            ),
      );
      expect(added['id'], 'https://10.0.0.7:38765');
    });

    test('op=test 只测启用的行；op=token 写手动令牌、不回显', () async {
      await addInterconnectClientUrlForCli(repo, <String, String>{
        'url': 'http://10.0.0.2:38765',
      });
      await addInterconnectClientUrlForCli(repo, <String, String>{
        'url': 'http://10.0.0.3:38765',
        'enabled': 'false',
      });
      final List<String> tested = <String>[];
      final Map<String, Object?> out =
          await interconnectClientConfigActionForCli(
            repo,
            const <String, String>{},
            test: (FushiClientUrl u) async {
              tested.add(u.url);
              return (ok: false, reason: 'token=abc 被拒');
            },
          );
      expect(tested, <String>['http://10.0.0.2:38765']);
      expect(out['ok'], isFalse);
      expect(
        ((out['results']! as List<Object?>).single!
            as Map<String, Object?>)['reason'],
        'token=*** 被拒',
      );

      final Map<String, Object?> token =
          await interconnectClientConfigActionForCli(
            repo,
            const <String, String>{'op': 'token', 'token': 'secret-1'},
          );
      expect(token['token'], 'set');
      expect(token.values.contains('secret-1'), isFalse);
      expect(
        (await repo.getFushiClientUrls()).every(
          (FushiClientUrl u) => u.token == 'secret-1',
        ),
        isTrue,
      );
      await expectLater(
        interconnectClientConfigActionForCli(repo, const <String, String>{
          'op': 'bogus',
        }),
        throwsArgumentError,
      );
    });
  });

  group('地址变换（设置页与 CLI 共用）', () {
    test('editInterconnectClientUrl：同端点保留指纹，换机器清指纹留令牌', () {
      final List<FushiClientUrl> rows = <FushiClientUrl>[
        const FushiClientUrl(
          url: 'https://a:1',
          fingerprintSha256: 'FP',
          token: 'tok',
        ),
      ];
      expect(
        editInterconnectClientUrl(
          rows,
          'https://a:1',
          'https://A:1/',
        ).single.fingerprintSha256,
        'FP',
      );
      final FushiClientUrl moved = editInterconnectClientUrl(
        rows,
        'https://a:1',
        'https://b:1',
      ).single;
      expect(moved.fingerprintSha256, isNull);
      expect(moved.token, 'tok');
      expect(
        identical(editInterconnectClientUrl(rows, 'x', 'y'), rows),
        isTrue,
      );
    });

    test('testInterconnectClientUrl：逐行取凭据、带钉扎指纹，没凭据不发请求', () async {
      final List<({String url, String token, String? fingerprint})> calls =
          <({String url, String token, String? fingerprint})>[];
      Future<void> probe({
        required String url,
        required String token,
        String? fingerprint,
      }) async {
        calls.add((url: url, token: token, fingerprint: fingerprint));
      }

      final InterconnectUrlTestResult a = await testInterconnectClientUrl(
        const FushiClientUrl(
          url: 'https://a:1',
          token: 'tok-a',
          fingerprintSha256: 'FP-A',
        ),
        probe: probe,
      );
      final InterconnectUrlTestResult b = await testInterconnectClientUrl(
        const FushiClientUrl(url: 'http://b:1', token: 'tok-b'),
        probe: probe,
      );
      expect(a.ok, isTrue);
      expect(b.ok, isTrue);
      expect(calls, <({String url, String token, String? fingerprint})>[
        (url: 'https://a:1', token: 'tok-a', fingerprint: 'FP-A'),
        (url: 'http://b:1', token: 'tok-b', fingerprint: null),
      ]);

      final InterconnectUrlTestResult none = await testInterconnectClientUrl(
        const FushiClientUrl(url: 'http://c:1'),
        probe: probe,
      );
      expect(none.ok, isFalse);
      expect(none.reason, isNotNull);
      expect(calls, hasLength(2), reason: '没有凭据的行不发请求');

      final InterconnectUrlTestResult failed = await testInterconnectClientUrl(
        const FushiClientUrl(url: 'http://d:1', token: 'tok-d'),
        probe:
            ({
              required String url,
              required String token,
              String? fingerprint,
            }) => throw StateError('boom'),
      );
      expect(failed.ok, isFalse);
      expect(failed.reason, isNotNull);
    });

    test('testInterconnectClientUrl：p2p:// 先换成本地转发口再测，换不出来报隧道建不起来', () async {
      final String p2pUrl = 'p2p://${'a' * 64}';
      final FushiClientUrl row = FushiClientUrl(url: p2pUrl, token: 'tok-p');
      final List<String> dialed = <String>[];
      Future<void> probe({
        required String url,
        required String token,
        String? fingerprint,
      }) async => dialed.add(url);
      addTearDown(() => setInterconnectP2pResolver(null));

      setInterconnectP2pResolver(
        (FushiClientUrl c) async => c.copyWith(url: 'http://127.0.0.1:4567'),
      );
      final InterconnectUrlTestResult ok = await testInterconnectClientUrl(
        row,
        probe: probe,
      );
      expect(ok.reason, isNull);
      expect(ok.ok, isTrue);
      expect(dialed, <String>['http://127.0.0.1:4567']);

      setInterconnectP2pResolver((FushiClientUrl c) async => null);
      final InterconnectUrlTestResult none = await testInterconnectClientUrl(
        row,
        probe: probe,
      );
      expect(none.ok, isFalse);
      expect(none.reason, t.interconnect_netcheck_failure_tunnel);
      expect(dialed, hasLength(1), reason: '没有隧道就没有可拨的地址');
    });

    test('interconnectPairTargetOf：点对点那一行拨本地转发口，落库仍认原地址', () async {
      final String p2pUrl = 'p2p://${'a' * 64}';
      addTearDown(() => setInterconnectP2pResolver(null));
      setInterconnectP2pResolver(
        (FushiClientUrl c) async => c.copyWith(url: 'http://127.0.0.1:4567'),
      );
      final InterconnectPairTarget? p2p = await interconnectPairTargetOf(
        FushiClientUrl(url: p2pUrl),
      );
      expect((p2p?.savedUrl, p2p?.dialUrl), (p2pUrl, 'http://127.0.0.1:4567'));
      final InterconnectPairTarget? direct = await interconnectPairTargetOf(
        const FushiClientUrl(url: 'http://10.0.0.2:38765'),
      );
      expect(direct?.dialUrl, 'http://10.0.0.2:38765');
      expect(direct!.probeTimeout, lessThan(p2p!.probeTimeout));

      setInterconnectP2pResolver((FushiClientUrl c) async => null);
      expect(
        await interconnectPairTargetOf(FushiClientUrl(url: p2pUrl)),
        isNull,
        reason: '隧道建不起来：说清楚，不抛',
      );
    });

    test('editInterconnectClientUrl：p2p:// 行改成直连地址 = 换了端点，不抛', () {
      final FushiClientUrl edited = editInterconnectClientUrl(
        <FushiClientUrl>[
          FushiClientUrl(
            url: 'p2p://${'a' * 64}?tls=1',
            token: 'tok-p',
            fingerprintSha256: 'FP',
          ),
        ],
        'p2p://${'a' * 64}?tls=1',
        'https://b:1',
      ).single;
      expect(edited.url, 'https://b:1');
      expect(edited.fingerprintSha256, isNull);
    });

    test('moveInterconnectUrlTo 按最终下标', () {
      final List<FushiClientUrl> rows = <FushiClientUrl>[
        for (final String u in <String>['a', 'b', 'c']) FushiClientUrl(url: u),
      ];
      expect(
        moveInterconnectUrlTo(rows, 'a', 1).map((FushiClientUrl u) => u.url),
        <String>['b', 'a', 'c'],
      );
      expect(
        moveInterconnectUrlTo(rows, 'a', 9).map((FushiClientUrl u) => u.url),
        <String>['b', 'c', 'a'],
      );
    });

    test('interconnectSchemelessSavedUrl：探明优先，否则按对端讲不讲 TLS', () {
      final List<FushiPairingCandidate> c = schemelessPairingCandidates('h:1');
      expect(
        interconnectSchemelessSavedUrl(
          c,
          const DiscoveredPairingProbeOutcome.failed(
            FushiPingFailure.unreachable,
            peerSpeaksTls: false,
          ),
        ),
        startsWith('http://'),
      );
      expect(
        interconnectSchemelessSavedUrl(
          c,
          DiscoveredPairingProbeOutcome.found(
            _probe(baseUrl: 'https://h:1'),
            peerSpeaksTls: true,
          ),
        ),
        'https://h:1',
      );
    });
  });

  group('局域网配对（sync.lan_devices）', () {
    test('device 写法', () {
      expect(parseInterconnectLanEndpoint('192.168.1.5:38765'), (
        host: '192.168.1.5',
        port: 38765,
      ));
      expect(parseInterconnectLanEndpoint('[fd00::1]:80'), (
        host: 'fd00::1',
        port: 80,
      ));
      expect(() => parseInterconnectLanEndpoint('nohost'), throwsArgumentError);
      expect(
        () => parseInterconnectLanEndpoint('h:70000'),
        throwsArgumentError,
      );
    });

    test('https 对端：不给指纹先报回来，给错拒绝，给对才配对', () async {
      final List<FushiPairLink> links = <FushiPairLink>[];
      Future<InterconnectLinkPairingResult> pair(FushiPairLink l) async {
        links.add(l);
        return InterconnectLinkPaired(baseUrl: l.addresses.single.url);
      }

      await expectLater(
        pairInterconnectEndpointForCli(
          _unusedAppModel,
          _probe(),
          fingerprint: null,
          pair: pair,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('fingerprint=AA:BB'),
          ),
        ),
      );
      await expectLater(
        pairInterconnectEndpointForCli(
          _unusedAppModel,
          _probe(),
          fingerprint: 'CC:DD',
          pair: pair,
        ),
        throwsArgumentError,
      );
      expect(links, isEmpty);
      final Map<String, Object?> ok = await pairInterconnectEndpointForCli(
        _unusedAppModel,
        _probe(),
        fingerprint: 'aa:bb',
        pair: pair,
      );
      expect(ok['paired'], isTrue);
      expect(links.single.hostId, 'host-1');
      expect(links.single.fingerprint, 'AA:BB');
      expect(links.single.hasTicket, isFalse);
    });

    test('明文对端免指纹；要 PIN / 老 host 如实报错', () async {
      final Map<String, Object?> ok = await pairInterconnectEndpointForCli(
        _unusedAppModel,
        _probe(baseUrl: 'http://10.0.0.2:1', fingerprint: null),
        fingerprint: null,
        pair: (FushiPairLink l) async =>
            InterconnectLinkPaired(baseUrl: l.addresses.single.url),
      );
      expect(ok['url'], 'http://10.0.0.2:1');
      await expectLater(
        pairInterconnectEndpointForCli(
          _unusedAppModel,
          _probe(baseUrl: 'http://10.0.0.2:1', fingerprint: null),
          fingerprint: null,
          pair: (FushiPairLink _) async =>
              const InterconnectLinkPairingFailed('cancelled'),
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('PIN'),
          ),
        ),
      );
      await expectLater(
        pairInterconnectEndpointForCli(
          _unusedAppModel,
          _probe(hostId: null),
          fingerprint: 'AA:BB',
        ),
        throwsStateError,
      );
    });
  });

  group('主机服务（sync.server_mode）', () {
    test('op 校验在碰库之前', () async {
      final InterconnectHostCliHooks hooks = (
        portChanged: (int _) {},
        runningChanged: (bool _) {},
      );
      await expectLater(
        interconnectHostActionForCli(
          _UnusedRepo(),
          _UnusedController(),
          const <String, String>{'op': 'nuke'},
          hooks: hooks,
        ),
        throwsArgumentError,
      );
      await expectLater(
        interconnectHostActionForCli(
          _UnusedRepo(),
          _UnusedController(),
          const <String, String>{'op': 'set'},
          hooks: hooks,
        ),
        throwsArgumentError,
      );
      await expectLater(
        interconnectHostActionForCli(
          _UnusedRepo(),
          _UnusedController(),
          const <String, String>{'op': 'owner', 'peer': 'p'},
          hooks: hooks,
        ),
        throwsArgumentError,
      );
    });

    test('端口校验与启动失败文本脱敏', () async {
      await expectLater(
        setInterconnectHostPort(_UnusedRepo(), '70000'),
        throwsArgumentError,
      );
      expect(interconnectHostStartError(null), isNull);
      expect(
        interconnectHostStartError(const FushiServerPortInUse(38765)),
        contains('38765'),
      );
      expect(
        interconnectHostStartError(
          const FushiServerStartError('bad ?token=abc'),
        ),
        contains('token=***'),
      );
    });

    group('切 TLS 的提示', () {
      late FushiDatabase db;
      late SyncRepository repo;
      const InterconnectHostCliHooks hooks = (
        portChanged: _noPort,
        runningChanged: _noRunning,
      );

      setUp(() async {
        db = FushiDatabase.forTesting(NativeDatabase.memory());
        repo = SyncRepository(db);
        await repo.setServerTlsEnabled(false);
      });
      tearDown(() => db.close());

      test('判据：没在跑 / 重启成功才提示重新配对，失败不提示（BUG-1563）', () {
        expect(interconnectTlsRepairHintApplies(null), isTrue);
        expect(
          interconnectTlsRepairHintApplies(const FushiServerStarted()),
          isTrue,
        );
        expect(
          interconnectTlsRepairHintApplies(const FushiServerPortInUse(1)),
          isFalse,
        );
        expect(
          interconnectTlsRepairHintApplies(const FushiServerStartError('x')),
          isFalse,
        );
      });

      test('op=set tls：重启成功给提示，端口被占只报失败不叫人重新配对', () async {
        final _FakeHostController ok = _FakeHostController(
          running: true,
          restartOutcome: const FushiServerStarted(),
        );
        final Map<String, Object?> done = await interconnectHostActionForCli(
          repo,
          ok,
          const <String, String>{'op': 'set', 'tls': 'true'},
          hooks: hooks,
        );
        expect(ok.restarts, 1);
        expect(done['notes'], <String>[t.sync_server_tls_repair_hint]);

        await repo.setServerTlsEnabled(false);
        final _FakeHostController busy = _FakeHostController(
          running: true,
          restartOutcome: const FushiServerPortInUse(38765),
        );
        final Map<String, Object?> failed = await interconnectHostActionForCli(
          repo,
          busy,
          const <String, String>{'op': 'set', 'tls': 'true'},
          hooks: hooks,
        );
        final List<Object?> notes = failed['notes']! as List<Object?>;
        expect(notes, hasLength(1));
        expect(notes.single, contains('38765'));
        expect(notes, isNot(contains(t.sync_server_tls_repair_hint)));
      });

      test('op=set 先校验后写入：tls 不合法时 port / public_urls 都不落库', () async {
        final int port = await repo.getServerPort();
        final _FakeHostController c = _FakeHostController(
          running: false,
          restartOutcome: const FushiServerStarted(),
        );
        await expectLater(
          interconnectHostActionForCli(repo, c, const <String, String>{
            'op': 'set',
            'port': '1234',
            'public_urls': 'https://example.com',
            'tls': 'foo',
          }, hooks: hooks),
          throwsArgumentError,
        );
        expect(await repo.getServerPort(), port);
        expect(await repo.getInterconnectPublicUrls(), isEmpty);
        expect(await repo.getServerTlsEnabled(), isFalse);
      });
    });
  });
}
