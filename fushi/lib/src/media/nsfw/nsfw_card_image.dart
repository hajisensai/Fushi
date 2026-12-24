/// 从 NSFW 作品制卡时要不要在卡面上遮住卡图（拍板台 w04vrhUAaX；2026-12-24 改为可点开的
/// 遮罩）。开关是独立偏好「制卡图片也模糊」（`blur_nsfw_card_images`，默认关）。
///
/// 卡里存原图，只给笔记打 `NSFW` 标签（[AnkiMiningContext.nsfwCover]）；遮罩由卡面画：
/// Lapis / Fushi 卡片模板的样式表与原生复习卡面都按这个标签模糊，点图看原图、关掉又遮住。
library;

import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_anki/fushi_anki.dart' show AnkiMiningContext;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_nsfw.dart';

/// 卡图要不要遮住：[maskCardImages]（开关）开、有卡图（[path] 非 null）且宿主是 NSFW。
///
/// 判定出错时按「要遮」处理：多遮一张图点一下就能看，漏遮会直接露出来。
Future<bool> shouldMaskNsfwCardImage({
  required FushiDatabase db,
  required String? path,
  required bool maskCardImages,
  required TagHostKind kind,
  required String? entryKey,
}) async {
  if (path == null || !maskCardImages || entryKey == null) return false;
  try {
    return await isMediaNsfwEffective(db, kind, entryKey);
  } on Exception catch (error, stack) {
    ErrorLogService.instance.log('shouldMaskNsfwCardImage', error, stack);
    return true;
  }
}
