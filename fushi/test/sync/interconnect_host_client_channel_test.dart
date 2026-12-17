import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_host_client.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/refuse_connect_client.dart';
import '../helpers/real_until.dart';

/// BUG-4403 步骤 11：[InterconnectHostClient] 收到共享 host 通道上——GET 与 POST
/// 共用同一套选路、per-peer 凭据、钉扎闸与 client 生命周期。
void main() {
  late FushiDatabase database;
  late SyncRepository repository;

  setUp(() async {
    resetInterconnectRaceCache();
    database = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    repository = SyncRepository(database);
  });
  tearDown(() async {
    debugInterconnectAddressProbeOverride = null;
    resetInterconnectRaceCache();
    await database.close();
  });

  const FushiClientUrl deadLan = FushiClientUrl(
    url: 'http://192.168.1.5:38765',
    token: 'secret',
    hostId: 'H',
    learned: true,
  );
  const FushiClientUrl liveHttps = FushiClientUrl(
    url: 'https://h.example:38766',
    token: 'secret',
    hostId: 'H',
    fingerprintSha256: 'aa:bb',
  );

  test('getFromHost：同组 [死明文 LAN, 活 https] 经选路走活地址，死地址不吃超时、拿不到凭据', () async {
    // 未钉扎的 host：钉扎闸挡不住明文地址，只能靠选路。
    const FushiClientUrl liveUnpinned = FushiClientUrl(
      url: 'https://h.example:38766',
      token: 'secret',
      hostId: 'H',
    );
    await repository.setFushiClientUrls(<FushiClientUrl>[
      deadLan,
      liveUnpinned,
    ]);
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl c, String? hostId) async =>
            c.url == liveUnpinned.url && hostId == 'H';
    final List<Uri> reached = <Uri>[];
    final InterconnectHostClient client = InterconnectHostClient(
      repository: repository,
      peer: deadLan,
      httpClient: MockClient((http.Request r) {
        reached.add(r.url);
        if (r.url.host == '192.168.1.5') {
          // 死地址：永不回答。
          return Completer<http.Response>().future;
        }
        return Future<http.Response>.value(http.Response('{"ok":true}', 200));
      }),
    );
    addTearDown(client.cancelPending);

    final Stopwatch clock = Stopwatch()..start();
    final http.Response? response = await client.getFromHost(
      '/api/capabilities',
      timeout: const Duration(milliseconds: 800),
    );
    expect(response?.statusCode, 200);
    expect(reached.map((Uri u) => u.host), <String>[
      'h.example',
    ], reason: '没核对过 hostId 的死明文地址不该收到带凭据的请求');
    expect(clock.elapsed, lessThan(const Duration(milliseconds: 800)));
  });

  // BUG-5603：视频页每次切 tab 都探一遍能力表；改成条件请求——正文没变只回 304，host 改了设置下一次就看到。
  test(
    'declaresCapability：重复探测带 If-None-Match、304 不传正文；host 改了能力位下一次就看到',
    () async {
      const FushiClientUrl live = FushiClientUrl(
        url: 'https://h.example:38766',
        token: 'secret',
        hostId: 'H',
      );
      await repository.setFushiClientUrls(<FushiClientUrl>[live]);
      debugInterconnectAddressProbeOverride =
          (FushiClientUrl c, String? hostId) async => hostId == 'H';
      final List<String?> conditional = <String?>[];
      int fullBodies = 0;
      String body = '{"videoRemoteControlV1":true}';
      String tag = '"v1"';
      final MockClient plain = MockClient((http.Request r) async {
        if (r.url.path != '/api/capabilities') return http.Response('', 404);
        conditional.add(r.headers['If-None-Match']);
        if (r.headers['If-None-Match'] == tag) {
          return http.Response('', 304, headers: <String, String>{'etag': tag});
        }
        fullBodies++;
        return http.Response(body, 200, headers: <String, String>{'etag': tag});
      });
      Future<bool?> declares(String name) async {
        final InterconnectHostClient client = InterconnectHostClient(
          repository: repository,
          peer: live,
          httpClient: plain,
        );
        try {
          return await client.declaresCapability(name);
        } finally {
          client.cancelPending();
        }
      }

      for (int i = 0; i < 3; i++) {
        expect(await declares('videoRemoteControlV1'), isTrue);
      }
      expect(fullBodies, 1, reason: '后两次都是 304');
      expect(conditional, <String?>[null, '"v1"', '"v1"']);

      body = '{}';
      tag = '"v2"';
      expect(
        await declares('videoRemoteControlV1'),
        isFalse,
        reason: '不等任何有效期',
      );
      expect(fullBodies, 2);
    },
  );

  test(
    'postJson：缓存胜者是同组的死 LAN（连接被拒）→ 换到活地址，不再整次失败（评审 compat-1 / tests-1）',
    () async {
      // 未钉扎的 host：死 LAN 也核对通过（刚离开家里 Wi-Fi，选路缓存还指着它）。
      const FushiClientUrl liveUnpinned = FushiClientUrl(
        url: 'https://h.example:38766',
        token: 'secret',
        hostId: 'H',
      );
      await repository.setFushiClientUrls(<FushiClientUrl>[
        deadLan,
        liveUnpinned,
      ]);
      debugInterconnectAddressProbeOverride =
          (FushiClientUrl c, String? hostId) async => hostId == 'H';
      final List<String> reached = <String>[];
      final InterconnectHostClient client = InterconnectHostClient(
        repository: repository,
        peer: deadLan,
        httpClient: RefuseConnectClient(
          <String>{'192.168.1.5'},
          MockClient((http.Request r) async {
            reached.add(r.url.host);
            return http.Response('{"ok":true}', 200);
          }),
        ),
      );
      addTearDown(client.cancelPending);

      // 先让死 LAN 当上缓存胜者（两条都核对通过，组首胜出）。
      for (int i = 0; i < 2; i++) {
        expect(
          await client.postJson('/api/x', authErrorMessage: 'rejected'),
          <String, dynamic>{'ok': true},
          reason: '修复前第一条地址连接被拒就抛 unreachable',
        );
      }
      expect(reached, <String>['h.example', 'h.example']);
    },
  );

  test('会话绑定（凭据）：同一台 host 重新配对换了 token，旧会话不再发请求', () async {
    await repository.setFushiClientUrls(<FushiClientUrl>[liveHttps]);
    final List<String> reachedTokens = <String>[];
    final InterconnectHostClient client = InterconnectHostClient(
      repository: repository,
      peer: liveHttps,
      pinnedClientFactory: (String pin) => MockClient((http.Request r) async {
        reachedTokens.add(r.headers['Authorization'] ?? '');
        return http.Response('{"ok":true}', 200);
      }),
    );
    addTearDown(client.cancelPending);
    expect(
      await client.postJson('/api/x', authErrorMessage: 'rejected'),
      <String, dynamic>{'ok': true},
    );

    // hostId 不变、只换凭据：只按 hostId 筛成员挡不住，靠的是通道的会话绑定。
    await repository.setFushiClientTokenForUrl(
      liveHttps.url,
      'rotated',
      hostId: 'H',
    );
    final FushiClientUrl rotated =
        (await repository.getFushiClientUrls()).single;
    expect(rotated.hostId, 'H');
    expect(rotated.token, 'rotated');

    await expectLater(
      client.postJson('/api/x', authErrorMessage: 'rejected'),
      throwsA(isA<InterconnectHostError>()),
    );
    expect(
      await client.getFromHost('/api/x', timeout: const Duration(seconds: 1)),
      isNull,
    );
    expect(reachedTokens, hasLength(1), reason: '凭据换了的会话一次请求都不该发出');
  });

  test('重新配对后旧会话不换库：URL 改归另一台 host，旧会话抛 unreachable、新 host 零请求', () async {
    await repository.setFushiClientUrls(<FushiClientUrl>[liveHttps]);
    final List<String> reachedTokens = <String>[];
    final InterconnectHostClient client = InterconnectHostClient(
      repository: repository,
      peer: liveHttps,
      pinnedClientFactory: (String pin) => MockClient((http.Request r) async {
        reachedTokens.add(r.headers['Authorization'] ?? '');
        return http.Response('{"ok":true}', 200);
      }),
    );
    addTearDown(client.cancelPending);
    expect(
      await client.postJson('/api/x', authErrorMessage: 'rejected'),
      <String, dynamic>{'ok': true},
    );
    expect(reachedTokens, hasLength(1));

    await repository.setFushiClientTokenForUrl(
      liveHttps.url,
      'new-token',
      hostId: 'B',
      reassignOwner: true,
    );
    final FushiClientUrl reassigned =
        (await repository.getFushiClientUrls()).single;
    expect(reassigned.hostId, 'B');

    await expectLater(
      client.postJson('/api/x', authErrorMessage: 'rejected'),
      throwsA(
        isA<InterconnectHostError>().having(
          (InterconnectHostError e) => e.message,
          'message',
          InterconnectHostError.unreachableCode,
        ),
      ),
    );
    expect(
      await client.getFromHost('/api/x', timeout: const Duration(seconds: 1)),
      isNull,
    );
    expect(reachedTokens, hasLength(1), reason: '新 host 一次请求都不该收到');
  });

  test('cancelPending：在途请求立即收尾，自建的钉扎 client 全部关闭；之后可继续请求', () async {
    await repository.setFushiClientUrls(<FushiClientUrl>[liveHttps]);
    final List<_TrackingClient> built = <_TrackingClient>[];
    bool hang = true;
    final InterconnectHostClient client = InterconnectHostClient(
      repository: repository,
      peer: liveHttps,
      pinnedClientFactory: (String pin) {
        final _TrackingClient c = _TrackingClient(
          MockClient((http.Request r) {
            if (hang) return Completer<http.Response>().future;
            return Future<http.Response>.value(
              http.Response('{"ok":true}', 200),
            );
          }),
        );
        built.add(c);
        return c;
      },
    );
    addTearDown(client.cancelPending);

    final Future<Map<String, dynamic>> inFlight = client.postJson(
      '/api/x',
      authErrorMessage: 'rejected',
    );
    final Future<Object?> settled = inFlight.then<Object?>(
      (Map<String, dynamic> v) => v,
      onError: (Object e) => e,
    );
    // 让请求真正发出去。
    await untilReal(() => built.isNotEmpty, what: 'built.isNotEmpty');
    expect(built, hasLength(1));

    client.cancelPending();
    final Object? outcome = await settled.timeout(
      const Duration(seconds: 2),
      onTimeout: () => 'still pending',
    );
    expect(outcome, isA<InterconnectHostError>());
    expect(built.every((_TrackingClient c) => c.closed), isTrue);

    hang = false;
    expect(
      await client.postJson('/api/x', authErrorMessage: 'rejected'),
      <String, dynamic>{'ok': true},
      reason: 'cancelPending 之后重建通道，同一个 client 还能继续用',
    );
  });

  group('postJsonLive（边算边写心跳的长请求）', () {
    /// 一台按 [chunks] 逐块写应答体的 host：每块之间等 [gap]；[error] 非空时写完
    /// 之后让应答体以它出错（host 中途掉线 / 执行出错中止应答）。
    InterconnectHostClient liveClient(
      List<String> chunks, {
      Duration gap = Duration.zero,
      Duration stallAfter = Duration.zero,
      Object? error,
    }) => InterconnectHostClient(
      repository: repository,
      peer: liveHttps,
      pinnedClientFactory: (String pin) => MockClient.streaming((
        http.BaseRequest r,
        http.ByteStream _,
      ) async {
        final StreamController<List<int>> body = StreamController<List<int>>();
        unawaited(() async {
          for (final String chunk in chunks) {
            await Future<void>.delayed(gap);
            if (body.isClosed) return;
            body.add(utf8.encode(chunk));
          }
          if (stallAfter > Duration.zero) {
            await Future<void>.delayed(stallAfter);
          }
          if (body.isClosed) return;
          if (error != null) body.addError(error);
          await body.close();
        }());
        return http.StreamedResponse(
          body.stream,
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }),
    );

    setUp(() async {
      await repository.setFushiClientUrls(<FushiClientUrl>[liveHttps]);
    });

    test('心跳空白之后才到 JSON 本体：照常解析', () async {
      final InterconnectHostClient client = liveClient(<String>[
        ' ',
        ' ',
        '{"ok":true}',
      ], gap: const Duration(milliseconds: 20));
      addTearDown(client.cancelPending);
      expect(
        await client.postJsonLive(
          '/api/x',
          headersTimeout: const Duration(seconds: 5),
          idleTimeout: const Duration(seconds: 5),
          authErrorMessage: 'rejected',
        ),
        <String, dynamic>{'ok': true},
      );
    });

    test('应答头之后应答体停滞超过 idleTimeout：抛 TimeoutException', () async {
      final InterconnectHostClient client = liveClient(<String>[
        ' ',
      ], stallAfter: const Duration(seconds: 2));
      addTearDown(client.cancelPending);
      await expectLater(
        client.postJsonLive(
          '/api/x',
          headersTimeout: const Duration(seconds: 5),
          idleTimeout: const Duration(milliseconds: 200),
          authErrorMessage: 'rejected',
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('应答体中途断开：抛 unreachable 的 InterconnectHostError，不透出传输层异常', () async {
      final InterconnectHostClient client = liveClient(<String>[
        ' ',
      ], error: http.ClientException('Connection closed while receiving data'));
      addTearDown(client.cancelPending);
      await expectLater(
        client.postJsonLive(
          '/api/x',
          headersTimeout: const Duration(seconds: 5),
          idleTimeout: const Duration(seconds: 5),
          authErrorMessage: 'rejected',
        ),
        throwsA(
          isA<InterconnectHostError>().having(
            (InterconnectHostError e) => e.message,
            'message',
            InterconnectHostError.unreachableCode,
          ),
        ),
      );
    });
  });
}

class _TrackingClient extends http.BaseClient {
  _TrackingClient(this.inner);
  final http.Client inner;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);
  @override
  void close() {
    closed = true;
    inner.close();
  }
}
