/// 「外部 AI 操作时，用到 AI 的部分由谁做」的决定：查看、设置、清除
/// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。实现在 app
/// `fushi/lib/src/ops/ctl_ai_route_routes.dart`，与设置 › AI「外部 AI 操作时」读写同一份偏好；
/// CLI 命令 `ai route-ls` / `route-set` / `route-clear` 在 `commands/settings_ai_commands.dart`。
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
        'user. Buttons in Fushi and background tasks are not affected.',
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
}
