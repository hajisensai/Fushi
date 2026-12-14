/// OCR 游戏模式会话控制的操作声明（拍板台 wkU3PmrlF0 方案 b：游戏画面上的 OCR 浮条
/// 「暂停识别」）。实现在 app `fushi/lib/src/ops/ctl_game_routes.dart`
/// （`buildGameOcrOpsWith`），CLI 命令在 `commands/game_commands.dart`
/// （`game ocr-pause` / `game ocr-resume`），都引用这里的同一个对象。
///
/// 暂停只属于本局（不进按游戏的捕获记忆），撤销 = 设回执行前的状态。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class GameOcrOps {
  static const OpParam paused = OpParam.boolean(
    'paused',
    description:
        'true = pause recognition (no captures, no new lines, no lookup '
        'boxes on the game); false = resume.',
    required: true,
  );

  static const OpSpec pause = OpSpec(
    id: 'game.ocr.pause',
    method: 'PUT',
    pattern: '/api/admin/game/ocr/paused',
    summary:
        'Pause or resume recognition of the running OCR capture session '
        '(e.g. while the game shows menus or battles instead of dialogue). '
        'Resuming re-reads the current dialogue box; the same line is not '
        'emitted twice.',
    risk: OpRisk.write,
    params: <OpParam>[paused],
  );
}
