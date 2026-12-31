import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/sync/ai_relay_routes.dart'
    show kInterconnectAiRelayEnabledPref;
import 'package:fushi_engine/sync/host_jobs/host_job.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_host_proxy.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_ai_endpoints.dart';
import 'package:fushi_server/src/server_ai_route.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/server_subtitle_providers.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';
import 'support/poll_until.dart';

/// 服务端的「外部 AI 操作时，用到 AI 的部分由谁做」：整个 host + admin 真起来，AI 提供商是本机
/// 一个只计数的 HTTP 服务。拿口令来的（命令行、外部 AI）受约束，登录会话与互联设备不受。
void main() {
  const String kToken = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
  late Directory tmp;
  late FushiDatabase db;
  late ServerPrefs prefs;
  late HeadlessHost host;
  late AdminServer admin;
  late AdminApi api;
  late HttpServer provider;
  late HttpClient http;
  late _FakeSubtitleProvider subtitles;
  late String hostToken;

  /// 提供商收到的请求数。
  late int asked;

  Future<void> boot({bool ai = true}) async {
    final ServerConfig config =
        ServerConfig.defaults(dataDir: p.join(tmp.path, 'data')).copyWith(
          port: 0,
          bind: '127.0.0.1',
          tls: false,
          adminToken: kToken,
          adminBind: '127.0.0.1',
          adminPort: 0,
          ai: ai
              ? ServerAiConfig(
                  preset: kAiCustomPresetId,
                  baseUrl: 'http://127.0.0.1:${provider.port}/v1',
                  model: 'm',
                  apiKey: 'k',
                  allowInsecureHttp: true,
                  webKnowledge: false,
                  agentForPeers: true,
                )
              : null,
        );
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    hostToken = identity.hostToken;
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
      subtitleRegistryFactory: () =>
          VideoSubtitleRegistry(<VideoSubtitleProvider>[subtitles]),
    );
    await host.start();
    final AdminContext ctx = AdminContext(
      config: config,
      configFile: File(p.join(tmp.path, 'fushi_server.yaml')),
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
      db: db,
      identity: identity,
      host: host,
      startedAt: DateTime.now(),
      environment: const <String, String>{},
    );
    api = AdminApi(ctx);
    host.adminInvoke = api.invoke;
    admin = AdminServer(ctx: ctx, token: kToken, api: api);
    await admin.start();
  }

  setUp(() async {
    asked = 0;
    tmp = await Directory.systemTemp.createTemp('fushi_server_ai_route_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = await ServerPrefs.open(db);
    await prefs.setPref(kSubtitleReferenceSyncEnabledPref, false);
    subtitles = _FakeSubtitleProvider();
    provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    provider.listen((HttpRequest request) async {
      asked++;
      await request.drain<void>();
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(<String, Object?>{
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content': '{"order":[2,1]}',
              },
            },
          ],
          'usage': <String, Object?>{
            'prompt_tokens': 1,
            'completion_tokens': 1,
          },
        }),
      );
      await request.response.close();
    });
    http = HttpClient();
  });

  tearDown(() async {
    http.close(force: true);
    await admin.stop();
    await host.stop();
    await provider.close(force: true);
    await db.close();
    await tmp.delete(recursive: true);
  });

  /// [as]：admin 口令（外部 AI / 命令行）、WebUI 会话、互联设备。
  Future<({int status, Map<String, Object?> json})> send(
    String method,
    String path, {
    Object? body,
    _As as = _As.token,
    String? cookie,
  }) async {
    final HttpClientRequest req = await http.openUrl(
      method,
      Uri.parse(
        as == _As.device
            ? 'http://127.0.0.1:${host.port}'
                  '${path.replaceFirst(kAdminHostProxyRoot, '/api')}'
            : 'http://127.0.0.1:${admin.port}$path',
      ),
    );
    req.followRedirects = false;
    switch (as) {
      case _As.token:
        req.headers.set('authorization', 'Bearer $kToken');
      case _As.webUi:
        req.headers.set('cookie', cookie!);
      case _As.device:
        req.headers.set(
          'authorization',
          'Basic ${base64Encode(utf8.encode('fushi:$hostToken'))}',
        );
    }
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final HttpClientResponse res = await req.close();
    final String text = await utf8.decodeStream(res);
    Object? decoded;
    try {
      decoded = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      decoded = <String, Object?>{'text': text};
    }
    return (
      status: res.statusCode,
      json: decoded is Map
          ? decoded.cast<String, Object?>()
          : const <String, Object?>{},
    );
  }

  Future<String> login() async {
    final HttpClientRequest req = await http.postUrl(
      Uri.parse('http://127.0.0.1:${admin.port}/login'),
    );
    req.followRedirects = false;
    req.write('token=${Uri.encodeQueryComponent(kToken)}');
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    return res.headers.value(HttpHeaders.setCookieHeader)!.split(';').first;
  }

  /// 一集已刮削、缺字幕的视频；返回补字幕的 admin 路径。
  Future<String> addVideo(String name) async {
    final File video = File(p.join(tmp.path, 'videos', '$name.mkv'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(4096, 0));
    final String uid = 'video-$name';
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: name,
        videoPath: rootRegistry.toStored(video.path),
      ),
    );
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: Value<String?>(uid),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    await db.replaceVideoMetadataProviderIdentities(
      workId: workId,
      identities: <VideoMetadataProviderIdentitiesCompanion>[
        VideoMetadataProviderIdentitiesCompanion.insert(
          identityKey: 'work:$workId:anilist',
          workId: Value<int?>(workId),
          provider: 'anilist',
          externalId: '154587',
          isPrimary: const Value<bool>(true),
          updatedAt: 1,
        ),
      ],
    );
    return '$kAdminHostProxyRoot/library/videos/$uid/subtitle/backfill';
  }

  String? stored() => prefs.prefOrNull<String>(kServerAiAgentRoutesPref);

  Matcher refused(String code) =>
      isA<({int status, Map<String, Object?> json})>()
          .having((r) => r.status, 'status', 422)
          .having((r) => r.json['reason'], 'reason', code)
          .having(
            (r) => r.json['details'],
            'details',
            isA<Map<Object?, Object?>>(),
          );

  group('补字幕（顺带用 AI）', () {
    test('没决定：不执行、不发请求，给出功能与怎样重发', () async {
      await boot();
      final r = await send('POST', await addVideo('Show - 03'));
      expect(r, refused(kAiRouteRequiredCode));
      final Map<Object?, Object?> details = r.json['details']! as Map;
      final Map<Object?, Object?> feature =
          (details['features']! as List<Object?>).single! as Map;
      expect(feature['feature'], 'videoSearch');
      expect(feature['agentPath'], isEmpty);
      expect(feature['agentUnavailable'], isNotNull);
      expect(details['retryWith'], isNotNull);
      expect((asked, subtitles.requests.length), (0, 0));
      // 绕着写的路径也是同一条接口。
      expect(
        await send(
          'POST',
          '$kAdminHostProxyRoot/x/%2E%2E/library/videos/video-Show%20-%2003/subtitle/backfill',
        ),
        refused(kAiRouteRequiredCode),
      );
    });

    test('选外部 AI：先跑规则装上字幕，要问的放进 aiPending，请求数为 0', () async {
      await boot();
      final r = await send(
        'POST',
        await addVideo('Show - 03'),
        body: <String, Object?>{'aiRoute': 'agent'},
      );
      expect(r.status, 200, reason: '${r.json}');
      expect(r.json['installed'], isTrue);
      final Map<Object?, Object?> pending =
          (r.json['aiPending']! as List<Object?>).single! as Map;
      expect(pending['feature'], 'videoSearch');
      expect(pending['writeBack'], isEmpty, reason: '服务端没有这个写回操作');
      expect(pending['note'], contains('服务端没有逐条挑选字幕的操作'));
      expect((pending['input']! as Map)['subject'], <String, Object?>{
        'bookUid': 'video-Show - 03',
      });
      expect(asked, 0);
      expect(stored(), isNull, reason: '没给范围 = 只管这一次');
    });

    test('选 API：正常发请求；三种范围的记忆', () async {
      await boot();
      final String first = await addVideo('Show - 03');
      Future<({int status, Map<String, Object?> json})> choose(
        String path,
        String? scope,
      ) => send(
        'POST',
        path,
        body: <String, Object?>{'aiRoute': 'api', 'aiRouteScope': ?scope},
      );
      expect((await choose(first, 'once')).status, 200);
      expect(asked, 1);
      final String second = await addVideo('Show - 04');
      expect(await send('POST', second), refused(kAiRouteRequiredCode));
      expect(asked, 1);

      expect((await choose(second, 'feature')).status, 200);
      expect(asked, 2);
      expect(jsonDecode(stored()!), <String, Object?>{'videoSearch': 'api'});
      expect((await send('POST', await addVideo('Show - 05'))).status, 200);
      expect(asked, 3);
      // 别的功能还没决定。
      const String sessions = '$kAdminHostProxyRoot/assistant/sessions';
      expect(
        await send(
          'POST',
          sessions,
          body: <String, Object?>{'feature': 'agent'},
        ),
        refused(kAiRouteRequiredCode),
      );

      expect((await choose(await addVideo('Show - 06'), 'all')).status, 200);
      expect(jsonDecode(stored()!), <String, Object?>{
        '_default': 'api',
        'videoSearch': 'api',
      });
      expect(
        (await send(
          'POST',
          sessions,
          body: <String, Object?>{'feature': 'agent'},
        )).status,
        200,
      );

      // 每次选择都进操作记录；记住的带撤销凭据。
      final List<AiAgentActionRow> log = await db
          .select(db.aiAgentActions)
          .get();
      expect(log, hasLength(3));
      expect(log.map((AiAgentActionRow a) => a.opId).toSet(), <String>{
        ServerAiRouteOps.set.id,
      });
      expect(log.map((AiAgentActionRow a) => a.undoPayloadJson == null), <bool>[
        true,
        false,
        false,
      ]);
    });

    test('登录会话与互联设备不受约束：不问，照旧发请求', () async {
      await boot();
      await prefs.setPref(kServerAiAgentRoutesPref, '{"_default":"agent"}');
      final String cookie = await login();
      final web = await send(
        'POST',
        await addVideo('Show - 03'),
        as: _As.webUi,
        cookie: cookie,
      );
      expect((web.status, asked), (200, 1), reason: '${web.json}');
      expect(web.json, isNot(contains('aiPending')));
      final device = await send(
        'POST',
        await addVideo('Show - 04'),
        as: _As.device,
      );
      expect((device.status, asked), (200, 2), reason: '${device.json}');
    });

    test('没配 AI 的服务端从来不问：已有脚本照旧', () async {
      await boot(ai: false);
      final r = await send('POST', await addVideo('Show - 03'));
      expect((r.status, asked), (200, 0), reason: '${r.json}');
      expect(r.json['installed'], isTrue);
    });
  });

  group('视频字幕任务', () {
    Map<String, Object?> job({bool proofread = true}) => <String, Object?>{
      'kind': 'video_subtitle',
      'params': <String, Object?>{'input': 'a.mkv', 'proofread': proofread},
    };
    const String jobs = '$kAdminHostProxyRoot/jobs';

    test('提交时就问，不等上传完；不校对的不问', () async {
      await boot();
      expect(
        await send('POST', jobs, body: job()),
        refused(kAiRouteRequiredCode),
      );
      expect(host.jobs!.list(), isEmpty);
      expect(
        (await send('POST', jobs, body: job(proofread: false))).status,
        200,
      );
      expect(asked, 0);
    });

    test('选外部 AI：任务照建，提交、启动、查询都带 aiPending；启动不再问', () async {
      await boot();
      final created = await send(
        'POST',
        jobs,
        body: <String, Object?>{...job(), 'aiRoute': 'agent'},
      );
      expect(created.status, 200, reason: '${created.json}');
      expect(created.json['aiPending'], hasLength(1));
      final String id = created.json['jobId']! as String;
      expect(
        host.jobs!.get(id).params,
        isNot(contains('aiRoute')),
        reason: '选择不混进任务参数',
      );
      final started = await send('POST', '$jobs/$id/start');
      expect(started.status, 200, reason: '${started.json}');
      expect(started.json['aiPending'], hasLength(1));
      await pollUntil(() => host.jobs!.get(id).isTerminal, reason: '假视频很快失败');
      await host.jobs!.whenIdle();
      expect((await send('GET', '$jobs/$id')).json['aiPending'], hasLength(1));
      expect(asked, 0);
    });

    test('提交时选 API、启动时改成外部 AI：以启动时的为准', () async {
      await boot();
      final made = await send(
        'POST',
        jobs,
        body: <String, Object?>{...job(), 'aiRoute': 'api'},
      );
      expect(made.status, 200, reason: '${made.json}');
      expect(made.json['aiPending'], isNull);
      final String id = made.json['jobId']! as String;
      final started = await send(
        'POST',
        '$jobs/$id/start',
        body: <String, Object?>{'aiRoute': 'agent'},
      );
      expect(started.status, 200, reason: '${started.json}');
      expect(started.json['aiPending'], hasLength(1));
      await host.jobs!.whenIdle();
      expect((await send('GET', '$jobs/$id')).json['aiPending'], hasLength(1));
      expect(asked, 0);
    });

    test('配对设备建的任务由外部 AI 启动：照样要选', () async {
      await boot();
      final made = await send('POST', jobs, body: job(), as: _As.device);
      expect(made.status, 200, reason: '${made.json}');
      final String id = made.json['jobId']! as String;
      expect(
        await send('POST', '$jobs/$id/start'),
        refused(kAiRouteRequiredCode),
      );
      expect(host.jobs!.get(id).state, HostJobState.pending);
    });
  });

  group('以 AI 为主要工作的入口', () {
    const String sessions = '$kAdminHostProxyRoot/assistant/sessions';

    test('助手会话：没决定要问，选外部 AI 拒绝并说明；请求数为 0', () async {
      await boot();
      for (final String feature in <String>['agent', 'videoAcquire']) {
        final Map<String, Object?> body = <String, Object?>{'feature': feature};
        expect(
          await send('POST', sessions, body: body),
          refused(kAiRouteRequiredCode),
        );
        expect(
          await send(
            'POST',
            sessions,
            body: <String, Object?>{...body, 'aiRoute': 'agent'},
          ),
          refused(kAiRouteAgentCode),
        );
      }
      expect(asked, 0);
    });

    test('选 API 开的会话：后面的对话不再问，真的发请求', () async {
      await boot();
      final open = await send(
        'POST',
        sessions,
        body: <String, Object?>{'feature': 'agent', 'aiRoute': 'api'},
      );
      expect(open.status, 200, reason: '${open.json}');
      final act = await send(
        'POST',
        '$sessions/${open.json['id']}/actions',
        body: <String, Object?>{'type': 'text', 'text': 'hi'},
      );
      expect(act.status, 200, reason: '${act.json}');
      await pollUntil(() => asked > 0, reason: '助手向提供商发了请求');
    });

    test('配对设备开的会话：设备照旧，外部 AI 往里说话要先选', () async {
      await boot();
      final open = await send(
        'POST',
        sessions,
        body: <String, Object?>{'feature': 'agent'},
        as: _As.device,
      );
      expect(open.status, 200, reason: '${open.json}');
      final String act = '$sessions/${open.json['id']}/actions';
      const Map<String, Object?> text = <String, Object?>{
        'type': 'text',
        'text': 'hi',
      };
      expect(
        await send('POST', act, body: text),
        refused(kAiRouteRequiredCode),
      );
      expect(asked, 0);
      expect((await send('POST', act, body: text, as: _As.device)).status, 200);
      await pollUntil(() => asked > 0, reason: '设备自己的会话不受约束');
    });

    test('代发 AI 请求', () async {
      await boot();
      await prefs.setPref(kInterconnectAiRelayEnabledPref, true);
      const String relay = '$kAdminHostProxyRoot/ai/relay/chat';
      final Map<String, Object?> body = <String, Object?>{
        'mode': 'complete',
        'provider': kServerAiProviderId,
        'messages': <Object?>[
          <String, Object?>{'role': 'user', 'content': 'hi'},
        ],
      };
      expect(
        await send('POST', relay, body: body),
        refused(kAiRouteRequiredCode),
      );
      expect(
        await send(
          'POST',
          relay,
          body: <String, Object?>{...body, 'aiRoute': 'agent'},
        ),
        refused(kAiRouteAgentCode),
      );
      expect(asked, 0);
      final ok = await send(
        'POST',
        relay,
        body: <String, Object?>{...body, 'aiRoute': 'api'},
      );
      expect((ok.status, asked), (200, 1), reason: '${ok.json}');
    });
  });

  group('代调的接口走到没声明的 AI 功能', () {
    const String sessions = '$kAdminHostProxyRoot/assistant/sessions';

    Future<({int status, Map<String, Object?> json})> through(
      AdminHostAiGate gate,
      String method,
      String path,
      Map<String, Object?> body,
      Future<Map<String, Object?>> Function() host,
    ) async {
      final shelf.Response response = await gate.handle(
        shelf.Request(
          method,
          Uri.parse('http://127.0.0.1$path'),
          body: method == 'GET' ? null : jsonEncode(body),
        ),
        admin: path,
        origin: CtlCallOrigin.cli,
        forward: (shelf.Request _) async =>
            shelf.Response.ok(jsonEncode(await host())),
      );
      return (
        status: response.statusCode,
        json: (jsonDecode(await response.readAsString()) as Map)
            .cast<String, Object?>(),
      );
    }

    void leak() {
      try {
        AiCallContext.current!.refuseUndeclared('mangaOcr');
      } on Object catch (_) {
        // 「AI 没给答案就退回规则」。
      }
    }

    test('当场走到的：专用错误码，带接口的结果；后台走到的：查状态时报出来', () async {
      await boot();
      final AdminHostAiGate gate = AdminHostAiGate(
        route: ServerAiRoute(
          prefs: prefs,
          db: db,
          provider: () => AiProviderConfig(
            id: 'p',
            presetId: kAiCustomPresetId,
            name: 'p',
            baseUrl: Uri.parse('https://example.invalid/v1'),
            apiKey: 'k',
            model: 'm',
          ),
        ),
        jobs: () => null,
      );
      const Map<String, Object?> open = <String, Object?>{
        'feature': 'agent',
        'aiRoute': 'api',
      };
      final failed = await through(gate, 'POST', sessions, open, () async {
        leak();
        return <String, Object?>{'id': 's1'};
      });
      expect(failed.status, 500);
      expect(failed.json['reason'], kAiRouteUndeclaredCode);
      expect(
        failed.json['details'],
        allOf(
          containsPair('feature', 'mangaOcr'),
          containsPair('retry', false),
          containsPair('result', <String, Object?>{'id': 's1'}),
        ),
      );

      final Completer<void> later = Completer<void>();
      late Future<void> background;
      final opened = await through(gate, 'POST', sessions, open, () async {
        background = later.future.then((_) => leak());
        return <String, Object?>{'id': 's2'};
      });
      expect(opened.status, 200, reason: '${opened.json}');
      Future<Map<String, Object?>> read() async => (await through(
        gate,
        'GET',
        '$sessions/s2',
        const <String, Object?>{},
        () async => <String, Object?>{'id': 's2'},
      )).json;
      expect(await read(), isNot(contains('aiRouteError')));
      later.complete();
      await background;
      expect(
        ((await read())['aiRouteError']! as Map)['details'],
        containsPair('feature', 'mangaOcr'),
      );
    });
  });

  group('读、设、清', () {
    test('admin 端点：同一份决定，未知功能拒绝；清掉后重新询问', () async {
      await boot();
      final set = await send(
        'PUT',
        AiRouteOps.root,
        body: <String, Object?>{'feature': 'videoSearch', 'route': 'agent'},
      );
      expect(set.status, 200, reason: '${set.json}');
      expect(set.json['all'], isNull);
      final List<Object?> rows = set.json['features']! as List<Object?>;
      expect(rows, hasLength(AiFeature.values.length));
      expect(
        rows.cast<Map<Object?, Object?>>().singleWhere(
          (Map<Object?, Object?> f) => f['feature'] == 'videoSearch',
        ),
        containsPair('route', 'agent'),
      );
      expect((await send('GET', AiRouteOps.root)).json, set.json);
      expect(
        (await send(
          'PUT',
          AiRouteOps.root,
          body: <String, Object?>{'feature': 'nope', 'route': 'api'},
        )).status,
        400,
      );
      expect((await send('POST', '${AiRouteOps.root}/clear')).status, 200);
      expect(
        await send('POST', await addVideo('Show - 03')),
        refused(kAiRouteRequiredCode),
      );
    });

    test('经操作目录改的能撤销', () async {
      await boot();
      final OpInvoker invoker = OpInvoker(OpCatalog(api.aiRoute.ops()));
      final OpInvocation done = await invoker.invoke(
        ServerAiRouteOps.set.id,
        <String, Object?>{'route': 'api'},
        caller: OpCaller.user,
        captureUndo: true,
      );
      expect(stored(), '{"_default":"api"}');
      final OpUndoOutcome undone = await invoker
          .catalog[ServerAiRouteOps.set.id]!
          .undo!
          .revert(done.undo!.storagePayload);
      expect(undone.status, OpUndoStatus.done);
      expect(stored(), isEmpty);
    });
  });

  group('ctl', () {
    Future<({int code, String out, String err})> ctl(
      List<String> args, {
      bool direct = false,
      List<String>? answers,
    }) async {
      final AdminClient client = direct
          ? AdminClient.forInterconnect(
              url: 'http://127.0.0.1:${host.port}',
              password: hostToken,
            )
          : AdminClient(
              baseUri: Uri.parse('http://127.0.0.1:${admin.port}'),
              token: kToken,
            );
      final StringBuffer out = StringBuffer(), err = StringBuffer();
      final ArgResults command = buildCtlParser().parse(args);
      final int code = await runCtlAction(
        client,
        command,
        out: out,
        err: err,
        interactive: answers != null,
        readLine: () async => answers!.isEmpty ? null : answers.removeAt(0),
      );
      client.close();
      return (code: code, out: '$out', err: '$err');
    }

    test('没决定：退出码 12，--json 带 code 与 details，文案给出两种做法', () async {
      await boot();
      await addVideo('Show03');
      const List<String> args = <String>[
        'videos',
        'subtitle',
        'backfill',
        'video-Show03',
      ];
      final plain = await ctl(args);
      expect(plain.code, kExitChoiceRequired);
      expect(plain.err, contains('--ai-route api|agent'));
      expect(plain.err, contains('videoSearch'));
      final json = await ctl(<String>[...args, '--json']);
      expect(json.code, kExitChoiceRequired);
      final Map<Object?, Object?> body = jsonDecode(json.out) as Map;
      expect(body['ok'], isFalse);
      expect(body['code'], kAiRouteRequiredCode);
      expect((body['details']! as Map)['features'], hasLength(1));
      expect(asked, 0);

      // 脚本一次性选定，之后不再问。
      expect((await ctl(<String>['ai', 'route-set', 'api'])).code, kExitOk);
      expect((await ctl(args)).code, kExitOk);
      expect(asked, 1);
      final ls = await ctl(<String>['ai']);
      expect(ls.out, contains('videoSearch'));
      expect((await ctl(<String>['ai', 'route-clear'])).code, kExitOk);
      expect(stored(), isEmpty);
    });

    test('终端里当场问：答案带着重发并记住', () async {
      await boot();
      await addVideo('Show03');
      final r = await ctl(
        <String>['videos', 'subtitle', 'backfill', 'video-Show03'],
        answers: <String>['2', '1'],
      );
      expect(r.code, kExitOk, reason: r.err);
      expect(stored(), '{"_default":"agent"}');
      expect(asked, 0);
    });

    test('jobs submit：选择随提交与启动带上，结果里有 aiPending', () async {
      await boot();
      final File video = File(p.join(tmp.path, 'up.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final List<String> args = <String>[
        'jobs',
        'submit',
        'video_subtitle',
        video.path,
        '--json',
      ];
      expect((await ctl(args)).code, kExitChoiceRequired);
      expect(host.jobs!.list(), isEmpty, reason: '没上传就问');
      final done = await ctl(<String>[...args, '--ai-route', 'agent']);
      expect(done.code, kExitOk, reason: done.err);
      expect((jsonDecode(done.out) as Map)['aiPending'], hasLength(1));
      await pollUntil(
        () => host.jobs!.list().single.isTerminal,
        reason: '假视频很快失败',
      );
      await host.jobs!.whenIdle();
      expect(asked, 0);
    });

    test('--interconnect 直连：对端分不清是谁，发请求之前在这边核对', () async {
      await boot();
      // 对端记着的决定管不到这条路。
      await prefs.setPref(kServerAiAgentRoutesPref, '{"_default":"api"}');
      await addVideo('Show03');
      const List<String> args = <String>[
        'videos',
        'subtitle',
        'backfill',
        'video-Show03',
      ];
      expect((await ctl(args, direct: true)).code, kExitChoiceRequired);
      final agent = await ctl(<String>[
        ...args,
        '--ai-route',
        'agent',
      ], direct: true);
      expect(agent.code, kExitFailure);
      expect((asked, subtitles.requests.length), (0, 0));
      expect(
        (await ctl(<String>[
          ...args,
          '--ai-route',
          'api',
          '--ai-route-scope',
          'all',
        ], direct: true)).code,
        kExitUsage,
      );
      final ok = await ctl(<String>[
        ...args,
        '--ai-route',
        'api',
      ], direct: true);
      expect(ok.code, kExitOk, reason: ok.err);
      expect(asked, 1);
    });

    test('命令声明的 AI 端点 = 端点表', () {
      expect(
        <String>{
          for (final CtlCommandGroup group in kServerCtlGroups)
            for (final CtlCommandSpec spec in group.commands)
              ...spec.aiEndpoints,
        },
        <String>{
          for (final HostAiEndpoint e in HostAiEndpoint.values) e.endpoint,
        },
      );
    });
  });

  test('每个功能的外部 AI 做法只列服务端真有的操作', () async {
    await boot();
    final OpCatalog catalog = buildServerAdminOpCatalog(
      () => api.invoke,
      downloads: () => null,
      jobs: () => null,
      dictionaries: () => null,
      database: () => db,
      aiRoute: api.aiRoute,
    );
    for (final AiFeature feature in AiFeature.values) {
      final AiFeatureAgentPath path = serverAiFeatureAgentPathOf(feature);
      expect(path.isAvailable, path.ops.isNotEmpty, reason: feature.storageKey);
      for (final String op in path.ops) {
        expect(catalog[op], isNotNull, reason: '${feature.storageKey} → $op');
      }
    }
  });
}

enum _As { token, webUi, device }

class _FakeSubtitleProvider implements VideoSubtitleProvider {
  final List<VideoSubtitleSearchRequest> requests =
      <VideoSubtitleSearchRequest>[];

  @override
  String get id => 'jimaku';

  @override
  int get priority => 100;

  @override
  bool get allowsFreeProbeDownload => true;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async {
    requests.add(request);
    return ProviderBatchResult<VideoSubtitleCandidate>.success(
      <VideoSubtitleCandidate>[
        _Candidate('a', request.episode),
        _Candidate('b', request.episode),
      ],
    );
  }

  @override
  Future<VideoSubtitleDownload> download(
    VideoSubtitleCandidate candidate,
  ) async => VideoSubtitleDownload(
    bytes: Uint8List.fromList(
      utf8.encode(
        '1\n00:00:01,000 --> 00:00:03,000\nこんにちは、元気ですか。\n\n'
        '2\n00:00:04,000 --> 00:00:06,000\n今日はいい天気ですね。\n',
      ),
    ),
    fileName: '${candidate.remoteId}.ja.srt',
    language: 'ja',
  );

  @override
  void close() {}
}

class _Candidate extends VideoSubtitleCandidate {
  _Candidate(String remoteId, int? episode)
    : super(
        providerId: 'jimaku',
        remoteId: remoteId,
        fileName: 'Show [$remoteId].ja.srt',
        language: 'ja',
        providerPriority: 100,
        episode: episode,
      );
}
