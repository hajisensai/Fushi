import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:fushi/src/utils/components/apple/apple_radii.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart'
    show fushiDialogGlassSettings;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

/// 底部短时通知（[FushiToast]）的 Apple 外观：库的 [GlassToast]（经
/// [FushiAppleNotice]）。M3E 外观是 [FushiToastCapsule]，两者由调用方经
/// [FushiSkinSwitch] 分派。
class FushiAppleToastHud extends StatelessWidget {
  const FushiAppleToastHud({
    super.key,
    required this.message,
    this.icon,
    this.severity = ToastSeverity.neutral,
    this.backgroundColor,
    this.textColor,
    this.busy = false,
  });

  final String message;
  final IconData? icon;
  final ToastSeverity severity;

  /// 进行中（[FushiToast.showOngoing]）：图标位画系统菊花（iOS HUD 的不定态），优先于
  /// [icon]。
  final bool busy;

  /// 调用方显式给的底色（优先于默认玻璃）。
  final Color? backgroundColor;

  /// 调用方显式给的字色（优先于 label）。
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    final IconData? icon = this.icon;
    return FushiAppleNotice(
      message: message,
      icon: busy
          ? fushiAppleActivityIndicator(context, size: 20)
          : icon == null
          ? null
          : FushiIcon(icon),
      type: switch (severity) {
        ToastSeverity.neutral => GlassToastType.neutral,
        ToastSeverity.info => GlassToastType.info,
        ToastSeverity.success => GlassToastType.success,
        ToastSeverity.warning => GlassToastType.warning,
        ToastSeverity.error => GlassToastType.error,
      },
      backgroundColor: backgroundColor,
      textColor: textColor,
    );
  }
}

/// Apple 短时提示（toast 与 SnackBar 共用）：库的 [GlassToast]。
///
/// [GlassToast] 的正文固定两行截断、只收字符串、不能换字色 / 底色，所以放不下的
/// 长文（错误信息）、调用方给的自定义内容或颜色，用同一圆角与玻璃参数的
/// [GlassContainer] 完整显示。
class FushiAppleNotice extends StatelessWidget {
  const FushiAppleNotice({
    super.key,
    this.message,
    this.content,
    this.icon,
    this.type = GlassToastType.neutral,
    this.action,
    this.backgroundColor,
    this.textColor,
  }) : assert(message != null || content != null);

  final String? message;

  /// [message] 为空时的自定义内容。
  final Widget? content;

  /// null = 按 [type] 取默认图标（只有 [message] 时）。
  final Widget? icon;
  final GlassToastType type;
  final GlassToastAction? action;
  final Color? backgroundColor;
  final Color? textColor;

  /// 库里 [GlassToast] 的正文字样与尺寸（glass_toast.dart），量「两行放不放得下」
  /// 用；动作字比正文小一号，按正文字号量只会略偏保守。
  static const TextStyle _messageStyle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.2,
  );
  static const double _toastMaxWidth = 400;

  /// 边框 2 + 左右内边距 32 + 图标 20 + 间距 12。
  static const double _toastChrome = 66;

  /// 动作前间距 12 + 按钮左右内边距 24。
  static const double _actionChrome = 36;

  @override
  Widget build(BuildContext context) {
    final String? text = message;
    // 普通提示（info / neutral）图标与边框一律中性，强调色只给动作。库的动作字跟着
    // 类型色走（中性就是灰字），带动作时改用 [_panel]。
    final bool plain =
        type == GlassToastType.info || type == GlassToastType.neutral;
    // [GlassToast] 不能走系统模糊，弹在 WebView 上时也用 [_panel]。
    final bool overPlatformView = FushiOverPlatformView.of(context);
    if (text == null ||
        overPlatformView ||
        backgroundColor != null ||
        textColor != null ||
        (plain && action != null)) {
      return _panel(context);
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (!_fitsToast(context, text, constraints.maxWidth)) {
          return _panel(context);
        }
        return GlassToast(
          message: text,
          icon: _icon,
          type: plain ? GlassToastType.neutral : type,
          action: action,
          settings: fushiDialogGlassSettings(context),
          quality: fushiGlassQuality(context, prominent: true),
        );
      },
    );
  }

  Widget get _icon =>
      icon ??
      FushiIcon(switch (type) {
        GlassToastType.success => CupertinoIcons.check_mark_circled_solid,
        GlassToastType.error => CupertinoIcons.xmark_circle_fill,
        GlassToastType.warning => CupertinoIcons.exclamationmark_triangle_fill,
        GlassToastType.info ||
        GlassToastType.neutral => CupertinoIcons.info_circle_fill,
      });

  bool _fitsToast(BuildContext context, String text, double maxWidth) {
    final TextStyle base = DefaultTextStyle.of(context).style;
    TextPainter layout(String value, TextStyle style, double width) =>
        TextPainter(
          text: TextSpan(text: value, style: base.merge(style)),
          maxLines: 2,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: math.max(0, width));
    double width = math.min(maxWidth, _toastMaxWidth) - _toastChrome;
    final GlassToastAction? action = this.action;
    if (action != null) {
      final TextPainter label = layout(
        action.label,
        _messageStyle,
        double.infinity,
      );
      width -= label.width + _actionChrome;
      label.dispose();
    }
    final TextPainter body = layout(text, _messageStyle, width);
    final bool fits = width > 0 && !body.didExceedMaxLines;
    body.dispose();
    return fits;
  }

  Widget _panel(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final GlassToastAction? action = this.action;
    final String? text = message;
    final Color accent = switch (type) {
      GlassToastType.neutral || GlassToastType.info => apple.secondaryLabel,
      GlassToastType.success => apple.success,
      GlassToastType.warning => apple.warning,
      GlassToastType.error => apple.destructive,
    };
    return Semantics(
      liveRegion: true,
      child: GlassContainer(
        useOwnLayer: true,
        platformViewBackdrop: FushiOverPlatformView.of(context),
        quality: fushiGlassQuality(context, prominent: true),
        settings: fushiDialogGlassSettings(context, tint: backgroundColor),
        shape: const LiquidRoundedSuperellipse(borderRadius: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, maxWidth: 560),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: action == null ? 12 : 8,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (text != null) ...<Widget>[
                  IconTheme.merge(
                    data: IconThemeData(color: accent, size: 20),
                    child: _icon,
                  ),
                  const SizedBox(width: 12),
                ],
                Flexible(
                  child: DefaultTextStyle.merge(
                    style: _messageStyle.copyWith(
                      color: textColor ?? apple.label,
                    ),
                    child: IconTheme.merge(
                      data: IconThemeData(color: apple.secondaryLabel),
                      child: text == null ? content! : Text(text),
                    ),
                  ),
                ),
                if (action != null) ...<Widget>[
                  const SizedBox(width: 12),
                  FushiPlainButton(
                    borderRadius: FushiAppleRadii.of(context).highlightRadius,
                    onPressed: action.onPressed,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Text(
                            action.label,
                            style: _messageStyle.copyWith(
                              color: apple.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
