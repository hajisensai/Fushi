/// `sync pull` / `sync peers|forget` 的契约：目标解析（指纹钉扎 / 明文门 / 凭据来源）、
/// 只拉与双向两种模式真写穿本机 DB、HTTP 传输的鉴权与状态码映射、退出码。
///
/// 不连真网络：传输用内存假实现，HTTP 层用本机回环上的假 host。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_server/src/commands/sync_commands.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../fushi_engine/test/support/host_test_assembly.dart';
import 'command_harness.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

const String _fp = 'aa:bb:cc:dd';

class _MemoryRemote implements AggregateRemote {
  _MemoryRemote(this.snapshot);

  Object? snapshot;
  final List<Object> pushed = <Object>[];
  bool closed = false;

  @override
  Future<AggregateRemoteRead> fetch() async => snapshot == null
      ? const AggregateRemoteEndpointMissing()
      : AggregateRemoteSnapshot(encodeAggregateWireJson(snapshot));

  @override
  Future<AggregatePushReceipt?> push(Uint8List body) async {
    pushed.add(decodeAggregateWireJson(body)!);
    return null;
  }

  @override
  void close() => closed = true;
}

StudySegmentsCompanion _segment(String uid, int minutes) {
  final DateTime start = DateTime(2026, 10, 3, 9);
  final DateTime end = start.add(Duration(minutes: minutes));
  return StudySegmentsCompanion.insert(
    uid: uid,
    deviceId: 'host-device',
    mediaKind: kActivityMediaBook,
    mediaKey: 'book-$uid',
    title: 'Book $uid',
    startAt: start.millisecondsSinceEpoch,
    endAt: end.millisecondsSinceEpoch,
    dateKey: _kCal.dateKeyOf(start),
    hour: start.hour,
    durationMs: Value<int>(minutes * 60000),
    chars: const Value<int>(500),
    updatedAt: end.millisecondsSinceEpoch,
  );
}

/// 不开 P2P 的宿主。
class _NoP2p implements InterconnectP2pHostPort {
  @override
  Future<bool> ensure() async => false;
  @override
  void hostListen(int port) {}
  @override
  void hostStop() {}
  @override
  String? hostPeer(int remotePort) => null;
  @override
  List<InterconnectHostAddress> hostAddresses({required bool tls}) =>
      const <InterconnectHostAddress>[];
  @override
  Future<void> restart() async {}
  @override
  Future<void> release() async {}
}

void main() {
  late Directory tmp;
  late File configFile;
  late ServerPaths paths;
  late StringBuffer out;
  late StringBuffer err;
  late _MemoryRemote remote;
  late Map<String, Object?> hostSnapshot;

  setUpAll(() async {
    // host 端的快照用真实 DB 物化，形状与线上 /api/library/aggregate 一致。
    final Directory hostDir = await Directory.systemTemp.createTemp(
      'fushi_sync_host_',
    );
    final FushiDatabase hostDb = FushiDatabase(hostDir.path);
    await hostDb.upsertStudySegment(_segment('h1', 30));
    await hostDb.upsertStudySegment(_segment('h2', 15));
    hostSnapshot = (await AggregateSyncService(
      hostDb,
    ).materializeLocalSnapshot()).toJson();
    await hostDb.close();
    await hostDir.delete(recursive: true);
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_sync_cli_');
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    final String dataDir = p.join(tmp.path, 'data');
    await ServerConfig.defaults(dataDir: dataDir).save(configFile);
    paths = ServerPaths(dataDir);
    await paths.ensureLayout();
    final FushiDatabase db = FushiDatabase(paths.support.path);
    await db.upsertStudySegment(_segment('local1', 5));
    await db.close();
    out = StringBuffer();
    err = StringBuffer();
    remote = _MemoryRemote(jsonDecode(jsonEncode(hostSnapshot)));
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  Future<int> sync(
    List<String> args, {
    Map<String, String> env = const <String, String>{},
  }) {
    final SyncModule module = SyncModule(
      env: env,
      remoteFactory: (SyncTarget _) => remote,
    );
    return runCliModule(
      module,
      <String>['sync', ...args],
      configFile: configFile,
      out: out,
      err: err,
    );
  }

  Future<Set<String>> localSegmentUids() async {
    final FushiDatabase db = FushiDatabase(paths.support.path);
    try {
      return (await db.select(db.studySegments).get())
          .map((StudySegmentRow r) => r.uid)
          .toSet();
    } finally {
      await db.close();
    }
  }

  group('sync pull', () {
    test('只拉：host 的段折进本机，不写 host；--json 形状', () async {
      final int code = await sync(
        <String>['pull', 'http://127.0.0.1:38765', '--allow-http', '--json'],
        env: <String, String>{kSyncTokenEnv: 'tok'},
      );
      expect(code, 0, reason: err.toString());
      expect(await localSegmentUids(), <String>{'local1', 'h1', 'h2'});
      expect(remote.pushed, isEmpty);
      expect(remote.closed, isTrue);
      final Map<String, Object?> r =
          jsonDecode(out.toString()) as Map<String, Object?>;
      expect(r['host'], 'http://127.0.0.1:38765');
      expect(r['mode'], 'pull');
      expect(r['pushed'], false);
      expect((r['pulled']! as Map<String, Object?>)['studySegments'], 2);
    });

    test('--push：host 缺的本机段推回去', () async {
      expect(
        await sync(
          <String>['pull', 'http://127.0.0.1:38765', '--allow-http', '--push'],
          env: <String, String>{kSyncTokenEnv: 'tok'},
        ),
        0,
        reason: err.toString(),
      );
      expect(await localSegmentUids(), <String>{'local1', 'h1', 'h2'});
      expect(remote.pushed, hasLength(1));
      final AggregateSnapshot pushed = AggregateSnapshot.fromJson(
        remote.pushed.single,
      );
      expect(
        pushed.studySegments.map((StudySegmentRecord s) => s.uid).toSet(),
        <String>{'local1'},
        reason: '上行只带 host 缺的行',
      );
    });

    test('--no-stats：统计不折进来', () async {
      expect(
        await sync(
          <String>[
            'pull',
            'http://127.0.0.1:38765',
            '--allow-http',
            '--no-stats',
          ],
          env: <String, String>{kSyncTokenEnv: 'tok'},
        ),
        0,
        reason: err.toString(),
      );
      expect(await localSegmentUids(), <String>{'local1'});
    });

    test('老 host 无端点：只拉 = 69', () async {
      remote.snapshot = null;
      expect(
        await sync(
          <String>['pull', 'http://127.0.0.1:38765', '--allow-http'],
          env: <String, String>{kSyncTokenEnv: 'tok'},
        ),
        69,
      );
    });

    test('老 host 无端点：--push 也 = 69，且一次都不 PUT（GET 与 PUT 同一处理器）', () async {
      remote.snapshot = null;
      expect(
        await sync(
          <String>['pull', 'http://127.0.0.1:38765', '--allow-http', '--push'],
          env: <String, String>{kSyncTokenEnv: 'tok'},
        ),
        69,
      );
      expect(remote.pushed, isEmpty);
    });

    test('已配对记录提供 token 与指纹', () async {
      await SyncPeerCredentialStore.under(paths.support).upsert(
        const SyncPeerCredential(
          url: 'https://10.0.0.2:38765',
          token: 'saved',
          fingerprint: _fp,
        ),
      );
      expect(
        await sync(<String>['pull', 'https://10.0.0.2:38765/']),
        0,
        reason: err.toString(),
      );
    });

    test('用法错误 = 64', () async {
      expect(await sync(<String>['pull']), 64);
      expect(await sync(<String>['pull', 'ftp://x']), 64);
      expect(
        await sync(<String>[
          'pull',
          'http://x',
          '--allow-http',
          '--no-stats',
          '--no-favorites',
        ]),
        64,
      );
      expect(await sync(<String>[]), 64);
    });
  });

  group('resolveSyncTarget', () {
    late SyncPeerCredentialStore store;
    setUp(() => store = SyncPeerCredentialStore.under(paths.support));

    Future<(SyncTarget?, int, String)> resolve(
      String url, {
      String? fp,
      bool allowHttp = false,
      String? token,
    }) => resolveSyncTarget(
      rawUrl: url,
      fingerprintArg: fp,
      allowHttp: allowHttp,
      envToken: token,
      store: store,
    );

    test('https 没有指纹 = 64（不做盲 TOFU）', () async {
      expect((await resolve('https://h:1', token: 't')).$2, 64);
    });

    test('http 不显式允许 = 64；http 带指纹 = 64', () async {
      expect((await resolve('http://h:1', token: 't')).$2, 64);
      expect(
        (await resolve('http://h:1', allowHttp: true, fp: _fp, token: 't')).$2,
        64,
      );
    });

    test('没有凭据 = 69', () async {
      expect((await resolve('https://h:1', fp: _fp)).$2, 69);
    });

    test('命令行指纹与已配对指纹不符 = 1', () async {
      await store.upsert(
        const SyncPeerCredential(
          url: 'https://h:1',
          token: 's',
          fingerprint: _fp,
        ),
      );
      expect((await resolve('https://h:1', fp: '11:22')).$2, 1);
      // 写法不同（大小写 / 去冒号）但同一张证书：放行。
      final (SyncTarget? t, int code, _) = await resolve(
        'https://h:1',
        fp: 'AABBCCDD',
      );
      expect(code, 0);
      expect(t!.token, 's');
    });

    test('环境变量 token 优先于已配对记录', () async {
      await store.upsert(
        const SyncPeerCredential(
          url: 'https://h:1',
          token: 's',
          fingerprint: _fp,
        ),
      );
      expect((await resolve('https://h:1', token: 'env')).$1!.token, 'env');
    });
  });

  group('凭据存储', () {
    test('落盘 0600，forget 删除，peers 不输出 token', () async {
      final SyncPeerCredentialStore store = SyncPeerCredentialStore.under(
        paths.support,
      );
      await store.upsert(
        const SyncPeerCredential(
          url: 'https://h:1',
          token: 'secret',
          fingerprint: _fp,
        ),
      );
      if (!Platform.isWindows) {
        expect((await store.file.stat()).modeString(), 'rw-------');
      }
      expect(await sync(<String>['peers', '--json']), 0);
      expect(out.toString(), isNot(contains('secret')));
      expect(out.toString(), contains('https://h:1'));
      expect(await sync(<String>['forget', 'https://h:1']), 64);
      expect(await store.load(), hasLength(1));
      expect(await sync(<String>['forget', 'https://h:1', '--yes']), 0);
      expect(await store.load(), isEmpty);
      expect(await sync(<String>['forget', 'https://h:1', '--yes']), 1);
    });
  });

  group('HttpAggregateRemote', () {
    late HttpServer server;
    late int status;
    final List<String?> auths = <String?>[];
    final List<String> methods = <String>[];

    setUp(() async {
      status = 200;
      auths.clear();
      methods.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        auths.add(req.headers.value(HttpHeaders.authorizationHeader));
        methods.add('${req.method} ${req.uri.path}');
        await req.drain<void>();
        req.response.statusCode = status;
        if (status == 200) {
          req.response.write(jsonEncode(<String, Object?>{'version': 1}));
        }
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    HttpAggregateRemote client() => HttpAggregateRemote(
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      token: 'tk',
    );

    test('Basic hibiki:<token>，GET / PUT 同一端点', () async {
      final HttpAggregateRemote c = client();
      expect(
        decodeAggregateWireJson(
          (await c.fetch() as AggregateRemoteSnapshot).body,
        ),
        <String, Object?>{'version': 1},
      );
      await c.push(encodeAggregateWireJson(<String, Object?>{'version': 1}));
      c.close();
      expect(auths.toSet(), <String>{
        'Basic ${base64Encode(utf8.encode('hibiki:tk'))}',
      });
      expect(methods, <String>[
        'GET /api/library/aggregate',
        'PUT /api/library/aggregate',
      ]);
    });

    test('404 = 老 host（端点不存在）；401 = 69；500 = 1', () async {
      final HttpAggregateRemote c = client();
      status = 404;
      expect(await c.fetch(), isA<AggregateRemoteEndpointMissing>());
      status = 401;
      await expectLater(
        c.fetch(),
        throwsA(
          isA<SyncRemoteException>().having(
            (SyncRemoteException e) => e.exitCode,
            'exitCode',
            69,
          ),
        ),
      );
      status = 500;
      await expectLater(
        c.fetch(),
        throwsA(
          isA<SyncRemoteException>().having(
            (SyncRemoteException e) => e.exitCode,
            'exitCode',
            1,
          ),
        ),
      );
      c.close();
    });

    test('连不上 = 69', () async {
      final int port = server.port;
      await server.close(force: true);
      final HttpAggregateRemote c = HttpAggregateRemote(
        baseUrl: Uri.parse('http://127.0.0.1:$port'),
        token: 'tk',
      );
      await expectLater(
        c.fetch(),
        throwsA(
          isA<SyncRemoteException>().having(
            (SyncRemoteException e) => e.exitCode,
            'exitCode',
            69,
          ),
        ),
      );
      c.close();
    });
  });

  group('sync pair', () {
    late FushiDatabase hostDb;
    late InterconnectHostRuntime host;
    late String url;
    late String fingerprint;

    setUp(() async {
      hostDb = FushiDatabase.forTesting(NativeDatabase.memory());
      host = InterconnectHostRuntime(
        database: () => hostDb,
        p2p: _NoP2p(),
        p2pEnabled: () async => false,
        p2pEndpointFailureText: () => null,
        onP2pChanged: () {},
        onPairedPeersChanged: () {},
      );
      final Directory hostDir = Directory(p.join(tmp.path, 'host'))
        ..createSync();
      final InterconnectHostTls tls = await InterconnectHostTls.load(
        dataDir: hostDir.path,
      );
      fingerprint = tls.fingerprintSha256;
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: hostDir.path,
        port: 0,
        token: 'shared',
        pairedPeerCredentialsProvider: host.loadPairedPeerCredentials,
        onPeerPaired: host.persistPairedPeer,
        onPairRequest: (FushiPairRequest _) async => true,
        lanRequiresPinProvider: () async => false,
        securityContext: tls.securityContext,
        hostFingerprint: fingerprint,
      );
      await host.start(server);
      url = 'https://127.0.0.1:${server.port}';
    });

    tearDown(() async {
      await host.stop();
      await hostDb.close();
    });

    Future<int> pair() =>
        sync(<String>['pair', url, '--fingerprint', fingerprint]);

    Future<MapEntry<String, String>> hostPeer() async =>
        (await host.loadPairedPeerCredentials()).entries.single;

    SyncPeerCredentialStore store() =>
        SyncPeerCredentialStore.under(paths.support);

    test('BUG-6445 配对时证明设备钥匙；主机移除后、重复配对时都配得回来', () async {
      expect(await pair(), 0, reason: '$err');
      final MapEntry<String, String> first = await hostPeer();
      final InterconnectOwnerDeviceStore owners = InterconnectOwnerDeviceStore(
        hostDb,
      );
      final String? key = (await owners.deviceKeyFingerprints())[first.key];
      expect(key, isNotNull);

      // 主机移除后，本机的凭据作废，靠设备钥匙证明是同一台。
      expect(await host.revokePeer(first.key), isTrue);
      expect(await pair(), 0, reason: '$err');
      expect((await hostPeer()).key, first.key);
      expect((await owners.deviceKeyFingerprints())[first.key], key);

      // 主机那行还在、本机凭据丢了：同样靠设备钥匙。
      await store().save(<SyncPeerCredential>[]);
      expect(await pair(), 0, reason: '$err');
      expect((await store().find(url))!.token, (await hostPeer()).value);
    });

    test('BUG-6445 旧版本配对过（主机没记设备钥匙）：带旧凭据证明，直接重配即可', () async {
      expect(await pair(), 0, reason: '$err');
      final MapEntry<String, String> first = await hostPeer();
      final InterconnectOwnerDeviceStore owners = InterconnectOwnerDeviceStore(
        hostDb,
      );
      await owners.setDeviceKeyFingerprint(first.key, null);

      expect(await pair(), 0, reason: '$err');
      final MapEntry<String, String> second = await hostPeer();
      expect(second.key, first.key);
      expect(second.value, isNot(first.value));
      expect(await owners.deviceKeyFingerprints(), contains(first.key));
    });
  });

  test('配对失败原因映射', () {
    expect(describePairFailure('declined').$1, 1);
    expect(describePairFailure('tls').$1, 69);
    expect(describePairFailure('unavailable').$1, 69);
  });
}
