import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show fushiAppleCompact, fushiAppleSolidButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show fushiAppleMacScale;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// Apple 设计系统下的 Apple Music（iOS 27 / macOS 27）式裸字形按钮：静止时无底、
/// 无着色、无玻璃圆钮，只有一枚 label / secondaryLabel 色的 SF 字形。本体是库
/// GlassButton 的无底实色面（[fushiAppleSolidButton]）：按下时字形缩小、身后浮出
/// 一枚半透明圆形高亮，松手即淡出。
///
/// 只在 `isGlassDesign(context)` 为真的分支里用（M3E 分支走
/// `FushiIconButtonControl` / `FushiExpressivePlayButton` 的 M3E 外形）。使用方：
/// 音乐「正在播放」页 / 迷你条 / 队列面板，以及所有播放条共用的
/// `FushiExpressivePlayButton` 的 Apple 分支（经 [FushiApplePlayPauseButton]）。
///
/// 开关类（循环 / 随机 / 喜欢 / AB 循环 / 音效）的「开」不铺色块：[selected] 时
/// 字形换实心版（[FushiIcons.filled]）并提到 label 色，关时是 secondaryLabel 的
/// 描边版。[prominent]（上一首 / 播放 / 下一首）恒为 label 色实心字形；其余非开关
/// 按钮静止时按 [secondary] 取 secondaryLabel（Apple Music 底部那排工具图标）或
/// label。
///
/// 键盘 / 手柄可达：Enter / 手柄 A（[ActivateIntent]）触发 [onPressed]，焦点环由库
/// 画；[tooltip] 同时作悬停提示与无障碍名称。
class FushiAppleGlyphButton extends StatelessWidget {
  const FushiAppleGlyphButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.selected,
    this.prominent = false,
    this.secondary = true,
    this.glyphSize,
    this.extent,
    this.focusNode,
    this.autofocus = false,
  });

  /// 描边版字形；选中时自动换 [FushiIcons.filled]。
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 开关态；null = 不是开关（语义上不报 selected）。
  final bool? selected;

  /// 主操作（上一首 / 下一首 / 播放）：恒为 label 色的实心字形。
  final bool prominent;

  /// 非开关、非主操作的按钮静止时用 secondaryLabel（true）还是 label（false）。
  final bool secondary;

  /// 字形边长；null = Apple bar button 口径（桌面 18 × macOS 档缩放 / 移动 20）。
  final double? glyphSize;

  /// 命中区 / 按下高亮圆的直径；null = 桌面 36 × 缩放 / 移动 44。
  final double? extent;

  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool compact = fushiAppleCompact(context);
    final double macScale = fushiAppleMacScale(context);
    final double glyph = glyphSize ?? (compact ? 18 * macScale : 20);
    final double side = extent ?? (compact ? 36 * macScale : 44);
    final bool on = selected ?? false;
    // 禁用态由库整体降到 50%，这里不再换 tertiaryLabel。
    final Color color = prominent || on || (selected == null && !secondary)
        ? apple.label
        : apple.secondaryLabel;
    final IconData shown = prominent || on ? FushiIcons.filled(icon) : icon;
    final Widget face = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.standard,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          FadeTransition(
            opacity: animation,
            child: ScaleTransition(scale: animation, child: child),
          ),
      child: FushiIcon(
        shown,
        key: ValueKey<IconData>(shown),
        size: glyph,
        color: color,
      ),
    );
    // 提示气泡在按钮外面；合并成一个语义节点，名称 / 选中 / 点按不漂到相邻控件。
    return MergeSemantics(
      child: FushiTooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: fushiAppleSolidButton(
          context,
          onPressed: onPressed,
          shape: const LiquidOval(),
          extent: side,
          pressScale: 0.86,
          semanticLabel: tooltip,
          selected: selected,
          focusNode: focusNode,
          autofocus: autofocus,
          child: face,
        ),
      ),
    );
  }
}

/// Apple Music 式播放 / 暂停键：无底、无着色的大号实心字形（play.fill /
/// pause.fill，label 色），按下缩小 + 身后半透明圆高亮；两态之间字形交叉淡入 +
/// 缩放（[FushiAppleGlyphButton] 里的 [AnimatedSwitcher]，时长取动效令牌）。
class FushiApplePlayPauseButton extends StatelessWidget {
  const FushiApplePlayPauseButton({
    super.key,
    required this.isPlaying,
    required this.tooltip,
    required this.onPressed,
    required this.glyphSize,
    required this.extent,
  });

  final bool isPlaying;
  final String tooltip;
  final VoidCallback? onPressed;
  final double glyphSize;
  final double extent;

  @override
  Widget build(BuildContext context) => FushiAppleGlyphButton(
    icon: isPlaying ? FushiIcons.pause : FushiIcons.play,
    tooltip: tooltip,
    onPressed: onPressed,
    prominent: true,
    glyphSize: glyphSize,
    extent: extent,
  );
}
