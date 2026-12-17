import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/subscriptions/subscription_ops.dart';
import 'package:fushi_server/src/admin/admin_subscriptions.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import '../../fushi_engine/test/support/host_test_assembly.dart';

/// 订阅能力三个宿主（app 控制通道、服务端 admin、互联 host）挂的是同一份实现
/// （engine `subscription_ops.dart`，架构重构 C3）。这里用同一个假订阅门面、同一组
/// 用例从三个宿主各自真实的 HTTP 入口打进去（互联走 [FushiSyncServer] 的整条请求管线：
/// 端点表、凭据门、子树匹配；admin 走 admin 路由表；app 走控制通道的 HTTP 监听）：状态码、错误短码、回包字段必须一致——
/// 以前三份手写外壳分叉过（服务端 enable 缺参静默停用、互联拒 `..` 而新建入口不拒、
/// 回包各一个形状），哪个宿主再自己写一份就会在这里对不上。
class _FakeHost implements HostSubscriptionHost {
  final Map<String, VideoDownloadSubscriptionRow> rows =
      <String, VideoDownloadSubscriptionRow>{};
  final List<String> calls = <String>[];

  VideoDownloadSubscriptionRow _row(
    String id,
    HostSubscriptionCreateRequest r,
  ) => VideoDownloadSubscriptionRow(
    subscriptionId: id,
    resourceProvider: r.resourceProvider,
    mediaKind: r.mediaKind,
    title: r.title,
    identityJson: r.identityJson,
    searchQuery: r.searchQuery,
    filterJson: r.filterJson,
    mode: r.effectiveMode,
    startAfterEpisode: r.startAfterEpisode,
    backendKind: 'embedded',
    backendProfileId: 'embedded',
    fingerprint: 'fp',
    category: 'fushi',
    targetSourceId: 1,
    organizationPolicy: 'library',
    subtitlePolicy: r.subtitlePolicy,
    enabled: true,
    retryCount: 0,
    createdAt: 1,
    updatedAt: 1,
  );

  VideoDownloadSubscriptionRow _require(String id) =>
      rows[id] ??
      (throw const HostSubscriptionRejected(
        404,
        'not_found',
        'unknown subscription',
      ));

  @override
  Future<T> atomicWrite<T>(
    Future<T> Function(HostSubscriptionHost host) write,
  ) => write(this);

  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'supported': true,
    'backend': 'embedded',
    'providers': <String>['nyaa'],
  };

  @override
  Future<List<VideoDownloadSubscriptionRow>> list() async =>
      rows.values.toList();

  @override
  Future<Map<String, Map<String, int>>> itemCounts() async =>
      <String, Map<String, int>>{
        for (final String id in rows.keys) id: <String, int>{'queued': 2},
      };

  @override
  Future<VideoDownloadSubscriptionRow> create(
    HostSubscriptionCreateRequest request, {
    bool insertOnly = false,
  }) async {
    calls.add('create:${request.resourceProvider}');
    if (!request.resourceProvider.startsWith('nyaa')) {
      throw HostSubscriptionRejected(
        400,
        'provider_unavailable',
        'no ${request.resourceProvider}',
      );
    }
    final String id = request.subscriptionId ?? 'gen';
    if (insertOnly && rows.containsKey(id)) {
      throw const HostSubscriptionRejected(
        409,
        'already_exists',
        'subscription already exists',
      );
    }
    return rows[id] = _row(id, request);
  }

  @override
  Future<void> setEnabled(String subscriptionId, bool enabled) async {
    calls.add('enable:$subscriptionId:$enabled');
    rows[subscriptionId] = _require(subscriptionId).copyWith(enabled: enabled);
  }

  @override
  Future<void> checkNow(String? subscriptionId) async {
    calls.add('check:${subscriptionId ?? '*'}');
    if (subscriptionId != null) _require(subscriptionId);
  }

  @override
  Future<void> delete(String subscriptionId) async {
    calls.add('delete:$subscriptionId');
    _require(subscriptionId);
    rows.remove(subscriptionId);
  }

  @override
  Future<List<VideoDownloadSubscriptionItemRow>> items(
    String subscriptionId,
  ) async {
    _require(subscriptionId);
    return const <VideoDownloadSubscriptionItemRow>[];
  }

  @override
  Future<VideoDownloadSubscriptionRow> update(
    String subscriptionId,
    VideoDownloadSubscriptionRuleEdit edit,
  ) async {
    final VideoDownloadSubscriptionRow row = _require(subscriptionId);
    return rows[subscriptionId] = row.copyWith(
      searchQuery: edit.searchQuery.present
          ? edit.searchQuery.value
          : row.searchQuery,
      startAfterEpisode: edit.startAfterEpisode.present
          ? Value<int?>(edit.startAfterEpisode.value)
          : Value<int?>(row.startAfterEpisode),
      subtitlePolicy: edit.subtitlePolicy.present
          ? edit.subtitlePolicy.value
          : row.subtitlePolicy,
      targetSourceId: edit.targetSourceId.present
          ? Value<int?>(edit.targetSourceId.value)
          : Value<int?>(row.targetSourceId),
      filterJson: edit.filterJson.present
          ? edit.filterJson.value
          : row.filterJson,
    );
  }

  @override
  SubscriptionProviderCatalog providerCatalog() => SubscriptionProviderCatalog(
    options: const <Map<String, String>>[
      <String, String>{'value': 'bt-site:s1', 'label': 'Site One'},
    ],
    labelOf: (String persisted) => 'label:$persisted',
    resolve: (String value) {
      if (value == 'bt-site:s1') return 'nyaa:s1';
      if (value.startsWith('bt-site:')) {
        throw const FormatException('unknown BT site');
      }
      return value;
    },
  );

  @override
  Future<bool> acceptsTargetSource(int sourceId) async => sourceId == 1;
}

/// [ignored]：回包头 `kCtlIgnoredParamsHeader`（被忽略的未声明参数），没有为 null。
typedef _Reply = ({int status, Map<String, Object?> body, String? ignored});

/// 一个宿主的真实 HTTP 入口。[codeOf]：从这个宿主的错误体里取错误短码（各宿主的错误体
/// 形状是各自的线上契约，短码必须一致）。
class _Surface {
  _Surface(this.name, this.send, this.codeOf);

  final String name;
  final Future<_Reply> Function(
    String method,
    String subPath, {
    Map<String, Object?>? body,
    Map<String, String>? query,
  })
  send;
  final String? Function(Map<String, Object?> body) codeOf;
}

Map<String, Object?> _decode(String text) => text.isEmpty
    ? const <String, Object?>{}
    : (jsonDecode(text) as Map).cast<String, Object?>();

Future<_Reply> _shelf(
  Future<shelf.Response> Function(shelf.Request) handler,
  String method,
  String path,
  Map<String, Object?>? body,
  Map<String, String>? query, {
  String? authorization,
}) async {
  final shelf.Response r = await handler(
    shelf.Request(
      method,
      Uri.parse('http://127.0.0.1$path').replace(queryParameters: query),
      body: body == null ? null : jsonEncode(body),
      headers: <String, String>{
        'content-type': 'application/json',
        'authorization': ?authorization,
      },
    ),
  );
  return (
    status: r.statusCode,
    body: _decode(await r.readAsString()),
    ignored: r.headers[kCtlIgnoredParamsHeader],
  );
}

class _AppHandler implements CtlDesktopHandler {
  _AppHandler(this.routes);

  @override
  final List<CtlRoute> routes;

  @override
  CtlAppStatus status() =>
      const CtlAppStatus(pid: 1, platform: 'test', initialised: true);

  @override
  Future<CtlOpenResult> open(String target) => throw UnimplementedError();

  @override
  Future<void> lookup(String word) => throw UnimplementedError();

  @override
  Future<void> quit() => throw UnimplementedError();
}

void main() {
  late _FakeHost host;
  late List<_Surface> surfaces;
  late Directory tmp;
  late CtlServer app;
  late HttpClient http;

  setUp(() async {
    host = _FakeHost();
    tmp = await Directory.systemTemp.createTemp('fushi-sub-contract-');
    http = HttpClient();

    const String token = 'contract-token';
    final FushiSyncServer interconnect = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: token,
      subscriptions: host,
    );
    final String credential =
        'Basic ${base64Encode(utf8.encode('peer:$token'))}';

    final AdminRouteTable admin = AdminRouteTable(
      onError: (Object error, StackTrace stack, String method, String path) =>
          error is FormatException
          ? CtlReply(400, <String, Object?>{'error': error.message})
          : Error.throwWithStackTrace(error, stack),
    );
    registerAdminSubscriptions(admin, () => host);

    app = CtlServer(
      handler: _AppHandler(<CtlRoute>[
        for (final FushiOp op in buildSubscriptionOps(
          SubscriptionOpMount.app,
          SubscriptionOpHost(host: () => host),
        ))
          op.route,
      ]),
      stateDir: tmp.path,
    );
    final CtlEndpoint endpoint = await app.start();

    surfaces = <_Surface>[
      _Surface(
        'interconnect',
        (
          String method,
          String sub, {
          Map<String, Object?>? body,
          Map<String, String>? query,
        }) => _shelf(
          interconnect.handleInProcess,
          method,
          '${SubscriptionOps.interconnectRoot}$sub',
          body,
          query,
          authorization: credential,
        ),
        (Map<String, Object?> b) => b['reason'] as String?,
      ),
      _Surface(
        'admin',
        (
          String method,
          String sub, {
          Map<String, Object?>? body,
          Map<String, String>? query,
        }) => _shelf(
          admin.handle,
          method,
          '${SubscriptionOps.adminRoot}$sub',
          body,
          query,
        ),
        (Map<String, Object?> b) => b['reason'] as String?,
      ),
      _Surface('app', (
        String method,
        String sub, {
        Map<String, Object?>? body,
        Map<String, String>? query,
      }) async {
        final HttpClientRequest req = await http.openUrl(
          method,
          Uri.parse(
            'http://127.0.0.1:${endpoint.port}${SubscriptionOps.adminRoot}$sub',
          ).replace(queryParameters: query),
        );
        req.headers.set('authorization', 'Bearer ${endpoint.token}');
        if (body != null) {
          req.headers.contentType = ContentType.json;
          req.write(jsonEncode(body));
        }
        final HttpClientResponse res = await req.close();
        return (
          status: res.statusCode,
          body: _decode(await utf8.decodeStream(res)),
          ignored: res.headers.value(kCtlIgnoredParamsHeader),
        );
      }, (Map<String, Object?> b) => b['error'] as String?),
    ];
  });

  tearDown(() async {
    http.close(force: true);
    await app.stop();
    await tmp.delete(recursive: true);
  });

  const Map<String, Object?> frieren = <String, Object?>{
    'title': 'Frieren',
    'searchQuery': 'Frieren 1080p',
    'mediaKind': 'tv',
    'resourceProvider': 'nyaa:nyaa.si',
    'subscriptionId': 's1',
    'identityJson': '{"providerId":"mal"}',
    'metadataProvider': 'mal',
    'externalId': '52991',
    'startAfterEpisode': 3,
    'subtitlePolicy': 'required',
    'year': 2023,
  };

  /// 在每个宿主上各跑一遍 [body]（每个宿主前清空假门面）。
  Future<void> onEach(Future<void> Function(_Surface s) body) async {
    for (final _Surface s in surfaces) {
      host.rows.clear();
      host.calls.clear();
      await body(s);
    }
  }

  test('新建：参数校验 400、id 校验 400、成功回 {ok, subscription}', () async {
    await onEach((_Surface s) async {
      _Reply r = await s.send(
        'POST',
        '',
        body: <String, Object?>{'title': 'x'},
      );
      expect(r.status, 400, reason: '${s.name} 缺必填');
      expect(s.codeOf(r.body), 'bad_request', reason: s.name);

      r = await s.send(
        'POST',
        '',
        body: <String, Object?>{...frieren, 'mediaKind': 'ova'},
      );
      expect(r.status, 400, reason: '${s.name} mediaKind 只认 movie / tv');

      r = await s.send(
        'POST',
        '',
        body: <String, Object?>{...frieren, 'externalId': null},
      );
      expect(
        r.status,
        400,
        reason: '${s.name} metadataProvider 与 externalId 成对',
      );

      r = await s.send(
        'POST',
        '',
        body: <String, Object?>{...frieren, 'subscriptionId': 'a..b'},
      );
      expect(r.status, 400, reason: '${s.name} 新建入口同样拒 ..');
      expect(host.calls, isEmpty, reason: '${s.name} 校验不过不碰门面');

      r = await s.send('POST', '', body: frieren);
      expect(r.status, 200, reason: s.name);
      expect(r.body['ok'], isTrue, reason: s.name);
      final Map<Object?, Object?> sub = r.body['subscription']! as Map;
      expect(sub['subscriptionId'], 's1', reason: s.name);
      expect(sub['startAfterEpisode'], 3, reason: s.name);
      expect(sub['subtitlePolicy'], 'required', reason: s.name);
      expect(sub['resourceProviderLabel'], 'label:nyaa:nyaa.si');

      r = await s.send(
        'POST',
        '',
        body: <String, Object?>{
          ...frieren,
          'resourceProvider': 'torznab:jackett',
        },
      );
      expect(r.status, 400, reason: s.name);
      expect(s.codeOf(r.body), 'provider_unavailable', reason: s.name);
    });
  });

  test('来源下拉值经 host 的来源面换回 provider id', () async {
    await onEach((_Surface s) async {
      final _Reply r = await s.send(
        'POST',
        '',
        body: <String, Object?>{...frieren, 'resourceProvider': 'bt-site:s1'},
      );
      expect(r.status, 200, reason: s.name);
      expect(host.calls, <String>['create:nyaa:s1'], reason: s.name);
      final _Reply bad = await s.send(
        'POST',
        '',
        body: <String, Object?>{...frieren, 'resourceProvider': 'bt-site:x'},
      );
      expect(bad.status, 400, reason: s.name);
    });
  });

  test('列表：能力位 + 来源下拉 + 行（逐集计数、目标库、来源名，无后端四元组）', () async {
    await onEach((_Surface s) async {
      await s.send('POST', '', body: frieren);
      final _Reply r = await s.send('GET', '');
      expect(r.status, 200, reason: s.name);
      expect(r.body['supported'], isTrue, reason: s.name);
      expect(r.body['providers'], <Object?>['nyaa'], reason: s.name);
      expect(r.body['providerOptions'], hasLength(1), reason: s.name);
      final List<Object?> rows = r.body['subscriptions']! as List<Object?>;
      expect(rows, hasLength(1), reason: s.name);
      final Map<Object?, Object?> row = rows.single! as Map;
      expect(row['itemCounts'], <String, Object?>{'queued': 2});
      expect(row['targetSourceId'], 1, reason: s.name);
      expect(row['resourceProviderLabel'], 'label:nyaa:nyaa.si');
      expect(row.containsKey('fingerprint'), isFalse, reason: s.name);
      expect(row.containsKey('backendKind'), isFalse, reason: s.name);
    });
  });

  test('启停：enabled 缺失 / 非布尔 400 且不碰门面；成功回 ok + 整行；未知 id 404', () async {
    await onEach((_Surface s) async {
      await s.send('POST', '', body: frieren);
      host.calls.clear();
      _Reply r = await s.send(
        'POST',
        '/s1/enable',
        body: const <String, Object?>{},
      );
      expect(r.status, 400, reason: '${s.name} 缺 enabled 不许当成停用');
      r = await s.send(
        'POST',
        '/s1/enable',
        body: const <String, Object?>{'enabled': 'maybe'},
      );
      expect(r.status, 400, reason: s.name);
      expect(host.calls, isEmpty, reason: s.name);

      r = await s.send(
        'POST',
        '/s1/enable',
        body: const <String, Object?>{'enabled': false},
      );
      expect(r.status, 200, reason: s.name);
      expect(r.body['ok'], isTrue, reason: s.name);
      expect(r.body['subscriptionId'], 's1', reason: s.name);
      expect(r.body['enabled'], isFalse, reason: s.name);

      r = await s.send(
        'POST',
        '/nope/enable',
        body: const <String, Object?>{'enabled': true},
      );
      expect(r.status, 404, reason: s.name);
      expect(s.codeOf(r.body), 'not_found', reason: s.name);
    });
  });

  test('路径里的订阅 id 带 .. → 400，不碰门面', () async {
    await onEach((_Surface s) async {
      for (final (String method, String sub) in <(String, String)>[
        ('POST', '/a..b/check'),
        ('DELETE', '/a..b'),
        ('POST', '/a%2Fb/check'),
      ]) {
        final _Reply r = await s.send(
          method,
          sub,
          body: method == 'POST' ? const <String, Object?>{} : null,
          // 删除先过表态门（app 控制通道上每个调用方都要），这里只看 id 判据。
          query: method == 'DELETE'
              ? const <String, String>{'confirm': 'true'}
              : null,
        );
        expect(r.status, 400, reason: '${s.name} $method $sub');
      }
      expect(host.calls, isEmpty, reason: s.name);
    });
  });

  test('检查 / 全部检查回 {ok}；删除回 {ok, subscriptionId}；人手检查不要表态', () async {
    await onEach((_Surface s) async {
      await s.send('POST', '', body: frieren);
      host.calls.clear();
      _Reply r = await s.send('POST', '/s1/check');
      expect((r.status, r.body['ok']), (200, true), reason: s.name);
      r = await s.send('POST', '/check');
      expect((r.status, r.body['ok']), (200, true), reason: s.name);
      const Map<String, String> confirmed = <String, String>{'confirm': 'true'};
      r = await s.send('DELETE', '/s1', query: confirmed);
      expect(r.status, 200, reason: s.name);
      expect(r.body, <String, Object?>{'ok': true, 'subscriptionId': 's1'});
      r = await s.send('DELETE', '/s1', query: confirmed);
      expect(r.status, 404, reason: s.name);
      expect(host.calls, <String>[
        'check:s1',
        'check:*',
        'delete:s1',
        'delete:s1',
      ], reason: s.name);
    });
  });

  test('删除的表态：app 控制通道上每个调用方都要 confirm，admin / 互联的人手调用不要', () async {
    await onEach((_Surface s) async {
      await s.send('POST', '', body: frieren);
      final _Reply r = await s.send('DELETE', '/s1');
      if (s.name == 'app') {
        expect(r.status, isNot(200), reason: '直连脚本没有确认界面，删除要显式 confirm');
        expect(host.rows, contains('s1'));
      } else {
        expect(r.status, 200, reason: s.name);
        expect(host.rows, isNot(contains('s1')));
      }
    });
  });

  test('HTTP 多带的未声明字段：三个面都告警不拒绝（仍 200，回包头列出被忽略的键）', () async {
    await onEach((_Surface s) async {
      final _Reply r = await s.send(
        'POST',
        '',
        body: <String, Object?>{...frieren, 'extraFutureField': 1},
      );
      expect(r.status, 200, reason: '${s.name} ${r.body}');
      expect(r.ignored, 'extraFutureField', reason: s.name);
      expect(host.rows, contains('s1'), reason: s.name);
    });
  });

  test('身份来源不设枚举：发现页的 anilist / bangumi 身份照常建订阅', () async {
    await onEach((_Surface s) async {
      for (final String provider in <String>['anilist', 'bangumi']) {
        final _Reply r = await s.send(
          'POST',
          '',
          body: <String, Object?>{
            ...frieren,
            'metadataProvider': provider,
            'externalId': '154587',
          },
        );
        expect(r.status, 200, reason: '${s.name} $provider ${r.body}');
      }
    });
  });

  test('真实客户端的序列化（HostSubscriptionCreateRequest.toJson）三个面都收', () async {
    // 互联客户端（app `InterconnectSubscriptionClient.create`）发的就是这个类型的 toJson：
    // 客户端的序列化、host 的解析与操作声明是同一份，不会再各写一份后分叉。
    const HostSubscriptionCreateRequest request = HostSubscriptionCreateRequest(
      subscriptionId: 'anilist-154587',
      title: 'Frieren',
      searchQuery: 'Frieren',
      mediaKind: 'tv',
      mode: 'ongoing',
      resourceProvider: 'nyaa:nyaa.si',
      identityJson: '{"providerId":"anilist"}',
      metadataProvider: 'anilist',
      externalId: '154587',
      discoveryCategory: 'anime',
      year: 2023,
      season: 1,
      coverUrl: 'https://img.example/c.jpg',
      filterJson: '{"resolution":["1080p"]}',
      startAfterEpisode: 2,
      subtitlePolicy: 'required',
    );
    expect(
      HostSubscriptionCreateRequest.fromJson(request.toJson()).toJson(),
      request.toJson(),
      reason: 'toJson 与 fromJson 互逆',
    );
    await onEach((_Surface s) async {
      final _Reply r = await s.send('POST', '', body: request.toJson());
      expect(r.status, 200, reason: '${s.name} ${r.body}');
      final Map<Object?, Object?> sub = r.body['subscription']! as Map;
      expect(sub['subscriptionId'], 'anilist-154587', reason: s.name);
      expect(sub['startAfterEpisode'], 2, reason: s.name);
    });
  });

  test('互联面只挂内容身份层面的操作：编辑 / 逐集历史 / 单条读取不在上面', () async {
    final _Surface interconnect = surfaces.first;
    await interconnect.send('POST', '', body: frieren);
    expect((await interconnect.send('GET', '/s1')).status, 405);
    expect(
      (await interconnect.send(
        'PUT',
        '/s1',
        body: const <String, Object?>{'searchQuery': 'x'},
      )).status,
      405,
    );
    expect((await interconnect.send('GET', '/s1/items')).status, 404);
    for (final _Surface owner in surfaces.skip(1)) {
      final _Reply r = await owner.send('GET', '/s1');
      expect(r.status, 200, reason: owner.name);
      expect(r.body['subscriptionId'], 's1', reason: owner.name);
      expect(
        (await owner.send('GET', '/s1/items')).body['items'],
        isEmpty,
        reason: owner.name,
      );
    }
  });

  test('编辑：只改给出的列；目标库要过 host 判据；什么都不给 400', () async {
    for (final _Surface s in surfaces.skip(1)) {
      host.rows.clear();
      await s.send('POST', '', body: frieren);
      _Reply r = await s.send(
        'PUT',
        '/s1',
        body: const <String, Object?>{
          'searchQuery': 'sousou',
          'releaseGroups': <String>['Erai'],
        },
      );
      expect(r.status, 200, reason: s.name);
      expect(r.body['ok'], isTrue, reason: s.name);
      expect(r.body['searchQuery'], 'sousou', reason: s.name);
      expect(r.body['subtitlePolicy'], 'required', reason: s.name);
      expect(
        jsonDecode(r.body['filterJson']! as String),
        containsPair('releaseGroup', 'Erai'),
        reason: s.name,
      );
      r = await s.send(
        'PUT',
        '/s1',
        body: const <String, Object?>{'source': 9},
      );
      expect(r.status, 400, reason: s.name);
      r = await s.send('PUT', '/s1', body: const <String, Object?>{});
      expect(r.status, 400, reason: s.name);
    }
  });

  group('撤销（同一份 engine 撤销，app 与服务端操作目录都用它）', () {
    late OpCatalog catalog;
    late OpInvoker invoker;

    setUp(() async {
      catalog = OpCatalog(
        buildSubscriptionOps(
          SubscriptionOpMount.server,
          SubscriptionOpHost(host: () => host),
        ),
      );
      invoker = OpInvoker(catalog);
      await host.create(HostSubscriptionCreateRequest.fromJson(frieren));
    });

    Future<OpUndoRecord> run(String id, Map<String, Object?> args) async {
      final OpInvocation inv = await invoker.invoke(
        id,
        args,
        caller: OpCaller.model,
        captureUndo: true,
      );
      final Map<String, Object?> payload = inv.undo!.payload;
      expect(jsonDecode(jsonEncode(payload)), payload);
      return inv.undo!;
    }

    Future<OpUndoStatus> revert(String id, OpUndoRecord r) async =>
        (await catalog[id]!.undo!.revert(
          (jsonDecode(jsonEncode(r.storagePayload)) as Map)
              .cast<String, Object?>(),
        )).status;

    test('启停 → 撤销恢复；被手动改过 → superseded', () async {
      OpUndoRecord r = await run(
        'server.subscription.enable',
        <String, Object?>{'id': 's1', 'enabled': false},
      );
      expect(host.rows['s1']!.enabled, isFalse);
      expect(await revert('server.subscription.enable', r), OpUndoStatus.done);
      expect(host.rows['s1']!.enabled, isTrue);

      r = await run('server.subscription.enable', <String, Object?>{
        'id': 's1',
        'enabled': false,
      });
      await host.setEnabled('s1', true);
      expect(
        await revert('server.subscription.enable', r),
        OpUndoStatus.superseded,
      );
    });

    test('编辑 → 撤销只写回改过的列；之后又被改过 → superseded', () async {
      final VideoDownloadSubscriptionRow before = host.rows['s1']!;
      OpUndoRecord r = await run('server.subscription.edit', <String, Object?>{
        'id': 's1',
        'searchQuery': 'sousou',
        'releaseGroups': <String>['Erai'],
      });
      expect(host.rows['s1']!.searchQuery, 'sousou');
      expect(await revert('server.subscription.edit', r), OpUndoStatus.done);
      expect(host.rows['s1']!.searchQuery, before.searchQuery);
      expect(host.rows['s1']!.filterJson, before.filterJson);
      expect(host.rows['s1']!.subtitlePolicy, before.subtitlePolicy);

      r = await run('server.subscription.edit', <String, Object?>{
        'id': 's1',
        'searchQuery': 'a',
      });
      await host.update(
        's1',
        VideoDownloadSubscriptionRuleEdit(
          searchQuery: const Value<String>('b'),
        ),
      );
      expect(
        await revert('server.subscription.edit', r),
        OpUndoStatus.superseded,
      );
      expect(host.rows['s1']!.searchQuery, 'b');
    });

    test('撤销字幕组不影响之后修改的分辨率与独立规则', () async {
      const String edit = 'server.subscription.edit';
      await host.update(
        's1',
        VideoDownloadSubscriptionRuleEdit(
          filterJson: const Value<String>('{"resolution":["1080p"]}'),
        ),
      );
      final OpUndoRecord record = await run(edit, <String, Object?>{
        'id': 's1',
        'releaseGroups': <String>['Erai'],
      });
      expect(
        jsonDecode(host.rows['s1']!.filterJson),
        containsPair('resolution', <String>['1080p']),
      );
      await host.update(
        's1',
        VideoDownloadSubscriptionRuleEdit(
          filterJson: const Value<String>(
            '{"releaseGroup":"Erai","resolution":"720p","strict":true}',
          ),
        ),
      );
      expect(await revert(edit, record), OpUndoStatus.done);
      expect(jsonDecode(host.rows['s1']!.filterJson), <String, Object?>{
        'resolution': '720p',
        'strict': true,
      });
    });

    test('撤销拒绝凭据越权写非编辑字段，也不删掉改过规则的同名订阅', () async {
      const String edit = 'server.subscription.edit';
      // 伪造的落盘凭据：声称拥有非编辑字段 enabled。
      const Map<String, Object?> invalid = <String, Object?>{
        'id': 's1',
        'columns': <String>['enabled'],
        'old': <String, Object?>{'enabled': false},
        'new': <String, Object?>{'enabled': true},
      };
      expect(
        (await catalog[edit]!.undo!.revert(invalid)).status,
        OpUndoStatus.superseded,
      );
      expect(host.rows['s1']!.enabled, isTrue);
      const String create = 'server.subscription.create';
      await expectLater(run(create, frieren), throwsA(isA<CtlFailure>()));
      final OpUndoRecord record = await run(create, <String, Object?>{
        ...frieren,
        'subscriptionId': 's2',
      });
      await host.setEnabled('s2', false);
      expect(await revert(create, record), OpUndoStatus.superseded);
      expect(host.rows['s2']!.enabled, isFalse);
    });

    test('启停的旧格式撤销载荷（app 迁移前 snapshotUndo 写的 {params: {id}}）照样能撤销', () async {
      await host.setEnabled('s1', false);
      // 迁移前 app `downloads.subscription.set-enabled` 存进 ai_agent_actions 的载荷形状。
      final Map<String, Object?> legacy = <String, Object?>{
        'params': <String, Object?>{'id': 's1'},
        'old': true,
        'new': false,
      };
      final OpCatalog app = OpCatalog(
        buildSubscriptionOps(
          SubscriptionOpMount.app,
          SubscriptionOpHost(host: () => host),
        ),
      );
      expect(
        (await app['downloads.subscription.set-enabled']!.undo!.revert(
          legacy,
        )).status,
        OpUndoStatus.done,
      );
      expect(host.rows['s1']!.enabled, isTrue);
    });

    test('新建 → 撤销删掉；已被删 → superseded', () async {
      final OpUndoRecord r = await run(
        'server.subscription.create',
        <String, Object?>{...frieren, 'subscriptionId': 's2'},
      );
      expect(host.rows, contains('s2'));
      expect(await revert('server.subscription.create', r), OpUndoStatus.done);
      expect(host.rows, isNot(contains('s2')));
      expect(
        await revert('server.subscription.create', r),
        OpUndoStatus.superseded,
      );
    });

    test('不可逆操作：模型没表态就拒绝，门面不动', () async {
      await expectLater(
        invoker.invoke('server.subscription.delete', <String, Object?>{
          'id': 's1',
        }, caller: OpCaller.model),
        throwsA(isA<CtlFailure>()),
      );
      expect(host.rows, contains('s1'));
    });
  });

  test('三个面声明的参数表同一份（参数对象相同）', () {
    String suffix(SubscriptionOpMount mount, OpSpec spec) =>
        spec.pattern.substring(mount.root.length);
    for (final SubscriptionOpMount mount in <SubscriptionOpMount>[
      SubscriptionOpMount.server,
      SubscriptionOpMount.interconnect,
    ]) {
      for (final SubscriptionOpKind kind in mount.kinds) {
        final OpSpec a = SubscriptionOpMount.app[kind]!;
        final OpSpec other = mount[kind]!;
        expect(other.method, a.method, reason: '${mount.surface} $kind');
        expect(other.risk, a.risk, reason: '${mount.surface} $kind');
        expect(other.summary, a.summary, reason: '${mount.surface} $kind');
        expect(
          suffix(mount, other),
          suffix(SubscriptionOpMount.app, a),
          reason: '${mount.surface} $kind',
        );
        expect(other.params.length, a.params.length);
        for (int k = 0; k < a.params.length; k++) {
          expect(identical(other.params[k], a.params[k]), isTrue);
        }
      }
    }
    expect(
      SubscriptionOpMount.app.kinds.toSet(),
      SubscriptionOpMount.server.kinds.toSet(),
    );
  });
}
