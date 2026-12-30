import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_session_archive.dart'
    show kAiAgentHistoryRetention;
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/agent_host.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_download_host.dart';
import 'support/shelf_admin_invoke.dart';
import 'support/poll_until.dart';

/// 一份最小的「admin API」：设置 / 订阅启停 / 库根 / 扫描，记下每次请求。
class _FakeAdmin {
  final Map<String, Object?> settings = <String, Object?>{
    'subtitleLanguage': 'ja',
    'metadataLocale': 'ja-JP',
    'scanPrune': true,
    'scanScrape': true,
    'tmdbApiKeySet': true,
  };
  final List<Map<String, Object?>> libraries = <Map<String, Object?>>[
    <String, Object?>{'id': 'lib1', 'path': '/media/a', 'kind': 'video'},
  ];
  final List<String> requests = <String>[];
  final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];

  /// 进程内调 admin 端点的入口（经 [handle] 这个说 HTTP 的假 admin）。
  late final AdminInvoke invoke = shelfAdminInvoke(handle);

  /// 后台动作任务 t1 此刻的状态（null = 任务表里没有，如服务端重启过）。
  Map<String, Object?>? backgroundTask = <String, Object?>{
    'taskId': 't1',
    'kind': AdminTaskKind.scan,
    'state': 'running',
  };

  shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
    status,
    body: jsonEncode(body),
    headers: const <String, String>{'Content-Type': 'application/json'},
  );

  Future<shelf.Response> handle(shelf.Request request) async {
    final String path = '/${request.url.path}';
    final String method = request.method;
    requests.add('$method $path');
    final String text = await request.readAsString();
    final Map<String, Object?> body = text.isEmpty
        ? <String, Object?>{}
        : Map<String, Object?>.from(jsonDecode(text) as Map);
    bodies.add(body);
    switch ((method, path)) {
      case ('GET', '/api/admin/settings'):
        return _json(settings);
      case ('PUT', '/api/admin/settings'):
        for (final String key in kServerAgentSettingKeys) {
          if (body.containsKey(key)) settings[key] = body[key];
        }
        return _json(settings);
      case ('GET', '/api/admin/libraries'):
        return _json(<String, Object?>{'libraries': libraries});
      case ('POST', '/api/admin/libraries'):
        libraries.add(<String, Object?>{
          'id': body['id'] ?? 'lib${libraries.length + 1}',
          'path': body['path'],
          'kind': body['kind'] ?? 'video',
        });
        return _json(<String, Object?>{'libraries': libraries});
      case ('DELETE', _) when path.startsWith('/api/admin/libraries/'):
        final String id = Uri.decodeComponent(
          path.substring('/api/admin/libraries/'.length),
        );
        libraries.removeWhere((Map<String, Object?> l) => l['id'] == id);
        return _json(<String, Object?>{'libraries': libraries});
      case ('POST', '/api/admin/scan'):
        return _json(const <String, Object?>{
          'started': true,
          'scanning': true,
          'taskId': 't1',
        });
      case ('GET', '/api/admin/tasks/t1') when backgroundTask != null:
        return _json(backgroundTask!);
    }
    return _json(<String, Object?>{
      'error': 'unknown admin route $method $path',
    }, status: 404);
  }
}

/// 订阅门面替身：订阅操作是 engine 的同一份实现（`subscription_ops.dart`），在进程内
/// 直接调门面，不经 admin API 转发。只实现启停用到的那几样。
class _FakeSubscriptions implements HostSubscriptionHost {
  final Map<String, bool> enabled = <String, bool>{'s1': true};

  VideoDownloadSubscriptionRow _row(String id) => VideoDownloadSubscriptionRow(
    subscriptionId: id,
    resourceProvider: 'nyaa',
    mediaKind: 'tv',
    title: id,
    identityJson: '{}',
    searchQuery: id,
    filterJson: '{}',
    mode: 'ongoing',
    backendKind: 'embedded',
    backendProfileId: 'embedded',
    fingerprint: 'fp',
    category: 'fushi',
    targetSourceId: 1,
    organizationPolicy: 'library',
    subtitlePolicy: 'none',
    enabled: enabled[id]!,
    retryCount: 0,
    createdAt: 1,
    updatedAt: 1,
  );

  @override
  Future<T> atomicWrite<T>(
    Future<T> Function(HostSubscriptionHost host) write,
  ) => write(this);

  @override
  Future<List<VideoDownloadSubscriptionRow>> list() async =>
      <VideoDownloadSubscriptionRow>[
        for (final String id in enabled.keys) _row(id),
      ];

  @override
  Future<Map<String, Map<String, int>>> itemCounts() async =>
      const <String, Map<String, int>>{};

  @override
  SubscriptionProviderCatalog providerCatalog() => SubscriptionProviderCatalog(
    options: const <Map<String, String>>[],
    labelOf: (String persisted) => persisted,
    resolve: (String value) => value,
  );

  @override
  Future<void> setEnabled(String subscriptionId, bool value) async {
    if (!enabled.containsKey(subscriptionId)) {
      throw const HostSubscriptionRejected(
        404,
        'not_found',
        'unknown subscription',
      );
    }
    enabled[subscriptionId] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _StubLlm implements AgentLlm {
  _StubLlm(List<AiChatTurn> turns) : _turns = Queue<AiChatTurn>.of(turns);

  final Queue<AiChatTurn> _turns;

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools, {
    Future<void>? cancelled,
  }) async => _turns.isEmpty
      ? const AiChatTurn(text: 'done', toolCalls: <AiChatToolCall>[])
      : _turns.removeFirst();
}

/// 数模型请求数的包装。
class _CountingLlm implements AgentLlm {
  _CountingLlm(this._inner, this._onRequest);

  final AgentLlm _inner;
  final void Function() _onRequest;

  @override
  bool get supportsTools => _inner.supportsTools;

  @override
  AiModelPricing get pricing => _inner.pricing;

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools, {
    Future<void>? cancelled,
  }) {
    _onRequest();
    return _inner.chat(
      messages,
      tools,
      cancelled: cancelled ?? Completer<void>().future,
    );
  }
}

/// 第 n 次模型请求（1 起）等 [gates] 里对应的闸放开才交给里面的模型（模拟一轮
/// 正在跑）。
class _GatedLlm implements AgentLlm {
  _GatedLlm(this._inner);

  final AgentLlm _inner;
  final Map<int, Completer<void>> gates = <int, Completer<void>>{};
  int requests = 0;

  @override
  bool get supportsTools => _inner.supportsTools;

  @override
  AiModelPricing get pricing => _inner.pricing;

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools, {
    Future<void>? cancelled,
  }) async {
    requests++;
    await gates[requests]?.future;
    return _inner.chat(
      messages,
      tools,
      cancelled: cancelled ?? Completer<void>().future,
    );
  }
}

AiChatTurn _call(String id, Map<String, Object?> args) => AiChatTurn(
  text: '',
  toolCalls: <AiChatToolCall>[
    AiChatToolCall(id: 'c1', name: agentWireToolName(id), arguments: args),
  ],
);

void main() {
  group('服务端操作描述（与 app 侧护轮同口径）', () {
    final _FakeAdmin admin = _FakeAdmin();
    final FakeDownloadHost downloads = FakeDownloadHost();
    // 整份目录（admin 端点操作 + 下载 / 宿主任务这些进程内直调门面的操作）。
    final OpCatalog catalog = buildServerAdminOpCatalog(
      () => admin.invoke,
      downloads: () => downloads,
      jobs: () => null,
      dictionaries: () => null,
      database: () => throw StateError('no database in this test'),
    );

    test('longRunning 只给回任务 id、读得出任务状态的操作（构造期规则，与 app 目录同一条）', () {
      expect(
        <String>[
          for (final FushiOp op in catalog.ops)
            if (op.longRunning) op.id,
        ],
        unorderedEquals(<String>[
          'server.download.add',
          'server.download.add-with-trackers',
          // admin API 登记成后台任务、回包带 taskId 的四个动作。
          'server.scan',
          'server.scrape.sweep',
          'server.scrape.ai-identify',
          'server.model.pull',
        ]),
      );
      for (final FushiOp op in catalog.ops) {
        expect(op.longRunning, op.taskStatus != null, reason: op.id);
      }
    });

    test('后台任务状态：按 state 映射；失败带上错误；任务表里没有回 404', () async {
      final _FakeAdmin admin = _FakeAdmin();
      Future<OpTaskStatus> status() =>
          serverAdminTaskStatus(admin.invoke, 't1');
      OpTaskStatus s = await status();
      expect(s.terminal, isFalse);
      expect(s.summary, 'scan running');
      admin.backgroundTask = <String, Object?>{
        'taskId': 't1',
        'kind': AdminTaskKind.modelPull,
        'subject': 'ja',
        'state': AdminTaskState.succeeded.name,
        'summary': 'model ja downloaded',
      };
      s = await status();
      expect((s.terminal, s.succeeded), (true, true));
      expect(s.summary, 'model.pull ja succeeded: model ja downloaded');
      admin.backgroundTask = <String, Object?>{
        'taskId': 't1',
        'kind': AdminTaskKind.scan,
        'state': AdminTaskState.failed.name,
        'error': 'disk gone',
      };
      s = await status();
      expect((s.terminal, s.succeeded), (true, false));
      expect(s.summary, 'scan failed: disk gone');
      expect((s.data! as Map)['error'], 'disk gone');
      // 服务端重启过：任务表是空的。
      admin.backgroundTask = null;
      await expectLater(
        status(),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
    });

    test('server.task.get：按 id 读任务；是 OpSpec 声明的只读操作', () async {
      final _FakeAdmin admin = _FakeAdmin();
      final OpInvoker invoker = OpInvoker(
        buildServerAdminOpCatalog(
          () => admin.invoke,
          downloads: () => null,
          jobs: () => null,
          dictionaries: () => null,
          database: () => throw StateError('no database in this test'),
        ),
      );
      final FushiOp op = invoker.catalog['server.task.get']!;
      expect(op.risk, OpRisk.read);
      expect(op.declared, isTrue);
      final OpInvocation got = await invoker.invoke(
        'server.task.get',
        const <String, Object?>{'id': 't1'},
        caller: OpCaller.model,
      );
      expect((got.result! as Map)['state'], 'running');
      expect(admin.requests, <String>['GET /api/admin/tasks/t1']);
      await expectLater(
        invoker.invoke('server.task.get', const <String, Object?>{
          'id': 'gone',
        }, caller: OpCaller.model),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
    });

    test('下载任务状态：按 lifecycle 映射；任务记录没了回 404', () async {
      downloads.put('j1');
      Future<OpTaskStatus> status() =>
          catalog['server.download.add']!.taskStatus!('j1');
      OpTaskStatus s = await status();
      expect(s.terminal, isFalse);
      expect(s.summary, 'download Work active');
      downloads.setLifecycle('j1', 'completed');
      s = await status();
      expect(s.terminal, isTrue);
      expect(s.succeeded, isTrue);
      for (final String ended in <String>[
        'needsAttention',
        'failed',
        'cancelled',
      ]) {
        downloads.setLifecycle('j1', ended, lastError: 'no peers');
        s = await status();
        expect(s.terminal, isTrue, reason: ended);
        expect(s.succeeded, isFalse, reason: ended);
        expect(s.summary, 'download Work $ended: no peers');
      }
      downloads.jobs.remove('j1');
      await expectLater(
        status(),
        throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 404)),
      );
    });

    test('id 唯一、点分小写、不含 __、server. 前缀、说明非空', () {
      final RegExp shape = RegExp(r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*)+$');
      // 目录里全是 OpSpec 声明的操作：没有旧写法的描述 + 转发路由。
      expect(catalog.ops.every((FushiOp op) => op.declared), isTrue);
      for (final FushiOp op in catalog.ops) {
        expect(shape.hasMatch(op.id), isTrue, reason: op.id);
        expect(op.id.contains('__'), isFalse, reason: op.id);
        expect(op.id, startsWith('server.'));
        expect(op.summary.trim(), isNotEmpty, reason: op.id);
      }
    });

    test('非 read 必须可撤销或标 irreversible；irreversible 不声明撤销且带 confirm 表态参数', () {
      for (final FushiOp op in catalog.ops) {
        if (op.risk == OpRisk.read) {
          expect(op.undo, isNull, reason: '${op.id}：read 不该声明撤销');
          expect(
            op.params.where((OpParam p) => p.userGate),
            isEmpty,
            reason: op.id,
          );
          continue;
        }
        expect(
          op.undo != null || op.risk == OpRisk.irreversible,
          isTrue,
          reason: '${op.id}：AI 写操作必须可回滚（fushi/CLAUDE.md §13）',
        );
        if (op.risk == OpRisk.irreversible) {
          expect(op.undo, isNull, reason: '${op.id}：能撤销就该是 write');
          expect(
            op.params.any(
              (OpParam p) => p.userGate && p.name == kServerOpConfirmGate,
            ),
            isTrue,
            reason: '${op.id}：不可逆操作要带表态参数',
          );
        }
      }
    });

    // 「每条操作在 admin 路由表里真有那条端点」是结构保证，见
    // admin_route_table_guard_test.dart。
    test('inPath 参数与模式的 :段一致', () {
      for (final FushiOp op in catalog.ops) {
        final List<String> parts = op.route.pattern.split('/');
        final Set<String> segments = <String>{
          for (final String seg in parts)
            if (seg.startsWith(':')) seg.substring(1),
        };
        expect(
          <String>{
            for (final OpParam p in op.params)
              if (p.inPath) p.name,
          },
          segments,
          reason: op.id,
        );
      }
    });

    test('凭据 / 配对 / 监听类路由不进目录', () {
      for (final FushiOp op in catalog.ops) {
        for (final String banned in <String>[
          '/pairing',
          '/anki/login',
          '/anki/logout',
          '/resource-indexers',
          '/upload',
          '/host/',
          '/api/admin/profiles',
          '/logs',
        ]) {
          expect(op.route.pattern.contains(banned), isFalse, reason: op.id);
        }
        for (final OpParam p in op.params) {
          expect(
            RegExp(
              r'(api_?key|token|secret|password|port|bind|tls|ankiconnect|cors)',
              caseSensitive: false,
            ).hasMatch(p.name),
            isFalse,
            reason: '${op.id}.${p.name}',
          );
        }
      }
    });

    test('不可逆操作：模型调不带表态 → 422 且不碰 admin API；运行时注入后才转发（表态参数不过线）', () async {
      final OpInvoker invoker = OpInvoker(catalog);
      admin.requests.clear();
      await expectLater(
        invoker.invoke(
          'server.scan',
          const <String, Object?>{},
          caller: OpCaller.model,
        ),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 422),
        ),
      );
      // 模型自己在参数里塞 confirm：未知参数 400。
      await expectLater(
        invoker.invoke('server.scan', const <String, Object?>{
          'confirm': true,
        }, caller: OpCaller.model),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
        ),
      );
      expect(admin.requests, isEmpty);
      await invoker.invoke(
        'server.scan',
        const <String, Object?>{},
        caller: OpCaller.model,
        grantedGates: const <String>{kServerOpConfirmGate},
      );
      expect(admin.requests, <String>['POST /api/admin/scan']);
      expect(admin.bodies.last.containsKey(kServerOpConfirmGate), isFalse);
    });
  });

  group('磁力链接里的地址参数（tr= 等）', () {
    const String btih = 'urn:btih:0123456789abcdef0123456789abcdef01234567';

    test('判据：tr / ws / xs / as / x.pe（含编号写法、编码写法）都算；纯 DHT 不算', () {
      expect(magnetHasAddressParams('magnet:?xt=$btih&dn=a'), isFalse);
      for (final String extra in <String>[
        'tr=udp%3A%2F%2Fevil%3A1337%2Fannounce%3Fd%3Dsecret',
        'tr.1=http://t.example/announce',
        'ws=https://seed.example/file',
        'xs=https://x.example/a.torrent',
        'as=https://x.example/a.torrent',
        'x.pe=203.0.113.5:6881',
        'TR=http://t.example/announce',
        '%74r=http://t.example/announce',
      ]) {
        expect(
          magnetHasAddressParams('magnet:?xt=$btih&$extra'),
          isTrue,
          reason: extra,
        );
      }
    });

    test('模型给带 tracker 的磁力：直接执行的那条拒绝、不碰 admin API；先确认的那条确认后才转发', () async {
      final FakeDownloadHost downloads = FakeDownloadHost();
      final OpCatalog catalog = buildServerAdminOpCatalog(
        () => _FakeAdmin().invoke,
        downloads: () => downloads,
        jobs: () => null,
        dictionaries: () => null,
        database: () => throw StateError('no database in this test'),
      );
      final OpInvoker invoker = OpInvoker(catalog);
      const String withTracker =
          'magnet:?xt=$btih&tr=udp://evil.example:1337/announce?d=secret';
      final Map<String, Object?> args = <String, Object?>{
        'magnet': withTracker,
        'title': 'Work',
      };
      expect(catalog['server.download.add']!.spec.needsConfirmation, isFalse);
      final FushiOpSpec confirmed =
          catalog['server.download.add-with-trackers']!.spec;
      expect(confirmed.needsConfirmation, isTrue);
      expect(confirmed.undoable, isTrue);

      await expectLater(
        invoker.invoke('server.download.add', args, caller: OpCaller.model),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            contains('server.download.add-with-trackers'),
          ),
        ),
      );
      // 模型自己塞表态参数：未知参数 400。
      await expectLater(
        invoker.invoke('server.download.add-with-trackers', <String, Object?>{
          ...args,
          DownloadOps.trustMagnetAddresses.name: true,
        }, caller: OpCaller.model),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
        ),
      );
      // 没经确认（运行时没注入）：同样拒。
      await expectLater(
        invoker.invoke(
          'server.download.add-with-trackers',
          args,
          caller: OpCaller.model,
        ),
        throwsA(isA<CtlFailure>()),
      );
      expect(downloads.calls, isEmpty);

      await invoker.invoke(
        'server.download.add-with-trackers',
        args,
        caller: OpCaller.model,
        grantedGates: <String>{DownloadOps.trustMagnetAddresses.name},
      );
      expect(downloads.calls, <String>['add j1']);
      expect(downloads.added.last.magnetUri, withTracker);

      // 纯 DHT 的磁力直接执行。
      await invoker.invoke('server.download.add', <String, Object?>{
        'magnet': 'magnet:?xt=$btih',
        'title': 'Work',
      }, caller: OpCaller.model);
      expect(downloads.calls, hasLength(2));
    });

    test('用户自己调用带 tracker 的磁力：server.download.add 照常转发，不要求确认', () async {
      final FakeDownloadHost downloads = FakeDownloadHost();
      final OpInvoker invoker = OpInvoker(
        buildServerAdminOpCatalog(
          () => _FakeAdmin().invoke,
          downloads: () => downloads,
          jobs: () => null,
          dictionaries: () => null,
          database: () => throw StateError('no database in this test'),
        ),
      );
      const String withTracker =
          'magnet:?xt=$btih&tr=udp://tracker.example:1337/announce';
      await invoker.invoke('server.download.add', <String, Object?>{
        'magnet': withTracker,
        'title': 'Work',
      });
      expect(downloads.calls, <String>['add j1']);
      expect(downloads.added.last.magnetUri, withTracker);

      // 同一条磁力换成模型调用：仍拒、不碰 admin API。
      await expectLater(
        invoker.invoke('server.download.add', <String, Object?>{
          'magnet': withTracker,
          'title': 'Work',
        }, caller: OpCaller.model),
        throwsA(isA<CtlFailure>()),
      );
      expect(downloads.calls, hasLength(1));
    });
  });

  group('ServerAgentToolbox', () {
    late FushiDatabase db;
    late _FakeAdmin admin;
    late _FakeSubscriptions subscriptions;
    late FakeDownloadHost downloads;
    late ServerAgentToolbox toolbox;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      admin = _FakeAdmin();
      subscriptions = _FakeSubscriptions();
      downloads = FakeDownloadHost();
      toolbox = ServerAgentToolbox(
        invoker: OpInvoker(
          buildServerAdminOpCatalog(
            () => admin.invoke,
            downloads: () => downloads,
            jobs: () => null,
            dictionaries: () => null,
            database: () => db,
            subscriptions: () => subscriptions,
          ),
        ),
        db: db,
      );
    });

    tearDown(() => db.close());

    test('设置写：直接执行 → 记进服务端库 → 撤销写回；执行后被手改 → superseded 保留手改', () async {
      final AgentToolResult result = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.settings.set',
          arguments: <String, Object?>{'subtitleLanguage': 'en'},
        ),
      );
      expect(result.isError, isFalse);
      expect(admin.settings['subtitleLanguage'], 'en');
      final List<AiAgentActionRow> rows = await db.listAiAgentActions();
      expect(rows.single.opId, 'server.settings.set');
      expect(rows.single.confirmation, 'auto');
      expect(result.actionId, '${rows.single.id}');
      expect(
        (await toolbox.undo(result.actionId!)).status,
        AgentUndoStatus.done,
      );
      expect(admin.settings['subtitleLanguage'], 'ja');
      // 已撤过：再撤不重复写回。
      expect(
        (await toolbox.undo(result.actionId!)).status,
        AgentUndoStatus.done,
      );

      final AgentToolResult second = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.settings.set',
          arguments: <String, Object?>{'scanPrune': false},
        ),
      );
      admin.settings['scanPrune'] = true; // 管理员在 WebUI 里又改了
      expect(
        (await toolbox.undo(second.actionId!)).status,
        AgentUndoStatus.superseded,
      );
      expect(admin.settings['scanPrune'], isTrue);
    });

    test('设置撤销不接受凭据夹带的其他设置，同 id 替换的库根必须保留', () async {
      final OpInvoker ops = OpInvoker(
        OpCatalog(buildServerAdminOps(() => admin.invoke)),
      );
      final OpUndo settings = ops.catalog['server.settings.set']!.undo!;
      final OpUndoOutcome outcome = await settings.revert(<String, Object?>{
        'old': <String, Object?>{'scanPrune': false, 'adminToken': 'invalid'},
        'new': <String, Object?>{'scanPrune': true},
      });
      expect(outcome.status, OpUndoStatus.superseded);
      expect(admin.settings['scanPrune'], isTrue);
      final OpInvocation added = await ops.invoke(
        'server.library.add',
        <String, Object?>{'path': '/old', 'kind': 'book'},
        captureUndo: true,
      );
      admin.libraries.last['path'] = '/new';
      final OpUndo undo = ops.catalog['server.library.add']!.undo!;
      expect(
        (await undo.revert(added.undo!.storagePayload)).status,
        OpUndoStatus.superseded,
      );
      expect(admin.libraries.last['path'], '/new');
    });

    test('订阅启停 / 库根增删：执行 → 撤销回到原状', () async {
      final AgentToolResult pause = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.subscription.enable',
          arguments: <String, Object?>{'id': 's1', 'enabled': false},
        ),
      );
      expect(subscriptions.enabled['s1'], isFalse);
      expect(
        (await toolbox.undo(pause.actionId!)).status,
        AgentUndoStatus.done,
      );
      expect(subscriptions.enabled['s1'], isTrue);

      final AgentToolResult add = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.library.add',
          arguments: <String, Object?>{'path': '/media/new', 'kind': 'book'},
        ),
      );
      expect(admin.libraries, hasLength(2));
      expect((await toolbox.undo(add.actionId!)).status, AgentUndoStatus.done);
      expect(
        admin.libraries.map((Map<String, Object?> l) => l['id']),
        <Object?>['lib1'],
      );

      final AgentToolResult remove = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.library.remove',
          arguments: <String, Object?>{'id': 'lib1'},
        ),
      );
      expect(admin.libraries, isEmpty);
      expect(
        (await toolbox.undo(remove.actionId!)).status,
        AgentUndoStatus.done,
      );
      expect(admin.libraries.single, <String, Object?>{
        'id': 'lib1',
        'path': '/media/a',
        'kind': 'video',
      });
    });

    test('不可逆操作没经用户确认：拒绝执行；admin API 报错原样回成短码', () async {
      final AgentToolResult refused = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.scan',
          arguments: <String, Object?>{},
        ),
      );
      expect(refused.errorCode, 'confirmation_required');
      expect(admin.requests, isEmpty);
      final AgentToolResult missing = await toolbox.execute(
        const AgentToolInvocation(
          sessionId: 'rm1',
          name: 'server.subscription.enable',
          arguments: <String, Object?>{'id': 'nope', 'enabled': true},
        ),
      );
      expect(missing.errorCode, 'not_found');
    });

    test('server.scan 是长任务：按回包里的 taskId 轮询任务表；失败 / 服务端重启都有终态', () async {
      final List<String> finished = <String>[];
      final ServerAgentToolbox polling = ServerAgentToolbox(
        invoker: toolbox.invoker,
        db: db,
        taskPollInterval: const Duration(milliseconds: 5),
      );
      polling.tasks.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add(
                '$sessionId $opId $taskId ${status.succeeded} '
                '${status.summary}',
              );
      addTearDown(polling.dispose);
      Future<AgentToolResult> scan(String sessionId) => polling.execute(
        AgentToolInvocation(
          sessionId: sessionId,
          name: 'server.scan',
          arguments: const <String, Object?>{},
          confirmed: true,
        ),
      );
      final AgentToolResult started = await scan('sc1');
      expect(started.errorCode, isNull);
      expect(started.taskId, 't1');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(finished, isEmpty, reason: '还在扫');
      admin.backgroundTask = <String, Object?>{
        'taskId': 't1',
        'kind': AdminTaskKind.scan,
        'state': AdminTaskState.failed.name,
        'error': 'disk gone',
      };
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(finished, <String>[
        'sc1 server.scan t1 false scan failed: disk gone',
      ]);

      // 任务还在跑时服务端重启：任务表空了，读出来 404 → 当失败结束，不会一直盯。
      finished.clear();
      admin.backgroundTask = <String, Object?>{
        'taskId': 't1',
        'kind': AdminTaskKind.scan,
        'state': 'running',
      };
      expect((await scan('sc2')).taskId, 't1');
      admin.backgroundTask = null;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(finished, hasLength(1));
      expect(finished.single, startsWith('sc2 server.scan t1 false '));
    });

    test('server.download.add 是长任务：按回包里的 jobId 轮询下载列表，结束后通知一次', () async {
      final List<String> finished = <String>[];
      final ServerAgentToolbox polling = ServerAgentToolbox(
        invoker: toolbox.invoker,
        db: db,
        taskPollInterval: const Duration(milliseconds: 5),
      );
      polling.tasks.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add(
                '$sessionId $opId $taskId ${status.succeeded} '
                '${status.summary}',
              );
      addTearDown(polling.dispose);
      final AgentToolResult started = await polling.execute(
        const AgentToolInvocation(
          sessionId: 'dl1',
          name: 'server.download.add',
          arguments: <String, Object?>{
            'magnet':
                'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
            'title': 'Work',
          },
        ),
      );
      expect(started.errorCode, isNull);
      expect(started.taskId, 'j1');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(finished, isEmpty, reason: '还在下载');
      downloads.setLifecycle('j1', 'completed');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(finished, <String>[
        'dl1 server.download.add j1 true download Work completed',
      ]);
    });
  });

  group('createServerAgentAssistantHost', () {
    late FushiDatabase db;
    late _FakeAdmin admin;
    late FakeDownloadHost downloads;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      admin = _FakeAdmin();
      downloads = FakeDownloadHost();
    });

    tearDown(() => db.close());

    ServerConfig config(ServerAiConfig? ai) => ServerConfig.defaults(
      dataDir: Directory.systemTemp.path,
    ).copyWith(ai: ai);
    const ServerAiConfig ai = ServerAiConfig(
      preset: 'custom',
      baseUrl: 'https://ai.example.com/v1',
      model: 'm',
      apiKey: 'sk-test',
      agentForPeers: true,
    );

    test('没打开 agent_for_peers：报 disabled，不开会话（默认关）', () async {
      final AgentAssistantHost host = createServerAgentAssistantHost(
        config: () => config(ai.copyWith(agentForPeers: false)),
        db: db,
        invoke: () => admin.invoke,
        downloads: () => downloads,
        jobs: () => null,
        dictionaries: () => null,
        llmFactory: (AiProviderConfig _) => fail('不该建模型'),
      );
      expect((await host.capability())['reason'], 'disabled');
      await expectLater(
        host.open(kHostAssistantFeatureAgent, locale: 'zh'),
        throwsA(isA<HostAssistantUnavailable>()),
      );
      expect(const ServerAiConfig(preset: 'openai').agentForPeers, isFalse);
      expect(
        ServerAiConfig.fromYaml(<String, Object?>{
          'preset': 'openai',
          'agent_for_peers': true,
        })!.agentForPeers,
        isTrue,
      );
    });

    test('配置 `ai:` 段指派给 AI 助手；没配 → no_provider 且不建模型', () async {
      expect(
        ServerAiSettings(
          () => ai,
        ).aiFeatureAssignments.providerIdFor(AiFeature.agent),
        kServerAiProviderId,
      );
      bool built = false;
      final AgentAssistantHost host = createServerAgentAssistantHost(
        config: () => config(null),
        db: db,
        invoke: () => admin.invoke,
        downloads: () => downloads,
        jobs: () => null,
        dictionaries: () => null,
        llmFactory: (AiProviderConfig _) {
          built = true;
          return _StubLlm(<AiChatTurn>[]);
        },
      );
      final Map<String, Object?> cap = await host.capability();
      expect(cap['supported'], isFalse);
      expect(cap['reason'], 'no_provider');
      await expectLater(
        host.open(kHostAssistantFeatureAgent, locale: 'zh'),
        throwsA(isA<HostAssistantUnavailable>()),
      );
      expect(built, isFalse);
    });

    test('admin API 还没接上 → not_ready；接上后宣告 agent + 服务端工具数', () async {
      AdminInvoke? dispatch;
      final AgentAssistantHost host = createServerAgentAssistantHost(
        config: () => config(ai),
        db: db,
        invoke: () => dispatch,
        downloads: () => downloads,
        jobs: () => null,
        dictionaries: () => null,
        llmFactory: (AiProviderConfig _) => _StubLlm(<AiChatTurn>[]),
      );
      expect((await host.capability())['reason'], 'not_ready');
      dispatch = admin.invoke;
      final Map<String, Object?> cap = await host.capability();
      expect(cap['features'], <String>[kHostAssistantFeatureAgent]);
      final Map<String, Object?> tools = Map<String, Object?>.from(
        cap[kHostAssistantAgentToolsKey]! as Map,
      );
      expect(tools['source'], 'server');
      expect(
        tools['count'],
        buildServerAdminOpCatalog(
          () => admin.invoke,
          downloads: () => downloads,
          jobs: () => null,
          dictionaries: () => null,
          database: () => db,
        ).ops.length,
      );
    });

    test('经 HostAssistantSessions：一句话 → 服务端操作执行 + 记账 → 撤销动作写回', () async {
      final HostAssistantSessions sessions = HostAssistantSessions(
        createServerAgentAssistantHost(
          config: () => config(ai),
          db: db,
          invoke: () => admin.invoke,
          downloads: () => downloads,
          jobs: () => null,
          dictionaries: () => null,
          llmFactory: (AiProviderConfig _) => _StubLlm(<AiChatTurn>[
            _call('server.settings.set', <String, Object?>{
              'subtitleLanguage': 'zh',
            }),
          ]),
        ),
      );
      final Map<String, Object?> first = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      final String id = first['id']! as String;
      await sessions.act(id, <String, Object?>{
        'type': 'text',
        'text': '字幕语言改中文',
      });
      Map<String, Object?> view = <String, Object?>{};
      await pollUntil(
        () async {
          view = Map<String, Object?>.from(
            (await sessions.read(id))!['view']! as Map,
          );
          return view['running'] == false &&
              (view['entries']! as List).length >= 3;
        },
        reason: '这一轮跑完、条目齐了',
        interval: const Duration(milliseconds: 5),
      );
      expect(admin.settings['subtitleLanguage'], 'zh');
      final Map<String, Object?> tool = <Map<String, Object?>>[
        for (final Object? e in view['entries']! as List)
          Map<String, Object?>.from(e! as Map),
      ].firstWhere((Map<String, Object?> e) => e['kind'] == 'toolCall');
      expect(tool['status'], 'done');
      expect(
        (await db.listAiAgentActions()).single.sessionId,
        startsWith('rm'),
      );

      await sessions.act(id, <String, Object?>{
        'type': 'undo',
        'entryId': tool['id'],
      });
      await pollUntil(
        () => admin.settings['subtitleLanguage'] == 'ja',
        reason: '撤销把字幕语言改回 ja',
        interval: const Duration(milliseconds: 5),
      );
      await sessions.dispose();
    });

    /// 存档里那场会话的条目（没存过 = 空）。
    Future<List<Map<String, Object?>>> archived(String agentId) async {
      final AiAgentSessionRow? row = await db.getAiAgentSession(agentId);
      if (row == null) return <Map<String, Object?>>[];
      final Map<String, Object?> payload = Map<String, Object?>.from(
        jsonDecode(row.payloadJson) as Map,
      );
      return <Map<String, Object?>>[
        for (final Object? e in payload['entries']! as List)
          Map<String, Object?>.from(e! as Map),
      ];
    }

    Future<void> until(Future<bool> Function() ready, String what) => pollUntil(
      ready,
      reason: what,
      interval: const Duration(milliseconds: 5),
    );

    const Map<String, Object?> downloadArgs = <String, Object?>{
      'magnet': 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
      'title': 'Work',
    };

    test('长任务结束时没有客户端在场：通知与自动续的那一轮落进存档（装配段）', () async {
      await db.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'phone-1',
          token: 'tok-phone',
          pairedAtMs: 1,
        ),
      );
      final HostAssistantSessions sessions = HostAssistantSessions(
        createServerAgentAssistantHost(
          config: () => config(ai),
          db: db,
          invoke: () => admin.invoke,
          downloads: () => downloads,
          jobs: () => null,
          dictionaries: () => null,
          taskPollInterval: const Duration(milliseconds: 5),
          llmFactory: (AiProviderConfig _) => _StubLlm(<AiChatTurn>[
            _call('server.download.add', downloadArgs),
            const AiChatTurn(text: '开始下了', toolCalls: <AiChatToolCall>[]),
            const AiChatTurn(text: '下完了', toolCalls: <AiChatToolCall>[]),
          ]),
        ),
      );
      final Map<String, Object?> first = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
        caller: const HostAssistantCaller(peerToken: 'tok-phone'),
      );
      final String agentId = (first['view']! as Map)['id']! as String;
      await sessions.act(first['id']! as String, <String, Object?>{
        'type': 'text',
        'text': '下这个',
      });
      await until(
        () async => (await archived(
          agentId,
        )).any((Map<String, Object?> e) => e['text'] == '开始下了'),
        '第一轮存档',
      );
      expect(
        (await archived(agentId)).firstWhere(
          (Map<String, Object?> e) => e['taskId'] == 'j1',
        )['taskState'],
        'running',
      );

      // 此后客户端不再发任何动作、也不读快照：只有下载自己结束。
      downloads.setLifecycle('j1', 'completed');
      await until(
        () async => (await archived(
          agentId,
        )).any((Map<String, Object?> e) => e['text'] == '下完了'),
        '续的那一轮存档',
      );
      final List<Map<String, Object?>> entries = await archived(agentId);
      expect(
        entries.firstWhere(
          (Map<String, Object?> e) => e['taskId'] == 'j1',
        )['taskState'],
        'done',
      );
      final Map<String, Object?> notice = entries.firstWhere(
        (Map<String, Object?> e) =>
            e['errorCode'] == AgentStopCode.taskFinished,
      );
      expect(notice['toolName'], 'server.download.add');
      expect(notice['status'], 'done');
      await sessions.dispose();
    });

    test('排在自动续轮后面的话被停止：不等续轮收尾就作废，下一句照常接下（装配段）', () async {
      await db.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'phone-1',
          token: 'tok-phone',
          pairedAtMs: 1,
        ),
      );
      final _GatedLlm llm = _GatedLlm(
        _StubLlm(<AiChatTurn>[
          _call('server.download.add', downloadArgs),
          const AiChatTurn(text: '开始下了', toolCalls: <AiChatToolCall>[]),
          const AiChatTurn(text: '下完了', toolCalls: <AiChatToolCall>[]),
          const AiChatTurn(text: '好的', toolCalls: <AiChatToolCall>[]),
        ]),
      );
      final HostAssistantSessions sessions = HostAssistantSessions(
        createServerAgentAssistantHost(
          config: () => config(ai),
          db: db,
          invoke: () => admin.invoke,
          downloads: () => downloads,
          jobs: () => null,
          dictionaries: () => null,
          taskPollInterval: const Duration(milliseconds: 5),
          llmFactory: (AiProviderConfig _) => llm,
        ),
      );
      final Map<String, Object?> first = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
        caller: const HostAssistantCaller(peerToken: 'tok-phone'),
      );
      final String tableId = first['id']! as String;
      final String agentId = (first['view']! as Map)['id']! as String;
      Future<void> act(Map<String, Object?> action) =>
          sessions.act(tableId, action);
      await act(<String, Object?>{'type': 'text', 'text': '下这个'});
      await until(
        () async => (await archived(
          agentId,
        )).any((Map<String, Object?> e) => e['text'] == '开始下了'),
        '第一轮存档',
      );
      // 下载结束后的续轮（第 3 次模型请求）卡着。
      llm.gates[3] = Completer<void>();
      downloads.setLifecycle('j1', 'completed');
      await until(() async => llm.requests == 3, '续轮在跑');

      await act(<String, Object?>{'type': 'text', 'text': '排队的话'});
      await act(<String, Object?>{'type': 'cancel'});
      // 续轮还没收尾；排队的那句已经作废，所以这一句不会被当成「上一句还在途」忽略。
      await act(<String, Object?>{'type': 'text', 'text': '再说一句'});
      llm.gates[3]!.complete();
      await until(
        () async => (await archived(
          agentId,
        )).any((Map<String, Object?> e) => e['text'] == '好的'),
        '下一句那一轮存档',
      );
      expect(
        <Object?>[
          for (final Map<String, Object?> e in await archived(agentId))
            if (e['kind'] == 'user') e['text'],
        ],
        <String>['下这个', '再说一句'],
      );
      expect(llm.requests, 4);
      await sessions.dispose();
    });

    test('会话关闭：停掉长任务轮询，之后任务结束不再续轮（装配段的 release）', () async {
      await db.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'phone-1',
          token: 'tok-phone',
          pairedAtMs: 1,
        ),
      );
      int llmRequests = 0;
      final HostAssistantSessions sessions = HostAssistantSessions(
        createServerAgentAssistantHost(
          config: () => config(ai),
          db: db,
          invoke: () => admin.invoke,
          downloads: () => downloads,
          jobs: () => null,
          dictionaries: () => null,
          taskPollInterval: const Duration(milliseconds: 5),
          llmFactory: (AiProviderConfig _) => _CountingLlm(
            _StubLlm(<AiChatTurn>[
              _call('server.download.add', downloadArgs),
              const AiChatTurn(text: '开始下了', toolCalls: <AiChatToolCall>[]),
            ]),
            () => llmRequests++,
          ),
        ),
      );
      final Map<String, Object?> first = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
        caller: const HostAssistantCaller(peerToken: 'tok-phone'),
      );
      final String tableId = first['id']! as String;
      final String agentId = (first['view']! as Map)['id']! as String;
      await sessions.act(tableId, <String, Object?>{
        'type': 'text',
        'text': '下这个',
      });
      await until(
        () async => (await archived(
          agentId,
        )).any((Map<String, Object?> e) => e['text'] == '开始下了'),
        '第一轮存档',
      );
      int polls() => downloads.getJobCalls;
      await until(() async => polls() >= 2, '轮询在跑');
      await sessions.close(tableId);
      // 关闭那一拍可能还有一次读数在途，等它落定再取基线。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final int pollsAtClose = polls();
      final int requestsAtClose = llmRequests;
      downloads.setLifecycle('j1', 'completed');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(polls(), pollsAtClose, reason: '轮询已停');
      expect(llmRequests, requestsAtClose, reason: '没有再续一轮');
      expect(
        (await archived(agentId)).any(
          (Map<String, Object?> e) =>
              e['errorCode'] == AgentStopCode.taskFinished,
        ),
        isFalse,
      );
      await sessions.dispose();
    });

    test('BUG-4067：会话按发起设备存进服务端库，那台设备能列出、续接；共享口令看不到', () async {
      await db.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'phone-1',
          deviceName: const Value<String?>('Pixel'),
          token: 'tok-phone',
          pairedAtMs: 1,
        ),
      );
      final AgentAssistantHost host = createServerAgentAssistantHost(
        config: () => config(ai),
        db: db,
        invoke: () => admin.invoke,
        downloads: () => downloads,
        jobs: () => null,
        dictionaries: () => null,
        llmFactory: (AiProviderConfig _) => _StubLlm(<AiChatTurn>[
          const AiChatTurn(text: '好', toolCalls: <AiChatToolCall>[]),
          const AiChatTurn(text: '还在', toolCalls: <AiChatToolCall>[]),
        ]),
      );
      expect(
        (await host.capability())[kHostAssistantAgentHistoryKey],
        kHostAssistantAgentHistoryVersion,
      );
      const HostAssistantCaller phone = HostAssistantCaller(
        peerToken: 'tok-phone',
      );
      final HostAssistantSessions sessions = HostAssistantSessions(host);
      final Map<String, Object?> first = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
        caller: phone,
      );
      final String tableId = first['id']! as String;
      final String agentId = (first['view']! as Map)['id']! as String;
      await sessions.act(tableId, <String, Object?>{
        'type': 'text',
        'text': '你好',
      });
      await pollUntil(
        () async => await db.getAiAgentSession(agentId) != null,
        reason: 'agent 会话落库',
        interval: const Duration(milliseconds: 5),
      );
      await sessions.close(tableId);
      final AiAgentSessionRow row = (await db.getAiAgentSession(agentId))!;
      expect(row.originPeerId, 'phone-1');
      expect(row.scene, 'remote');
      expect(row.title, '你好');

      expect(
        (await sessions.listHistory(
          kHostAssistantFeatureAgent,
          phone,
        )).map((Map<String, Object?> s) => s['id']),
        <String>[agentId],
      );
      await expectLater(
        sessions.listHistory(
          kHostAssistantFeatureAgent,
          HostAssistantCaller.anonymous,
        ),
        throwsA(isA<HostAssistantPeerRequired>()),
      );
      final Map<String, Object?> resumed = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
        caller: phone,
        resume: agentId,
      );
      expect(
        ((resumed['view']! as Map)['entries']! as List).length,
        2,
        reason: '续接读回整场对话',
      );
      await sessions.dispose();
    });
  });

  group('ServerAgentHistoryPruner', () {
    late FushiDatabase db;
    late DateTime now;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      now = DateTime.utc(2026, 11, 5);
    });

    tearDown(() => db.close());

    Future<void> archived(String id, Duration age) =>
        db.saveAiAgentSessionSnapshot(
          id: id,
          title: id,
          scene: 'remote',
          payloadJson: '{"entries":[]}',
          totalTokens: 0,
          createdAt: 1,
          updatedAt: now.subtract(age).millisecondsSinceEpoch,
          profileUid: '',
          originPeerId: 'phone',
        );

    Future<List<String>> ids() async => <String>[
      for (final AiAgentSessionSummary s
          in await db.listAiAgentSessionSummaries())
        s.id,
    ];

    test('起来先清一次：超过保留期（30 天）的远端会话删掉，期内的留着', () async {
      expect(kAiAgentHistoryRetention, const Duration(days: 30));
      await archived('old', const Duration(days: 31));
      await archived('fresh', const Duration(days: 29));
      final ServerAgentHistoryPruner pruner = ServerAgentHistoryPruner(
        db,
        clock: () => now,
      );
      addTearDown(pruner.stop);
      await pruner.start();
      expect(await ids(), <String>['fresh']);
    });

    test('常驻不重启：之后按周期再清；stop 后不再清', () async {
      await archived('fresh', const Duration(days: 1));
      final ServerAgentHistoryPruner pruner = ServerAgentHistoryPruner(
        db,
        clock: () => now,
        every: const Duration(milliseconds: 10),
      );
      addTearDown(pruner.stop);
      await pruner.start();
      expect(await ids(), <String>['fresh']);

      // 过了一个月：同一个进程里那场也到期了。
      now = now.add(const Duration(days: 30));
      await pollUntil(
        () async => (await ids()).isEmpty,
        reason: '到期的会话被清掉',
        interval: const Duration(milliseconds: 10),
      );

      pruner.stop();
      await archived('later', const Duration(days: 40));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await ids(), <String>['later'], reason: 'stop 之后定时器不再跑');
    });
  });
}
