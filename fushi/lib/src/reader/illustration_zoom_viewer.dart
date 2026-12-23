/// 插图全屏缩放查看：阅读器正文点图 / 插图册点大图 / 书架端插图册三处共用的
/// 一条缩放路径（半透明遮罩路由 + [InteractiveViewer] + 点图关闭），以及围绕
/// 「一张磁盘图片文件」的复制 / 分享 / 右键菜单动作。宿主只负责解析出 [File]
/// 并决定要不要挂上下文菜单。
library;

import 'dart:io';

import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'package:fushi_engine/epub/epub_book.dart' show fallbackMimeType;
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiSkinSwitch;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupMenuItem;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 缩放看图的路由：非不透明、深色 scrim、点 scrim 关闭。[builder] 提供路由
/// 内容（通常是 [IllustrationZoomViewer]，宿主可在外面再包上下文菜单触发口）。
Route<void> illustrationZoomRoute(BuildContext context, WidgetBuilder builder) {
  return PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.87),
    barrierDismissible: true,
    pageBuilder: (BuildContext routeContext, _, __) => builder(routeContext),
  );
}

/// 任意图片控件的全屏缩放查看：反馈截图（反馈人详情 / 开发者处理台）、复习卡面图
/// 等不是磁盘文件的图都走这里，与 [IllustrationZoomViewer] 同一条路由与同一个
/// [ImageZoomFrame]（缩放拖动、点图 / 点遮罩 / 右上角 × / Esc / 返回键关闭）。
/// 推在根 Navigator 上：铺满整个窗口，不被分栏 / 壳层裁小。
Future<void> showImageZoomViewer(BuildContext context, Widget picture) =>
    Navigator.of(context, rootNavigator: true).push<void>(
      illustrationZoomRoute(
        context,
        (BuildContext _) => ImageZoomFrame(child: picture),
      ),
    );

/// 一张图的缩放查看：点图关闭路由；[onLongPress]（移动端弹图片动作面板，见
/// image_actions_sheet.dart）由宿主决定挂不挂。
class IllustrationZoomViewer extends StatelessWidget {
  const IllustrationZoomViewer({
    super.key,
    required this.file,
    required this.diagnosticTag,
    this.onLongPress,
  });

  final File file;

  /// 坏图解码失败写诊断日志时的来源标签。
  final String diagnosticTag;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return ImageZoomFrame(
      onLongPress: onLongPress,
      child: Image.file(
        file,
        fit: BoxFit.contain,
        // BUG-2496：坏图解码失败退回占位图标，不当致命 FlutterError。
        errorBuilder: (_, Object error, __) {
          ErrorLogService.instance.logDiagnostic(
            '$diagnosticTag.coverDecode',
            '${file.path}: $error',
          );
          return const FushiIcon(FushiIcons.brokenImage, size: 64);
        },
      ),
    );
  }
}

/// 缩放看图的画面本体（放在 [illustrationZoomRoute] 里）：[child] 居中可双指 /
/// 滚轮缩放拖动，点图关闭；右上角一枚关闭圆钮。
class ImageZoomFrame extends StatelessWidget {
  const ImageZoomFrame({super.key, required this.child, this.onLongPress});

  final Widget child;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final Widget viewer = GestureDetector(
      onTap: () => Navigator.pop(context),
      onLongPress: onLongPress,
      child: InteractiveViewer(
        minScale: 0.5,
        maxScale: 10,
        child: Center(child: child),
      ),
    );
    // M3E 图片查看器：图从 0.92 弹到原尺寸（expressive spatial），右上角一枚
    // 浮在 scrim 上的 tonal 关闭圆钮（点图 / 点遮罩关闭照旧，这枚给鼠标与
    // 不知道「点图关闭」的人一个明确出口）。减弱动态效果 / 墨水屏不弹。
    final Duration enter = fushiMotionDuration(context, FushiMotion.long);
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: enter == Duration.zero ? 1 : 0, end: 1),
          duration: enter,
          builder: (BuildContext context, double t, Widget? child) {
            final double pop = const Cubic(0.42, 1.67, 0.21, 0.90).transform(t);
            return Opacity(
              opacity: FushiMotion.enter.transform(t),
              child: Transform.scale(scale: 0.92 + 0.08 * pop, child: child),
            );
          },
          child: viewer,
        ),
        PositionedDirectional(
          top: 0,
          end: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              // M3E：secondaryContainer 92% 圆底；Apple：组件自带的玻璃圆钮。
              child: FushiSkinSwitch(
                material: (BuildContext context) => FushiIconButton(
                  icon: FushiIcons.close,
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  backgroundColor: cs.secondaryContainer.withValues(
                    alpha: 0.92,
                  ),
                  enabledColor: cs.onSecondaryContainer,
                  onTap: () => Navigator.pop(context),
                ),
                apple: (BuildContext context) => FushiIconButton(
                  icon: FushiIcons.close,
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onTap: () => Navigator.pop(context),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 移动端：把图片文件交给系统分享面板。
Future<void> shareImageFile(File file) async {
  if (!file.existsSync()) {
    FushiToast.show(
      msg: t.reader_image_file_unavailable,
      severity: ToastSeverity.error,
    );
    return;
  }
  try {
    await FushiShare.shareFiles(<XFile>[
      XFile(file.path, mimeType: fallbackMimeType(file.path)),
    ], subject: p.basename(file.path));
  } catch (e) {
    FushiToast.show(
      msg: t.reader_image_share_failed(error: e),
      severity: ToastSeverity.error,
    );
  }
}

/// Windows：经原生 `copyImageFile` channel 把图片文件放进剪贴板（CF_DIB）。
Future<void> copyImageFileToClipboard(File file) async {
  if (!file.existsSync()) {
    FushiToast.show(
      msg: t.reader_image_file_unavailable,
      severity: ToastSeverity.error,
    );
    return;
  }
  try {
    await FushiChannels.clipboardImage.invokeMethod<void>(
      'copyImageFile',
      <String, String>{'path': file.path},
    );
    FushiToast.show(
      msg: t.copied_to_clipboard,
      severity: ToastSeverity.success,
    );
  } catch (e) {
    FushiToast.show(
      msg: t.reader_image_copy_failed(error: e),
      severity: ToastSeverity.error,
    );
  }
}

/// Windows 右键图片的菜单（「保存图片」+「复制图片」+「用图片搜索」），锚在
/// [globalPosition]；选中后调 [onSave] / [onCopy] / [onSearch]。[onSave] / [onSearch]
/// 为 null 时不列对应项。
Future<void> showImageCopyContextMenu(
  BuildContext context,
  Offset globalPosition, {
  required Future<void> Function() onCopy,
  Future<void> Function()? onSave,
  Future<void> Function()? onSearch,
}) async {
  // BUG-381 / 1438：[globalPosition] 是窗口坐标；换算到菜单路由所在 Overlay 的本地
  // 坐标（吸收全局界面缩放的 FittedBox）由 [showFushiContextMenu] 统一做，菜单内容
  // 也不再乘界面缩放——菜单在缩放画布内，已经天然跟随界面大小。
  final String? action = await showFushiContextMenu<String>(
    context: context,
    globalPosition: globalPosition,
    items: <PopupMenuEntry<String>>[
      if (onSave != null)
        FushiPopupMenuItem<String>(
          value: 'save',
          icon: FushiIcons.download,
          label: t.reader_image_save,
        ),
      FushiPopupMenuItem<String>(
        value: 'copy',
        icon: FushiIcons.copy,
        label: t.reader_copy_image,
      ),
      if (onSearch != null)
        FushiPopupMenuItem<String>(
          value: 'search',
          icon: FushiIcons.imageSearch,
          label: t.visual_search_action,
        ),
    ],
  );
  if (action == 'copy') {
    await onCopy();
  } else if (action == 'save') {
    await onSave?.call();
  } else if (action == 'search') {
    await onSearch?.call();
  }
}
