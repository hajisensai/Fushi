/// 图片搜索的唯一流程：用户主动选图 → 裁切 → 预览将发往第三方的范围与服务名 → 确认后
/// 才上传，结果在系统浏览器里打开。所有入口（长按图片面板、漫画 / 插图右键菜单、识字
/// 选取页、识字失败后的提示）都走这里，不各自拼上传。
///
/// 五个平台行为一致，没有平台被关掉：裁切与上传在应用内，结果页交给系统浏览器。没有
/// 网络 / 服务不可用 / 打不开浏览器时，都在确认框里说明，不静默失败。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/crop_image_dialog_page.dart'
    show discardCroppedImage, showCropImageDialog;
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiConfirmDialog;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/visual_search/visual_search_dialog.dart';
import 'package:fushi/src/visual_search/visual_search_service.dart';
import 'package:fushi_core/fushi_core.dart' show createScratchTemp;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// 让用户从磁盘图片 [source] 裁出要搜的范围，再进确认框。裁切或确认里取消 = 什么都不发。
Future<void> searchImageFile(BuildContext context, File source) async {
  final File? cropped = await showCropImageDialog(context, source);
  if (cropped == null) return;
  final Uint8List bytes;
  try {
    bytes = await cropped.readAsBytes();
  } finally {
    // 裁切件只为这次搜索存在，不留在盘上。
    await discardCroppedImage(cropped);
  }
  final Uint8List? jpeg = await encodeVisualSearchImageAsync(bytes);
  if (jpeg == null) {
    FushiToast.show(
      msg: t.creator_crop_image_unreadable,
      severity: ToastSeverity.error,
    );
    return;
  }
  if (!context.mounted) return;
  await showAppDialog<void>(
    context: context,
    builder: (_) => VisualSearchDialog(jpeg: jpeg),
  );
}

/// [searchImageFile] 的内存字节版（截图 / 照片 / 网页图）：裁切框读文件，这里落一份一次性
/// 临时件，流程结束就删。
Future<void> searchImageBytes(BuildContext context, Uint8List bytes) async {
  final Directory dir = await createScratchTemp('fushi_visual_search_');
  try {
    final File file = File(p.join(dir.path, 'image'));
    await file.writeAsBytes(bytes);
    if (!context.mounted) return;
    await searchImageFile(context, file);
  } finally {
    await dir.delete(recursive: true);
  }
}

/// 图片 [bytes] 没认出字（[reason] 是原来的失败提示）：说明原因，并给出「裁切后用图片
/// 搜索认字」。用户不要就到此为止。
Future<void> offerVisualSearchAfterOcr(
  BuildContext context, {
  required String reason,
  required Uint8List bytes,
}) async {
  final bool accepted = await showFushiConfirmDialog(
    context: context,
    title: reason,
    message: t.visual_search_ocr_offer,
    icon: FushiIcons.imageSearch,
    confirmLabel: t.visual_search_ocr_offer_confirm,
  );
  if (!accepted || !context.mounted) return;
  await searchImageBytes(context, bytes);
}
