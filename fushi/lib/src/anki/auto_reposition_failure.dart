/// 制卡后自动重排失败时给用户的提示（Anki 与 Fushi 复习共用）。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 文案在这一层渲染：调度器本身够不到 `t.*`（它要保持无 Flutter 依赖），在那边拼字面量等于让 17 种语言的用户都看英文。
///
/// 原因进错误日志（用户上传的就是这份）：自动重排无人值守，toast 只有牌组名，日志是唯一能定位「一直失败」的证据
/// （BUG-3272）。
void reportAutoRepositionFailure(
  String deckName,
  Object error,
  StackTrace? stack,
) {
  ErrorLogService.instance.log('AnkiAutoReposition[$deckName]', error, stack);
  FushiToast.showMine(
    msg: t.anki_reposition_auto_failed(deck: deckName),
    status: MineToastStatus.failed,
  );
}
