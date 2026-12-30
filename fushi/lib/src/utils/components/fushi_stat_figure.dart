/// 统计读数：数字大、单位小一半颜色淡，数值变了逐位滚动（mochi 的 MochiStat，
/// Apache-2.0；取值见组件重设计 2026-12-30）。
///
/// 内容层的文字，三种设计系统同一份；墨水屏与减少动画下直接换字（[FushiCounterText]）。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';

class FushiStatFigure extends StatelessWidget {
  const FushiStatFigure(
    this.value, {
    super.key,
    this.color,
    this.unitColor,
    this.style,
    this.large = true,
  });

  /// 带单位的整串读数（「1小时 6分」「92%」）。
  final String value;
  final Color? color;
  final Color? unitColor;

  /// 数字的字阶；null = 24 号（[large] 为假时 17 号，给挤在一排的小读数）。
  final TextStyle? style;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle figure =
        (style ??
                (large
                    ? context.fushiType.headlineSmall
                    : context.fushiType.titleMedium))
            .copyWith(
              color: color ?? cs.onSurface,
              fontWeight: FontWeight.w600,
              height: 1.2,
            );
    // 单位小一半；原本就不大的读数里不再小到看不清。
    final double size = figure.fontSize ?? 24;
    final double unit = (size / 2).clamp(12, 40);
    // 装不下时整体缩小，不折行：读数折成两行就不像一个数了。
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: FushiCounterText(
        value,
        style: figure,
        unitStyle: figure
            .apply(fontSizeFactor: unit / size)
            .copyWith(
              fontWeight: FontWeight.w500,
              color: unitColor ?? cs.onSurfaceVariant,
            ),
      ),
    );
  }
}
