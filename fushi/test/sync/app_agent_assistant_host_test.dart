/// 手机经互联把整场「AI 助手」会话交给电脑（`/api/assistant` feature `agent`，spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §6.5）。
///
/// 真 [FushiSyncServer] 挂 app 的 agent host 装配（[createAgentAssistantHostWith]：
/// stub 模型 + 一份最小的假操作目录 + 内存库），用真 [InterconnectAssistantClient]
/// 与 [RemoteAiAgentSession] 走一遍：能力位三态 → 开会话 → 手机说一句话 → 写操作在
/// **电脑**上执行并记进**电脑**的 `ai_agent_actions` → 手机点撤销 → 电脑写回；
/// 不可逆操作的确认卡片由手机作答；电脑停机 → 断线提示只插一次、放开输入。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_assistant_host.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/ai/agent/remote_ai_agent_session.dart';
import 'package:fushi/src/sync/interconnect_assistant_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';
import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import '../support/app_host_test_assembly.dart';
import '../helpers/real_until.dart';

class _Settings implements AiSettingsSource {
  _Settings(this.aiProviders);

  @override
  final List<AiProviderConfig> aiProviders;

  @override
  AiFeatureAssignments get aiFeatureAssignments =>
      AiFeatureAssignments(defaultProviderId: aiProviders.firstOrNull?.id);

  @override
  List<WebKnowledgeSite> get aiWebKnowledgeSites => const <WebKnowledgeSite>[];

  @override
  WebSearchConfig? get aiWebSearch => null;
}

final AiProviderConfig _provider = AiProviderConfig(
  id: 'p1',
  presetId: 'openai',
  name: 'test',
  baseUrl: Uri.parse('https://api.openai.com/v1'),
  apiKeys: const <AiApiKey>[AiApiKey('sk-test')],
  model: 'gpt-test',
  protocol: AiWireProtocol.openAiCompatible,
);

class _StubLlm implements AgentLlm {
  _StubLlm(List<AiChatTurn> turns) : _turns = Queue<AiChatTurn>.of(turns);

  final Queue<AiChatTurn> _turns;
  int requests = 0;

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools, {
    Future<void>? cancelled,
  }) async {
    requests++;
    return _turns.isEmpty
        ? const AiChatTurn(text: 'done', toolCalls: <AiChatToolCall>[])
        : _turns.removeFirst();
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

/// 记下手机发出的每个动作；[lastAct] 等最后一个动作的往返结束，让测试按序投递。
class _RecordingAssistantClient extends InterconnectAssistantClient {
  _RecordingAssistantClient(SyncRepository repo) : super(repo: repo);

  final List<Map<String, Object?>> actions = <Map<String, Object?>>[];
  Future<void> lastAct = Future<void>.value();

  @override
  Future<HostAssistantEnvelope> act(
    HostAssistantTarget target,
    String id,
    Map<String, Object?> action,
  ) {
    actions.add(Map<String, Object?>.of(action));
    final Future<HostAssistantEnvelope> result = super.act(target, id, action);
    lastAct = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

/// 让下一个 `text` 动作出错。[reachHost] = 动作先送到 host、应答回来之后才出错
/// （应答丢了）；否则根本不发（请求没到）。
class _FlakyActClient extends InterconnectAssistantClient {
  _FlakyActClient(SyncRepository repo, {required this.reachHost})
    : super(repo: repo);

  final bool reachHost;
  bool failNextText = false;

  @override
  Future<HostAssistantEnvelope> act(
    HostAssistantTarget target,
    String id,
    Map<String, Object?> action,
  ) async {
    if (action['type'] != 'text' || !failNextText) {
      return super.act(target, id, action);
    }
    failNextText = false;
    if (reachHost) await super.act(target, id, action);
    throw const HostAssistantException('unreachable');
  }
}

/// [offline] 置真后读与动作一律按连不上出错（电脑还在，只是这台手机够不着）。
class _OfflineSwitchClient extends InterconnectAssistantClient {
  _OfflineSwitchClient(SyncRepository repo) : super(repo: repo);

  bool offline = false;
  Future<void> lastAct = Future<void>.value();

  @override
  Future<HostAssistantEnvelope> read(
    HostAssistantTarget target,
    String id, {
    int? after,
    Duration wait = Duration.zero,
  }) async {
    if (offline) throw const HostAssistantException('unreachable');
    final HostAssistantEnvelope envelope = await super.read(
      target,
      id,
      after: after,
      wait: wait,
    );
    // 断线时还在途的长轮询：应答到不了手机。
    if (offline) throw const HostAssistantException('unreachable');
    return envelope;
  }

  @override
  Future<HostAssistantEnvelope> act(
    HostAssistantTarget target,
    String id,
    Map<String, Object?> action,
  ) {
    if (offline) {
      return Future<HostAssistantEnvelope>.error(
        const HostAssistantException('unreachable'),
      );
    }
    final Future<HostAssistantEnvelope> result = super.act(target, id, action);
    lastAct = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

/// 把 host 回的每一版快照里的 `asks` 去掉：手机看到的就是不回报下场的老版本。
class _LegacyHostClient extends InterconnectAssistantClient {
  _LegacyHostClient(SyncRepository repo) : super(repo: repo);

  bool failNextText = false;

  /// 不带 `after` 的读（出错之后「问一次现状」发的那种）次数。
  int directReads = 0;

  static HostAssistantEnvelope _strip(HostAssistantEnvelope e) =>
      HostAssistantEnvelope(
        id: e.id,
        revision: e.revision,
        view: Map<String, Object?>.of(e.view)..remove(kAgentAsksKey),
      );

  @override
  Future<HostAssistantEnvelope> open(
    HostAssistantTarget target, {
    required String feature,
    required String locale,
    String? resume,
  }) async => _strip(
    await super.open(target, feature: feature, locale: locale, resume: resume),
  );

  @override
  Future<HostAssistantEnvelope> read(
    HostAssistantTarget target,
    String id, {
    int? after,
    Duration wait = Duration.zero,
  }) async {
    if (after == null) directReads++;
    return _strip(await super.read(target, id, after: after, wait: wait));
  }

  @override
  Future<HostAssistantEnvelope> act(
    HostAssistantTarget target,
    String id,
    Map<String, Object?> action,
  ) async {
    if (action['type'] == 'text' && failNextText) {
      failNextText = false;
      throw const HostAssistantException('unreachable');
    }
    return _strip(await super.act(target, id, action));
  }
}

/// 统计发往会话路由的长轮询 GET（及其中的 401）与关会话 DELETE。借给
/// [InterconnectAssistantClient] 用（借用的 client 它不关），由测试自己关 [inner]。
class _CountingHttpClient extends http.BaseClient {
  final http.Client inner = http.Client();
  int sessionReads = 0;
  int sessionReads401 = 0;
  int sessionCloses = 0;

  /// 关会话 DELETE 关的会话 id（按发出顺序）。
  final List<String> closedIds = <String>[];

  /// 非 null 时，开会话 POST 送达 host 之后把应答扣到它完成为止（host 已建好
  /// 会话、应答还在路上）；[openHeld] 在应答被扣下时完成。
  Completer<void>? holdOpen;
  final Completer<void> openHeld = Completer<void>();

  static final RegExp _session = RegExp(r'^/api/assistant/sessions/[^/]+$');

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bool onSession = _session.hasMatch(request.url.path);
    final bool isRead = onSession && request.method == 'GET';
    if (isRead) sessionReads++;
    if (onSession && request.method == 'DELETE') {
      sessionCloses++;
      closedIds.add(request.url.pathSegments.last);
    }
    final bool isOpen =
        request.method == 'POST' &&
        request.url.path == '/api/assistant/sessions';
    final http.StreamedResponse response = await inner.send(request);
    if (isRead && response.statusCode == 401) sessionReads401++;
    final Completer<void>? hold = holdOpen;
    if (isOpen && hold != null) {
      if (!openHeld.isCompleted) openHeld.complete();
      await hold.future;
    }
    return response;
  }
}

/// 记下会话何时释放 client，以及释放那一刻已经发出的关会话请求数。
class _DisposeRecordingClient extends InterconnectAssistantClient {
  _DisposeRecordingClient(SyncRepository repo, this.counting)
    : super(repo: repo, httpClient: counting);

  final _CountingHttpClient counting;
  final Completer<int> disposed = Completer<int>();

  @override
  void dispose() {
    if (!disposed.isCompleted) disposed.complete(counting.sessionCloses);
    super.dispose();
  }
}

AiChatTurn _call(String id, Map<String, Object?> args) => AiChatTurn(
  text: '',
  toolCalls: <AiChatToolCall>[
    AiChatToolCall(id: 'c1', name: agentWireToolName(id), arguments: args),
  ],
);

/// 与 `ai_agent_controller_test.dart` 同形的最小目录：可撤销的设置写 + 不可逆删文件
/// + 一个长任务 `jobs.start`（回 `{taskId: t1}`，状态读数由 [taskStatus] 给）。
OpInvoker _invoker(
  Map<String, Object?> store,
  List<String> deleted, {
  Future<OpTaskStatus> Function(String taskId)? taskStatus,
}) {
  final List<CtlRoute> routes = <CtlRoute>[
    CtlRoute.post(
      '/api/admin/jobs/start',
      (CtlCall call) async => <String, Object?>{'taskId': 't1'},
    ),
    CtlRoute.put('/api/admin/settings/:key', (CtlCall call) async {
      store[call.params['key']!] = call.body['value'];
      return <String, Object?>{'value': store[call.params['key']]};
    }),
    CtlRoute.post('/api/admin/files/:name/delete', (CtlCall call) async {
      if (call.optBool('confirm') != true) {
        throw const CtlFailure.badRequest('需 confirm');
      }
      deleted.add(call.params['name']!);
      return null;
    }),
  ];
  return OpInvoker(
    OpCatalog.build(routes, <OpDescription>[
      OpDescription(
        id: 'settings.set',
        method: 'PUT',
        pattern: '/api/admin/settings/:key',
        summary: 'Set a setting.',
        risk: OpRisk.write,
        params: const <OpParam>[
          OpParam.string('key', description: 'k', required: true, inPath: true),
          OpParam.string('value', description: 'v', required: true),
        ],
        undo: OpUndo(
          capture: (CtlCall call) async => <String, Object?>{
            'key': call.params['key'],
            'old': store[call.params['key']],
          },
          record: (CtlCall call, Map<String, Object?> before, Object? _) =>
              OpUndoRecord(
                payload: <String, Object?>{
                  ...before,
                  'new': call.body['value'],
                },
                before: '${before['old']}',
                after: '${call.body['value']}',
              ),
          ownedFields: const <String>{'value'},
          restore: ConditionalRestore((
            Map<String, Object?> payload,
            Set<String> fields,
          ) async {
            final String key = payload['key']! as String;
            if (store[key] != payload['new']) {
              return const OpUndoOutcome.superseded();
            }
            store[key] = payload['old'];
            return const OpUndoOutcome.done();
          }),
        ),
      ),
      const OpDescription(
        id: 'files.delete',
        method: 'POST',
        pattern: '/api/admin/files/:name/delete',
        summary: 'Delete a file from disk.',
        risk: OpRisk.irreversible,
        params: <OpParam>[
          OpParam.string(
            'name',
            description: 'n',
            required: true,
            inPath: true,
          ),
          OpParam.userGate('confirm', description: 'user confirmed'),
        ],
      ),
      OpDescription(
        id: 'jobs.start',
        method: 'POST',
        pattern: '/api/admin/jobs/start',
        summary: 'Start a background job.',
        risk: OpRisk.write,
        longRunning: true,
        undo: OpUndo(
          capture: (CtlCall call) async => const <String, Object?>{},
          record: (CtlCall call, Map<String, Object?> before, Object? result) =>
              const OpUndoRecord(payload: <String, Object?>{}),
          ownedFields: const <String>{'value'},
          restore: ConditionalRestore(
            (Map<String, Object?> payload, Set<String> fields) async =>
                const OpUndoOutcome.done(),
          ),
        ),
        taskStatus:
            taskStatus ??
            (String taskId) async => const OpTaskStatus(terminal: false),
      ),
    ]),
  );
}

void main() {
  late Directory tmp;
  late FushiDatabase hostDb;
  late FushiDatabase phoneDb;
  late SyncRepository repo;
  late Map<String, Object?> store;
  late List<String> deleted;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi-app-agent-host-');
    hostDb = FushiDatabase.forTesting(NativeDatabase.memory());
    phoneDb = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(phoneDb);
    store = <String, Object?>{'subtitle.size': '20'};
    deleted = <String>[];
  });

  tearDown(() async {
    await hostDb.close();
    await phoneDb.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  AgentAssistantHost agentHost({
    List<AiChatTurn> turns = const <AiChatTurn>[],
    bool aiEnabled = true,
    bool allowPeers = true,
    List<AiProviderConfig>? providers,
    bool ready = true,
    void Function()? onLlm,
    DateTime Function()? clock,
    AgentLlm? llm,
    Future<OpTaskStatus> Function(String taskId)? taskStatus,
  }) => createAgentAssistantHostWith(
    aiModuleEnabled: () => aiEnabled,
    allowPeers: () => allowPeers,
    settings: _Settings(providers ?? <AiProviderConfig>[_provider]),
    database: hostDb,
    invoker: () =>
        ready ? _invoker(store, deleted, taskStatus: taskStatus) : null,
    llmFactory: (AiProviderConfig _) {
      onLlm?.call();
      return llm ?? _StubLlm(turns);
    },
    clock: clock ?? () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
    taskPollInterval: const Duration(milliseconds: 5),
  );

  Future<(FushiSyncServer, String)> startHost(
    HostAssistantProvider host,
  ) async {
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: p.join(tmp.path, 'sync'),
      port: 0,
      token: 'tok',
      assistant: host,
    );
    await server.start();
    addTearDown(server.stop);
    final String url = 'http://127.0.0.1:${server.port}';
    await repo.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: url, deviceName: 'PC'),
    ]);
    await repo.applyManualFushiClientToken('tok');
    return (server, url);
  }

  InterconnectAssistantClient client() =>
      InterconnectAssistantClient(repo: repo);

  Future<void> until(
    RemoteAiAgentSession session,
    bool Function() ready,
  ) async {
    if (ready()) return;
    final Completer<void> done = Completer<void>();
    void check() {
      if (ready() && !done.isCompleted) done.complete();
    }

    session.addListener(check);
    try {
      await done.future.timeout(const Duration(seconds: 10));
    } finally {
      session.removeListener(check);
    }
  }

  test('能力位：就绪 → 宣告 agent + 工具数；没指派 / 关了 AI / 没允许配对设备 / 未初始化 → '
      '按 feature 报短码，不建模型', () async {
    final (_, String url) = await startHost(agentHost());
    final HostAssistantTarget ready = (await client().probeUrl(url))!;
    expect(ready.supports(kHostAssistantFeatureAgent), isTrue);

    bool llmBuilt = false;
    for (final (AgentAssistantHost host, String reason)
        in <(AgentAssistantHost, String)>[
          (
            agentHost(
              providers: const <AiProviderConfig>[],
              onLlm: () => llmBuilt = true,
            ),
            'no_provider',
          ),
          (agentHost(aiEnabled: false), 'disabled'),
          // 与服务端 ai.agent_for_peers 同一判据：用户没打开就不对配对设备开放。
          (
            agentHost(allowPeers: false, onLlm: () => llmBuilt = true),
            'disabled',
          ),
          (agentHost(ready: false), 'not_ready'),
        ]) {
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: p.join(tmp.path, 'sync-${identityHashCode(host)}'),
        port: 0,
        token: 'tok',
        assistant: CompositeHostAssistantProvider(
          <String, HostAssistantProvider>{kHostAssistantFeatureAgent: host},
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final String u = 'http://127.0.0.1:${server.port}';
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: u, deviceName: 'PC', token: 'tok'),
      ]);
      final HostAssistantTarget target = (await client().probeUrl(u))!;
      expect(target.supports(kHostAssistantFeatureAgent), isFalse);
      expect(target.reasonFor(kHostAssistantFeatureAgent), reason);
      // 直接开会话同样被门挡住：409 + 同一个短码。
      await expectLater(
        RemoteAiAgentSession.open(
          client: client(),
          target: target,
          locale: 'zh',
        ),
        throwsA(
          isA<HostAssistantException>()
              .having((HostAssistantException e) => e.code, 'code', 'http_409')
              .having((HostAssistantException e) => e.detail, 'detail', reason),
        ),
      );
    }
    expect(llmBuilt, isFalse);
  });

  test('一句话 → 写操作在电脑上执行并记进电脑的操作记录 → 手机撤销 → 电脑写回', () async {
    final (_, String url) = await startHost(
      agentHost(
        turns: <AiChatTurn>[
          _call('settings.set', <String, Object?>{
            'key': 'subtitle.size',
            'value': '28',
          }),
        ],
      ),
    );
    final InterconnectAssistantClient c = client();
    final HostAssistantTarget target = (await c.probeUrl(url))!;
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: target,
      locale: 'zh-CN',
      longPollWait: const Duration(seconds: 2),
    );
    addTearDown(session.dispose);
    expect(session.executorLabel, 'PC');

    // 执行设备接下了这句话：界面据此不把它还给输入框。
    expect(
      (await session.send(
        '把字幕调大',
        context: const AgentUiContext(scene: 'video', itemTitle: 'X'),
      )).fate,
      AiAgentSendFate.entered,
    );
    await until(
      session,
      () =>
          !session.running &&
          session.entries.any(
            (AgentEntry e) => e.kind == AgentEntryKind.assistant,
          ),
    );
    expect(store['subtitle.size'], '28');
    final AgentEntry tool = session.entries.firstWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.toolCall,
    );
    expect(tool.status, AgentEntryStatus.done);
    expect((tool.before, tool.after), ('20', '28'));
    expect(session.undoableCount, 1);

    final List<AiAgentActionRow> actions = await hostDb.listAiAgentActions();
    expect(actions, hasLength(1));
    expect(actions.single.opId, 'settings.set');
    expect(actions.single.sessionId, startsWith('rm'));
    final AiAgentSessionRow? saved = await hostDb.getAiAgentSession(
      actions.single.sessionId,
    );
    expect(saved?.scene, kAiAgentRemoteScene);
    expect(saved?.title, '把字幕调大');
    // 手机本机库里什么都没有：记账与撤销都在电脑上。
    expect(await phoneDb.listAiAgentActions(), isEmpty);

    final AgentUndoResult undo = await session.undoEntry(tool.id);
    expect(undo.status, AgentUndoStatus.done);
    expect(store['subtitle.size'], '20');
    await until(
      session,
      () =>
          session.entries
              .firstWhere((AgentEntry e) => e.id == tool.id)
              .status ==
          AgentEntryStatus.undone,
    );
    expect(
      (await hostDb.getAiAgentAction(actions.single.id))!.undoStatus,
      'done',
    );
  });

  test('排在自动续轮后面的话被手机按停止：电脑上不等续轮收尾就作废，手机再说一句照常接下', () async {
    bool finished = false;
    final _GatedLlm llm = _GatedLlm(
      _StubLlm(<AiChatTurn>[
        _call('jobs.start', const <String, Object?>{}),
        const AiChatTurn(text: 'started', toolCalls: <AiChatToolCall>[]),
        const AiChatTurn(text: 'task seen', toolCalls: <AiChatToolCall>[]),
        const AiChatTurn(text: 'answered', toolCalls: <AiChatToolCall>[]),
      ]),
    );
    final (_, String url) = await startHost(
      agentHost(
        llm: llm,
        taskStatus: (String taskId) async =>
            OpTaskStatus(terminal: finished, succeeded: true, summary: 'ok'),
      ),
    );
    final _RecordingAssistantClient c = _RecordingAssistantClient(repo);
    final HostAssistantTarget target = (await c.probeUrl(url))!;
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: target,
      locale: 'zh-CN',
      longPollWait: const Duration(seconds: 2),
    );
    addTearDown(session.dispose);
    List<String> userTexts() => <String>[
      for (final AgentEntry e in session.entries)
        if (e.kind == AgentEntryKind.user) e.text,
    ];

    expect((await session.send('开始任务')).fate, AiAgentSendFate.entered);
    await until(
      session,
      () =>
          !session.running &&
          session.entries.any((AgentEntry e) => e.text == 'started'),
    );
    // 长任务结束后的续轮（第 3 次模型请求）卡着。
    llm.gates[3] = Completer<void>();
    finished = true;
    await untilReal(() => !(llm.requests < 3), what: '!(llm.requests < 3)');
    expect(llm.requests, 3);

    // 排在续轮后面：电脑接下了，但还没进对话——手机这句话还没有下场。
    final Future<AiAgentSendResult> queued = session.send('排队的话');
    await c.lastAct;
    expect(session.sending, isTrue);
    session.cancel();
    await c.lastAct;
    // 电脑把它作废了：手机得到 stopped（界面把话还回输入框），不是「已送达」。
    final AiAgentSendResult voided = await queued;
    expect(voided.fate, AiAgentSendFate.stopped);
    expect(voided.fate.returnsDraft, isTrue);
    // 续轮还没收尾；排队的那句已经作废，所以这一句不会被当成「上一句还在途」拒掉：
    // 它排在续轮后面，续轮跑完才进对话。
    final Future<AiAgentSendResult> next = session.send('再说一句');
    await c.lastAct;
    llm.gates[3]!.complete();
    expect((await next).fate, AiAgentSendFate.entered);
    await until(
      session,
      () =>
          !session.running &&
          session.entries.any((AgentEntry e) => e.text == 'answered'),
    );
    expect(userTexts(), <String>['开始任务', '再说一句']);
    expect(llm.requests, 4);
  });

  group('这句话的下场（askId → 快照 asks）', () {
    Future<(RemoteAiAgentSession, T)>
    openWith<T extends InterconnectAssistantClient>(T c, String url) async {
      final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
        client: c,
        target: (await c.probeUrl(url))!,
        locale: 'zh-CN',
        retryDelay: const Duration(milliseconds: 50),
        longPollWait: const Duration(seconds: 2),
      );
      addTearDown(session.dispose);
      return (session, c);
    }

    List<String> userTexts(RemoteAiAgentSession session) => <String>[
      for (final AgentEntry e in session.entries)
        if (e.kind == AgentEntryKind.user) e.text,
    ];

    test('上一句没跑完时再说一句：电脑没接，手机得到 busy（话还回输入框），不是成功', () async {
      final _GatedLlm llm = _GatedLlm(_StubLlm(const <AiChatTurn>[]));
      llm.gates[1] = Completer<void>();
      final (_, String url) = await startHost(agentHost(llm: llm));
      final (RemoteAiAgentSession session, _RecordingAssistantClient c) =
          await openWith(_RecordingAssistantClient(repo), url);

      expect((await session.send('一')).fate, AiAgentSendFate.entered);
      // 每句话带一个自己取的提问 id 过线。
      expect(parseAgentAskId(c.actions.last[kAgentAskIdKey]), isNotNull);
      // 手机这一侧已经放开（那一轮由快照的 running 表示在忙），电脑那边还在跑。
      expect((session.sending, session.running), (false, true));
      final AiAgentSendResult second = await session.send('二');
      expect(second.fate, AiAgentSendFate.busy);
      expect(second.fate.returnsDraft, isTrue);
      llm.gates[1]!.complete();
      await until(session, () => !session.running);
      expect(userTexts(session), <String>['一']);
      expect(llm.requests, 1);
    });

    test('应答丢了、电脑其实已经接下：按 id 问到，不还回输入框（不会说两遍）', () async {
      final (_, String url) = await startHost(agentHost());
      final (RemoteAiAgentSession session, _FlakyActClient c) = await openWith(
        _FlakyActClient(repo, reachHost: true),
        url,
      );
      c.failNextText = true;
      final AiAgentSendResult sent = await session.send('只说一遍');
      expect(sent.fate, AiAgentSendFate.entered);
      await until(
        session,
        () => !session.running && userTexts(session).isNotEmpty,
      );
      expect(userTexts(session), <String>['只说一遍']);
    });

    test('请求没到电脑：按 id 问到电脑没见过它，还回输入框', () async {
      final (_, String url) = await startHost(agentHost());
      final (RemoteAiAgentSession session, _FlakyActClient c) = await openWith(
        _FlakyActClient(repo, reachHost: false),
        url,
      );
      c.failNextText = true;
      final AiAgentSendResult sent = await session.send('没送到的话');
      expect(sent.fate, AiAgentSendFate.undelivered);
      expect(sent.fate.returnsDraft, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(userTexts(session), isEmpty);
      // 连接本身没事：下一句照常。
      expect((await session.send('再说')).fate, AiAgentSendFate.entered);
    });

    test('在电脑上排队时断线、用户按停止（停止发不过去）：不再等，话还回输入框', () async {
      bool finished = false;
      final _GatedLlm llm = _GatedLlm(
        _StubLlm(<AiChatTurn>[
          _call('jobs.start', const <String, Object?>{}),
          const AiChatTurn(text: 'started', toolCalls: <AiChatToolCall>[]),
        ]),
      );
      final (_, String url) = await startHost(
        agentHost(
          llm: llm,
          taskStatus: (String taskId) async =>
              OpTaskStatus(terminal: finished, succeeded: true, summary: 'ok'),
        ),
      );
      final (RemoteAiAgentSession session, _OfflineSwitchClient c) =
          await openWith(_OfflineSwitchClient(repo), url);
      expect((await session.send('开始任务')).fate, AiAgentSendFate.entered);
      await until(
        session,
        () =>
            !session.running &&
            session.entries.any((AgentEntry e) => e.text == 'started'),
      );
      // 长任务结束后的续轮（第 3 次模型请求）卡着：这时说的话在电脑上排队。
      llm.gates[3] = Completer<void>();
      finished = true;
      await untilReal(() => !(llm.requests < 3), what: '!(llm.requests < 3)');
      expect(llm.requests, 3);
      final Future<AiAgentSendResult> queued = session.send('排队的话');
      await c.lastAct;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(session.sending, isTrue, reason: '电脑接下了，还没进对话');

      c.offline = true;
      await until(
        session,
        () => session.entries.any(
          (AgentEntry e) => e.errorCode == kAiAgentRemoteUnavailableCode,
        ),
      );
      expect(session.sending, isTrue, reason: '断线不等于有了下场');
      session.cancel();
      final AiAgentSendResult result = await queued;
      expect(result.fate, AiAgentSendFate.undelivered);
      expect(result.fate.returnsDraft, isTrue);
      expect(session.sending, isFalse);
      llm.gates[3]!.complete();
    });

    test('老版本执行设备（快照没有 asks）：退回升级前的口径', () async {
      final _GatedLlm llm = _GatedLlm(_StubLlm(const <AiChatTurn>[]));
      llm.gates[1] = Completer<void>();
      final (_, String url) = await startHost(agentHost(llm: llm));
      final (RemoteAiAgentSession session, _LegacyHostClient c) =
          await openWith(_LegacyHostClient(repo), url);
      // 接下即 entered。
      expect((await session.send('一')).fate, AiAgentSendFate.entered);
      // 上一句没跑完时再说：老版本无从得知，仍回 entered（升级前的行为）。
      expect((await session.send('二')).fate, AiAgentSendFate.entered);
      // 请求出错：没处问，直接还给用户，不多发一次读。
      c.failNextText = true;
      final int reads = c.directReads;
      expect((await session.send('三')).fate, AiAgentSendFate.undelivered);
      expect(c.directReads, reads);
      llm.gates[1]!.complete();
      await until(session, () => !session.running);
    });
  });

  test('不可逆操作：确认卡片由手机作答，同意后才在电脑上执行', () async {
    final (_, String url) = await startHost(
      agentHost(
        turns: <AiChatTurn>[
          _call('files.delete', <String, Object?>{'name': 'a.mkv'}),
        ],
      ),
    );
    final InterconnectAssistantClient c = client();
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: (await c.probeUrl(url))!,
      locale: 'zh-CN',
      longPollWait: const Duration(seconds: 2),
    );
    addTearDown(session.dispose);
    await session.send('删掉 a.mkv');
    await until(session, () => session.awaitingConfirm);
    final AgentEntry card = session.entries.lastWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.confirm,
    );
    expect(card.status, AgentEntryStatus.pending);
    expect(deleted, isEmpty);
    session.answerConfirm(true);
    await until(
      session,
      () => !session.running && !session.awaitingConfirm && deleted.isNotEmpty,
    );
    expect(deleted, <String>['a.mkv']);
  });

  test('BUG-4458：确认作答带卡片 id，晚到的旧卡作答不落到下一张卡上', () async {
    final (_, String url) = await startHost(
      agentHost(
        turns: <AiChatTurn>[
          _call('files.delete', <String, Object?>{'name': 'a.mkv'}),
          _call('files.delete', <String, Object?>{'name': 'b.mkv'}),
        ],
      ),
    );
    final _RecordingAssistantClient c = _RecordingAssistantClient(repo);
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: (await c.probeUrl(url))!,
      locale: 'zh-CN',
      longPollWait: const Duration(seconds: 2),
    );
    addTearDown(session.dispose);
    // 页面只经接口拿控制器。
    final AiAgentConversationController controller = session;
    await session.send('删掉 a.mkv 和 b.mkv');
    await until(session, () => session.awaitingConfirm);
    final AgentEntry cardA = session.entries.lastWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.confirm,
    );

    // 不给卡片 id 时取发送那一刻快照里的待答卡片。
    controller.answerConfirm(true);
    await c.lastAct;
    expect(c.actions.last, <String, Object?>{
      'type': 'answerConfirm',
      'approve': true,
      'entryId': cardA.id,
    });
    await until(
      session,
      () =>
          session.awaitingConfirm &&
          session.entries
                  .lastWhere((AgentEntry e) => e.kind == AgentEntryKind.confirm)
                  .id !=
              cardA.id,
    );
    final AgentEntry cardB = session.entries.lastWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.confirm,
    );
    expect(deleted, <String>['a.mkv']);

    // 卡片 A 的重复点击晚到：host 按卡片 id 忽略，不把卡片 B 同意掉。
    controller.answerConfirm(true, entryId: cardA.id);
    await c.lastAct;
    expect(c.actions.last['entryId'], cardA.id);
    expect(session.awaitingConfirm, isTrue);

    controller.answerConfirm(false, entryId: cardB.id);
    await c.lastAct;
    await until(session, () => !session.running && !session.awaitingConfirm);
    expect(deleted, <String>['a.mkv']);
    expect(
      session.entries.firstWhere((AgentEntry e) => e.id == cardB.id).status,
      AgentEntryStatus.declined,
    );
  });

  test('电脑停机：断线提示只插一次、放开输入与待答卡片', () async {
    final (FushiSyncServer server, String url) = await startHost(agentHost());
    final InterconnectAssistantClient c = client();
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: (await c.probeUrl(url))!,
      locale: 'zh-CN',
      retryDelay: const Duration(milliseconds: 50),
      longPollWait: const Duration(seconds: 1),
    );
    addTearDown(session.dispose);
    await server.stop();
    await until(
      session,
      () => session.entries.any(
        (AgentEntry e) => e.errorCode == kAiAgentRemoteUnavailableCode,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(
      session.entries
          .where((AgentEntry e) => e.errorCode == kAiAgentRemoteUnavailableCode)
          .length,
      1,
    );
    expect(session.running, isFalse);
    expect(session.awaitingConfirm, isFalse);
    // 这时说的话送不到执行设备：没进对话，界面把它还给输入框。
    final AiAgentSendResult lost = await session.send('还在吗');
    expect(lost.fate, AiAgentSendFate.undelivered);
    expect(lost.fate.returnsDraft, isTrue);
    expect((await session.send('   ')).fate, AiAgentSendFate.empty);
  });

  test('BUG-4406：会话中途凭据被吊销 → 401 后停止轮询、不再可用；dispose 不发关会话、'
      '释放 client', () async {
    // 与 `FushiServerController.revokePeer` 同一路径：删掉 per-peer 口令 + 清缓存。
    final Set<String> peerTokens = <String>{'peer-tok'};
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: p.join(tmp.path, 'sync-revoke'),
      port: 0,
      token: 'tok',
      assistant: agentHost(),

      pairedPeerTokensProvider: () async => Set<String>.of(peerTokens),
    );
    await server.start();
    addTearDown(server.stop);
    final String url = 'http://127.0.0.1:${server.port}';
    await repo.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: url, deviceName: 'PC', token: 'peer-tok'),
    ]);
    final _CountingHttpClient counting = _CountingHttpClient();
    addTearDown(counting.inner.close);
    final _DisposeRecordingClient c = _DisposeRecordingClient(repo, counting);
    const Duration retryDelay = Duration(milliseconds: 20);
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: (await c.probeUrl(url))!,
      locale: 'zh-CN',
      retryDelay: retryDelay,
      longPollWait: const Duration(seconds: 1),
    );
    addTearDown(session.dispose);
    expect(session.isUsable, isTrue);

    peerTokens.remove('peer-tok');
    server.invalidatePeerTokenCache();
    await until(session, () => session.isLost);

    expect(session.isUsable, isFalse);
    expect(counting.sessionReads401, greaterThanOrEqualTo(1));
    final int reads = counting.sessionReads;
    await Future<void>.delayed(retryDelay * 5);
    expect(counting.sessionReads, reads, reason: '凭据被拒再试也不会好，不得每隔几秒重试');
    expect(
      session.entries
          .where((AgentEntry e) => e.errorCode == kAiAgentRemoteUnavailableCode)
          .length,
      1,
    );

    session.dispose();
    expect(
      await c.disposed.future.timeout(const Duration(seconds: 10)),
      0,
      reason: '永久失败后关会话也不会成功，不发',
    );
    expect(counting.sessionCloses, 0);
  });

  test('BUG-4406：dispose 先关 host 上的会话、再释放会话接管的 client', () async {
    final (_, String url) = await startHost(agentHost());
    final _CountingHttpClient counting = _CountingHttpClient();
    addTearDown(counting.inner.close);
    final _DisposeRecordingClient c = _DisposeRecordingClient(repo, counting);
    final HostAssistantTarget target = (await c.probeUrl(url))!;
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: target,
      locale: 'zh-CN',
      longPollWait: const Duration(seconds: 1),
    );
    addTearDown(session.dispose);

    session.dispose();
    expect(
      await c.disposed.future.timeout(const Duration(seconds: 10)),
      1,
      reason: '关会话的请求发完才释放 client',
    );
    // 释放后 client 不再可用：再发请求按本机已关闭收尾。
    await expectLater(
      c.read(target, session.currentSessionId ?? 'gone'),
      throwsA(
        isA<HostAssistantException>().having(
          (HostAssistantException e) => e.cancelled,
          'cancelled',
          isTrue,
        ),
      ),
    );
  });

  test('BUG-4406：开会话在途（host 已建好、应答未回）时 dispose：等它落地补关，'
      '再释放 client', () async {
    final (_, String url) = await startHost(agentHost());
    final _CountingHttpClient counting = _CountingHttpClient();
    addTearDown(counting.inner.close);
    final _DisposeRecordingClient c = _DisposeRecordingClient(repo, counting);
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: c,
      target: (await c.probeUrl(url))!,
      locale: 'zh-CN',
      longPollWait: const Duration(seconds: 1),
    );
    addTearDown(session.dispose);

    final Completer<void> release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    counting.holdOpen = release;
    // 新对话：关掉旧的一场，再开一场——开会话的应答被扣在路上。
    unawaited(session.newSession());
    await counting.openHeld.future.timeout(const Duration(seconds: 10));
    // 此刻只有旧的一场被关（新的一场应答还扣着）。记它在 host 上的会话句柄——
    // `currentSessionId` 是快照里的对话 id，不是 URL 里的句柄。
    final String first = counting.closedIds.single;

    session.dispose();
    // 应答还没回：client 不得先释放（释放会把这次开会话掐成 cancelled）。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.disposed.isCompleted, isFalse);
    release.complete();

    expect(
      await c.disposed.future.timeout(const Duration(seconds: 10)),
      2,
      reason: '旧的一场与在途开出的那场都关完才释放 client',
    );
    expect(counting.closedIds, hasLength(2));
    expect(counting.closedIds.first, first);
    expect(counting.closedIds.last, isNot(first));
  });

  group('BUG-4067：远端会话历史（按发起设备）', () {
    /// host 端配好一台已配对的手机（per-peer 口令），手机用它的专属口令连。
    Future<String> startPairedHost(HostAssistantProvider host) async {
      await hostDb.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'phone-1',
          deviceName: const Value<String?>('Pixel'),
          token: 'peer-tok',
          pairedAtMs: 1,
        ),
      );
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: p.join(tmp.path, 'sync'),
        port: 0,
        token: 'tok',
        assistant: host,

        pairedPeerTokensProvider: () async => <String>{'peer-tok'},
      );
      await server.start();
      addTearDown(server.stop);
      final String url = 'http://127.0.0.1:${server.port}';
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: url, deviceName: 'PC', token: 'peer-tok'),
      ]);
      return url;
    }

    List<String> texts(RemoteAiAgentSession s) => <String>[
      for (final AgentEntry e in s.entries)
        if (e.kind == AgentEntryKind.user) e.text,
    ];

    test('列出 / 续接 / 改名 / 删除手机发起的会话；host 端列表标「来自 Pixel」', () async {
      // 每次取时间前进 1 s：两场会话的 updatedAt 不同，「最近更新在前」才确定
      // （同一时刻按随机 id 排，列表顺序会随机翻）。
      int tick = 0;
      final String url = await startPairedHost(
        agentHost(
          clock: () => DateTime.fromMillisecondsSinceEpoch(
            1700000000000 + 1000 * tick++,
          ),
        ),
      );
      final InterconnectAssistantClient c = client();
      final HostAssistantTarget target = (await c.probeUrl(url))!;
      expect(target.supportsAgentHistory, isTrue);
      final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
        client: c,
        target: target,
        locale: 'zh-CN',
        longPollWait: const Duration(seconds: 2),
      );
      addTearDown(session.dispose);
      final AiAgentSessionLibrary library = session.sessionLibrary!;
      expect(library.storedOn, 'PC');
      expect(library.currentSessionUnsaved, isTrue);

      Future<void> say(String text) async {
        final int before = session.entries.length;
        await session.send(text);
        await until(
          session,
          () =>
              !session.running &&
              session.entries.length >= before + 2 &&
              session.entries.last.kind == AgentEntryKind.assistant,
        );
      }

      await say('第一句');
      final String first = library.currentSessionId!;
      expect(library.currentSessionUnsaved, isFalse);
      await library.newSession();
      await until(session, () => library.currentSessionId != null);
      await say('第二句');
      final String second = library.currentSessionId!;
      expect(second, isNot(first));

      // host 存的发起设备是配对表里的 peerId，不是口令。
      expect((await hostDb.getAiAgentSession(first))!.originPeerId, 'phone-1');
      List<String> ids(List<AiAgentSessionSummary> l) =>
          l.map((AiAgentSessionSummary s) => s.id).toList();
      final List<AiAgentSessionSummary> listed = await library.listSessions();
      expect(ids(listed), <String>[second, first]);
      expect(listed.last.title, '第一句');

      // 续接第一场：读回整场，接着说进同一场。
      expect(await library.switchToSession(first), isTrue);
      expect(library.currentSessionId, first);
      expect(texts(session), <String>['第一句']);
      await say('第三句');
      expect(texts(session), <String>['第一句', '第三句']);

      await library.renameSession(first, '  改过的名字 ');
      expect(
        (await library.listSessions())
            .firstWhere((AiAgentSessionSummary s) => s.id == first)
            .title,
        '改过的名字',
      );

      // 删手上这一场：先换成新对话，host 上的存档没了、不会被收尾写回。
      expect(await library.deleteSession(first), isTrue);
      expect(library.currentSessionUnsaved, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await hostDb.getAiAgentSession(first), isNull);
      expect(ids(await library.listSessions()), <String>[second]);
    });

    test('共享口令的老设备：不宣告会话历史（不发会被 403 的请求）', () async {
      final (_, String url) = await startHost(agentHost());
      final InterconnectAssistantClient c = client();
      final HostAssistantTarget target = (await c.probeUrl(url))!;
      expect(target.agentHistoryVersion, kHostAssistantAgentHistoryVersion);
      expect(target.supportsAgentHistory, isFalse);
      final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
        client: c,
        target: target,
        locale: 'zh-CN',
        longPollWait: const Duration(seconds: 1),
      );
      addTearDown(session.dispose);
      expect(session.sessionLibrary, isNull);
      await expectLater(
        c.listHistory(target, feature: kHostAssistantFeatureAgent),
        throwsA(isA<HostAssistantException>()),
      );
    });

    test('老 host（能力位没有 agentHistory）：没有会话库，不发 resume', () async {
      const HostAssistantTarget old = HostAssistantTarget(
        baseUrl: 'http://old',
        deviceName: 'Old',
        features: <String>[kHostAssistantFeatureAgent],
        pairedToken: true,
      );
      expect(old.supportsAgentHistory, isFalse);
      await expectLater(
        client().open(
          old,
          feature: kHostAssistantFeatureAgent,
          locale: 'zh',
          resume: 'rm1',
        ),
        throwsA(
          isA<HostAssistantException>().having(
            (HostAssistantException e) => e.code,
            'code',
            'history_unsupported',
          ),
        ),
      );
    });
  });
}
