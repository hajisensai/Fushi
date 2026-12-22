/// 笔记编辑器 / 卡片外观编辑器里一排颜色格共用的一格（字色、标记色、块颜色）。
library;

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

/// 32 见方的圆形颜色格；[argb] 为 null = 「不用颜色」（禁止符号）。M3E 选中是 3px
/// primary 描边；Apple 是颜色选择器的色点（[FushiColorSwatch]，选中外圈强调色环），
/// 按下变淡。
class SrsColorSwatchButton extends StatelessWidget {
  const SrsColorSwatchButton({
    super.key,
    required this.argb,
    required this.selected,
    required this.onTap,
    this.curve = Curves.linear,
    this.focusable = false,
  });

  final int? argb;
  final bool selected;
  final VoidCallback onTap;

  /// M3E 选中描边过渡的曲线。
  final Curve curve;

  /// Apple 下是否进焦点链；false = 点它不动输入框的焦点。
  final bool focusable;

  static const double _size = 32;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final int? argb = this.argb;
    final Color fill = argb == null
        ? FushiDesignTokens.of(context).surfaces.page
        : Color(argb);
    final Widget? glyph = argb == null
        ? FushiIcon(FushiIcons.block, size: 18, color: scheme.onSurfaceVariant)
        : null;
    return FushiSkinSwitch(
      apple: (BuildContext context) => ExcludeFocus(
        excluding: !focusable,
        child: FushiPlainButton(
          onPressed: onTap,
          borderRadius: const BorderRadius.all(Radius.circular(_size / 2)),
          child: FushiColorSwatch(
            color: fill,
            size: _size,
            shape: FushiColorSwatchShape.dot,
            selected: selected,
            overlay: glyph,
          ),
        ),
      ),
      material: (BuildContext context) => FushiPressScale(
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: curve,
            width: _size,
            height: _size,
            decoration: BoxDecoration(
              color: fill,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
                width: selected ? 3 : 1,
              ),
            ),
            child: glyph,
          ),
        ),
      ),
    );
  }
}
