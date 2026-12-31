import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';

import 'package:fushi/src/ai/agent/ai_agent_controller.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 终端版 AI 助手（`fushi_cli ai ask / undo / log`，spec §8 P2）的控制通道路由。
///
/// 每次 `ask` 开一场不挂界面的会话（[AiAgentController.headless]），与 app 内的 AI
/// 浮层互不干扰；不可逆 / 装扩展的确认由终端 y/N 经 `answer` 作答——与 app 内一样，
/// 模型填不出表态参数。这些路由本身**不进操作目录**（AI 不能调 AI，见棘轮守卫的
/// 豁免表）。
///
/// `ask` 带可选 `askId`（终端给这次提问取的随机串）：这句话的下场记进会话的提问
/// 下场表（[AgentSession.asks]），随 `GET sessions/:id` 的 `asks` 回给终端——`ask`
/// 不等那一轮跑完就返回，话之后被停止作废 / 会话关掉了，终端只能从这里知道。同一个
/// `askId` 再发一次（重发）不再提问，回的还是当初那场对话。不带 `askId` 的旧调用方
/// 照旧，不记账。
///
/// `answer` 带可选 `entryId`（取自 `GET sessions/:id` 的 `pending.entryId`）：只答
/// 那一张卡片，卡片已不在待答时回 409，不落到下一张卡片上（BUG-4458）。不带时
/// 照旧答当前那张。
List<CtlRoute> buildAiAgentCtlRoutes(OpContext context) =>
    buildAiAgentCtlRoutesFor(
      newController: () => AiAgentController.headless(context),
      database: () => context.appModel.database,
    );

/// [buildAiAgentCtlRoutes] 的本体：[newController] 开一场不挂界面的会话，
/// [database] 是操作记录所在的库（测试注入内存库与 stub 模型的控制器）。
List<CtlRoute> buildAiAgentCtlRoutesFor({
  required AiAgentController Function() newController,
  required FushiDatabase Function() database,
}) {
  final Map<String, AiAgentController> sessions = <String, AiAgentController>{};

  // 最近接过的提问 id → 它进的那场对话：重发的 `ask` 不再开一场 / 再问一遍。
  final LinkedHashMap<String, String> askSessions =
      LinkedHashMap<String, String>();

  AiAgentController session(CtlCall call) {
    final String id = call.params['id'] ?? '';
    final AiAgentController? controller = sessions[id];
    if (controller == null) throw CtlFailure.notFound('没有这场对话：$id');
    return controller;
  }

  // 每场对话最近一句是在什么选择下说的：接着说的话沿用，不再问一遍；显式改了就换。
  // 只留最近几十场：更早的忘掉，接着说时再问一遍。
  final LinkedHashMap<String, Map<String, AiRoute>> aiRoutes =
      LinkedHashMap<String, Map<String, AiRoute>>();

  final CtlRoute ask = CtlRoute.post('/api/admin/ai/agent/ask', (
    CtlCall call,
  ) async {
    final String text = call.requireString('text');
    final String? askId;
    try {
      askId = parseAgentAskId(call.body[kAgentAskIdKey]);
    } on FormatException catch (error) {
      throw CtlFailure.badRequest(error.message);
    }
    final String? askedIn = askId == null ? null : askSessions[askId];
    if (askedIn != null) {
      return <String, Object?>{'sessionId': askedIn, kAgentAskIdKey: askId};
    }
    final String? resumeId = call.optString('sessionId');
    AiAgentController? controller = resumeId == null
        ? null
        : sessions[resumeId];
    if (controller == null) {
      controller = newController();
      if (!controller.hasProvider) {
        controller.dispose();
        throw const CtlFailure.rejected(
          'AI 助手还没指派提供商：先在「设置 › 模型 › LLM」指派'
          '（fushi_cli ai assign agent <提供商>）',
        );
      }
      if (resumeId != null && !await controller.resume(resumeId)) {
        controller.dispose();
        throw CtlFailure.notFound('没有这场对话：$resumeId');
      }
    }
    // 只挡用户自己的上一句；长任务结束后的自动续轮（续接带未完成任务的对话时
    // 立刻就有一轮）不挡，这句话排在它后面。
    if (controller.sending) {
      throw const CtlFailure.conflict('上一句还在执行');
    }
    final AgentSession agent = controller.ensureSession(scene: 'cli');
    sessions[agent.id] = controller;
    final AiCallContext? aiContext = AiCallContext.current;
    aiRoutes
      ..remove(agent.id)
      ..[agent.id] = aiContext?.routes ?? const <String, AiRoute>{};
    while (aiRoutes.length > _kAskSessionsKept) {
      aiRoutes.remove(aiRoutes.keys.first);
    }
    // 不等这一轮跑完：终端轮询 `sessions/:id` 渲染进度并回答确认卡片，这句话
    // 的下场（进了对话 / 被作废）按 askId 从同一个回包的 asks 里读。
    unawaited(
      AiCallContext.runIn(
        aiContext,
        () => controller!.send(text, askId: askId),
      ),
    );
    if (askId != null) {
      askSessions[askId] = agent.id;
      while (askSessions.length > _kAskSessionsKept) {
        askSessions.remove(askSessions.keys.first);
      }
    }
    return <String, Object?>{'sessionId': agent.id, kAgentAskIdKey: ?askId};
  });
  ask.bindAiUses(
    OpAiGate(
      op: 'ai.agent.ask',
      uses: <OpAiUse>[OpAiUse.primary(AiFeature.agent.storageKey)],
      runtime: OpAiRuntime(
        // 重发同一句只回它进的那场对话，什么都不发。
        needed: (CtlCall call, String feature) =>
            !askSessions.containsKey('${call.body[kAgentAskIdKey]}'),
        decided: (CtlCall call, String feature) =>
            aiRoutes[call.optString('sessionId')]?[feature],
      ),
    ),
  );
  return <CtlRoute>[
    ask,
    CtlRoute.get('/api/admin/ai/agent/sessions/:id', (CtlCall call) async {
      final AiAgentController controller = session(call);
      final AgentSession? agent = controller.session;
      final List<AgentEntry> entries = agent?.entries ?? const <AgentEntry>[];
      final String? confirm = controller.host.awaitingConfirm
          ? _pendingCardId(controller, AgentEntryKind.confirm)
          : null;
      final String? choice = controller.host.awaitingChoice
          ? _pendingCardId(controller, AgentEntryKind.choice)
          : null;
      return <String, Object?>{
        'sessionId': agent?.id,
        'running': controller.running,
        'tokens': agent?.totalTokens ?? 0,
        if (agent != null && agent.cost.isNotEmpty) 'cost': agent.cost,
        'entries': <Object?>[for (final AgentEntry e in entries) e.toJson()],
        if (confirm != null)
          'pending': <String, Object?>{'kind': 'confirm', 'entryId': confirm},
        if (choice != null)
          'pending': <String, Object?>{'kind': 'choice', 'entryId': choice},
        kAgentAsksKey: agent?.asks.toWire() ?? const <Map<String, Object?>>[],
      };
    }),
    CtlRoute.post('/api/admin/ai/agent/sessions/:id/answer', (
      CtlCall call,
    ) async {
      answerAiAgentCtlCard(
        session(call),
        approve: call.optBool('approve'),
        choice: call.optString('choice'),
        entryId: call.optString('entryId'),
      );
      return null;
    }),
    CtlRoute.post('/api/admin/ai/agent/sessions/:id/cancel', (
      CtlCall call,
    ) async {
      session(call).cancel();
      return null;
    }),
    CtlRoute.get('/api/admin/ai/agent/actions', (CtlCall call) async {
      final FushiDatabase db = database();
      final List<AiAgentActionRow> rows = await db.listAiAgentActions(
        sessionId: call.optString('sessionId'),
        limit: call.optInt('limit') ?? 50,
      );
      return <String, Object?>{
        'actions': <Object?>[
          for (final AiAgentActionRow r in rows) _actionJson(r),
        ],
      };
    }),
    CtlRoute.post('/api/admin/ai/agent/actions/:id/undo', (CtlCall call) async {
      final AiAgentController controller = newController();
      try {
        final AgentUndoResult result = await controller.toolbox.undo(
          call.params['id'] ?? '',
        );
        if (result.status == AgentUndoStatus.notUndoable) {
          throw CtlFailure.rejected('这一条不可撤销：${call.params['id']}');
        }
        return <String, Object?>{
          'status': result.status.name,
          if (result.message != null) 'message': result.message,
          'ok': result.status != AgentUndoStatus.failed,
        };
      } finally {
        controller.dispose();
      }
    }),
  ];
}

/// 记多少个最近的提问 id 用来认重发。
const int _kAskSessionsKept = 64;

Map<String, Object?> _actionJson(AiAgentActionRow r) => <String, Object?>{
  'id': r.id,
  'sessionId': r.sessionId,
  'op': r.opId,
  'args': _decode(r.argsJson),
  'risk': r.risk,
  'confirmation': r.confirmation,
  'result': r.resultCode,
  'undoable': r.undoPayloadJson != null && r.undoneAt == null,
  if (r.beforeText != null) 'before': r.beforeText,
  if (r.afterText != null) 'after': r.afterText,
  'createdAt': r.createdAt,
  if (r.undoneAt != null) 'undoneAt': r.undoneAt,
  if (r.undoStatus != null) 'undoStatus': r.undoStatus,
};

Object? _decode(String json) {
  try {
    return jsonDecode(json);
  } on FormatException {
    return json;
  }
}

/// 此刻待答的 [kind] 卡片 id：最后一张该类卡片仍是 pending 才算。
String? _pendingCardId(AiAgentController controller, AgentEntryKind kind) {
  final List<AgentEntry> entries = controller.entries;
  for (int i = entries.length - 1; i >= 0; i--) {
    if (entries[i].kind == kind) {
      return entries[i].status == AgentEntryStatus.pending
          ? entries[i].id
          : null;
    }
  }
  return null;
}

/// `POST sessions/:id/answer` 的作答：确认卡片用 [approve]，候选卡片用 [choice]
/// （null = 都不是）。
///
/// [entryId] 非 null = 调用方看到的那张卡片：它已不是此刻待答的那张（答过了、会话
/// 走到了下一张）时抛 409，不替调用方回答别的卡片——终端上的 y/N、脚本里晚到的重试
/// 都可能在卡片换了之后才到（BUG-4458）。null = 答当前那张（旧调用方）。
void answerAiAgentCtlCard(
  AiAgentController controller, {
  required bool? approve,
  required String? choice,
  required String? entryId,
}) {
  final AgentEntryKind? kind = controller.host.awaitingConfirm
      ? AgentEntryKind.confirm
      : controller.host.awaitingChoice
      ? AgentEntryKind.choice
      : null;
  if (kind == null) throw const CtlFailure.conflict('没有待回答的卡片');
  if (entryId != null && entryId != _pendingCardId(controller, kind)) {
    throw const CtlFailure.conflict('这张卡片已经不在等待回答');
  }
  if (kind == AgentEntryKind.confirm) {
    if (approve == null) throw const CtlFailure.badRequest('approve 缺失');
    controller.answerConfirm(approve, entryId: entryId);
  } else {
    controller.answerChoice(choice, entryId: entryId);
  }
}
