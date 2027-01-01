import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/fushi_preview_frame.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';

/// 外观 › 主题 的色板网格卡（2026-10 M3E 预设精简）：种子色块 + primary /
/// secondary / tertiary 三色条 + 名称。
///
/// - 三色条取自 [scheme]——调用方按**当前明暗**（含「纯黑深色背景」）生成，与
///   生效主题同源；预设本身不带明暗。
/// - 选中：种子色块从圆弹簧变形成圆角方块并浮出对勾（M3E 形状语言）；Apple
///   设计系统恒为圆形颜色井，选中只加对勾。墨水屏 / 减弱动态效果下直接到位。
/// - 整卡是 [FushiCard]：Tab / 方向键 / 手柄可达，Enter / A 选中，长按走
///   [onLongPress]（自定义主题进编辑页）。
class FushiThemePresetCard extends StatelessWidget {
  const FushiThemePresetCard({
    required this.seed,
    required this.scheme,
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
    this.onLongPress,
    this.overlay,
    this.cellWidth = width,
  });

  /// 卡片最小宽度（设置行里按可用宽度算列数，见 [themePresetCellWidth]）。
  static const double width = 72;

  /// 本张卡的实际宽度：调用方按整行宽度等分后传入，卡片拉伸铺满一列，
  /// 行尾不留空白（2026-10-30 用户「这种地方都要自适应自调节」）。
  final double cellWidth;

  final Color seed;
  final ColorScheme scheme;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 未选中时叠在种子色块中央的小图标（「跟随系统取色」的 ✨、新建的 +）。
  final IconData? overlay;

  static const double _blockSize = 36;

  @override
  Widget build(BuildContext context) => FushiContentSkinSwitch(
    material: _swatchCard,
    apple: (BuildContext context) =>
        FushiSkinSwitch(material: _previewCard, apple: _swatchCard),
  );

  /// Apple 与墨水屏：种子色块 + 三色条。
  Widget _swatchCard(BuildContext context) {
    final SettingsKitStyle style = SettingsKitStyle.of(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color onSeed = seed.computeLuminance() > 0.5
        ? const Color(0xFF000000)
        : const Color(0xFFFFFFFF);
    final Widget block = SettingsSpringValue(
      value: selected ? 1 : 0,
      spring: fushiExpressiveFastSpatial,
      builder: (BuildContext context, double v, Widget? _) {
        final double settled = v.clamp(0.0, 1.0);
        final double radius = style.presetSwatchRadius(_blockSize, v);
        return Container(
          width: _blockSize,
          height: _blockSize,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: seed,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              if (overlay != null)
                Opacity(
                  opacity: 1 - settled,
                  child: FushiIcon(overlay!, size: 18, color: onSeed),
                ),
              Opacity(
                opacity: settled,
                child: FushiIcon(FushiIcons.check, size: 22, color: onSeed),
              ),
            ],
          ),
        );
      },
    );
    final Widget stripes = ClipRRect(
      borderRadius: BorderRadius.circular(style.presetStripeRadius),
      child: SizedBox(
        height: 10,
        child: Row(
          children: <Widget>[
            for (final Color c in <Color>[
              scheme.primary,
              scheme.secondary,
              scheme.tertiary,
            ])
              Expanded(child: ColoredBox(color: c)),
          ],
        ),
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      excludeSemantics: true,
      child: FushiCard(
        selected: selected,
        // 紧凑色板：未选中不铺底，只有选中底色与悬停 / 按下状态层，十几个主题
        // 不再一格一张卡占满整屏（2026-10-30 用户「太多太占位」）。
        color: selected ? null : const Color(0x00000000),
        borderRadius: BorderRadius.circular(style.cardRadius),
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          width: cellWidth - 8,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              block,
              const SizedBox(height: 6),
              stripes,
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.fushiType.labelMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Fushi 外观：缩小的真实界面 + 选框（[FushiPreviewFrame]）。
  Widget _previewCard(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      excludeSemantics: true,
      child: FushiCard(
        color: const Color(0x00000000),
        borderRadius: const BorderRadius.all(
          Radius.circular(FushiPreviewFrame.radius),
        ),
        padding: EdgeInsets.zero,
        // 名称排在圆角范围内、与卡同宽：不裁，否则首尾字的下角被圆角切掉。
        clipBehavior: Clip.none,
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          width: cellWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiPreviewFrame(
                selected: selected,
                child: _MiniInterface(scheme: scheme, overlay: overlay),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.fushiType.labelMedium,
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// 宽 [maxWidth]、间距 [gap] 的一行里，主题卡在不窄于
/// [FushiThemePresetCard.width] 的前提下尽量多放、并等分铺满整行时的卡宽。
double themePresetCellWidth(double maxWidth, double gap) {
  const double min = FushiThemePresetCard.width;
  if (!maxWidth.isFinite || maxWidth <= min) return min;
  final int columns = ((maxWidth + gap) / (min + gap)).floor().clamp(
    1,
    1 << 10,
  );
  return (maxWidth - gap * (columns - 1)) / columns;
}

/// 用 [scheme] 画的缩小界面：标题、一张卡片里的两行字、一颗主按钮。
class _MiniInterface extends StatelessWidget {
  const _MiniInterface({required this.scheme, this.overlay});

  final ColorScheme scheme;

  /// 叠在主按钮上的小图标（「跟随系统取色」、新建）。
  final IconData? overlay;

  @override
  Widget build(BuildContext context) {
    Widget bar(Color color, double factor, double height) =>
        FractionallySizedBox(
          widthFactor: factor,
          child: SizedBox(
            height: height,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: color,
                shape: const StadiumBorder(),
              ),
            ),
          ),
        );
    final IconData? mark = overlay;
    return ColoredBox(
      color: scheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            bar(scheme.onSurface, 0.55, 5),
            const SizedBox(height: 5),
            DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: const BorderRadius.all(Radius.circular(6)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    bar(scheme.onSurfaceVariant, 0.9, 3),
                    const SizedBox(height: 4),
                    bar(scheme.tertiary, 0.6, 3),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 5),
            Container(
              height: 14,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: scheme.primary,
                shape: const StadiumBorder(),
              ),
              child: mark == null
                  ? null
                  : FushiIcon(mark, size: 11, color: scheme.onPrimary),
            ),
          ],
        ),
      ),
    );
  }
}
