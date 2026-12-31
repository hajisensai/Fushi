import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_action_confirmation.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';

import 'package:fushi/src/ai/agent/ai_agent_skills.dart';

/// 常驻工具（spec §6.1：约 15 个，每轮都带上）；其余经 `ops.search` → `ops.describe`
/// 现取。只列目录里真实存在的 id（守卫 `ai_agent_token_budget_test.dart`）；当前
/// 不可用的（模块关了、平台没有）由 [AiAgentToolbox.residentTools] 跳过。
///
/// 初版写的 `nav.open` / `library.search` / `video.library.list` / `downloads.list` /
/// `tasks.list` / `tasks.get` 在目录里从来不存在，静默跳过后常驻只剩 4 条：模型每场都
/// 要先 `ops__search` 再 `ops__describe` 才能列库，多一轮请求，describe 又改了工具表、
/// 让提供商的前缀缓存从工具表起整段失效（本机存档 6 场里 4 场 describe 过
/// `library.item.list` / `video.work.list` / `downloads.job.list`，见
/// docs/agent/ai-token-budget.md）。换成目录里对应的真实 id；`tasks.*` 没有通用
/// 等价物（`task.list` 只管设置页后台任务），不放。
const List<String> kAiAgentResidentOps = <String>[
  'settings.search',
  'settings.get',
  'settings.set',
  'modules.list',
  'nav.go',
  'library.item.list',
  'video.work.list',
  'downloads.job.list',
];

/// 某条操作此刻可用时才写进 system prompt 的一句话（[AiAgentToolbox.promptNote]）。
/// 常驻内容每轮都付费：只放「不说模型就想不到要用」的，且只在可用时出现（没配
/// 搜索后端 / 在设置里关了联网搜索的用户一个字也不多付）。
const Map<String, String> kAiAgentOpPromptNotes = <String, String>{
  'web.search':
      'Web search is available: when the local library and metadata sources '
      "can't answer (e.g. to check facts about a work), use web__search, then "
      'web__read with a result id.',
};

/// 参数里看起来像凭据的键：记账前抹掉（spec §5.3「参数（剔除凭据）」）。
final RegExp _kSecretKey = RegExp(
  r'(api_?key|token|secret|password|passwd|cookie|authorization|credential)',
  caseSensitive: false,
);

/// 结果里「这一项是凭据」的标题 / 键名（含中日文）：源偏好、表单项这类
/// `{key, title, value}` 形状的条目按它判，值换成 `<redacted>`。
final RegExp _kSecretLabel = RegExp(
  r'(password|passwd|passcode|api[ _-]?key|token|secret|cookie|credential|密码|密碼|口令|パスワード|トークン)',
  caseSensitive: false,
);

/// 交给模型前抹掉结果里的凭据（spec §4.3 / §10：AI 不可读凭据）。递归处理：
/// 键名像凭据的值整体抹掉；`{key/title/name, value}` 形状的条目按其标题判。
Object? redactAiAgentResult(Object? data) {
  if (data is List) {
    return <Object?>[for (final Object? e in data) redactAiAgentResult(e)];
  }
  if (data is! Map) return data;
  final Map<String, Object?> map = <String, Object?>{
    for (final MapEntry<Object?, Object?> e in data.entries)
      '${e.key}': e.value,
  };
  final bool labelledSecret = <Object?>[
    map['key'],
    map['title'],
    map['name'],
    map['label'],
  ].any((Object? v) => v is String && _kSecretLabel.hasMatch(v));
  return <String, Object?>{
    for (final MapEntry<String, Object?> e in map.entries)
      e.key: _kSecretKey.hasMatch(e.key) && e.value is! Map && e.value is! List
          ? '<redacted>'
          : labelledSecret && e.key == 'value'
          ? '<redacted>'
          : redactAiAgentResult(e.value),
  };
}

/// 把操作目录适配成 AI 助手的工具箱（spec §5、§6）。
///
/// - 只暴露带描述、当前可用的操作；`irreversible` / `confirm` 的由 agent loop 先
///   出确认卡片，这里按 [AgentToolInvocation.confirmed] 注入表态参数；可撤销操作
///   直接注入（spec §4.1）。
/// - 每次写操作都记进本机 `ai_agent_actions`（不同步、不备份），撤销按记录里的
///   撤销载荷调 [OpUndo.revert]——过了会话、重启 app 也能撤。
class AiAgentToolbox
    implements AgentToolbox, AgentSkillProvider, AgentPromptNoteProvider {
  AiAgentToolbox({
    required this.invoker,
    required this.database,
    DateTime Function()? clock,
    this.resident = kAiAgentResidentOps,
    this.promptNotes = kAiAgentOpPromptNotes,
    List<AiAgentAppSkill>? skills,
    Duration taskPollInterval = OpTaskWatcher.defaultPollInterval,
    this.origin = CtlCallOrigin.assistant,
  }) : _clock = clock ?? DateTime.now,
       _skills = skills ?? buildAiAgentSkills(),
       tasks = OpTaskWatcher(
         opOf: (String id) => invoker.catalog[id],
         clock: clock,
         pollInterval: taskPollInterval,
       );

  final List<AiAgentAppSkill> _skills;

  /// 组合技能（spec §6.3）：所需操作全部当前可用的才给模型。
  @override
  List<AgentSkill> skills() => <AgentSkill>[
    for (final AiAgentAppSkill skill in _skills)
      if (skill.requiredOps.every((String id) => _available(id) != null)) skill,
  ];

  /// 长任务轮询（spec §6.1；与服务端的 AI 工具箱同一份 [OpTaskWatcher]）。结束时经
  /// [OpTaskWatcher.onFinished] 通知，控制器据此在对话里报告并自动续一轮。
  final OpTaskWatcher tasks;

  /// 停掉所有在途的长任务轮询。
  void dispose() => tasks.dispose();

  final OpInvoker invoker;

  /// 这个工具箱替谁调用：app 内 AI 助手（缺省）、外部 AI（MCP）、app 自己的后台编排
  /// （库管家）。决定「用 API 还是外部 AI 自己做」要不要问（[CtlCallOrigin]）。
  final CtlCallOrigin origin;
  final FushiDatabase database;
  final List<String> resident;
  final DateTime Function() _clock;

  /// 操作 id → 可用时追加进 system prompt 的一句话（见 [kAiAgentOpPromptNotes]）。
  final Map<String, String> promptNotes;

  OpCatalog get catalog => invoker.catalog;

  @override
  String? promptNote() {
    final List<String> notes = <String>[
      for (final MapEntry<String, String> e in promptNotes.entries)
        if (_available(e.key) != null) e.value,
    ];
    return notes.isEmpty ? null : notes.join('\n');
  }

  @override
  List<AgentToolSpec> residentTools() => <AgentToolSpec>[
    for (final String id in resident)
      if (_available(id) case final FushiOp op) agentToolSpecOf(op),
  ];

  @override
  List<AgentToolSpec> searchTools(String query, {int limit = 12}) =>
      <AgentToolSpec>[
        for (final FushiOp op in catalog.search(query, limit: limit))
          agentToolSpecOf(op),
      ];

  @override
  AgentToolSpec? describeTool(String name) {
    final FushiOp? op = _available(name);
    return op == null ? null : agentToolSpecOf(op);
  }

  FushiOp? _available(String id) {
    final FushiOp? op = catalog[id];
    if (op == null || !op.currentAvailability().isAvailable) return null;
    return op;
  }

  /// 一条操作此刻不能用的拒绝结果；能用返回 null。工具清单（[residentTools] /
  /// [describeTool] / MCP `tools/list`）与执行（[execute]、MCP 确认前预检）共用
  /// 这一个判据：清单里藏起来的操作，按名字也调不动。
  AgentToolResult? unavailableResultOf(FushiOp op) {
    final OpAvailability availability = op.currentAvailability();
    if (availability.isAvailable) return null;
    return AgentToolResult.error(
      'rejected',
      '${availability.code}'
          '${availability.message == null ? '' : ': ${availability.message}'}',
    );
  }

  @override
  Future<AgentToolResult> execute(AgentToolInvocation invocation) async {
    final FushiOp? op = catalog[invocation.name];
    if (op == null) return const AgentToolResult.error('unknown_tool');
    // 不可用（模块关了、平台不支持、没配置……）：与清单同一判据，在记账之前
    // 拒绝——这不是一次「AI 试过的写操作」，不进操作记录。
    final AgentToolResult? unavailable = unavailableResultOf(op);
    if (unavailable != null) return unavailable;
    final FushiOpSpec spec = op.spec;
    // 首次确认过的操作（[FushiOp.consentGranted]）不再逐次确认：用户那次点的同意
    // 已由路由记进本机偏好，这里照「已表态」注入表态参数。
    final bool needsConfirmation =
        spec.needsConfirmation && !op.consentAlreadyGranted;
    if (needsConfirmation && !invocation.confirmed) {
      // agent loop 保证不会走到这里；万一走到，绝不替用户表态。
      return const AgentToolResult.error('confirmation_required');
    }
    final Set<String> gates = <String>{
      // 可逆操作：撤销就是兜底，直接注入；强制确认 / 不可逆：只在用户点了同意
      // （或之前已给过长期同意）后注入。
      if (spec.risk != OpRisk.read &&
          (invocation.confirmed || !needsConfirmation))
        for (final OpParam p in spec.gateParams) p.name,
    };
    final OpInvocation result;
    try {
      result = await invoker.invoke(
        invocation.name,
        invocation.arguments,
        caller: OpCaller.model,
        origin: origin,
        grantedGates: gates,
        captureUndo: op.undo != null,
      );
    } on AiRouteUndeclaredFailure catch (failure) {
      // 处理器可能已经写了：照记一笔，带上撤销，让它（和用户）能收回。
      if (!failure.mayHaveWritten) return _failed(failure);
      final int actionId = await _record(
        invocation,
        spec,
        resultCode: failure.code,
        undo: failure.undo,
      );
      return _failed(
        failure.undo == null
            ? failure
            : failure.withUndo(failure.undo, actionId: actionId),
      );
    } on CtlFailure catch (failure) {
      // 还没决定由谁做、或交给了外部 AI：处理器没跑，不算一次试过的写操作。
      if (spec.risk != OpRisk.read &&
          failure.code != kAiRouteRequiredCode &&
          failure.code != kAiRouteAgentCode) {
        await _record(invocation, spec, resultCode: failure.code);
      }
      return _failed(failure);
    } on Object catch (error) {
      if (spec.risk != OpRisk.read) {
        await _record(invocation, spec, resultCode: 'internal');
      }
      return AgentToolResult.error('internal', '$error');
    }
    final Object? modelData = spec.sensitiveResult
        ? const <String, Object?>{
            'ok': true,
            'note':
                'The result contains a one-time credential; it was shown to the user and withheld from you.',
          }
        : redactAiAgentResult(result.result);
    final String? userPreview = spec.sensitiveResult
        ? _preview(result.result)
        : null;
    // 任务 id 一律经 tasks.track 取（长任务随即开始盯）：只读操作不记操作日志，
    // 但它起的长任务同样要有人盯到终态。
    final String? taskId = tasks.track(invocation.sessionId, op, result.result);
    if (spec.risk == OpRisk.read) {
      return AgentToolResult.ok(
        modelData,
        taskId: taskId,
        userPreview: userPreview,
      );
    }
    final int actionId = await _record(
      invocation,
      spec,
      resultCode: 'ok',
      undo: result.undo,
    );
    return AgentToolResult.ok(
      modelData,
      actionId: result.undo == null ? null : '$actionId',
      before: result.undo?.before,
      after: result.undo?.after,
      taskId: taskId,
      userPreview: userPreview,
    );
  }

  /// 操作失败交给模型的唯一出口：`details` 与成功结果一样先抹掉凭据。
  static AgentToolResult _failed(CtlFailure failure) => AgentToolResult.error(
    failure.code,
    failure.message,
    failure.details == null
        ? null
        : redactAiAgentResult(failure.details)! as Map<String, Object?>,
  );

  static String _preview(Object? data) {
    try {
      return const JsonEncoder.withIndent('  ').convert(data);
    } on JsonUnsupportedObjectError {
      return '$data';
    }
  }

  Future<int> _record(
    AgentToolInvocation invocation,
    FushiOpSpec spec, {
    required String resultCode,
    OpUndoRecord? undo,
  }) => database.insertAiAgentAction(
    AiAgentActionsCompanion.insert(
      sessionId: invocation.sessionId,
      opId: invocation.name,
      argsJson: jsonEncode(redactAiAgentArgs(invocation.arguments)),
      risk: spec.risk.name,
      confirmation:
          (invocation.confirmed || (undo?.userConfirmed ?? false)
                  ? AiActionConfirmation.user
                  : AiActionConfirmation.auto)
              .dbValue,
      resultCode: resultCode,
      undoPayloadJson: Value<String?>(
        undo == null ? null : jsonEncode(undo.storagePayload),
      ),
      beforeText: Value<String?>(undo?.before),
      afterText: Value<String?>(undo?.after),
      createdAt: _clock().millisecondsSinceEpoch,
    ),
  );

  @override
  Future<AgentUndoResult> undo(String actionId) async {
    final int? id = int.tryParse(actionId);
    final AiAgentActionRow? row = id == null
        ? null
        : await database.getAiAgentAction(id);
    if (row == null || row.undoPayloadJson == null) {
      return const AgentUndoResult(AgentUndoStatus.notUndoable);
    }
    if (row.undoneAt != null) {
      return AgentUndoResult(switch (row.undoStatus) {
        'superseded' => AgentUndoStatus.superseded,
        'partial' => AgentUndoStatus.partial,
        _ => AgentUndoStatus.done,
      });
    }
    final OpUndo? undo = catalog[row.opId]?.undo;
    if (undo == null) return const AgentUndoResult(AgentUndoStatus.notUndoable);
    final Object? payload = jsonDecode(row.undoPayloadJson!);
    if (payload is! Map) {
      return const AgentUndoResult(AgentUndoStatus.failed, 'bad_payload');
    }
    final OpUndoOutcome outcome;
    try {
      outcome = await undo.revert(Map<String, Object?>.from(payload));
    } on Object catch (error) {
      return AgentUndoResult(AgentUndoStatus.failed, '$error');
    }
    final AgentUndoStatus status = switch (outcome.status) {
      OpUndoStatus.done => AgentUndoStatus.done,
      OpUndoStatus.superseded => AgentUndoStatus.superseded,
      OpUndoStatus.partial => AgentUndoStatus.partial,
      OpUndoStatus.failed => AgentUndoStatus.failed,
    };
    if (status != AgentUndoStatus.failed) {
      await database.markAiAgentActionUndone(
        row.id,
        undoneAt: _clock().millisecondsSinceEpoch,
        status: outcome.status.name,
      );
    }
    return AgentUndoResult(status, outcome.message);
  }
}

/// 目录操作 → agent 工具描述（表态参数不进 schema）。
AgentToolSpec agentToolSpecOf(FushiOp op) {
  final FushiOpSpec spec = op.spec;
  return AgentToolSpec(
    name: spec.id,
    description: spec.summary,
    // 内置助手说话就是在用 API，不问「由谁做」，那两个参数不给它看。
    parameters: spec.modelSchema(aiRoute: false),
    risk: AgentToolRisk.fromName(spec.risk.name),
    confirm: spec.confirm,
    undoable: spec.undoable,
    longRunning: spec.longRunning,
    preapproved: spec.needsConfirmation && op.consentAlreadyGranted,
  );
}

/// 抹掉参数里像凭据的值（递归）。
Map<String, Object?> redactAiAgentArgs(Map<String, Object?> args) =>
    <String, Object?>{
      for (final MapEntry<String, Object?> e in args.entries)
        e.key: _kSecretKey.hasMatch(e.key)
            ? '<redacted>'
            : e.value is Map
            ? redactAiAgentArgs(Map<String, Object?>.from(e.value! as Map))
            : e.value,
    };
