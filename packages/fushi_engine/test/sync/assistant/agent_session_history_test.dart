import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart'
    show
        CtlFailure,
        FushiOp,
        OpArgs,
        OpRisk,
        OpSpec,
        OpTaskStatus,
        OpTaskWatcher;
import 'package:fushi_core/fushi_core.dart' show AiAgentSessionSummary;
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_session_archive.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/assistant/host_assistant_routes.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// BUG-4067：互联 host 的远端 AI 助手会话历史——按发起设备存档，已配对设备只能列 /
/// 续接 / 改名 / 删除自己发起的；共享口令认不出设备、看不到任何历史；同一场会话
/// 一个进程里只许一处打开。
class _StubLlm implements AgentLlm {
  _StubLlm(List<String> replies) : _replies = Queue<String>.of(replies);

  final Queue<String> _replies;
  final List<List<AiChatMessage>> seen = <List<AiChatMessage>>[];

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools,
  ) async {
    seen.add(List<AiChatMessage>.of(messages));
    if (_replies.isEmpty) throw const AiChatFailure('empty_response');
    return AiChatTurn(
      text: _replies.removeFirst(),
      toolCalls: const <AiChatToolCall>[],
      usage: const AiChatUsage(inputTokens: 1, outputTokens: 1),
    );
  }
}

/// 第一次照常答，之后的请求一直挂着（模拟 host 还在跑这一轮）。
class _HangingLlm implements AgentLlm {
  int calls = 0;

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools,
  ) {
    calls++;
    if (calls > 1) return Completer<AiChatTurn>().future;
    return Future<AiChatTurn>.value(
      AiChatTurn(
        text: 'a$calls',
        toolCalls: const <AiChatToolCall>[],
        usage: const AiChatUsage(inputTokens: 1, outputTokens: 1),
      ),
    );
  }
}

/// 第 n 次请求（1 起）等 [gates] 里对应的闸放开才答（模拟一轮正在跑）。
class _GatedLlm implements AgentLlm {
  final Map<int, Completer<void>> gates = <int, Completer<void>>{};
  final List<List<AiChatMessage>> seen = <List<AiChatMessage>>[];

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools,
  ) async {
    seen.add(List<AiChatMessage>.of(messages));
    final int n = seen.length;
    await gates[n]?.future;
    return AiChatTurn(
      text: 'g$n',
      toolCalls: const <AiChatToolCall>[],
      usage: const AiChatUsage(inputTokens: 1, outputTokens: 1),
    );
  }
}

class _Toolbox implements AgentToolbox {
  @override
  List<AgentToolSpec> residentTools() => const <AgentToolSpec>[];

  @override
  List<AgentToolSpec> searchTools(String query, {int limit = 12}) =>
      const <AgentToolSpec>[];

  @override
  AgentToolSpec? describeTool(String name) => null;

  @override
  Future<AgentToolResult> execute(AgentToolInvocation invocation) async =>
      const AgentToolResult.ok(<String, Object?>{});

  @override
  Future<AgentUndoResult> undo(String actionId) async =>
      const AgentUndoResult(AgentUndoStatus.notUndoable);
}

/// 内存版存档（与 [DatabaseAgentSessionHistory] 同一语义：发起设备首次落库定下）。
class _MemoryHistory implements AgentSessionHistoryStore {
  final Map<String, String> peers = <String, String>{
    'tok-phone': 'phone',
    'tok-tablet': 'tablet',
  };
  final Map<String, AgentArchivedSession> rows =
      <String, AgentArchivedSession>{};
  int clock = 100;

  @override
  Future<String?> peerIdForToken(String peerToken) async => peers[peerToken];

  @override
  Future<void> save(
    AgentSession session, {
    required String originPeerId,
  }) async {
    final AgentArchivedSession? old = rows[session.id];
    rows[session.id] = AgentArchivedSession(
      id: session.id,
      title: old?.title ?? aiAgentSessionTitleOf(session),
      scene: kAiAgentRemoteScene,
      originPeerId: old?.originPeerId ?? originPeerId,
      createdAt: old?.createdAt ?? clock,
      updatedAt: ++clock,
      totalTokens: session.totalTokens,
      // 过一遍 JSON：与库里存的是同一形状。
      payload: Map<String, Object?>.from(
        jsonDecode(jsonEncode(session.toJson())) as Map,
      ),
    );
  }

  @override
  Future<List<AiAgentSessionSummary>> list(String originPeerId) async =>
      <AiAgentSessionSummary>[
        for (final AgentArchivedSession r
            in rows.values.toList()..sort(
              (AgentArchivedSession a, AgentArchivedSession b) =>
                  b.updatedAt.compareTo(a.updatedAt),
            ))
          if (r.originPeerId == originPeerId)
            AiAgentSessionSummary(
              id: r.id,
              title: r.title,
              scene: r.scene,
              profileUid: '',
              totalTokens: r.totalTokens,
              createdAt: r.createdAt,
              updatedAt: r.updatedAt,
              originPeerId: r.originPeerId,
            ),
      ];

  @override
  Future<AgentArchivedSession?> load(String id) async => rows[id];

  @override
  Future<bool> rename(String id, String title) async {
    final AgentArchivedSession? r = rows[id];
    if (r == null || title.trim().isEmpty) return false;
    rows[id] = AgentArchivedSession(
      id: r.id,
      title: title.trim(),
      scene: r.scene,
      originPeerId: r.originPeerId,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
      totalTokens: r.totalTokens,
      payload: r.payload,
    );
    return true;
  }

  @override
  Future<void> delete(String id) async => rows.remove(id);
}

const HostAssistantCaller _phone = HostAssistantCaller(peerToken: 'tok-phone');
const HostAssistantCaller _tablet = HostAssistantCaller(
  peerToken: 'tok-tablet',
);

/// 端点表的门要的「认人」：`x-test-peer` 头里是设备口令就是那台已配对设备，没有这个头就是共享口令
/// （认得出是合法调用方、认不出是哪台设备）。
class _Authority implements InterconnectGateAuthority {
  final LibraryMediaStreams _streams = LibraryMediaStreams(
    now: DateTime.now,
    libraryConnection: () => null,
  );

  @override
  bool get tlsEnabled => false;

  @override
  Future<InterconnectCaller?> authenticate(shelf.Request request) async {
    final String? peer = request.headers['x-test-peer'];
    return InterconnectCaller(
      credentialFingerprint: 'fp-${peer ?? 'shared'}',
      password: peer ?? 'shared',
      sharedCredential: peer == null,
      isPairedPeer: () async => peer != null,
    );
  }

  @override
  InterconnectRequest request(shelf.Request raw, String path) =>
      InterconnectRequest(
        raw: raw,
        path: path,
        hostId: null,
        streams: _streams,
      );
}

Future<void> _until(bool Function() ready) async {
  for (int i = 0; i < 200; i++) {
    if (ready()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('condition never became true');
}

List<String> _texts(HostAssistantSession s) => <String>[
  for (final Object? e in s.snapshot()['entries']! as List)
    '${(e! as Map)['kind']}:${(e as Map)['text'] ?? ''}',
];

void main() {
  late _MemoryHistory history;
  late AgentLiveSessions live;
  late int nextId;
  late _StubLlm llm;

  AgentAssistantHost host({bool withHistory = true}) => AgentAssistantHost(
    blocker: () async => null,
    source: 'test',
    history: withHistory ? history : null,
    live: live,
    newSessionId: () => 'rm${nextId++}',
    open: (String locale) async =>
        AgentSessionParts(llm: llm, toolbox: _Toolbox()),
  );

  Future<HostAssistantSession> talk(
    AgentAssistantHost h,
    HostAssistantCaller caller,
    String text,
  ) async {
    final HostAssistantSession s = await h.open(
      kHostAssistantFeatureAgent,
      locale: 'zh',
      caller: caller,
    );
    await s.act(<String, Object?>{'type': 'text', 'text': text});
    await _until(
      () => s.snapshot()['running'] == false && _texts(s).length > 1,
    );
    return s;
  }

  setUp(() {
    history = _MemoryHistory();
    live = AgentLiveSessions();
    nextId = 1;
    llm = _StubLlm(<String>['a1', 'a2', 'a3', 'a4']);
  });

  test('能力位：有存档才宣告 agentHistory 协议版本；老装配（无存档）不宣告', () async {
    expect(
      (await host().capability())[kHostAssistantAgentHistoryKey],
      kHostAssistantAgentHistoryVersion,
    );
    expect(
      (await host(
        withHistory: false,
      ).capability()).containsKey(kHostAssistantAgentHistoryKey),
      isFalse,
    );
    expect(
      host(withHistory: false).hasHistory(kHostAssistantFeatureAgent),
      isFalse,
    );
  });

  test('按发起设备存档与列出；别的设备看不到，共享口令一律 403', () async {
    final AgentAssistantHost h = host();
    final HostAssistantSession mine = await talk(h, _phone, '手机问的');
    await mine.close();
    final HostAssistantSession anon = await talk(
      h,
      HostAssistantCaller.anonymous,
      '共享口令问的',
    );
    await anon.close();

    expect(history.rows['rm1']!.originPeerId, 'phone');
    expect(history.rows['rm2']!.originPeerId, '', reason: '认不出设备就不归属');
    final List<Map<String, Object?>> listed = await h.listHistory(
      kHostAssistantFeatureAgent,
      _phone,
    );
    expect(listed.map((Map<String, Object?> s) => s['id']), <String>['rm1']);
    expect(listed.single['title'], '手机问的');
    expect(() => jsonEncode(listed), returnsNormally);
    expect(await h.listHistory(kHostAssistantFeatureAgent, _tablet), isEmpty);
    await expectLater(
      () => h.listHistory(
        kHostAssistantFeatureAgent,
        HostAssistantCaller.anonymous,
      ),
      throwsA(isA<HostAssistantPeerRequired>()),
    );
    await expectLater(
      () => h.listHistory(
        kHostAssistantFeatureAgent,
        const HostAssistantCaller(peerToken: 'revoked'),
      ),
      throwsA(isA<HostAssistantPeerRequired>()),
      reason: '已吊销的口令认不出设备',
    );
  });

  test('续接：读回整场对话接着说（模型拿到之前的历史）；别的设备续不了', () async {
    final AgentAssistantHost h = host();
    final HostAssistantSession first = await talk(h, _phone, '第一句');
    await first.close();
    expect(live.contains('rm1'), isFalse, reason: '关了就释放占用');

    await expectLater(
      () => h.resume(
        kHostAssistantFeatureAgent,
        'rm1',
        locale: 'zh',
        caller: _tablet,
      ),
      throwsA(isA<HostAssistantHistoryNotFound>()),
    );
    final HostAssistantSession resumed = await h.resume(
      kHostAssistantFeatureAgent,
      'rm1',
      locale: 'zh',
      caller: _phone,
    );
    expect(resumed.snapshot()['id'], 'rm1');
    expect(_texts(resumed), <String>['user:第一句', 'assistant:a1']);
    await resumed.act(<String, Object?>{'type': 'text', 'text': '第二句'});
    await _until(
      () =>
          resumed.snapshot()['running'] == false && _texts(resumed).length == 4,
    );
    expect(
      llm.seen.last.map((AiChatMessage m) => m.content).join('|'),
      allOf(contains('第一句'), contains('a1'), contains('第二句')),
    );
    await resumed.close();
    expect(
      (history.rows['rm1']!.payload['entries']! as List).length,
      4,
      reason: '续接后的几轮照样存回同一场',
    );
    expect(history.rows['rm1']!.originPeerId, 'phone');
  });

  test('同一场会话只许一处打开：别处占着 → in_use；同一台设备重开 → 接管旧连接', () async {
    final AgentAssistantHost h = host();
    final HostAssistantSessions table = HostAssistantSessions(h);
    final Map<String, Object?> opened = await table.open(
      kHostAssistantFeatureAgent,
      locale: 'zh',
      caller: _phone,
    );
    final String oldTableId = opened['id']! as String;
    await table.act(oldTableId, <String, Object?>{
      'type': 'text',
      'text': 'hi',
    });
    await _until(() => history.rows.containsKey('rm1'));

    // 手机重开 app：旧连接成了遗孤，同一台设备续接同一场 → 接管。
    final Map<String, Object?> again = await table.open(
      kHostAssistantFeatureAgent,
      locale: 'zh',
      caller: _phone,
      resume: 'rm1',
    );
    expect((again['view']! as Map)['id'], 'rm1');
    expect(
      await table.read(oldTableId),
      isNull,
      reason: '被接管的旧连接读到「会话没了」，不对着关掉的会话空转长轮询',
    );
    await table.close(again['id']! as String);

    // host 本机（或别的连接）正开着它：不许再开一份。
    expect(live.claim('rm1'), isTrue);
    await expectLater(
      () => h.resume(
        kHostAssistantFeatureAgent,
        'rm1',
        locale: 'zh',
        caller: _phone,
      ),
      throwsA(
        isA<HostAssistantUnavailable>().having(
          (HostAssistantUnavailable e) => e.reason,
          'reason',
          kHostAssistantReasonInUse,
        ),
      ),
    );
    await expectLater(
      () => h.deleteHistory(kHostAssistantFeatureAgent, 'rm1', _phone),
      throwsA(isA<HostAssistantUnavailable>()),
      reason: '那边收尾时会把它写回来：不删',
    );
    live.release('rm1');
  });

  test('同一台设备接管时旧连接还有没落盘的条目：续接拿到的是接管后存下的那份', () async {
    final _HangingLlm hanging = _HangingLlm();
    final AgentAssistantHost h = AgentAssistantHost(
      blocker: () async => null,
      source: 'test',
      history: history,
      live: live,
      newSessionId: () => 'rm${nextId++}',
      open: (String locale) async =>
          AgentSessionParts(llm: hanging, toolbox: _Toolbox()),
    );
    final HostAssistantSession old = await h.open(
      kHostAssistantFeatureAgent,
      locale: 'zh',
      caller: _phone,
    );
    await old.act(<String, Object?>{'type': 'text', 'text': '第一句'});
    await _until(
      () =>
          old.snapshot()['running'] == false && history.rows.containsKey('rm1'),
    );
    // 第二轮：host 还在等模型，用户消息只在内存里、没落盘，手机这时断线重开。
    await old.act(<String, Object?>{'type': 'text', 'text': '第二句'});
    await _until(() => hanging.calls == 2);
    expect(_texts(old), contains('user:第二句'));
    expect(
      (history.rows['rm1']!.payload['entries']! as List).length,
      2,
      reason: '前提：第二句还没存进历史',
    );

    final HostAssistantSession resumed = await h.resume(
      kHostAssistantFeatureAgent,
      'rm1',
      locale: 'zh',
      caller: _phone,
    );
    expect((old as AgentAssistantHostSession).isClosed, isTrue);
    expect(
      _texts(resumed),
      containsAllInOrder(<String>['user:第一句', 'assistant:a1', 'user:第二句']),
      reason: '接管前读的旧快照会把第二句盖掉',
    );
    await resumed.close();
    expect(
      (history.rows['rm1']!.payload['entries']! as List)
          .map((Object? e) => (e! as Map)['text'])
          .toList(),
      contains('第二句'),
      reason: '续接会话收尾写回的也带着第二句',
    );
  });

  test('改名 / 删除只认发起设备；删掉开着的那场：关掉且不再写回', () async {
    final AgentAssistantHost h = host();
    final HostAssistantSession s = await talk(h, _phone, '要删的');
    await expectLater(
      () => h.renameHistory(kHostAssistantFeatureAgent, 'rm1', 'x', _tablet),
      throwsA(isA<HostAssistantHistoryNotFound>()),
    );
    await h.renameHistory(kHostAssistantFeatureAgent, 'rm1', ' 新名字 ', _phone);
    expect(history.rows['rm1']!.title, '新名字');
    await expectLater(
      () => h.renameHistory(kHostAssistantFeatureAgent, 'rm1', '  ', _phone),
      throwsArgumentError,
    );
    await expectLater(
      () => h.deleteHistory(kHostAssistantFeatureAgent, 'rm1', _tablet),
      throwsA(isA<HostAssistantHistoryNotFound>()),
    );
    await h.deleteHistory(kHostAssistantFeatureAgent, 'rm1', _phone);
    expect(history.rows, isEmpty);
    expect((s as AgentAssistantHostSession).isClosed, isTrue);
    expect(live.contains('rm1'), isFalse);
    await s.close();
    expect(history.rows, isEmpty, reason: '关闭收尾不把删掉的会话写回');
  });

  group('续接时重新盯存档里仍是 running 的长任务', () {
    const OpSpec job = OpSpec(
      id: 'download.add',
      method: 'POST',
      pattern: '/api/admin/downloads',
      summary: 'Start a download.',
      risk: OpRisk.irreversible,
      longRunning: true,
    );
    // 另一个操作：它的任务与 [job] 的任务可以同名（各自的登记表里才唯一）。
    const OpSpec otherJob = OpSpec(
      id: 'download.verify',
      method: 'POST',
      pattern: '/api/admin/downloads/verify',
      summary: 'Verify a download.',
      risk: OpRisk.irreversible,
      longRunning: true,
    );
    late Future<OpTaskStatus> Function(String taskId) status;
    late Future<OpTaskStatus> Function(String opId, String taskId) statusOf;
    late int reads;
    late List<OpTaskWatcher> watchers;

    setUp(() {
      reads = 0;
      watchers = <OpTaskWatcher>[];
      statusOf = (String opId, String taskId) => status(taskId);
    });

    // 与真实装配同形：每开一场会话一个工具箱 / 一个轮询，会话关闭时停掉。
    AgentAssistantHost taskHost({AgentLlm? model}) => AgentAssistantHost(
      blocker: () async => null,
      source: 'test',
      history: history,
      live: live,
      newSessionId: () => 'rm${nextId++}',
      open: (String locale) async {
        final Map<String, FushiOp> ops = <String, FushiOp>{
          for (final OpSpec spec in <OpSpec>[job, otherJob])
            spec.id: spec.bind(
              handler: (OpArgs args) async => null,
              taskStatus: (String taskId) {
                reads++;
                return statusOf(spec.id, taskId);
              },
            ),
        };
        final OpTaskWatcher tasks = OpTaskWatcher(
          opOf: (String id) => ops[id],
          pollInterval: const Duration(milliseconds: 5),
        );
        watchers.add(tasks);
        return AgentSessionParts(
          llm: model ?? llm,
          toolbox: _Toolbox(),
          tasks: tasks,
          release: tasks.dispose,
        );
      },
    );

    /// 说过一句、存档里带一条仍是 running 的长任务条目的 rm1（任务是那场对话里
    /// 起的，存档时还没结束）。[alsoOtherOp]：另一个操作起的同名任务也还在跑。
    Future<void> archiveWithRunningTask(
      AgentAssistantHost h, {
      bool alsoOtherOp = false,
    }) async {
      await (await talk(h, _phone, '下第三集')).close();
      final AgentArchivedSession row = history.rows['rm1']!;
      history.rows['rm1'] = AgentArchivedSession(
        id: row.id,
        title: row.title,
        scene: row.scene,
        originPeerId: row.originPeerId,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
        totalTokens: row.totalTokens,
        payload: <String, Object?>{
          ...row.payload,
          'entries': <Object?>[
            ...row.payload['entries']! as List,
            <String, Object?>{
              'id': 'rm1-task',
              'kind': 'toolCall',
              'createdAt': 1,
              'toolName': 'download.add',
              'status': 'done',
              'taskId': 't1',
              'taskState': 'running',
            },
            if (alsoOtherOp)
              <String, Object?>{
                'id': 'rm1-task2',
                'kind': 'toolCall',
                'createdAt': 2,
                'toolName': 'download.verify',
                'status': 'done',
                'taskId': 't1',
                'taskState': 'running',
              },
          ],
        },
      );
    }

    /// 等真实时间（轮询按毫秒间隔走，[_until] 的零延时循环等不到下一拍）。
    Future<void> waitFor(bool Function() ready) async {
      for (int i = 0; i < 1000; i++) {
        if (ready()) return;
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      fail('condition never became true');
    }

    Future<HostAssistantSession> resume(AgentAssistantHost h) => h.resume(
      kHostAssistantFeatureAgent,
      'rm1',
      locale: 'zh',
      caller: _phone,
    );

    Map<String, Object?> entryOf(List<Object?> entries, String id) =>
        Map<String, Object?>.from(
          entries.firstWhere((Object? e) => (e! as Map)['id'] == id)! as Map,
        );

    String? archivedTaskState([String entryId = 'rm1-task']) =>
        entryOf(
              history.rows['rm1']!.payload['entries']! as List,
              entryId,
            )['taskState']
            as String?;

    List<Map<String, Object?>> noticesOf(HostAssistantSession s) =>
        <Map<String, Object?>>[
          for (final Object? e in s.snapshot()['entries']! as List)
            if ((e! as Map)['errorCode'] == AgentStopCode.taskFinished)
              Map<String, Object?>.from(e as Map),
        ];

    test('任务在存档后结束：续接后条目进终态、插通知、自动续一轮并落盘', () async {
      final AgentAssistantHost h = taskHost();
      await archiveWithRunningTask(h);
      status = (String taskId) async => const OpTaskStatus(
        terminal: true,
        succeeded: true,
        summary: 'ep3.mkv downloaded',
      );
      final HostAssistantSession resumed = await resume(h);
      await waitFor(
        () =>
            resumed.snapshot()['running'] == false &&
            _texts(resumed).contains('assistant:a2'),
      );
      expect(
        entryOf(
          resumed.snapshot()['entries']! as List,
          'rm1-task',
        )['taskState'],
        'done',
      );
      final Map<String, Object?> notice = noticesOf(resumed).single;
      expect(notice['toolName'], 'download.add');
      expect(notice['status'], 'done');
      expect(notice['text'], 'ep3.mkv downloaded');
      expect(llm.seen, hasLength(2), reason: '没有客户端动作也续了一轮');
      expect(
        llm.seen.last.last.content,
        allOf(contains('Background task update'), contains('t1')),
      );
      // 落盘：存档里那条不再是 running，下次续接不会再问一遍。
      await waitFor(() => archivedTaskState() == 'done');
      await resumed.close();
      final int readsAtClose = reads;
      final HostAssistantSession again = await resume(h);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reads, readsAtClose, reason: '已是终态的任务不再盯');
      expect(llm.seen, hasLength(2));
      await again.close();
    });

    test('任务已不存在（host 重启后任务表清空 → 状态路由 404）：按失败收尾、续一轮并落盘', () async {
      final AgentAssistantHost h = taskHost();
      await archiveWithRunningTask(h);
      status = (String taskId) async =>
          throw CtlFailure.notFound('no task $taskId');
      final HostAssistantSession resumed = await resume(h);
      await waitFor(
        () =>
            resumed.snapshot()['running'] == false &&
            _texts(resumed).contains('assistant:a2'),
      );
      expect(
        entryOf(
          resumed.snapshot()['entries']! as List,
          'rm1-task',
        )['taskState'],
        'failed',
      );
      expect(noticesOf(resumed).single['status'], 'failed');
      expect(noticesOf(resumed).single['text'], 'no task t1');
      await waitFor(() => archivedTaskState() == 'failed');
      await resumed.close();
    });

    test('任务还在跑：续接两次（同一台设备接管）只有一条轮询；结束只续一轮；关闭后不再轮询', () async {
      final AgentAssistantHost h = taskHost();
      await archiveWithRunningTask(h);
      bool terminal = false;
      status = (String taskId) async =>
          OpTaskStatus(terminal: terminal, succeeded: true, summary: 'ok');
      final HostAssistantSession first = await resume(h);
      await waitFor(() => reads >= 2);
      expect(noticesOf(first), isEmpty);
      // 还盯着时同一台设备又续接：旧连接被接管，它那条轮询随之停掉。
      final HostAssistantSession second = await resume(h);
      expect((first as AgentAssistantHostSession).isClosed, isTrue);
      // watchers：[开那场, 第一次续接, 第二次续接]。
      expect(
        <int>[for (final OpTaskWatcher w in watchers) w.watchCount],
        <int>[0, 0, 1],
      );
      expect(llm.seen, hasLength(1), reason: '任务没结束，不发模型请求');

      terminal = true;
      await waitFor(
        () =>
            second.snapshot()['running'] == false &&
            _texts(second).contains('assistant:a2'),
      );
      expect(noticesOf(second), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(llm.seen, hasLength(2), reason: '同一个任务只续一轮');

      await second.close();
      final int readsAtClose = reads;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reads, readsAtClose);
      expect(watchers.every((OpTaskWatcher w) => w.watchCount == 0), isTrue);
    });

    test('两个操作的同名任务并存（同一本书的标注与生成）：续接后两条都被盯，各按各的结局收尾', () async {
      final AgentAssistantHost h = taskHost();
      await archiveWithRunningTask(h, alsoOtherOp: true);
      final Set<String> finished = <String>{};
      statusOf = (String opId, String taskId) async => OpTaskStatus(
        terminal: finished.contains(opId),
        succeeded: opId == 'download.add',
        summary: '$opId $taskId',
      );
      final HostAssistantSession resumed = await resume(h);
      expect(watchers.last.watchCount, 2, reason: '同名但不是同一个任务');

      // 先结束的是另一个操作的那条：只有它进终态，同名的另一条还在盯。
      finished.add('download.verify');
      await waitFor(() => archivedTaskState('rm1-task2') == 'failed');
      expect(archivedTaskState(), 'running');
      expect(watchers.last.watchCount, 1);
      expect(noticesOf(resumed).single['toolName'], 'download.verify');

      finished.add('download.add');
      await waitFor(() => archivedTaskState() == 'done');
      expect(archivedTaskState('rm1-task2'), 'failed');
      expect(
        <String>[
          for (final Map<String, Object?> n in noticesOf(resumed))
            '${n['toolName']} ${n['status']} ${n['text']}',
        ],
        <String>[
          'download.verify failed download.verify t1',
          'download.add done download.add t1',
        ],
      );
      await waitFor(() => resumed.snapshot()['running'] == false);
      await resumed.close();
    });

    test('自动续轮正在跑时客户端说的话排在它后面；自己的上一句没跑完时再说照旧忽略', () async {
      final _GatedLlm gated = _GatedLlm();
      final AgentAssistantHost h = taskHost(model: gated);
      await archiveWithRunningTask(h);
      status = (String taskId) async => const OpTaskStatus(
        terminal: true,
        succeeded: true,
        summary: 'ep3.mkv downloaded',
      );
      // 第 2 次请求 = 续接后的自动续轮，第 3 次 = 排队的那句话。
      gated.gates[2] = Completer<void>();
      gated.gates[3] = Completer<void>();
      final HostAssistantSession resumed = await resume(h);
      await waitFor(() => gated.seen.length == 2);
      expect(resumed.snapshot()['running'], isTrue);

      await resumed.act(<String, Object?>{'type': 'text', 'text': '顺便补字幕'});
      // 已有一句在排队：再说一句是「自己的上一句没跑完」，照旧忽略。
      await resumed.act(<String, Object?>{'type': 'text', 'text': '第二句'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gated.seen, hasLength(2), reason: '续轮没结束，排队的话还没发');
      expect(_texts(resumed), isNot(contains('user:顺便补字幕')));

      gated.gates[2]!.complete();
      await waitFor(() => gated.seen.length == 3);
      expect(
        _texts(resumed),
        containsAllInOrder(<String>['assistant:g2', 'user:顺便补字幕']),
      );
      expect(gated.seen[2].last.content, contains('顺便补字幕'));
      // 这句正在跑：再说一句照旧忽略。
      await resumed.act(<String, Object?>{'type': 'text', 'text': '第三句'});
      gated.gates[3]!.complete();
      await waitFor(
        () =>
            resumed.snapshot()['running'] == false &&
            _texts(resumed).contains('assistant:g3'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gated.seen, hasLength(3));
      expect(
        _texts(resumed).where((String t) => t.startsWith('user:')),
        <String>['user:下第三集', 'user:顺便补字幕'],
      );
      // 排队的那句也落了盘。
      await waitFor(
        () => (history.rows['rm1']!.payload['entries']! as List).any(
          (Object? e) => (e! as Map)['text'] == '顺便补字幕',
        ),
      );
      await resumed.close();
    });

    /// 续接 rm1（任务已结束）、自动续轮卡在第 2 次模型请求上时，客户端排上一句话。
    Future<(HostAssistantSession, _GatedLlm)> queueBehindTaskTurn() async {
      final _GatedLlm gated = _GatedLlm();
      final AgentAssistantHost h = taskHost(model: gated);
      await archiveWithRunningTask(h);
      status = (String taskId) async => const OpTaskStatus(
        terminal: true,
        succeeded: true,
        summary: 'ep3.mkv downloaded',
      );
      gated.gates[2] = Completer<void>();
      final HostAssistantSession resumed = await resume(h);
      await waitFor(() => gated.seen.length == 2);
      await resumed.act(<String, Object?>{'type': 'text', 'text': '顺便补字幕'});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(gated.seen, hasLength(2));
      return (resumed, gated);
    }

    bool archived(String text) =>
        (history.rows['rm1']!.payload['entries']! as List).any(
          (Object? e) => (e! as Map)['text'] == text,
        );

    test('排队中关闭会话：排队的那句话不再发模型请求（也就不执行任何工具）、不进存档，'
        '会话让出后别处可以再开', () async {
      final (HostAssistantSession resumed, _GatedLlm gated) =
          await queueBehindTaskTurn();
      await resumed.close();
      expect(live.contains('rm1'), isFalse);
      // 被关掉的续轮此刻才从模型请求里回来：它停下，排队的那句不得接着起一轮。
      gated.gates[2]!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gated.seen, hasLength(2), reason: '已关闭的会话上不得再有模型请求');
      expect(archived('顺便补字幕'), isFalse);
    });

    test('排队中按停止：续轮停下，排队的那句话作废；之后再说一句照常', () async {
      final (HostAssistantSession resumed, _GatedLlm gated) =
          await queueBehindTaskTurn();
      await resumed.act(<String, Object?>{'type': 'cancel'});
      gated.gates[2]!.complete();
      await waitFor(() => resumed.snapshot()['running'] == false);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(gated.seen, hasLength(2), reason: '按了停止：排队的话不发');
      expect(_texts(resumed), isNot(contains('user:顺便补字幕')));

      await resumed.act(<String, Object?>{'type': 'text', 'text': '现在继续'});
      await waitFor(
        () =>
            resumed.snapshot()['running'] == false &&
            _texts(resumed).contains('assistant:g3'),
      );
      expect(gated.seen, hasLength(3));
      expect(gated.seen[2].last.content, contains('现在继续'));
      await resumed.close();
      expect(archived('顺便补字幕'), isFalse);
      expect(archived('现在继续'), isTrue);
    });

    test('还在跑的任务：关闭会话（没等到结束）后不再轮询，条目留在 running 等下次续接', () async {
      final AgentAssistantHost h = taskHost();
      await archiveWithRunningTask(h);
      status = (String taskId) async => const OpTaskStatus(terminal: false);
      final HostAssistantSession resumed = await resume(h);
      await waitFor(() => reads >= 2);
      await resumed.close();
      final int readsAtClose = reads;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reads, readsAtClose);
      expect(llm.seen, hasLength(1));
      expect(archivedTaskState(), 'running');
    });
  });

  group('路由', () {
    // 走端点表：history 的「要已配对设备」是表上的门，不是 handler 里的判断。
    Future<shelf.Response> call(
      HostAssistantInterconnectModule module,
      String method,
      String path, {
      Object? body,
      HostAssistantCaller caller = HostAssistantCaller.anonymous,
    }) async {
      final String? peer = caller.peerToken;
      final shelf.Response? res =
          await InterconnectModuleTable(<InterconnectHostModule>[module]).serve(
            shelf.Request(
              method,
              Uri.parse('http://host$path'),
              headers: <String, String>{'x-test-peer': ?peer},
              body: body == null ? null : jsonEncode(body),
            ),
            Uri.parse(path).path,
            _Authority(),
          );
      return res!;
    }

    test('history：403 / 200 / PATCH / DELETE；resume 未知 404、别人的 404', () async {
      final AgentAssistantHost h = host();
      final HostAssistantInterconnectModule module =
          HostAssistantInterconnectModule(
            CompositeHostAssistantProvider(<String, HostAssistantProvider>{
              kHostAssistantFeatureAgent: h,
            }),
          );
      final HostAssistantSessions sessions = module.sessions!;
      await (await talk(h, _phone, '路由里的')).close();

      final shelf.Response anon = await call(
        module,
        'GET',
        '/api/assistant/history?feature=agent',
      );
      expect(anon.statusCode, 403);
      expect(
        InterconnectDenial.parseBody(await anon.readAsString()),
        InterconnectDenial.pairedPeerRequired,
      );

      final shelf.Response listed = await call(
        module,
        'GET',
        '/api/assistant/history?feature=agent',
        caller: _phone,
      );
      expect(listed.statusCode, 200);
      final Map<String, Object?> body = Map<String, Object?>.from(
        jsonDecode(await listed.readAsString()) as Map,
      );
      expect((body['sessions']! as List).single, containsPair('id', 'rm1'));

      expect(
        (await call(
          module,
          'GET',
          '/api/assistant/history?feature=videoAcquire',
          caller: _phone,
        )).statusCode,
        anyOf(404, 400),
        reason: '没有历史的 feature 不给历史路由',
      );

      final shelf.Response renamed = await call(
        module,
        'PATCH',
        '/api/assistant/history/rm1',
        body: <String, Object?>{'feature': 'agent', 'title': '改过'},
        caller: _phone,
      );
      expect(renamed.statusCode, 200);
      expect(history.rows['rm1']!.title, '改过');

      final shelf.Response resumed = await call(
        module,
        'POST',
        '/api/assistant/sessions',
        body: <String, Object?>{
          'feature': 'agent',
          'locale': 'zh',
          'resume': 'rm1',
        },
        caller: _phone,
      );
      expect(resumed.statusCode, 200);
      final Map<String, Object?> envelope = Map<String, Object?>.from(
        jsonDecode(await resumed.readAsString()) as Map,
      );
      expect((envelope['view']! as Map)['id'], 'rm1');
      await sessions.close(envelope['id']! as String);

      expect(
        (await call(
          module,
          'POST',
          '/api/assistant/sessions',
          body: <String, Object?>{'feature': 'agent', 'resume': 'rm1'},
          caller: _tablet,
        )).statusCode,
        404,
      );
      expect(
        (await call(
          module,
          'POST',
          '/api/assistant/sessions',
          body: <String, Object?>{'feature': 'agent', 'resume': 'nope'},
          caller: _phone,
        )).statusCode,
        404,
      );
      expect(
        (await call(
          module,
          'POST',
          '/api/assistant/sessions',
          body: <String, Object?>{'feature': 'agent', 'resume': '../x'},
          caller: _phone,
        )).statusCode,
        400,
      );

      // 续接要已配对设备：这条要求由请求体决定，判在门的凭证上——共享口令进不了服务，回与历史路由
      // 同一种 403（连「这场会话在不在」都问不出来）。
      for (final String resume in <String>['rm1', 'nope']) {
        final shelf.Response refused = await call(
          module,
          'POST',
          '/api/assistant/sessions',
          body: <String, Object?>{'feature': 'agent', 'resume': resume},
        );
        expect(refused.statusCode, 403, reason: resume);
        expect(
          (jsonDecode(await refused.readAsString()) as Map)['error'],
          'paired_peer_required',
        );
      }

      final shelf.Response deleted = await call(
        module,
        'DELETE',
        '/api/assistant/history/rm1?feature=agent',
        caller: _phone,
      );
      expect(deleted.statusCode, 200);
      expect(history.rows, isEmpty);
    });

    test('老装配（无存档）：history 404，resume 404，普通开会话照旧', () async {
      final HostAssistantInterconnectModule module =
          HostAssistantInterconnectModule(host(withHistory: false));
      final HostAssistantSessions sessions = module.sessions!;
      expect(
        (await call(
          module,
          'GET',
          '/api/assistant/history?feature=agent',
          caller: _phone,
        )).statusCode,
        404,
      );
      expect(
        (await call(
          module,
          'POST',
          '/api/assistant/sessions',
          body: <String, Object?>{'feature': 'agent', 'resume': 'rm1'},
          caller: _phone,
        )).statusCode,
        404,
      );
      final shelf.Response opened = await call(
        module,
        'POST',
        '/api/assistant/sessions',
        body: <String, Object?>{'feature': 'agent', 'locale': 'zh'},
      );
      expect(opened.statusCode, 200);
      await sessions.dispose();
    });
  });
}
