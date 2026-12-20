/// BUG-6276：卡落进 Fushi 复习、而复习库在换代途中（要升级 / 上次没升级完 / 正在升级 / 要人处理，见
/// `srs_generation_kind.dart`）时，读制卡落点（`srsMiningChoicesProvider`）抛的是代际状态错误。此前每个读它的地方
/// 各自处理：设置页「Fushi 复习」分区的牌组 / 笔记类型行静默消失，「添加制卡按钮」与「高级制卡」点了什么都不发生
/// （异常没人接）。这里是唯一出口：一律说与点「+」制卡失败同一句话（BUG-5085 的文案），给同一个下一步「打开复习」
/// （`mineFailureOpenReview`，复习页就是升级 / 说明页）。
///
/// 保持本文件为叶子模块（不 import `srs_providers.dart` / `AppModel`），避免被拖进
/// `import_cycle_guard_test` 的强连通分量。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart' show AsyncValue;
import 'package:fushi/src/srs/srs_generation_kind.dart'
    show isSrsGenerationBlocked, srsGenerationMineFailure;
import 'package:fushi/src/srs/srs_mining_choices.dart' show SrsMiningChoices;
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show mineFailureMessage, mineFailureToastAction;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_anki/fushi_anki.dart' show MineOutcome;
import 'package:fushi_engine/srs/srs_storage.dart'
    show SrsLegacyMainDatabasePending;
import 'package:fushi_srs/fushi_srs.dart' show SrsStoreOpenBlocked;
import 'package:material_ui/material_ui.dart';

/// [error] 是代际状态错误时，把它当成一次没写进复习的制卡结果（带分类码，文案与动作都从它派生）；否则 null。
MineOutcome? srsMiningTargetBlockedOutcome(
  Object? error, [
  StackTrace? stackTrace,
]) => error != null && isSrsGenerationBlocked(error)
    ? srsGenerationMineFailure(error, stackTrace ?? StackTrace.empty)
    : null;

void _showBlockedMineToast(Object error, StackTrace stackTrace) {
  final MineOutcome blocked = srsGenerationMineFailure(error, stackTrace);
  FushiToast.showMine(
    msg: mineFailureMessage(blocked),
    status: MineToastStatus.failed,
    action: mineFailureToastAction(blocked),
  );
}

/// 开窗前（制卡按钮编辑器、高级制卡）检查制卡落点：卡落进 Fushi 复习且库在换代途中时，
/// 出与制卡失败同一条提示并返回 false，调用方就不开窗。卡落进 Anki、或落点读得出来时返回
/// true。别的错误（包括偏好未加载等程序缺陷）照旧抛出，不在这里吞。
Future<bool> checkSrsMiningTargetReadable({
  required bool landsInLocalReview,
  required Future<SrsMiningChoices?> Function() loadChoices,
}) async {
  if (!landsInLocalReview) return true;
  try {
    await loadChoices();
    return true;
  } on SrsStoreOpenBlocked catch (error, stackTrace) {
    _showBlockedMineToast(error, stackTrace);
    return false;
  } on SrsLegacyMainDatabasePending catch (error, stackTrace) {
    _showBlockedMineToast(error, stackTrace);
    return false;
  }
}

/// 设置页「Fushi 复习」分区：[choices] 因库在换代途中读不出来时的说明横幅（同一句话 + 「打开复习」）；
/// 读得出来、还在读或别的错误时 null（别的错误不在这里吞，也不在这里解释）。
Widget? srsMiningTargetBlockedNotice(AsyncValue<SrsMiningChoices?> choices) {
  final MineOutcome? blocked = srsMiningTargetBlockedOutcome(
    choices.error,
    choices.stackTrace,
  );
  if (blocked == null) return null;
  // 「打开复习」与制卡失败提示上的是同一个动作（[mineFailureToastAction]）：只有主窗口进程装着它，
  // 正在升级（等它完成就行）时也不给。
  final MineNoticeAction? action = mineFailureToastAction(blocked);
  return FushiInlineNotice(
    key: const ValueKey<String>('srs-mining-target-blocked'),
    severity: FushiNoticeSeverity.warning,
    message: mineFailureMessage(blocked),
    actions: <Widget>[
      if (action != null)
        FushiTextButton(
          key: const ValueKey<String>('srs-mining-target-blocked-open-review'),
          onPressed: action.onPressed,
          child: Text(action.label),
        ),
    ],
  );
}
