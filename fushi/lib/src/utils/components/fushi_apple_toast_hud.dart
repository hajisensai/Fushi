import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

/// Apple toast 胶囊的单行最小高度。
const double _kAppleToastMinHeight = 48;

/// Apple toast 胶囊的圆角：取单行高的一半，单行时正好是全胶囊，多行退成圆角块（与
/// Apple 版 SnackBar 同一形态）。是由高度推出的几何形状，不是圆角档位 token。
const Radius _kAppleToastCorner = Radius.circular(_kAppleToastMinHeight / 2);

/// Apple 下语义图标的颜色：iOS 系统色（单色强调色主题下 info 就是黑 / 白）。
Color? _appleSeverityColor(FushiAppleColors apple, ToastSeverity severity) {
  switch (severity) {
    case ToastSeverity.neutral:
      return null;
    case ToastSeverity.info:
      return apple.accent;
    case ToastSeverity.success:
      return apple.success;
    case ToastSeverity.warning:
      return apple.warning;
    case ToastSeverity.error:
      return apple.destructive;
  }
}

/// 底部短时通知（[FushiToast]）的 Apple 外观：iOS HUD 式毛玻璃胶囊（系统「降低
/// 透明度」/ 增强对比度下材质为 off，不模糊、实色铺满），柔和大半径投影把它从
/// 内容上托起来。M3E 外观是 [FushiToastCapsule]，两者由调用方经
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

  /// 调用方显式给的底色（优先于 HUD 默认的毛玻璃底）。
  final Color? backgroundColor;

  /// 调用方显式给的字色（优先于 label）。
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final bool dark = theme.colorScheme.brightness == Brightness.dark;
    // 系统「降低透明度」/ 增强对比度下（材质 off）不模糊、实色铺满。
    final bool translucent = glassMaterialOf(context) != FushiGlassMaterial.off;
    final Color fill =
        backgroundColor ??
        (dark ? const Color(0xFF2C2C2E) : Colors.white).withValues(
          alpha: translucent ? 0.92 : 1,
        );
    final Color foreground = textColor ?? apple.label;
    final Color? iconColor = _appleSeverityColor(apple, severity);
    final IconData? icon = this.icon;
    final bool lead = busy || icon != null;
    final Widget content = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: _kAppleToastMinHeight,
        maxWidth: 480,
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: lead ? 16 : 20,
          end: 20,
          top: 12,
          bottom: 12,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (busy) ...<Widget>[
              SizedBox.square(
                dimension: 18,
                child: FushiCircularProgressIndicator(
                  constraints: const BoxConstraints.tightFor(
                    width: 18,
                    height: 18,
                  ),
                  // 不定态菊花取系统灰（null），语义色只在调用方给了 severity 时用。
                  color: iconColor,
                ),
              ),
              const SizedBox(width: 10),
            ] else if (icon != null) ...<Widget>[
              FushiIcon(icon, color: iconColor ?? foreground, size: 18),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: Text(
                message,
                textAlign: lead ? TextAlign.start : TextAlign.center,
                style: (theme.textTheme.bodyMedium ?? const TextStyle())
                    .copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      height: 1.25,
                    )
                    .copyWith(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
    return DecoratedBox(
      // 柔和大半径投影只画在胶囊外圈，把 HUD 从内容上托起来。
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.all(_kAppleToastCorner),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.40 : 0.14),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(_kAppleToastCorner),
        child: translucent
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: ColoredBox(color: fill, child: content),
              )
            : ColoredBox(color: fill, child: content),
      ),
    );
  }
}
