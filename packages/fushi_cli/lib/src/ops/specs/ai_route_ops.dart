/// 「外部 AI 操作时，用到 AI 的部分由谁做」的决定：查看、设置、清除
/// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。实现在 app
/// `fushi/lib/src/ops/ctl_ai_route_routes.dart`，与设置 › AI「外部 AI 操作时」读写同一份偏好；服务端在
/// `fushi_server` 的 `server_ai_route.dart`，存在服务端自己的库里；
/// CLI 命令 `ai route-ls` / `route-set` / `route-clear` / `pending` / `pending-done` 在 `commands/settings_ai_commands.dart`。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class AiRouteOps {
  static const String root = '/api/admin/ai/routes';

  static const OpParam feature = OpParam.string(
    'feature',
    description:
        'AI feature key from settings.ai.route.list. Omit it to mean every '
        'AI feature.',
  );

  static const OpParam route = OpParam.string(
    'route',
    description:
        'api = use the AI provider configured in Fushi, agent = the external '
        'AI does it itself.',
    required: true,
    enumValues: <String>['api', 'agent'],
  );

  static const OpSpec list = OpSpec(
    id: 'settings.ai.route.list',
    method: 'GET',
    pattern: root,
    summary:
        'What the user decided about who does the AI part when an external AI '
        'operates Fushi: the choice for every feature (null = ask each time), '
        'the features decided separately, and for each feature what would be '
        'sent, the provider in use and which operations an external AI uses '
        'to do it itself.',
  );

  static const OpSpec set = OpSpec(
    id: 'settings.ai.route.set',
    method: 'PUT',
    pattern: root,
    summary:
        'Remember who does the AI part when an external AI operates Fushi, '
        'for one feature or for all of them (features decided separately keep '
        'their own choice). Only when the user said so; never choose for the '
        'user. route=api makes Fushi ask the user in its own window and waits '
        'up to 2 minutes; without their approval nothing is saved. Buttons in '
        'Fushi and background tasks are not affected.',
    risk: OpRisk.write,
    params: <OpParam>[feature, route],
  );

  static const OpSpec clear = OpSpec(
    id: 'settings.ai.route.clear',
    method: 'POST',
    pattern: '$root/clear',
    summary:
        'Forget the remembered choice of one feature (it follows the choice '
        'for every feature again), or all remembered choices when `feature` '
        'is omitted (ask each time again).',
    risk: OpRisk.write,
    params: <OpParam>[feature],
  );

  static const OpParam pendingId = OpParam.entityRef(
    'id',
    description: 'aiPendingInfo.id of the result that listed the questions.',
    required: true,
  );
  static const OpParam pendingAfter = OpParam.integer(
    'after',
    description: 'aiPendingInfo.nextAfter of the previous page.',
  );
  static const OpParam pendingLimit = OpParam.integer(
    'limit',
    description: 'Questions per page (default 50, at most 200).',
  );
  static const OpParam pendingNumber = OpParam.integer(
    'n',
    description: 'The n of the question.',
    required: true,
  );
  static const OpParam pendingKeys = OpParam.stringList(
    'keys',
    description:
        'Only these entries of the question (from `keys`). Omit it when the '
        'whole question is settled.',
  );

  static const OpSpec pending = OpSpec(
    id: 'ai.pending.list',
    method: 'GET',
    pattern: pendingRoot,
    summary:
        'The next page of what an operation left for you to decide '
        '(aiPending): total, the prompt of each kind of question once, and '
        'the questions still open. Answered ones drop out by themselves when '
        'the write-back operation succeeds. Kept in memory only.',
    params: <OpParam>[pendingId, pendingAfter, pendingLimit],
  );

  static const OpSpec pendingDone = OpSpec(
    id: 'ai.pending.done',
    method: 'POST',
    pattern: '$pendingRoot/done',
    summary:
        'Tell Fushi you decided a question of aiPending and there is nothing '
        '(more) to write back: it should stay as it is, or none of the '
        'candidates fits. Same outcome as the built-in AI not recognizing '
        'it: left for the user to confirm and not asked again, not even '
        'after switching to the API. Without it the question comes back on '
        'the next run.',
    risk: OpRisk.write,
    params: <OpParam>[pendingId, pendingNumber, pendingKeys],
  );

  static const String pendingRoot = '/api/admin/ai/pending';
}

/// 同一组操作挂在无头服务端的 admin 上：决定存在服务端，管的是外部 AI 经 `fushi_server`
/// 命令行或 admin_token 发起的调用。
abstract final class ServerAiRouteOps {
  static const OpSpec list = OpSpec(
    id: 'server.settings.ai.route.list',
    method: 'GET',
    pattern: AiRouteOps.root,
    summary:
        'What was decided on this server about who does the AI part when an '
        'external AI operates it: the choice for every feature (null = ask '
        'each time), the features decided separately, and for each feature '
        'what would be sent, the provider in use and which server operations '
        'an external AI uses to do it itself.',
  );

  static const OpSpec set = OpSpec(
    id: 'server.settings.ai.route.set',
    method: 'PUT',
    pattern: AiRouteOps.root,
    summary:
        'Remember on this server who does the AI part when an external AI '
        'operates it, for one feature or for all of them (features decided '
        'separately keep their own choice). Only when the user said so; never '
        'choose for the user. The WebUI, paired devices and background tasks '
        'are not affected.',
    risk: OpRisk.write,
    params: <OpParam>[_feature, AiRouteOps.route],
  );

  static const OpSpec clear = OpSpec(
    id: 'server.settings.ai.route.clear',
    method: 'POST',
    pattern: '${AiRouteOps.root}/clear',
    summary:
        'Forget the choice remembered on this server for one feature (it '
        'follows the choice for every feature again), or all remembered '
        'choices when `feature` is omitted (ask each time again).',
    risk: OpRisk.write,
    params: <OpParam>[_feature],
  );

  static const OpSpec pending = OpSpec(
    id: 'server.ai.pending.list',
    method: 'GET',
    pattern: AiRouteOps.pendingRoot,
    summary:
        'The next page of what a server operation left for you to decide '
        '(aiPending): total, the prompt of each kind of question once, and '
        'the questions still open. Kept in memory only.',
    params: <OpParam>[
      AiRouteOps.pendingId,
      AiRouteOps.pendingAfter,
      AiRouteOps.pendingLimit,
    ],
  );

  static const OpSpec pendingDone = OpSpec(
    id: 'server.ai.pending.done',
    method: 'POST',
    pattern: '${AiRouteOps.pendingRoot}/done',
    summary:
        'Tell the server you decided a question of aiPending and there is '
        'nothing (more) to write back: it should stay as it is, or none of '
        'the candidates fits.',
    risk: OpRisk.write,
    params: <OpParam>[
      AiRouteOps.pendingId,
      AiRouteOps.pendingNumber,
      AiRouteOps.pendingKeys,
    ],
  );

  static const OpParam _feature = OpParam.string(
    'feature',
    description:
        'AI feature key from server.settings.ai.route.list. Omit it to mean '
        'every AI feature.',
  );
}

/// 一个挂载面上的声明（实现只有引擎的 `ai_route_ops.dart` 一份）。
final class AiRouteOpMount {
  const AiRouteOpMount._({
    required this.list,
    required this.set,
    required this.clear,
    required this.feature,
    required this.pending,
    required this.pendingDone,
  });

  static const AiRouteOpMount app = AiRouteOpMount._(
    list: AiRouteOps.list,
    set: AiRouteOps.set,
    clear: AiRouteOps.clear,
    feature: AiRouteOps.feature,
    pending: AiRouteOps.pending,
    pendingDone: AiRouteOps.pendingDone,
  );

  static const AiRouteOpMount server = AiRouteOpMount._(
    list: ServerAiRouteOps.list,
    set: ServerAiRouteOps.set,
    clear: ServerAiRouteOps.clear,
    feature: ServerAiRouteOps._feature,
    pending: ServerAiRouteOps.pending,
    pendingDone: ServerAiRouteOps.pendingDone,
  );

  final OpSpec list;
  final OpSpec set;
  final OpSpec clear;

  /// [set] 与 [clear] 的功能参数（说明里指的是各自那面的列表操作）。
  final OpParam feature;

  /// 交给外部 AI 判断的项：续读，以及说一声「判断完了、不用写」。
  final OpSpec pending;
  final OpSpec pendingDone;
}
