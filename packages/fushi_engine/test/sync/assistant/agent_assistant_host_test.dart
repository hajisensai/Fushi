import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart' show OpTaskStatus, OpTaskWatcher;
import 'package:fushi_core/fushi_core.dart' show AiAgentSessionSummary;
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_session_archive.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_model_pricing.dart';
import 'package:fushi_engine/sync/assistant/agent_assistant_host.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:test/test.dart';

/// 回放固定回合的 stub 模型。
class _StubLlm implements AgentLlm {
  _StubLlm(List<AiChatTurn> turns) : _turns = Queue<AiChatTurn>.of(turns);

  final Queue<AiChatTurn> _turns;
  int requests = 0;

  /// 第 n 次请求（1 起）等这里对应的闸放开才答（模拟一轮正在跑）。
  final Map<int, Completer<void>> gates = <int, Completer<void>>{};

  @override
  bool get supportsTools => true;

  @override
  AiModelPricing get pricing => const AiModelPricing();

  @override
  Future<AiChatTurn> chat(
    List<AiChatMessage> messages,
    List<AiChatToolSpec> tools,
  ) async {
    requests++;
    await gates[requests]?.future;
    if (_turns.isEmpty) throw const AiChatFailure('empty_response');
    return _turns.removeFirst();
  }
}

AiChatTurn _call(String name, Map<String, Object?> args, {String id = 'c1'}) =>
    AiChatTurn(
      text: '',
      toolCalls: <AiChatToolCall>[
        AiChatToolCall(id: id, name: agentWireToolName(name), arguments: args),
      ],
      usage: const AiChatUsage(inputTokens: 10, outputTokens: 5),
    );

AiChatTurn _reply(String text) => AiChatTurn(
  text: text,
  toolCalls: const <AiChatToolCall>[],
  usage: const AiChatUsage(inputTokens: 10, outputTokens: 5),
);

class _Toolbox implements AgentToolbox {
  final Map<String, Object?> settings = <String, Object?>{'size': 20};
  final List<String> executed = <String>[];
  final Map<String, Object?> undoPayload = <String, Object?>{};
  int seq = 0;

  static const AgentToolSpec set = AgentToolSpec(
    name: 'settings.set',
    description: 'Write a setting.',
    parameters: <String, Object?>{'type': 'object'},
    risk: AgentToolRisk.write,
    undoable: true,
  );
  static const AgentToolSpec wipe = AgentToolSpec(
    name: 'library.file.delete',
    description: 'Delete a file.',
    parameters: <String, Object?>{'type': 'object'},
    risk: AgentToolRisk.irreversible,
  );

  @override
  List<AgentToolSpec> residentTools() => const <AgentToolSpec>[set, wipe];

  @override
  List<AgentToolSpec> searchTools(String query, {int limit = 12}) =>
      residentTools();

  @override
  AgentToolSpec? describeTool(String name) =>
      residentTools().where((AgentToolSpec t) => t.name == name).firstOrNull;

  @override
  Future<AgentToolResult> execute(AgentToolInvocation invocation) async {
    executed.add(invocation.name);
    if (invocation.name == set.name) {
      final String id = 'a${++seq}';
      undoPayload[id] = settings['size'];
      settings['size'] = invocation.arguments['value'];
      return AgentToolResult.ok(
        const <String, Object?>{'ok': true},
        actionId: id,
        before: '${undoPayload[id]}',
        after: '${settings['size']}',
      );
    }
    return const AgentToolResult.ok(<String, Object?>{'deleted': true});
  }

  @override
  Future<AgentUndoResult> undo(String actionId) async {
    if (!undoPayload.containsKey(actionId)) {
      return const AgentUndoResult(AgentUndoStatus.notUndoable);
    }
    settings['size'] = undoPayload.remove(actionId);
    return const AgentUndoResult(AgentUndoStatus.done);
  }
}

/// 只记下存了哪几场的存档（这组用例不测历史面，见 agent_session_history_test）。
class _RecordingHistory implements AgentSessionHistoryStore {
  _RecordingHistory(this.saved);

  final List<String> saved;

  @override
  Future<String?> peerIdForToken(String peerToken) async => null;

  @override
  Future<void> save(
    AgentSession session, {
    required String originPeerId,
  }) async => saved.add(session.id);

  @override
  Future<List<AiAgentSessionSummary>> list(String originPeerId) async =>
      const <AiAgentSessionSummary>[];

  @override
  Future<AgentArchivedSession?> load(String id) async => null;

  @override
  Future<bool> rename(String id, String title) async => false;

  @override
  Future<void> delete(String id) async {}
}

/// 让排进微任务 / 事件队列的后台 loop 跑起来，直到 [ready] 成立。
Future<void> _until(bool Function() ready) async {
  for (int i = 0; i < 200; i++) {
    if (ready()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('condition never became true');
}

({AgentAssistantHost host, _Toolbox toolbox, List<int> released}) _host(
  _StubLlm llm, {
  String? blocked,
  List<String>? persisted,
  OpTaskWatcher? tasks,
}) {
  final _Toolbox toolbox = _Toolbox();
  final List<int> released = <int>[];
  final AgentAssistantHost host = AgentAssistantHost(
    blocker: () async => blocked,
    source: 'test',
    toolCount: () => 2,
    history: persisted == null ? null : _RecordingHistory(persisted),
    newSessionId: () => 'rmtest',
    open: (String locale) async => AgentSessionParts(
      llm: llm,
      toolbox: toolbox,
      tasks: tasks,
      release: () => released.add(1),
    ),
  );
  return (host: host, toolbox: toolbox, released: released);
}

Map<String, Object?> _pending(HostAssistantSession s) =>
    Map<String, Object?>.from(s.snapshot()['pending']! as Map);

List<Map<String, Object?>> _entries(HostAssistantSession s) =>
    <Map<String, Object?>>[
      for (final Object? e in s.snapshot()['entries']! as List)
        Map<String, Object?>.from(e! as Map),
    ];

void main() {
  group('AgentAssistantHost', () {
    test('能力位：能开时报 feature 与工具来源 / 数量；开不了报短码', () async {
      final Map<String, Object?> ok = await _host(
        _StubLlm(<AiChatTurn>[]),
      ).host.capability();
      expect(ok['supported'], isTrue);
      expect(ok['features'], <String>[kHostAssistantFeatureAgent]);
      expect(ok[kHostAssistantAgentToolsKey], <String, Object?>{
        'source': 'test',
        'count': 2,
      });
      final Map<String, Object?> blocked = await _host(
        _StubLlm(<AiChatTurn>[]),
        blocked: 'no_provider',
      ).host.capability();
      expect(blocked['supported'], isFalse);
      expect(blocked['features'], isEmpty);
      expect(blocked['reason'], 'no_provider');
      expect(blocked.containsKey(kHostAssistantAgentToolsKey), isFalse);
    });

    test(
      '未知 feature 抛 ArgumentError；被门挡住抛 HostAssistantUnavailable 且不开会话',
      () async {
        final _StubLlm llm = _StubLlm(<AiChatTurn>[]);
        final AgentAssistantHost ok = _host(llm).host;
        await expectLater(
          ok.open('videoAcquire', locale: 'zh'),
          throwsA(isA<ArgumentError>()),
        );
        final AgentAssistantHost blocked = _host(
          llm,
          blocked: 'no_provider',
        ).host;
        await expectLater(
          blocked.open(kHostAssistantFeatureAgent, locale: 'zh'),
          throwsA(
            isA<HostAssistantUnavailable>().having(
              (HostAssistantUnavailable e) => e.reason,
              'reason',
              'no_provider',
            ),
          ),
        );
        expect(llm.requests, 0);
      },
    );

    test('一句话 → 写操作直接执行；快照与语言无关、可 JSON 编码；undo 动作回推 lastUndo', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('settings.set', <String, Object?>{'value': 30}),
        _reply('done'),
      ]);
      final List<String> persisted = <String>[];
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm, persisted: persisted);
      final HostAssistantSession session = await parts.host.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      final int before = session.revision;
      await session.act(<String, Object?>{
        'type': 'text',
        'text': 'bigger subtitles',
        'context': <String, Object?>{'scene': 'video', 'itemTitle': 'X'},
      });
      await _until(
        () =>
            session.snapshot()['running'] == false &&
            _entries(
              session,
            ).any((Map<String, Object?> e) => e['kind'] == 'assistant'),
      );
      expect(session.revision, greaterThan(before));
      expect(parts.toolbox.settings['size'], 30);
      final Map<String, Object?> snap = session.snapshot();
      expect(() => jsonEncode(snap), returnsNormally);
      expect(snap['tokens'], 30);
      expect(snap['undoable'], 1);
      expect(snap['tools'], <String, Object?>{'source': 'test', 'count': 2});
      expect(snap.containsKey('pending'), isFalse);
      final Map<String, Object?> tool = _entries(
        session,
      ).firstWhere((Map<String, Object?> e) => e['kind'] == 'toolCall');
      expect(tool['toolName'], 'settings.set');
      expect(tool['status'], 'done');
      expect(tool['before'], '20');
      expect(tool['after'], '30');
      // 上下文随话注入（条目里不带，进的是发给模型的历史）。
      expect(persisted, isNotEmpty);

      await session.act(<String, Object?>{
        'type': 'undo',
        'entryId': tool['id'],
      });
      await _until(() => session.snapshot().containsKey('lastUndo'));
      final Map<String, Object?> lastUndo = Map<String, Object?>.from(
        session.snapshot()['lastUndo']! as Map,
      );
      expect(lastUndo['seq'], 1);
      expect(lastUndo['results'], <Object?>[
        <String, Object?>{'entryId': tool['id'], 'status': 'done'},
      ]);
      expect(parts.toolbox.settings['size'], 20);
      expect(
        _entries(session).firstWhere(
          (Map<String, Object?> e) => e['id'] == tool['id'],
        )['status'],
        'undone',
      );
      await session.close();
      expect(parts.released, <int>[1]);
    });

    test('长任务结束：只认本场会话；插通知、自动续一轮并存档（没有客户端动作）；关闭后不再续', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _reply('started'),
        _reply('task seen'),
      ]);
      final List<String> persisted = <String>[];
      final OpTaskWatcher tasks = OpTaskWatcher(opOf: (String _) => null);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm, persisted: persisted, tasks: tasks);
      final HostAssistantSession session = await parts.host.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      await session.act(<String, Object?>{'type': 'text', 'text': 'download'});
      await _until(
        () => session.snapshot()['running'] == false && persisted.isNotEmpty,
      );
      final int savedBefore = persisted.length;
      const OpTaskStatus done = OpTaskStatus(
        terminal: true,
        succeeded: true,
        summary: 'download finished',
      );

      // 别的会话的任务：不动这场对话，不发模型请求，不存档。
      tasks.onFinished!('other', 'download.add', 't1', done);
      await Future<void>.delayed(Duration.zero);
      expect(llm.requests, 1);
      expect(persisted.length, savedBefore);
      expect(
        _entries(
          session,
        ).any((Map<String, Object?> e) => e['kind'] == 'notice'),
        isFalse,
      );

      tasks.onFinished!('rmtest', 'download.add', 't1', done);
      await _until(() => llm.requests == 2 && persisted.length > savedBefore);
      final Map<String, Object?> notice = _entries(
        session,
      ).firstWhere((Map<String, Object?> e) => e['kind'] == 'notice');
      expect(notice['errorCode'], AgentStopCode.taskFinished);
      expect(notice['toolName'], 'download.add');
      expect(notice['text'], 'download finished');
      expect(
        _entries(
          session,
        ).any((Map<String, Object?> e) => e['text'] == 'task seen'),
        isTrue,
      );

      // 续的那一轮模型出错（回合已用完）：仍然存档，不留未处理的异常。
      final int savedAfterFirst = persisted.length;
      tasks.onFinished!('rmtest', 'download.add', 't2', done);
      await _until(
        () => llm.requests == 3 && persisted.length > savedAfterFirst,
      );

      await session.close();
      final int requestsAtClose = llm.requests;
      final int savedAtClose = persisted.length;
      tasks.onFinished!('rmtest', 'download.add', 't3', done);
      await Future<void>.delayed(Duration.zero);
      expect(llm.requests, requestsAtClose);
      expect(persisted.length, savedAtClose);
    });

    test('不可逆操作：快照报 pending confirm；客户端同意后才执行', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('library.file.delete', <String, Object?>{'path': '/a'}),
        _reply('deleted'),
      ]);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm);
      final HostAssistantSession session = await parts.host.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      await session.act(<String, Object?>{'type': 'text', 'text': 'delete a'});
      await _until(() => session.snapshot().containsKey('pending'));
      final Map<String, Object?> pending = _pending(session);
      expect(pending['kind'], kAgentPendingConfirm);
      final Map<String, Object?> card = _entries(
        session,
      ).firstWhere((Map<String, Object?> e) => e['id'] == pending['entryId']);
      expect(card['kind'], 'confirm');
      expect(card['status'], 'pending');
      expect(parts.toolbox.executed, isEmpty);
      // 没有待答候选卡片时的 answerChoice 原样忽略。
      await session.act(<String, Object?>{
        'type': 'answerChoice',
        'choice': 'x',
      });
      await session.act(<String, Object?>{
        'type': 'answerConfirm',
        'approve': true,
      });
      await _until(() => session.snapshot()['running'] == false);
      expect(parts.toolbox.executed, <String>['library.file.delete']);
      expect(session.snapshot().containsKey('pending'), isFalse);
      await session.close();
    });

    test('待答确认时关闭会话：按拒绝收尾，不执行、不再发模型请求', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('library.file.delete', <String, Object?>{'path': '/a'}),
        _reply('should never be requested'),
      ]);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm);
      final AgentAssistantHostSession session =
          await parts.host.open(kHostAssistantFeatureAgent, locale: 'zh')
              as AgentAssistantHostSession;
      await session.act(<String, Object?>{'type': 'text', 'text': 'delete a'});
      await _until(() => session.snapshot().containsKey('pending'));
      await session.close();
      await _until(() => !session.session.running);
      expect(parts.toolbox.executed, isEmpty);
      expect(llm.requests, 1);
      final AgentEntry card = session.session.entries.firstWhere(
        (AgentEntry e) => e.kind == AgentEntryKind.confirm,
      );
      expect(card.status, AgentEntryStatus.declined);
      await expectLater(
        session.act(<String, Object?>{'type': 'cancel'}),
        throwsA(isA<StateError>()),
      );
    });

    test('排在自动续轮后面的话被 cancel 动作作废：不等续轮收尾就不再占着「上一句在途」，'
        '下一句照常接下', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _reply('started'),
        _reply('task seen'),
        _reply('answered'),
      ]);
      final List<String> persisted = <String>[];
      final OpTaskWatcher tasks = OpTaskWatcher(opOf: (String _) => null);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm, persisted: persisted, tasks: tasks);
      final AgentAssistantHostSession session =
          await parts.host.open(kHostAssistantFeatureAgent, locale: 'zh')
              as AgentAssistantHostSession;
      await session.act(<String, Object?>{'type': 'text', 'text': 'download'});
      await _until(
        () => session.snapshot()['running'] == false && persisted.isNotEmpty,
      );
      // 长任务结束后的续轮（第 2 次模型请求）卡着。
      llm.gates[2] = Completer<void>();
      tasks.onFinished!(
        'rmtest',
        'download.add',
        't1',
        const OpTaskStatus(terminal: true, succeeded: true, summary: 'ok'),
      );
      await _until(() => llm.requests == 2);
      await session.act(<String, Object?>{'type': 'text', 'text': 'queued'});
      expect(session.session.sending, isTrue);

      await session.act(<String, Object?>{'type': 'cancel'});
      expect(
        (session.session.sending, session.session.running),
        (false, true),
        reason: '续轮还没收尾，排队的话已经作废',
      );
      // 所以下一句不会被当成「上一句还在途」忽略。
      await session.act(<String, Object?>{'type': 'text', 'text': 'again'});
      expect(session.session.sending, isTrue);
      llm.gates[2]!.complete();
      await _until(
        () => llm.requests == 3 && session.snapshot()['running'] == false,
      );
      expect(
        <Object?>[
          for (final Map<String, Object?> e in _entries(session))
            if (e['kind'] == 'user') e['text'],
        ],
        <String>['download', 'again'],
      );
      await session.close();
    });

    test('cancel 动作：待答确认按拒绝收尾，loop 停下', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('library.file.delete', <String, Object?>{'path': '/a'}),
        _reply('should never be requested'),
      ]);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm);
      final HostAssistantSession session = await parts.host.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      await session.act(<String, Object?>{'type': 'text', 'text': 'delete a'});
      await _until(() => session.snapshot().containsKey('pending'));
      await session.act(<String, Object?>{'type': 'cancel'});
      await _until(() => session.snapshot()['running'] == false);
      expect(parts.toolbox.executed, isEmpty);
      expect(llm.requests, 1);
      expect(
        _entries(session).any(
          (Map<String, Object?> e) =>
              e['kind'] == 'notice' &&
              e['errorCode'] == AgentStopCode.cancelled,
        ),
        isTrue,
      );
      await session.close();
    });

    test('候选卡片：pending choice；只认候选里的 id，选中后续跑', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('ui.ask_choice', <String, Object?>{
          'prompt': 'Which?',
          'options': <Object?>[
            <String, Object?>{'id': 'a', 'label': 'A'},
            <String, Object?>{'id': 'b', 'label': 'B'},
          ],
        }),
        _reply('picked'),
      ]);
      final HostAssistantSession session = await _host(
        llm,
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      await session.act(<String, Object?>{'type': 'text', 'text': 'pick'});
      await _until(() => session.snapshot().containsKey('pending'));
      expect(_pending(session)['kind'], kAgentPendingChoice);
      await expectLater(
        session.act(<String, Object?>{'type': 'answerChoice', 'choice': 'zzz'}),
        throwsA(isA<ArgumentError>()),
      );
      await session.act(<String, Object?>{
        'type': 'answerChoice',
        'choice': 'b',
      });
      await _until(() => session.snapshot()['running'] == false);
      final Map<String, Object?> card = _entries(
        session,
      ).firstWhere((Map<String, Object?> e) => e['kind'] == 'choice');
      expect(card['selected'], 'b');
      expect(llm.requests, 2);
      await session.close();
    });

    test('动作形状不对一律 ArgumentError（路由 400）', () async {
      final HostAssistantSession session = await _host(
        _StubLlm(<AiChatTurn>[]),
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{'type': 'text', 'text': '  '},
        <String, Object?>{'type': 'text', 'text': 'x', 'context': 'nope'},
        <String, Object?>{'type': 'answerConfirm'},
        <String, Object?>{'type': 'answerChoice', 'choice': 3},
        <String, Object?>{'type': 'undo'},
        <String, Object?>{'type': 'bogus'},
      ]) {
        await expectLater(
          session.act(bad),
          throwsA(isA<ArgumentError>()),
          reason: '$bad',
        );
      }
      await session.close();
    });

    test('经 HostAssistantSessions：开会话 → 长轮询拿到新快照 → 关闭后 404', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[_reply('hi')]);
      final HostAssistantSessions sessions = HostAssistantSessions(
        CompositeHostAssistantProvider(<String, HostAssistantProvider>{
          kHostAssistantFeatureAgent: _host(llm).host,
        }),
      );
      final Map<String, Object?> first = await sessions.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      final String id = first['id']! as String;
      final int rev = first['revision']! as int;
      await sessions.act(id, <String, Object?>{
        'type': 'text',
        'text': 'hello',
      });
      final Map<String, Object?>? later = await sessions.read(
        id,
        after: rev,
        wait: const Duration(seconds: 2),
      );
      expect(later!['revision'] as int, greaterThan(rev));
      expect(jsonEncode(later), contains('"kind":"user"'));
      expect(await sessions.close(id), isTrue);
      expect(await sessions.read(id), isNull);
    });
  });

  // BUG-4458：作答带 entryId 时只答那一张卡片；晚到的旧卡作答不落到下一张卡上。
  group('answers bind to the card', () {
    Map<String, Object?> entryOf(HostAssistantSession s, Object? id) =>
        _entries(s).firstWhere((Map<String, Object?> e) => e['id'] == id);

    test('确认：晚到的旧卡作答被忽略，新卡仍待答、第二个工具不执行', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('library.file.delete', <String, Object?>{'path': '/a'}),
        _call('library.file.delete', <String, Object?>{'path': '/b'}, id: 'c2'),
        _reply('done'),
      ]);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm);
      final HostAssistantSession session = await parts.host.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      await session.act(<String, Object?>{'type': 'text', 'text': 'delete'});
      await _until(() => session.snapshot().containsKey('pending'));
      final Object? a = _pending(session)['entryId'];
      await session.act(<String, Object?>{
        'type': 'answerConfirm',
        'approve': true,
        'entryId': a,
      });
      await _until(
        () =>
            session.snapshot().containsKey('pending') &&
            _pending(session)['entryId'] != a,
      );
      final Object? b = _pending(session)['entryId'];
      expect(parts.toolbox.executed, <String>['library.file.delete']);

      // 手机上对卡片 A 的重复点击晚到：不得把卡片 B 同意掉。
      await session.act(<String, Object?>{
        'type': 'answerConfirm',
        'approve': true,
        'entryId': a,
      });
      for (int i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(_pending(session)['entryId'], b);
      expect(entryOf(session, b)['status'], 'pending');
      expect(parts.toolbox.executed, <String>['library.file.delete']);

      await session.act(<String, Object?>{
        'type': 'answerConfirm',
        'approve': false,
        'entryId': b,
      });
      await _until(() => session.snapshot()['running'] == false);
      expect(entryOf(session, b)['status'], 'declined');
      expect(parts.toolbox.executed, <String>['library.file.delete']);
      await session.close();
    });

    test('候选：两张卡选项 id 重叠，晚到的旧卡作答不落到新卡上', () async {
      AiChatTurn ask(String id) => _call('ui.ask_choice', <String, Object?>{
        'prompt': 'Which?',
        'options': <Object?>[
          <String, Object?>{'id': '1', 'label': 'One'},
          <String, Object?>{'id': '2', 'label': 'Two'},
        ],
      }, id: id);
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        ask('c1'),
        ask('c2'),
        _reply('picked'),
      ]);
      final HostAssistantSession session = await _host(
        llm,
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      await session.act(<String, Object?>{'type': 'text', 'text': 'pick'});
      await _until(() => session.snapshot().containsKey('pending'));
      final Object? a = _pending(session)['entryId'];
      await session.act(<String, Object?>{
        'type': 'answerChoice',
        'choice': '1',
        'entryId': a,
      });
      await _until(
        () =>
            session.snapshot().containsKey('pending') &&
            _pending(session)['entryId'] != a,
      );
      final Object? b = _pending(session)['entryId'];

      await session.act(<String, Object?>{
        'type': 'answerChoice',
        'choice': '1',
        'entryId': a,
      });
      // 晚到的「都不是」也不得把新卡取消掉。
      await session.act(<String, Object?>{
        'type': 'answerChoice',
        'choice': null,
        'entryId': a,
      });
      for (int i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(_pending(session)['entryId'], b);
      expect(entryOf(session, b)['status'], 'pending');

      await session.act(<String, Object?>{
        'type': 'answerChoice',
        'choice': '2',
        'entryId': b,
      });
      await _until(() => session.snapshot()['running'] == false);
      expect(entryOf(session, a)['selected'], '1');
      expect(entryOf(session, b)['selected'], '2');
      expect(llm.requests, 3);
      await session.close();
    });

    test('兼容旧客户端：不带 entryId 的作答仍答当前那张', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[
        _call('library.file.delete', <String, Object?>{'path': '/a'}),
        _reply('deleted'),
      ]);
      final ({AgentAssistantHost host, _Toolbox toolbox, List<int> released})
      parts = _host(llm);
      final HostAssistantSession session = await parts.host.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      await session.act(<String, Object?>{'type': 'text', 'text': 'delete'});
      await _until(() => session.snapshot().containsKey('pending'));
      await session.act(<String, Object?>{
        'type': 'answerConfirm',
        'approve': true,
      });
      await _until(() => session.snapshot()['running'] == false);
      expect(parts.toolbox.executed, <String>['library.file.delete']);
      await session.close();
    });

    test('entryId 形状不对一律 ArgumentError（路由 400）', () async {
      final HostAssistantSession session = await _host(
        _StubLlm(<AiChatTurn>[]),
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{
          'type': 'answerConfirm',
          'approve': true,
          'entryId': 3,
        },
        <String, Object?>{
          'type': 'answerConfirm',
          'approve': true,
          'entryId': '',
        },
        <String, Object?>{'type': 'answerChoice', 'choice': '1', 'entryId': 3},
        <String, Object?>{'type': 'answerChoice', 'entryId': ''},
      ]) {
        await expectLater(
          session.act(bad),
          throwsA(isA<ArgumentError>()),
          reason: '$bad',
        );
      }
      await session.close();
    });
  });

  group('提问下场（askId → 快照 asks）', () {
    List<String> asks(HostAssistantSession s) => <String>[
      for (final Object? row in s.snapshot()['asks']! as List)
        '${(row! as Map)['id']}=${(row as Map)['state']}',
    ];
    List<String> userTexts(HostAssistantSession s) => <String>[
      for (final Map<String, Object?> e in _entries(s))
        if (e['kind'] == 'user') '${e['text']}',
    ];

    test('带 id 的一句：下场进快照；重发同一个 id 不再问；版本号当场进一', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[_reply('one'), _reply('two')]);
      llm.gates[1] = Completer<void>();
      final HostAssistantSession session = await _host(
        llm,
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      expect(session.snapshot()['asks'], isEmpty);
      final int before = session.revision;
      await session.act(<String, Object?>{
        'type': 'text',
        'text': 'hi',
        'askId': 'a1',
      });
      // 动作的回包（act 返回时取的快照）已经带着这句话，且比动作之前的任何一版新。
      expect(session.revision, greaterThan(before));
      expect(asks(session), <String>['a1=running']);
      // 重发：不排队、不记 busy、不进对话。
      await session.act(<String, Object?>{
        'type': 'text',
        'text': 'hi',
        'askId': 'a1',
      });
      expect(asks(session), <String>['a1=running']);
      llm.gates[1]!.complete();
      await _until(() => asks(session).single == 'a1=delivered');
      await session.act(<String, Object?>{
        'type': 'text',
        'text': 'hi',
        'askId': 'a1',
      });
      await _until(() => session.snapshot()['running'] == false);
      expect(userTexts(session), <String>['hi']);
      expect(llm.requests, 1);
      await session.close();
    });

    test('上一句没跑完时再说一句：带 id 的记成 busy（不静默吞掉）；旧客户端照旧忽略', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[_reply('one')]);
      llm.gates[1] = Completer<void>();
      final HostAssistantSession session = await _host(
        llm,
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      await session.act(<String, Object?>{
        'type': 'text',
        'text': '一',
        'askId': 'a1',
      });
      await session.act(<String, Object?>{
        'type': 'text',
        'text': '二',
        'askId': 'a2',
      });
      await session.act(<String, Object?>{'type': 'text', 'text': '三'});
      expect(asks(session), <String>['a1=running', 'a2=busy']);
      llm.gates[1]!.complete();
      await _until(() => asks(session).first == 'a1=delivered');
      expect(userTexts(session), <String>['一']);
      await session.close();
    });

    test('排队时被停止：那句话记成 cancelled，没进对话', () async {
      final _StubLlm llm = _StubLlm(<AiChatTurn>[_reply('task seen')]);
      llm.gates[1] = Completer<void>();
      final AgentAssistantHostSession session =
          await _host(llm).host.open(kHostAssistantFeatureAgent, locale: 'zh')
              as AgentAssistantHostSession;
      // 长任务结束后的续轮卡在模型请求上：这时说的话排在它后面。
      unawaited(
        session.continueAfterOpTask(
          opId: 'jobs.start',
          taskId: 't1',
          status: const OpTaskStatus(terminal: true, succeeded: true),
        ),
      );
      await _until(() => llm.requests == 1);
      await session.act(<String, Object?>{
        'type': 'text',
        'text': '排队的话',
        'askId': 'a1',
      });
      expect(asks(session), <String>['a1=queued']);
      final int before = session.revision;
      await session.act(<String, Object?>{'type': 'cancel'});
      expect(asks(session), <String>['a1=cancelled']);
      await _until(() => session.revision > before);
      llm.gates[1]!.complete();
      await _until(() => session.snapshot()['running'] == false);
      expect(userTexts(session), isEmpty);
      await session.close();
    });

    test('askId 形状不对 → ArgumentError（路由 400）', () async {
      final HostAssistantSession session = await _host(
        _StubLlm(<AiChatTurn>[]),
      ).host.open(kHostAssistantFeatureAgent, locale: 'zh');
      for (final Object? bad in <Object?>[1, '', 'x' * 65]) {
        await expectLater(
          session.act(<String, Object?>{
            'type': 'text',
            'text': 'hi',
            'askId': bad,
          }),
          throwsArgumentError,
        );
      }
      expect(session.snapshot()['asks'], isEmpty);
      await session.close();
    });
  });

  group('CompositeHostAssistantProvider', () {
    test('features 取并集；开不了的按 feature 报 reasons；额外字段并入', () async {
      final CompositeHostAssistantProvider composite =
          CompositeHostAssistantProvider(<String, HostAssistantProvider>{
            kHostAssistantFeatureVideoAcquire: _FakeProvider(
              const <String, Object?>{
                'supported': true,
                'features': <String>[kHostAssistantFeatureVideoAcquire],
              },
            ),
            kHostAssistantFeatureAgent: _host(
              _StubLlm(<AiChatTurn>[]),
              blocked: 'no_provider',
            ).host,
          });
      final Map<String, Object?> cap = await composite.capability();
      expect(cap['supported'], isTrue);
      expect(cap['features'], <String>[kHostAssistantFeatureVideoAcquire]);
      expect(cap.containsKey('reason'), isFalse);
      expect(cap[kHostAssistantReasonsKey], <String, String>{
        kHostAssistantFeatureAgent: 'no_provider',
      });
    });

    test('全部开不了：顶层 reason 取第一个 feature 的（老客户端只认它）', () async {
      final CompositeHostAssistantProvider composite =
          CompositeHostAssistantProvider(<String, HostAssistantProvider>{
            kHostAssistantFeatureVideoAcquire: _FakeProvider(
              const <String, Object?>{
                'supported': false,
                'features': <String>[],
                'reason': 'not_ready',
              },
            ),
            kHostAssistantFeatureAgent: _host(
              _StubLlm(<AiChatTurn>[]),
              blocked: 'no_provider',
            ).host,
          });
      final Map<String, Object?> cap = await composite.capability();
      expect(cap['supported'], isFalse);
      expect(cap['features'], isEmpty);
      expect(cap['reason'], 'not_ready');
    });

    test('两者都能开时都报；open 按 feature 分派，未知 feature 抛 ArgumentError', () async {
      final _FakeProvider video = _FakeProvider(const <String, Object?>{
        'supported': true,
        'features': <String>[kHostAssistantFeatureVideoAcquire],
      });
      final CompositeHostAssistantProvider composite =
          CompositeHostAssistantProvider(<String, HostAssistantProvider>{
            kHostAssistantFeatureVideoAcquire: video,
            kHostAssistantFeatureAgent: _host(_StubLlm(<AiChatTurn>[])).host,
          });
      final Map<String, Object?> cap = await composite.capability();
      expect(cap['features'], <String>[
        kHostAssistantFeatureVideoAcquire,
        kHostAssistantFeatureAgent,
      ]);
      expect(cap[kHostAssistantAgentToolsKey], isNotNull);
      await composite.open(kHostAssistantFeatureVideoAcquire, locale: 'zh');
      expect(video.opened, <String>[kHostAssistantFeatureVideoAcquire]);
      final HostAssistantSession agent = await composite.open(
        kHostAssistantFeatureAgent,
        locale: 'zh',
      );
      expect(agent, isA<AgentAssistantHostSession>());
      await agent.close();
      expect(
        () => composite.open('nope', locale: 'zh'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}

class _FakeProvider implements HostAssistantProvider {
  _FakeProvider(this._capability);

  final Map<String, Object?> _capability;
  final List<String> opened = <String>[];

  @override
  Future<Map<String, Object?>> capability() async => _capability;

  @override
  Future<HostAssistantSession> open(
    String feature, {
    required String locale,
    HostAssistantCaller caller = HostAssistantCaller.anonymous,
  }) async {
    opened.add(feature);
    return _NoopSession();
  }
}

class _NoopSession implements HostAssistantSession {
  @override
  int get revision => 0;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Map<String, Object?> snapshot() => const <String, Object?>{};

  @override
  Future<void> act(Map<String, Object?> action) async {}

  @override
  Future<void> close() async {}
}
