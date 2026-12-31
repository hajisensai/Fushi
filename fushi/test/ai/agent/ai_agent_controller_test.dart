import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_controller.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/ai/agent/ai_agent_session_archive.dart';
import 'package:fushi/src/ai/agent/ai_agent_toolbox.dart';
import 'package:fushi/src/ops/ctl_ai_agent_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_config.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_toolbox.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_transport.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';
import '../../helpers/ai_route_test_kit.dart';
import '../../helpers/real_until.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试走注入的 invoker，不碰 ref');
}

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

/// 数模型请求次数的包装；[_onRequest] 返回的 Future 完成后才放行这次请求。
class _CountingLlm implements AgentLlm {
  _CountingLlm(this._inner, this._onRequest);

  final AgentLlm _inner;
  final Future<void> Function() _onRequest;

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
    await _onRequest();
    return _inner.chat(
      messages,
      tools,
      cancelled: cancelled ?? Completer<void>().future,
    );
  }
}

/// 模型请求等 [gate] 放开；[failure] 非空时抛它（不是 [AiChatFailure]：模型客户端
/// 以外的异常）。
class _ScriptedLlm implements AgentLlm {
  Completer<void>? gate;
  StateError? failure;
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
    await gate?.future;
    final StateError? error = failure;
    if (error != null) throw error;
    return const AiChatTurn(text: 'ok', toolCalls: <AiChatToolCall>[]);
  }
}

/// 没有 server 的 MCP 工具箱：`prepare` 抛 [failure]（连外部工具出错）。
class _FailingMcp extends McpClientToolbox {
  _FailingMcp(this.failure)
    : super(
        servers: () => const <McpServerConfig>[],
        connect: (McpServerConfig _) => throw UnsupportedError('没有 server'),
      );

  final StateError failure;

  @override
  Future<void> prepare() async => throw failure;
}

/// 没有 server 的 MCP 工具箱：`prepare` 等 [ready] 放开（连外部工具要一会儿）。
class _GatedMcp extends McpClientToolbox {
  _GatedMcp()
    : super(
        servers: () => const <McpServerConfig>[],
        connect: (McpServerConfig _) => throw UnsupportedError('没有 server'),
      );

  final Completer<void> ready = Completer<void>();
  bool preparing = false;

  @override
  Future<void> prepare() {
    preparing = true;
    return ready.future;
  }
}

AiChatTurn _call(
  String id,
  Map<String, Object?> args, {
  String callId = 'c1',
}) => AiChatTurn(
  text: '',
  toolCalls: <AiChatToolCall>[
    AiChatToolCall(id: callId, name: agentWireToolName(id), arguments: args),
  ],
);

/// 一份最小的「设置」路由 + 描述：与真实 settings.set 同一撤销形态（读旧值写回）。
/// 外加一个长任务 `jobs.start`（回 `{taskId: t1}`），状态读数由 [taskStatus] 给。
OpInvoker _invoker(
  Map<String, Object?> store,
  List<String> deleted, {
  Future<OpTaskStatus> Function(String taskId)? taskStatus,
}) {
  final List<CtlRoute> routes = <CtlRoute>[
    CtlRoute.get(
      '/api/admin/settings/:key',
      (CtlCall call) async => <String, Object?>{
        'value': store[call.params['key']],
      },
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
    CtlRoute.post(
      '/api/admin/jobs/start',
      (CtlCall call) async => <String, Object?>{'taskId': 't1'},
    ),
    CtlRoute.get(
      '/api/admin/jobs/probe',
      (CtlCall call) async => <String, Object?>{'taskId': 'p1'},
    ),
  ];
  Future<Object?> read(String key) async => store[key];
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
            'old': await read(call.params['key']!),
          },
          record: (CtlCall call, Map<String, Object?> before, Object? result) =>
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
      // 只读风险的长任务：不记操作日志、没有撤销，但任务同样要有人盯。
      OpDescription(
        id: 'jobs.probe',
        method: 'GET',
        pattern: '/api/admin/jobs/probe',
        summary: 'Start a read-only background probe.',
        longRunning: true,
        taskStatus:
            taskStatus ??
            (String taskId) async => const OpTaskStatus(terminal: false),
      ),
    ]),
  );
}

void main() {
  late FushiDatabase db;
  late Map<String, Object?> store;
  late List<String> deleted;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    store = <String, Object?>{'subtitle.size': '20'};
    deleted = <String>[];
  });

  tearDown(() => db.close());

  AiAgentController controller(
    List<AiChatTurn> turns, {
    DateTime Function()? clock,
    AgentLiveSessions? live,
  }) => AiAgentController.forTesting(
    live: live,
    database: db,
    settings: _Settings(<AiProviderConfig>[
      AiProviderConfig(
        id: 'p1',
        presetId: 'openai',
        name: 'test',
        baseUrl: Uri.parse('https://api.openai.com/v1'),
        apiKeys: const <AiApiKey>[AiApiKey('sk-test')],
        model: 'gpt-test',
        protocol: AiWireProtocol.openAiCompatible,
      ),
    ]),
    opContext: OpContext(ref: _UnusedRef()),
    invoker: _invoker(store, deleted),
    llmFactory: (AiProviderConfig _) => _StubLlm(turns),
    clock: clock ?? () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
  );

  test('没指派提供商：hasProvider = false，不开会话', () {
    final AiAgentController c = AiAgentController.forTesting(
      database: db,
      settings: _Settings(const <AiProviderConfig>[]),
      opContext: OpContext(ref: _UnusedRef()),
      invoker: _invoker(store, deleted),
      llmFactory: (AiProviderConfig _) => fail('不该建模型'),
    );
    expect(c.hasProvider, isFalse);
    expect(() => c.ensureSession(), throwsStateError);
  });

  test('可撤销写：直接执行 → 记进操作记录 → 撤销写回；存档可恢复', () async {
    final AiAgentController c = controller(<AiChatTurn>[
      _call('settings.set', <String, Object?>{
        'key': 'subtitle.size',
        'value': '28',
      }),
    ]);
    await c.send('把字幕调大');
    expect(store['subtitle.size'], '28');

    final List<AiAgentActionRow> actions = await db.listAiAgentActions();
    expect(actions, hasLength(1));
    expect(actions.single.opId, 'settings.set');
    expect(actions.single.confirmation, 'auto');
    expect(actions.single.undoPayloadJson, isNotNull);
    expect((actions.single.beforeText, actions.single.afterText), ('20', '28'));

    final AgentEntry entry = c.session!.entries.firstWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.toolCall,
    );
    expect(entry.actionId, '${actions.single.id}');
    final AgentUndoResult undo = await c.undoEntry(entry.id);
    expect(undo.status, AgentUndoStatus.done);
    expect(store['subtitle.size'], '20');
    final AiAgentActionRow after = (await db.getAiAgentAction(
      actions.single.id,
    ))!;
    expect(after.undoneAt, isNotNull);
    expect(after.undoStatus, 'done');
    // 再撤一次：已撤过，不重复写回。
    expect((await c.toolbox.undo('${after.id}')).status, AgentUndoStatus.done);

    final String sessionId = c.session!.id;
    expect((await db.getAiAgentSession(sessionId))!.title, '把字幕调大');
    await c.newSession();
    expect(c.session, isNull);
    expect(await c.resume(sessionId), isTrue);
    expect(
      c.session!.entries
          .firstWhere((AgentEntry e) => e.kind == AgentEntryKind.toolCall)
          .status,
      AgentEntryStatus.undone,
    );
  });

  test('执行后被手动改过：撤销报 superseded，保留用户的值', () async {
    final AiAgentController c = controller(<AiChatTurn>[
      _call('settings.set', <String, Object?>{
        'key': 'subtitle.size',
        'value': '28',
      }),
    ]);
    await c.send('调大');
    store['subtitle.size'] = '32';
    final AgentEntry entry = c.session!.entries.firstWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.toolCall,
    );
    expect((await c.undoEntry(entry.id)).status, AgentUndoStatus.superseded);
    expect(store['subtitle.size'], '32');
  });

  test('不可逆：等用户在卡片上点；同意才注入表态参数，记账为 user 确认', () async {
    final AiAgentController c = controller(<AiChatTurn>[
      _call('files.delete', <String, Object?>{'name': 'a.epub'}),
    ]);
    final Future<void> turn = c.send('删掉 a.epub');
    await pumpEventQueue();
    expect(c.host.awaitingConfirm, isTrue);
    expect(deleted, isEmpty);
    c.host.answerConfirm(true);
    await turn;
    expect(deleted, <String>['a.epub']);
    final AiAgentActionRow row = (await db.listAiAgentActions()).single;
    expect(row.confirmation, 'user');
    expect(row.undoPayloadJson, isNull);
  });

  test('BUG-4458：页面带卡片 id 作答；旧卡的晚到作答不落到下一张卡上', () async {
    final AiAgentController c = controller(<AiChatTurn>[
      _call('files.delete', <String, Object?>{'name': 'a.epub'}),
      _call('files.delete', <String, Object?>{'name': 'b.epub'}),
    ]);
    final Future<void> turn = c.send('删掉 a 和 b');
    await pumpEventQueue();
    final AgentEntry cardA = c.entries.lastWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.confirm,
    );
    c.answerConfirm(true, entryId: cardA.id);
    await pumpEventQueue();
    final AgentEntry cardB = c.entries.lastWhere(
      (AgentEntry e) => e.kind == AgentEntryKind.confirm,
    );
    expect(cardB.id, isNot(cardA.id));
    expect(deleted, <String>['a.epub']);

    c.answerConfirm(true, entryId: cardA.id);
    await pumpEventQueue();
    expect(c.awaitingConfirm, isTrue);
    expect(deleted, <String>['a.epub']);

    c.answerConfirm(false, entryId: cardB.id);
    await turn;
    expect(deleted, <String>['a.epub']);
  });

  test('BUG-4458：ctl 作答带卡片 id 只答那一张，卡片换了回 409；不带 id 照旧答当前那张', () async {
    final AiAgentController c = controller(<AiChatTurn>[
      _call('files.delete', <String, Object?>{'name': 'a.epub'}),
      _call('files.delete', <String, Object?>{'name': 'b.epub'}),
      _call('files.delete', <String, Object?>{'name': 'c.epub'}),
    ]);
    final Future<void> turn = c.send('删掉 a、b、c');
    await pumpEventQueue();
    String pendingCard() => c.entries
        .lastWhere((AgentEntry e) => e.kind == AgentEntryKind.confirm)
        .id;
    final String cardA = pendingCard();
    answerAiAgentCtlCard(c, approve: true, choice: null, entryId: cardA);
    await pumpEventQueue();
    final String cardB = pendingCard();
    expect(cardB, isNot(cardA));
    expect(deleted, <String>['a.epub']);

    // 对卡片 A 的晚到重试：409，卡片 B 仍在等，第二个不可逆操作没执行。
    expect(
      () =>
          answerAiAgentCtlCard(c, approve: true, choice: null, entryId: cardA),
      throwsA(
        isA<CtlFailure>().having((CtlFailure e) => e.status, 'status', 409),
      ),
    );
    await pumpEventQueue();
    expect(c.awaitingConfirm, isTrue);
    expect(deleted, <String>['a.epub']);

    // 确认卡片缺 approve：400，不当成拒绝。
    expect(
      () =>
          answerAiAgentCtlCard(c, approve: null, choice: null, entryId: cardB),
      throwsA(
        isA<CtlFailure>().having((CtlFailure e) => e.status, 'status', 400),
      ),
    );
    expect(c.awaitingConfirm, isTrue);

    answerAiAgentCtlCard(c, approve: false, choice: null, entryId: cardB);
    await pumpEventQueue();
    expect(deleted, <String>['a.epub']);

    // 旧调用方不带 id：答当前那张。
    expect(c.awaitingConfirm, isTrue);
    answerAiAgentCtlCard(c, approve: true, choice: null, entryId: null);
    await turn;
    expect(deleted, <String>['a.epub', 'c.epub']);

    // 没有待答卡片：409。
    expect(
      () => answerAiAgentCtlCard(c, approve: true, choice: null, entryId: null),
      throwsA(
        isA<CtlFailure>().having((CtlFailure e) => e.status, 'status', 409),
      ),
    );
  });

  test('取消会话：待答的确认卡片按拒绝收尾，不替用户同意', () async {
    final AiAgentController c = controller(<AiChatTurn>[
      _call('files.delete', <String, Object?>{'name': 'b.epub'}),
    ]);
    final Future<void> turn = c.send('删掉 b.epub');
    await pumpEventQueue();
    c.cancel();
    await turn;
    expect(deleted, isEmpty);
  });

  group('多会话（反馈 uILXKiYRhl）', () {
    late int now;
    DateTime tick() => DateTime.fromMillisecondsSinceEpoch(now += 1000);

    setUp(() => now = 1700000000000);

    List<String> ids(List<AiAgentSessionSummary> list) =>
        list.map((AiAgentSessionSummary s) => s.id).toList();

    test('新建 / 列表 / 切换续接 / 重命名不被重存冲掉 / 删当前会话', () async {
      final AiAgentController c = controller(const <AiChatTurn>[], clock: tick);
      addTearDown(c.dispose);
      int revisions = 0;
      c.sessionsRevision.addListener(() => revisions++);
      expect(c.sessionLibrary, same(c));
      expect(c.currentSessionUnsaved, isTrue);

      await c.send('第一场：把字幕调大');
      final String first = c.currentSessionId!;
      expect(c.currentSessionUnsaved, isFalse);
      await c.newSession();
      expect(c.currentSessionId, isNull);
      expect(c.currentSessionUnsaved, isTrue);
      await c.send('第二场');
      final String second = c.currentSessionId!;
      expect(second, isNot(first));
      expect(ids(await c.listSessions()), <String>[second, first]);
      expect(revisions, greaterThan(0));

      // 切回第一场：条目原样恢复，能接着说。
      expect(await c.switchToSession(first), isTrue);
      expect(c.currentSessionId, first);
      expect(
        c.entries
            .where((AgentEntry e) => e.kind == AgentEntryKind.user)
            .map((AgentEntry e) => e.text),
        <String>['第一场：把字幕调大'],
      );
      // 切到的就是当前这场：什么都不做。
      expect(await c.switchToSession(first), isTrue);
      expect(await c.switchToSession('missing'), isFalse);
      expect(c.currentSessionId, first, reason: '切换失败不动当前会话');

      // 重命名后再说一句：标题保持用户改的，updatedAt 前移到列表最前。
      await c.renameSession(first, '  字幕设置  ');
      await c.renameSession(first, '   ');
      await c.send('再大一点');
      final AiAgentSessionRow row = (await db.getAiAgentSession(first))!;
      expect(row.title, '字幕设置');
      expect(
        (await c.listSessions()).first,
        isA<AiAgentSessionSummary>()
            .having((AiAgentSessionSummary s) => s.id, 'id', first)
            .having((AiAgentSessionSummary s) => s.title, 'title', '字幕设置'),
      );

      // 删当前这场：换成新对话，存档没了，另一场还在。
      await c.deleteSession(first);
      expect(c.currentSessionId, isNull);
      expect(await db.getAiAgentSession(first), isNull);
      expect(ids(await c.listSessions()), <String>[second]);
    });

    test('BUG-4067：互联 host 替已配对设备跑的会话进本机会话列表，标发起设备名', () async {
      final AiAgentController c = controller(const <AiChatTurn>[], clock: tick);
      addTearDown(c.dispose);
      await c.send('本机的会话');
      final String local = c.currentSessionId!;
      await db.upsertPairedPeer(
        FushiPairedPeersCompanion.insert(
          peerId: 'phone-1',
          deviceName: const Value<String?>(' Pixel '),
          token: 'tok',
          pairedAtMs: 1,
        ),
      );
      // 与 host 的远端会话同一个写入口、同一个 Profile 归属。
      for (final (String id, String origin) in <(String, String)>[
        ('remote-1', 'phone-1'),
        ('remote-2', 'gone-peer'),
      ]) {
        await db.saveAiAgentSessionSnapshot(
          id: id,
          title: '对端的会话',
          scene: kAiAgentRemoteScene,
          payloadJson: '{}',
          totalTokens: 0,
          createdAt: 1,
          updatedAt: now + (id == 'remote-1' ? 60000 : 30000),
          originPeerId: origin,
        );
      }
      final List<AiAgentSessionSummary> listed = await c.listSessions();
      expect(ids(listed), <String>['remote-1', 'remote-2', local]);
      expect(listed[0].originDeviceName, 'Pixel');
      expect(listed[1].originPeerId, 'gone-peer');
      expect(listed[1].originDeviceName, isNull, reason: '配对已解除：认不出名字');
      expect(listed[2].originPeerId, isEmpty);
    });

    test('同一场会话只许一处打开：已配对设备正经互联开着 → 本机不续接、不删', () async {
      final AgentLiveSessions live = AgentLiveSessions();
      final AiAgentController c = controller(
        const <AiChatTurn>[],
        clock: tick,
        live: live,
      );
      addTearDown(c.dispose);
      await c.send('第一场');
      final String first = c.currentSessionId!;
      expect(live.contains(first), isTrue, reason: '手上这场占着');
      await c.newSession();
      expect(live.contains(first), isFalse, reason: '换走就释放');

      // 手机经互联续接了它（host 侧占用）。
      expect(live.claim(first), isTrue);
      expect(await c.switchToSession(first), isFalse);
      expect(c.currentSessionId, isNot(first));
      expect(await c.deleteSession(first), isFalse);
      expect(await db.getAiAgentSession(first), isNotNull);

      live.release(first);
      expect(await c.switchToSession(first), isTrue);
      expect(c.currentSessionId, first);
      expect(live.claim(first), isFalse, reason: '本机开着时远端开不了第二份');
      expect(await c.deleteSession(first), isTrue);
      expect(live.contains(first), isFalse);
    });

    test('删掉正在跑的会话：收尾存档不把它写回，操作记录保留', () async {
      final AiAgentController c = controller(<AiChatTurn>[
        _call('settings.set', <String, Object?>{
          'key': 'subtitle.size',
          'value': '28',
        }),
        const AiChatTurn(text: '好的', toolCalls: <AiChatToolCall>[]),
        _call('files.delete', <String, Object?>{'name': 'c.epub'}),
      ], clock: tick);
      addTearDown(c.dispose);
      await c.send('调大字幕');
      final String id = c.currentSessionId!;
      expect(await db.getAiAgentSession(id), isNotNull);

      final Future<void> turn = c.send('删掉 c.epub');
      await pumpEventQueue();
      expect(c.host.awaitingConfirm, isTrue);
      await c.deleteSession(id);
      await turn;
      expect(deleted, isEmpty, reason: '删会话按取消收尾，不替用户同意');
      expect(await db.getAiAgentSession(id), isNull);
      expect(
        (await db.listAiAgentActions()).map((AiAgentActionRow r) => r.opId),
        contains('settings.set'),
        reason: '操作记录不随会话删除，仍可在「AI 操作记录」里撤销',
      );
    });

    test('会话按 Profile 归属：列表只列当前 Profile 的；切过 Profile 再打开换新对话', () async {
      final int a = await db.insertProfile(
        ProfilesCompanion.insert(
          name: 'A',
          uid: const Value<String?>('uid-a'),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      final int b = await db.insertProfile(
        ProfilesCompanion.insert(
          name: 'B',
          uid: const Value<String?>('uid-b'),
          createdAt: 2,
          updatedAt: 2,
        ),
      );
      await db.setPref(kActiveProfileIdPrefKey, '$a');
      final AiAgentController c = controller(const <AiChatTurn>[], clock: tick);
      addTearDown(c.dispose);

      await c.send('A 的会话');
      final String sessionA = c.currentSessionId!;
      expect((await db.getAiAgentSession(sessionA))!.profileUid, 'uid-a');

      await db.setPref(kActiveProfileIdPrefKey, '$b');
      expect(await c.listSessions(), isEmpty);
      await c.syncWithActiveProfile();
      expect(c.currentSessionId, isNull, reason: '手上这场属于 A，换成新对话');
      await c.send('B 的会话');
      final String sessionB = c.currentSessionId!;
      expect(ids(await c.listSessions()), <String>[sessionB]);
      // 同一 Profile 下再打开：不换。
      await c.syncWithActiveProfile();
      expect(c.currentSessionId, sessionB);

      await db.setPref(kActiveProfileIdPrefKey, '$a');
      expect(ids(await c.listSessions()), <String>[sessionA]);
      // 续接 A 的会话后在 A 里接着说：归属仍是 A。
      expect(await c.switchToSession(sessionA), isTrue);
      await c.send('接着说');
      expect((await db.getAiAgentSession(sessionA))!.profileUid, 'uid-a');
    });
  });

  group('续接时重新盯存档里仍是 running 的长任务', () {
    late Future<OpTaskStatus> Function(String taskId) status;
    late int reads;
    late int llmRequests;

    /// 第几次模型请求（从 1 数）要等这个 Future 才放行。
    late Map<int, Future<void>> llmGates;

    setUp(() {
      reads = 0;
      llmRequests = 0;
      llmGates = <int, Future<void>>{};
      status = (String taskId) async => const OpTaskStatus(terminal: false);
    });

    AiAgentController taskController(List<AiChatTurn> turns) {
      // 一个模型替身贯穿各场会话：续接时控制器会再要一次模型，剧本接着往下走。
      final AgentLlm llm = _CountingLlm(_StubLlm(turns), () async {
        llmRequests++;
        await llmGates[llmRequests];
      });
      return AiAgentController.forTesting(
        database: db,
        settings: _Settings(<AiProviderConfig>[
          AiProviderConfig(
            id: 'p1',
            presetId: 'openai',
            name: 'test',
            baseUrl: Uri.parse('https://api.openai.com/v1'),
            apiKeys: const <AiApiKey>[AiApiKey('sk-test')],
            model: 'gpt-test',
            protocol: AiWireProtocol.openAiCompatible,
          ),
        ]),
        opContext: OpContext(ref: _UnusedRef()),
        invoker: _invoker(
          store,
          deleted,
          taskStatus: (String taskId) {
            reads++;
            return status(taskId);
          },
        ),
        llmFactory: (AiProviderConfig _) => llm,
        taskPollInterval: const Duration(milliseconds: 5),
      );
    }

    AgentEntry taskEntry(AiAgentController c) =>
        c.entries.firstWhere((AgentEntry e) => e.taskId == 't1');

    List<AgentEntry> notices(AiAgentController c) => c.entries
        .where((AgentEntry e) => e.errorCode == AgentStopCode.taskFinished)
        .toList();

    Future<String?> archivedTaskState(String sessionId) async {
      final Map<String, Object?> payload = Map<String, Object?>.from(
        jsonDecode((await db.getAiAgentSession(sessionId))!.payloadJson) as Map,
      );
      for (final Object? e in payload['entries']! as List) {
        if ((e! as Map)['taskId'] == 't1') {
          return (e as Map)['taskState'] as String?;
        }
      }
      return null;
    }

    Future<void> until(Future<bool> Function() ready) async {
      await untilRealAsync(
        ready,
        what: 'agent 条件',
        interval: const Duration(milliseconds: 2),
      );
    }

    /// 起一个长任务、对话存档后切走（任务还在跑）；返回那场会话的 id。
    Future<String> startTaskThenLeave(AiAgentController c) async {
      await c.send('开始任务');
      expect(taskEntry(c).taskState, 'running');
      final String sessionId = c.currentSessionId!;
      await c.newSession();
      expect(c.toolbox.tasks.watchCount, 0, reason: '会话离开内存，它的轮询停下');
      expect(await archivedTaskState(sessionId), 'running');
      return sessionId;
    }

    test('任务在存档后结束：续接后条目进终态、插通知、自动续一轮并落盘', () async {
      final AiAgentController c = taskController(<AiChatTurn>[
        _call('jobs.start', const <String, Object?>{}),
      ]);
      addTearDown(c.dispose);
      final String sessionId = await startTaskThenLeave(c);
      final int requestsBefore = llmRequests;
      final int readsBefore = reads;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reads, readsBefore, reason: '切走之后不再轮询');

      status = (String taskId) async => const OpTaskStatus(
        terminal: true,
        succeeded: true,
        summary: 'job finished',
      );
      expect(await c.resume(sessionId), isTrue);
      await until(
        () async => !c.running && await archivedTaskState(sessionId) == 'done',
      );
      expect(taskEntry(c).taskState, 'done');
      expect(notices(c).single.text, 'job finished');
      expect(notices(c).single.status, AgentEntryStatus.done);
      expect(llmRequests, requestsBefore + 1, reason: '自动续了一轮');
      expect(c.toolbox.tasks.watchCount, 0);
    });

    test('任务已不存在（状态路由 404）：按失败收尾、续一轮并落盘', () async {
      final AiAgentController c = taskController(<AiChatTurn>[
        _call('jobs.start', const <String, Object?>{}),
      ]);
      addTearDown(c.dispose);
      final String sessionId = await startTaskThenLeave(c);
      final int requestsBefore = llmRequests;
      status = (String taskId) async =>
          throw CtlFailure.notFound('no task $taskId');
      expect(await c.resume(sessionId), isTrue);
      await until(
        () async =>
            !c.running && await archivedTaskState(sessionId) == 'failed',
      );
      expect(taskEntry(c).taskState, 'failed');
      expect(notices(c).single.status, AgentEntryStatus.failed);
      expect(llmRequests, requestsBefore + 1);
    });

    test('任务还在跑：来回切换 / 重复续接只有一条轮询；结束只续一轮；dispose 后不再轮询', () async {
      final AiAgentController c = taskController(<AiChatTurn>[
        _call('jobs.start', const <String, Object?>{}),
      ]);
      final String sessionId = await startTaskThenLeave(c);
      final int requestsBefore = llmRequests;
      expect(await c.resume(sessionId), isTrue);
      expect(await c.resume(sessionId), isTrue, reason: '已是当前这场');
      expect(c.toolbox.tasks.watchCount, 1);
      // 切到别的会话再切回来。
      await c.newSession();
      expect(c.toolbox.tasks.watchCount, 0);
      expect(await c.switchToSession(sessionId), isTrue);
      expect(c.toolbox.tasks.watchCount, 1);
      // 屏障：任务轮询已读满三次，这段时间里本该发生的模型请求都已发生（断言的是没发）。
      await until(() async => reads >= 3);
      expect(llmRequests, requestsBefore, reason: '任务没结束，不发模型请求');
      expect(notices(c), isEmpty);

      status = (String taskId) async =>
          const OpTaskStatus(terminal: true, succeeded: true, summary: 'ok');
      await until(
        () async => !c.running && await archivedTaskState(sessionId) == 'done',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(notices(c), hasLength(1));
      expect(llmRequests, requestsBefore + 1, reason: '同一个任务只续一轮');

      c.dispose();
      final int readsAtDispose = reads;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reads, readsAtDispose);
    });

    test('只读风险的长任务同样被盯到终态：不留「进行中却没人盯」的条目', () async {
      final AiAgentController c = taskController(<AiChatTurn>[
        _call('jobs.probe', const <String, Object?>{}),
        const AiChatTurn(text: 'probing', toolCalls: <AiChatToolCall>[]),
        const AiChatTurn(text: 'probe seen', toolCalls: <AiChatToolCall>[]),
      ]);
      addTearDown(c.dispose);
      await c.send('查一下');
      final AgentEntry entry = c.entries.firstWhere(
        (AgentEntry e) => e.taskId == 'p1',
      );
      expect(entry.taskState, 'running');
      expect(c.toolbox.tasks.watchCount, 1, reason: '标了进行中就一定在盯');
      expect(await db.listAiAgentActions(), isEmpty, reason: '只读操作不记账');

      status = (String taskId) async => const OpTaskStatus(
        terminal: true,
        succeeded: true,
        summary: 'probe finished',
      );
      await until(() async => !c.running && entry.taskState == 'done');
      expect(notices(c).single.toolName, 'jobs.probe');
      expect(notices(c).single.text, 'probe finished');
      expect(c.entries.last.text, 'probe seen');
      expect(c.toolbox.tasks.watchCount, 0);
    });

    test('续接后紧跟着说一句（ai.ask --resume）：排在收尾那一轮后面，两轮都跑完、都落盘', () async {
      final AiAgentController c = taskController(<AiChatTurn>[
        _call('jobs.start', const <String, Object?>{}),
        const AiChatTurn(text: 'started', toolCalls: <AiChatToolCall>[]),
        const AiChatTurn(text: 'task seen', toolCalls: <AiChatToolCall>[]),
        const AiChatTurn(text: 'next done', toolCalls: <AiChatToolCall>[]),
      ]);
      addTearDown(c.dispose);
      final String sessionId = await startTaskThenLeave(c);
      status = (String taskId) async =>
          const OpTaskStatus(terminal: true, succeeded: true, summary: 'ok');
      // 收尾那一轮的模型请求（第 3 次）卡住：这句话到的时候它正在跑。
      final Completer<void> gate = Completer<void>();
      llmGates[3] = gate.future;
      expect(await c.resume(sessionId), isTrue);
      expect(c.sending, isFalse);
      await until(() async => llmRequests == 3);
      expect(c.running, isTrue);
      final Future<void> sent = c.send('接着做下一步');
      expect(c.sending, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        c.entries.where((AgentEntry e) => e.text == '接着做下一步'),
        isEmpty,
        reason: '排在收尾那一轮后面，不抢同一场会话',
      );
      gate.complete();
      await sent;
      expect(c.sending, isFalse);
      final List<String> said = <String>[
        for (final AgentEntry e in c.entries)
          if (e.kind == AgentEntryKind.user ||
              e.kind == AgentEntryKind.assistant)
            '${e.kind.name}:${e.text}',
      ];
      expect(said, <String>[
        'user:开始任务',
        'assistant:started',
        'assistant:task seen',
        'user:接着做下一步',
        'assistant:next done',
      ]);
      expect(await archivedTaskState(sessionId), 'done');
    });

    Future<List<String>> archivedTexts(String sessionId) async {
      final Map<String, Object?> payload = Map<String, Object?>.from(
        jsonDecode((await db.getAiAgentSession(sessionId))!.payloadJson) as Map,
      );
      return <String>[
        for (final Object? e in payload['entries']! as List)
          '${(e! as Map)['text'] ?? ''}',
      ];
    }

    // 排队的那句话（ai.ask --resume 排在收尾那一轮后面）还没轮到，用户就把这场
    // 对话换掉 / 按了停止：它不得随后在已脱离的会话上自己起一轮。
    for (final (
          String how,
          Future<void> Function(AiAgentController c, String otherId) leave,
        )
        in <(String, Future<void> Function(AiAgentController, String))>[
          ('点「新对话」', (AiAgentController c, String _) => c.newSession()),
          (
            '续接别的对话',
            (AiAgentController c, String otherId) async =>
                expect(await c.resume(otherId), isTrue),
          ),
          ('按停止', (AiAgentController c, String _) async => c.cancel()),
        ]) {
      test('排队中$how：排队的话作废，不再发模型请求、不执行工具、不进存档', () async {
        final AiAgentController c = taskController(<AiChatTurn>[
          const AiChatTurn(text: 'other', toolCalls: <AiChatToolCall>[]),
          _call('jobs.start', const <String, Object?>{}),
          const AiChatTurn(text: 'started', toolCalls: <AiChatToolCall>[]),
          const AiChatTurn(text: 'task seen', toolCalls: <AiChatToolCall>[]),
          // 排队的那句若被发出去，模型会让它删文件——不该走到这里。
          _call('files.delete', <String, Object?>{'name': 'b.epub'}),
        ]);
        addTearDown(c.dispose);
        await c.send('别的对话');
        final String otherId = c.currentSessionId!;
        await c.newSession();
        final String sessionId = await startTaskThenLeave(c);
        status = (String taskId) async =>
            const OpTaskStatus(terminal: true, succeeded: true, summary: 'ok');
        final Completer<void> gate = Completer<void>();
        llmGates[4] = gate.future;
        expect(await c.resume(sessionId), isTrue);
        await until(() async => llmRequests == 4);
        final Future<AiAgentSendResult> sent = c.send('接着做下一步');
        expect(c.sending, isTrue);

        await leave(c, otherId);
        expect((await sent).fate, AiAgentSendFate.stopped);
        expect(c.sending, isFalse);
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(llmRequests, 4, reason: '排队的话没有发给模型');
        expect(c.host.awaitingConfirm, isFalse, reason: '没有弹出确认卡片');
        expect(deleted, isEmpty);
        expect(await archivedTexts(sessionId), isNot(contains('接着做下一步')));
      });
    }

    test('准备期间（认 Profile / 连 MCP）按停止或换对话：这句话同样作废；之后再说照常', () async {
      final AiAgentController c = taskController(const <AiChatTurn>[]);
      addTearDown(c.dispose);
      final Future<AiAgentSendResult> stopped = c.send('你好');
      c.cancel();
      expect((await stopped).fate, AiAgentSendFate.stopped);
      final Future<AiAgentSendResult> left = c.send('你好');
      await c.newSession();
      expect((await left).fate, AiAgentSendFate.stopped);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(llmRequests, 0);
      expect(c.entries, isEmpty);

      expect((await c.send('你好')).fate, AiAgentSendFate.entered);
      expect(llmRequests, 1);
    });
  });

  group('send 不抛错：话进没进对话（fate）与出没出错（error）分开给', () {
    AiAgentController scripted(
      _ScriptedLlm llm, {
      McpClientToolbox? mcp,
      bool provider = true,
    }) {
      final AiAgentController c = AiAgentController.forTesting(
        database: db,
        settings: _Settings(<AiProviderConfig>[
          if (provider)
            AiProviderConfig(
              id: 'p1',
              presetId: 'openai',
              name: 'test',
              baseUrl: Uri.parse('https://api.openai.com/v1'),
              apiKeys: const <AiApiKey>[AiApiKey('sk-test')],
              model: 'gpt-test',
              protocol: AiWireProtocol.openAiCompatible,
            ),
        ]),
        opContext: OpContext(ref: _UnusedRef()),
        invoker: _invoker(store, deleted),
        llmFactory: (AiProviderConfig _) => llm,
        mcpToolbox: mcp,
      );
      addTearDown(c.dispose);
      return c;
    }

    group('控制通道 ask：这句话的下场随会话状态回包（asks）', () {
      late List<AiAgentController> opened;
      late List<CtlRoute> routes;
      late _ScriptedLlm llm;
      _GatedMcp? mcp;

      setUp(() {
        opened = <AiAgentController>[];
        llm = _ScriptedLlm();
        mcp = null;
        routes = buildAiAgentCtlRoutesFor(
          newController: () {
            final AiAgentController c = scripted(llm, mcp: mcp);
            opened.add(c);
            return c;
          },
          database: () => db,
        );
      });

      Future<Map<String, Object?>> call(
        String method,
        String path, {
        Map<String, Object?> body = const <String, Object?>{},
      }) async {
        for (final CtlRoute route in routes) {
          if (route.method != method) continue;
          final Map<String, String>? params = route.match(path);
          if (params == null) continue;
          final Object? result = await route.invoke(
            CtlCall(method: method, path: path, params: params, body: body),
          );
          return result is Map
              ? Map<String, Object?>.from(result)
              : const <String, Object?>{};
        }
        throw StateError('没有路由 $method $path');
      }

      Future<String?> askState(String sessionId, String askId) async =>
          AgentAskReport.fromWire(
            (await call(
              'GET',
              '/api/admin/ai/agent/sessions/$sessionId',
            ))[kAgentAsksKey],
          )!.stateOf(askId)?.wire;

      Future<void> until(Future<bool> Function() ready) async {
        await untilRealAsync(
          ready,
          what: 'agent 条件',
          interval: const Duration(milliseconds: 2),
        );
      }

      test('接着说：不带选择沿用开对话时的，显式改成外部 AI 就照新的来', () async {
        final MemoryAiRoutes memory = MemoryAiRoutes();
        for (final CtlRoute route in routes) {
          route.bindAiRouteHost(memory.host);
        }
        final CtlRoute ask = routes.firstWhere(
          (CtlRoute r) => r.pattern == '/api/admin/ai/agent/ask',
        );
        Future<Map<String, Object?>> say(Map<String, Object?> body) async =>
            (await ask.invoke(
                  CtlCall(
                    method: 'POST',
                    path: ask.pattern,
                    body: body,
                    origin: CtlCallOrigin.cli,
                  ),
                ))!
                as Map<String, Object?>;
        Matcher fails(String code) => throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code),
        );
        await expectLater(
          say(<String, Object?>{'text': 'a'}),
          fails(kAiRouteRequiredCode),
        );
        final Object? id = (await say(<String, Object?>{
          'text': 'a',
          'aiRoute': 'api',
        }))['sessionId'];
        await until(() async => !opened.last.sending);
        await say(<String, Object?>{'text': 'b', 'sessionId': id});
        await until(() async => !opened.last.sending);
        await expectLater(
          say(<String, Object?>{
            'text': 'c',
            'sessionId': id,
            'aiRoute': 'agent',
          }),
          fails(kAiRouteAgentCode),
        );
        expect(opened, hasLength(1));

        // 只记最近 64 场：更早那场忘掉，接着说时再问一遍，不替用户沿用。
        for (int i = 0; i < 64; i++) {
          await say(<String, Object?>{'text': 'n$i', 'aiRoute': 'api'});
          await until(() async => !opened.last.sending);
        }
        await expectLater(
          say(<String, Object?>{'text': 'd', 'sessionId': id}),
          fails(kAiRouteRequiredCode),
        );
      });

      test('回显 askId；进了对话 → running → delivered；重发同一个 id 不再问', () async {
        llm.gate = Completer<void>();
        final Map<String, Object?> first = await call(
          'POST',
          '/api/admin/ai/agent/ask',
          body: <String, Object?>{'text': '你好', 'askId': 'a1'},
        );
        final String sessionId = first['sessionId']! as String;
        expect(first[kAgentAskIdKey], 'a1');
        await until(() async => await askState(sessionId, 'a1') == 'running');
        // 重发（不带 sessionId，脚本重试的样子）：回同一场，不另开会话、不再问。
        expect(
          await call(
            'POST',
            '/api/admin/ai/agent/ask',
            body: <String, Object?>{'text': '你好', 'askId': 'a1'},
          ),
          first,
        );
        expect(opened, hasLength(1));
        llm.gate!.complete();
        // 屏障：问到 delivered 之前模型请求已经发出。
        await until(() async => await askState(sessionId, 'a1') == 'delivered');
        expect(llm.requests, 1);
        expect(
          opened.single.entries.where(
            (AgentEntry e) => e.kind == AgentEntryKind.user,
          ),
          hasLength(1),
        );
      });

      test('还在准备时被停止：那句话记成 cancelled，没进对话、不发模型请求', () async {
        mcp = _GatedMcp();
        final Map<String, Object?> first = await call(
          'POST',
          '/api/admin/ai/agent/ask',
          body: <String, Object?>{'text': '你好', 'askId': 'a1'},
        );
        final String sessionId = first['sessionId']! as String;
        // 屏障：MCP 进入准备中时会话已排队，随后读到的就是排队态。
        await until(() async => mcp!.preparing);
        final Map<String, Object?> queued = await call(
          'GET',
          '/api/admin/ai/agent/sessions/$sessionId',
        );
        // 准备期间 running 是 false：终端不能只看它，要看这句话自己的下场。
        expect(queued['running'], isFalse);
        expect(await askState(sessionId, 'a1'), 'queued');
        await call('POST', '/api/admin/ai/agent/sessions/$sessionId/cancel');
        expect(await askState(sessionId, 'a1'), 'cancelled');
        expect(AgentAskState.cancelled.entered, isFalse);
        mcp!.ready.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(llm.requests, 0);
        expect(opened.single.entries, isEmpty);
      });

      test('上一句还在执行时再问：409，不记成功', () async {
        llm.gate = Completer<void>();
        final String sessionId =
            (await call(
                  'POST',
                  '/api/admin/ai/agent/ask',
                  body: <String, Object?>{'text': '一', 'askId': 'a1'},
                ))['sessionId']!
                as String;
        await expectLater(
          call(
            'POST',
            '/api/admin/ai/agent/ask',
            body: <String, Object?>{
              'text': '二',
              'askId': 'a2',
              'sessionId': sessionId,
            },
          ),
          throwsA(
            isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 409),
          ),
        );
        llm.gate!.complete();
        await until(() async => await askState(sessionId, 'a1') == 'delivered');
        expect(await askState(sessionId, 'a2'), isNull);
      });

      test('不带 askId 的旧调用方照旧：不回显、不记账；形状不对 400', () async {
        final Map<String, Object?> first = await call(
          'POST',
          '/api/admin/ai/agent/ask',
          body: <String, Object?>{'text': '你好'},
        );
        expect(first.keys, <String>['sessionId']);
        final String sessionId = first['sessionId']! as String;
        // 屏障：会话不再忙说明这一轮已落盘，随后读的会话视图就是收尾后的样子。
        await until(() async => !opened.single.busy);
        expect(
          (await call(
            'GET',
            '/api/admin/ai/agent/sessions/$sessionId',
          ))[kAgentAsksKey],
          isEmpty,
        );
        await expectLater(
          call(
            'POST',
            '/api/admin/ai/agent/ask',
            body: <String, Object?>{'text': '你好', 'askId': 7},
          ),
          throwsA(
            isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
          ),
        );
      });
    });

    test('没指派提供商：回 noProvider，不抛、不开会话', () async {
      final _ScriptedLlm llm = _ScriptedLlm();
      final AiAgentController c = scripted(llm, provider: false);
      final AiAgentSendResult result = await c.send('你好');
      expect((result.fate, result.error), (AiAgentSendFate.noProvider, null));
      expect(result.fate.returnsDraft, isTrue);
      expect((c.session, c.sending, llm.requests), (null, false, 0));
    });

    test('上一句还没有下场时再说一句：回 busy，不抛、不进对话；sending 的变化通知监听者', () async {
      final _ScriptedLlm llm = _ScriptedLlm()..gate = Completer<void>();
      final AiAgentController c = scripted(llm);
      final List<bool> seen = <bool>[];
      c.addListener(() {
        if (seen.isEmpty || seen.last != c.sending) seen.add(c.sending);
      });
      final Future<AiAgentSendResult> first = c.send('第一句');
      expect(c.sending, isTrue);
      final AiAgentSendResult second = await c.send('第二句');
      expect(second.fate, AiAgentSendFate.busy);
      expect(c.sending, isTrue, reason: '第一句还在途');
      llm.gate!.complete();
      expect((await first).fate, AiAgentSendFate.entered);
      expect(c.sending, isFalse);
      expect(seen, <bool>[true, false]);
      expect(
        <String>[
          for (final AgentEntry e in c.entries)
            if (e.kind == AgentEntryKind.user) e.text,
        ],
        <String>['第一句'],
      );
    });

    test('准备出错（连外部工具抛错）：回 failed 带原错，话没进对话、不发模型请求', () async {
      final _ScriptedLlm llm = _ScriptedLlm();
      final StateError boom = StateError('mcp');
      final AiAgentController c = scripted(llm, mcp: _FailingMcp(boom));
      final AiAgentSendResult result = await c.send('你好');
      expect(result.fate, AiAgentSendFate.failed);
      expect(result.error, same(boom));
      expect(result.fate.returnsDraft, isTrue);
      expect(c.entries, isEmpty);
      expect((c.sending, llm.requests), (false, 0));
    });

    test('连外部 MCP server 的那几秒里按停止：话立刻有下场（不等连接）；连接留在后台做完，'
        '下一句接着等同一次连接、不重连', () async {
      final _ScriptedLlm llm = _ScriptedLlm();
      // 真工具箱 + 一个连不上的 server：连接卡到 [answered] 放开才失败。
      final Completer<void> answered = Completer<void>();
      int connects = 0;
      final McpClientToolbox mcp = McpClientToolbox(
        servers: () => const <McpServerConfig>[
          McpServerConfig(
            id: 'm1',
            name: 'slow',
            url: 'https://mcp.example.com/mcp',
          ),
        ],
        connect: (McpServerConfig _) async {
          connects++;
          await answered.future;
          throw const McpClientException('connect_failed', 'unreachable');
        },
      );
      final AiAgentController c = scripted(llm, mcp: mcp);
      final Future<AiAgentSendResult> sent = c.send('你好');
      await untilReal(() => connects != 0, what: 'connects != 0');
      expect((connects, c.sending, c.running), (1, true, false));

      c.cancel();
      final AiAgentSendResult stopped = await sent;
      expect(stopped.fate, AiAgentSendFate.stopped);
      expect(stopped.fate.returnsDraft, isTrue);
      expect(answered.isCompleted, isFalse, reason: '连接还没收尾，下场已经给了');
      expect((c.sending, c.busy), (false, false));

      // 连接还在后台：下一句照常接下，等的是同一次连接。
      final Future<AiAgentSendResult> next = c.send('再说一句');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((connects, c.sending, llm.requests), (1, true, 0));
      answered.complete();
      final AiAgentSendResult entered = await next;
      expect((entered.fate, entered.error), (AiAgentSendFate.entered, null));
      expect((connects, llm.requests), (1, 1));
      expect(
        <String>[
          for (final AgentEntry e in c.entries)
            if (e.kind == AgentEntryKind.user) e.text,
        ],
        <String>['再说一句'],
      );
    });

    test('那一轮里模型客户端以外的异常：话已进对话，回 entered 带原错（不当成没进）', () async {
      final StateError boom = StateError('tool runtime');
      final _ScriptedLlm llm = _ScriptedLlm()..failure = boom;
      final AiAgentController c = scripted(llm);
      final AiAgentSendResult result = await c.send('把字幕调大');
      expect(result.fate, AiAgentSendFate.entered);
      expect(result.error, same(boom));
      expect(result.fate.returnsDraft, isFalse);
      expect(c.entries.single.text, '把字幕调大');
      expect((c.running, c.sending), (false, false));
    });

    test('收尾存档写库失败：话已进对话，回 entered 带存档的错', () async {
      final _ScriptedLlm llm = _ScriptedLlm()..gate = Completer<void>();
      final AiAgentController c = scripted(llm);
      final Future<AiAgentSendResult> sent = c.send('把字幕调大');
      await untilReal(() => llm.requests != 0, what: 'llm.requests != 0');
      expect(llm.requests, 1);
      await db.close();
      llm.gate!.complete();
      final AiAgentSendResult result = await sent;
      expect(result.fate, AiAgentSendFate.entered);
      expect(result.error, isNotNull);
      expect(
        <String>[for (final AgentEntry e in c.entries) e.text],
        <String>['把字幕调大', 'ok'],
      );
      expect(c.sending, isFalse);
    });
  });

  test('参数里的凭据在记账前抹掉（递归），设置键名这类普通 key 不误伤', () {
    expect(
      redactAiAgentArgs(<String, Object?>{
        'key': 'subtitle.size',
        'apiKey': 'sk-1',
        'nested': <String, Object?>{'token': 't', 'value': 3},
        'password': 'p',
      }),
      <String, Object?>{
        'key': 'subtitle.size',
        'apiKey': '<redacted>',
        'nested': <String, Object?>{'token': '<redacted>', 'value': 3},
        'password': '<redacted>',
      },
    );
  });

  test('结果交给模型前抹掉凭据：键名像凭据的、标题像凭据的条目值', () {
    expect(
      redactAiAgentResult(<String, Object?>{
        'providers': <Object?>[
          <String, Object?>{'name': 'x', 'apiKey': 'sk-1', 'model': 'm'},
        ],
        'preferences': <Object?>[
          <String, Object?>{'key': 'pwd', 'title': '密码', 'value': 'hunter2'},
          <String, Object?>{
            'key': 'quality',
            'title': 'Quality',
            'value': 'hd',
          },
        ],
      }),
      <String, Object?>{
        'providers': <Object?>[
          <String, Object?>{'name': 'x', 'apiKey': '<redacted>', 'model': 'm'},
        ],
        'preferences': <Object?>[
          <String, Object?>{'key': 'pwd', 'title': '密码', 'value': '<redacted>'},
          <String, Object?>{
            'key': 'quality',
            'title': 'Quality',
            'value': 'hd',
          },
        ],
      },
    );
  });
}
