/// 复习媒体操作。菜单锚点始终是窗口坐标，所有缩放交给菜单路由。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride, visibleForTesting;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart' show XFile;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/reader/illustration_zoom_viewer.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/srs/srs_navigation.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupMenuItem;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/clipboard_image.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 用原图的 provider 取首帧（含内嵌图、原生 AVIF 解码）。不截卡面，缩放、裁剪、
/// 出处胶囊都不影响复制结果。ImageStream 每次推给监听者的 ImageInfo 由它释放。
Future<Uint8List?> srsImagePng(ImageProvider<Object> provider) async {
  final ImageStream stream = provider.resolve(ImageConfiguration.empty);
  final Completer<ImageInfo> result = Completer<ImageInfo>();
  final ImageStreamListener listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      if (result.isCompleted) {
        info.dispose();
      } else {
        result.complete(info);
      }
    },
    onError: (Object error, StackTrace? stack) {
      if (!result.isCompleted) result.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  try {
    final ImageInfo info = await result.future;
    try {
      final ByteData? data = await info.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      info.dispose();
    }
  } finally {
    stream.removeListener(listener);
  }
}

Future<void> _copyPicture(Future<Uint8List?> Function() read) async {
  try {
    final Uint8List? bytes = await read();
    if (bytes == null || bytes.isEmpty) throw StateError('No image');
    final bool copied = await copyImageToClipboard(bytes);
    FushiToast.show(
      msg: copied
          ? t.copied_to_clipboard
          : t.video_screenshot_clipboard_unsupported,
      severity: copied ? ToastSeverity.success : ToastSeverity.error,
    );
  } catch (e, stack) {
    ErrorLogService.instance.log('SrsCard.copyPicture', e, stack);
    FushiToast.show(
      msg: t.reader_image_copy_failed(error: e),
      severity: ToastSeverity.error,
    );
  }
}

Future<void> showSrsImageViewer(
  BuildContext context,
  Widget picture,
  ImageProvider<Object> provider,
) => srsPushOverlay<void>(
  context,
  illustrationZoomRoute,
  (BuildContext route) => ContextMenuTrigger(
    surface: ShortcutSurface.srsReview,
    onInvoke: (Offset point) => unawaited(
      showImageCopyContextMenu(
        route,
        point,
        onCopy: () => _copyPicture(() => srsImagePng(provider)),
      ),
    ),
    child: ImageZoomFrame(
      onLongPress: () => unawaited(_copyPicture(() => srsImagePng(provider))),
      child: picture,
    ),
  ),
);

enum _ImageAction { zoom, copy }

Future<void> showSrsImageMenu(
  BuildContext context,
  Offset point, {
  required ImageProvider<Object> provider,
  required VoidCallback zoom,
}) async {
  final _ImageAction? action = await showFushiContextMenu<_ImageAction>(
    context: context,
    globalPosition: point,
    items: <PopupMenuEntry<_ImageAction>>[
      FushiPopupMenuItem<_ImageAction>(
        value: _ImageAction.zoom,
        icon: FushiIcons.zoomIn,
        label: t.srs_review_layout_image_large,
      ),
      FushiPopupMenuItem<_ImageAction>(
        value: _ImageAction.copy,
        icon: FushiIcons.copy,
        label: t.reader_copy_image,
      ),
    ],
  );
  if (!context.mounted) return;
  switch (action) {
    case _ImageAction.zoom:
      zoom();
    case _ImageAction.copy:
      await _copyPicture(() => srsImagePng(provider));
    case null:
      break;
  }
}

/// 模板链接仍由左键触发，右键始终可直接操作图片。
class SrsImageActions extends StatelessWidget {
  const SrsImageActions({
    super.key,
    required this.provider,
    required this.picture,
    required this.child,
    this.onLink,
  });
  final ImageProvider<Object> provider;
  final Widget Function() picture;
  final Widget child;
  final VoidCallback? onLink;

  @override
  Widget build(BuildContext context) {
    void zoom() => unawaited(showSrsImageViewer(context, picture(), provider));
    return ContextMenuTrigger(
      surface: ShortcutSurface.srsReview,
      onInvoke: (Offset point) => unawaited(
        showSrsImageMenu(context, point, provider: provider, zoom: zoom),
      ),
      child: MouseRegion(
        cursor: onLink == null
            ? SystemMouseCursors.zoomIn
            : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onLink ?? zoom,
          child: child,
        ),
      ),
    );
  }
}

enum _VideoAction { expand, copy, save, speed, pip }

/// 测试注入口：覆盖 [saveSrsMediaFile] 的桌面另存对话框（不碰真实平台通道）。
@visibleForTesting
Future<String?> Function({
  required String dialogTitle,
  required String fileName,
})?
debugSrsMediaDesktopSaveFileOverride;

/// 测试注入口：覆盖 [saveSrsMediaFile] 的移动端系统分享交付。
@visibleForTesting
Future<bool> Function(List<XFile> files, {String? subject})?
debugSrsMediaMobileShareOverride;

bool _isDesktopForSrsMediaSave() {
  final TargetPlatform? override = debugDefaultTargetPlatformOverride;
  if (override != null) {
    return override == TargetPlatform.windows ||
        override == TargetPlatform.macOS ||
        override == TargetPlatform.linux;
  }
  return isDesktopPlatform;
}

/// 保存复习媒体文件（视频片段等，BUG-6268）：
/// - 桌面：走 [FilePicker.platform.saveFile] 另存为（不传 `bytes`，保持 macOS 兼容，BUG-4786）
///   并把原文件复制到选定路径；
/// - 移动端（Android / iOS）：走 [FushiShare.shareFiles] 系统分享，避免把完整视频读进内存，
///   也避免 `file_picker` 在移动端因缺少 `bytes` 抛 `ArgumentError`。
///
/// 返回是否真的完成另存或成功呈现系统分享面板。
Future<bool> saveSrsMediaFile(
  File file, {
  required String dialogTitle,
  @visibleForTesting bool? desktopOverride,
  @visibleForTesting
  Future<String?> Function({
    required String dialogTitle,
    required String fileName,
  })?
  desktopSaveFile,
  @visibleForTesting
  Future<bool> Function(List<XFile> files, {String? subject})? mobileShare,
}) async {
  final String fileName = p.basename(file.path);
  final bool desktop = desktopOverride ?? _isDesktopForSrsMediaSave();
  if (desktop) {
    final Future<String?> Function({
      required String dialogTitle,
      required String fileName,
    })?
    picker = desktopSaveFile ?? debugSrsMediaDesktopSaveFileOverride;
    final String? path = await (picker != null
        ? picker(dialogTitle: dialogTitle, fileName: fileName)
        : FilePicker.platform.saveFile(
            dialogTitle: dialogTitle,
            fileName: fileName,
          ));
    if (path == null || path.isEmpty || p.equals(path, file.path)) {
      return false;
    }
    if (await File(path).exists() &&
        await FileSystemEntity.identical(path, file.path)) {
      return false;
    }
    await file.copy(path);
    return true;
  }
  final Future<bool> Function(List<XFile> files, {String? subject}) share =
      mobileShare ?? debugSrsMediaMobileShareOverride ?? FushiShare.shareFiles;
  return share(<XFile>[XFile(file.path, name: fileName)], subject: fileName);
}

/// 原生片段和 WebView 里的视频共用。复制的是当前画面，保存的是媒体库原文件。
Future<void> showSrsVideoMenu(
  BuildContext context,
  Offset point, {
  required Future<void> Function() expand,
  required Future<Uint8List?> Function() frame,
  required File? file,
  Future<void> Function(double rate)? speed,
  Future<void> Function()? pip,
}) async {
  final _VideoAction? action = await showFushiContextMenu<_VideoAction>(
    context: context,
    globalPosition: point,
    items: <PopupMenuEntry<_VideoAction>>[
      FushiPopupMenuItem<_VideoAction>(
        value: _VideoAction.expand,
        icon: FushiIcons.fullscreen,
        label: t.video_control_fullscreen,
      ),
      FushiPopupMenuItem<_VideoAction>(
        value: _VideoAction.copy,
        icon: FushiIcons.copy,
        label: t.reader_copy_image,
      ),
      if (file != null)
        FushiPopupMenuItem<_VideoAction>(
          value: _VideoAction.save,
          icon: FushiIcons.download,
          label: t.feedback_dev_video_save,
        ),
      if (speed != null)
        FushiPopupMenuItem<_VideoAction>(
          value: _VideoAction.speed,
          icon: FushiIcons.speed,
          label: t.video_setting_speed,
        ),
      if (pip != null)
        FushiPopupMenuItem<_VideoAction>(
          value: _VideoAction.pip,
          icon: FushiIcons.pictureInPicture,
          label: t.shortcut_action_video_toggle_mini_window,
        ),
    ],
  );
  if (!context.mounted || action == null) return;
  try {
    switch (action) {
      case _VideoAction.expand:
        await expand();
      case _VideoAction.copy:
        await _copyPicture(frame);
      case _VideoAction.save:
        if (file == null) return;
        final bool saved = await saveSrsMediaFile(
          file,
          dialogTitle: t.feedback_dev_video_save,
        );
        if (saved) {
          FushiToast.show(
            msg: t.feedback_dev_video_saved,
            severity: ToastSeverity.success,
          );
        }
      case _VideoAction.speed:
        final double? rate = await showFushiContextMenu<double>(
          context: context,
          globalPosition: point,
          items: <PopupMenuEntry<double>>[
            for (final double rate in const <double>[
              0.25,
              0.5,
              0.75,
              1,
              1.25,
              1.5,
              1.75,
              2,
            ])
              FushiPopupMenuItem<double>(
                value: rate,
                icon: FushiIcons.speed,
                label: '$rate×',
              ),
          ],
        );
        if (context.mounted && rate != null) await speed?.call(rate);
      case _VideoAction.pip:
        await pip?.call();
    }
  } catch (e, stack) {
    ErrorLogService.instance.log('SrsCard.videoMenu', e, stack);
    FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
  }
}
