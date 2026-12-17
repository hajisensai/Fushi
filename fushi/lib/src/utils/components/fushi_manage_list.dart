import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 「管理 xx」类列表页（标签管理、合集管理……）的共用部件：页首计数摘要块与列表行
/// 的行首徽记列度量。两套设计系统的差异只在这里写一次。

/// 管理列表行的度量：M3E 行首是 40 的彩色圆角方徽记、行高 64；Apple 行首是与
/// 行首图标同宽的字形 / 色点列、行高随列表默认。
@immutable
class FushiManageRowMetrics {
  const FushiManageRowMetrics({
    required this.leadingWidth,
    required this.minHeight,
  });

  /// 行属于内容层（[usesAppleContentLayer]）：Fushi 设计也取 Apple 行度量，与
  /// [FushiListItem] 的 iOS 行同一套；墨水屏取 M3E。
  static FushiManageRowMetrics of(BuildContext context) {
    if (usesAppleContentLayer(context)) {
      return FushiManageRowMetrics(
        leadingWidth: FushiAppleMetrics.of(context).leadingIconSize,
        minHeight: null,
      );
    }
    return const FushiManageRowMetrics(leadingWidth: 40, minHeight: 64);
  }

  /// 行首徽记列宽。
  final double leadingWidth;

  /// 行最小高度；null = 列表默认。
  final double? minHeight;
}

/// 管理列表行首的方形徽记（M3E）/ 素字形（Apple）：M3E 是 40 的
/// secondaryContainer 小圆角方块里一枚 20 的图标；Apple 只画 primary 色的图标。
class FushiManageRowGlyph extends StatelessWidget {
  const FushiManageRowGlyph({required this.icon, super.key});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    // 内容层（[usesAppleContentLayer]）：Fushi 设计也是 Apple 素字形。
    if (usesAppleContentLayer(context)) {
      return FushiIcon(icon, color: cs.primary);
    }
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: FushiM3eShape.smallRadius,
      ),
      child: FushiIcon(icon, size: 20, color: cs.onSecondaryContainer),
    );
  }
}

/// 管理页页首的计数摘要：M3E 是饱和 primaryContainer 大色块 + Display 级大号数字；
/// Apple 不铺色块，只留文字层级（headline 级数字、紧凑内边距）；墨水屏不铺底、
/// 描一圈 outline。
class FushiCountSummaryBlock extends StatelessWidget {
  const FushiCountSummaryBlock({
    required this.count,
    required this.title,
    required this.subtitle,
    super.key,
  });

  /// 大号数字。
  final int count;

  /// 数字右侧的标题（「n 个标签」）。
  final String title;

  /// 标题下的说明（最多两行）。
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    final bool apple = isGlassDesign(context);
    final bool eink = isEinkTheme(context);
    final bool plain = apple || eink;
    final Color fill = plain
        ? Colors.transparent
        : theme.colorScheme.primaryContainer;
    final Color fg = plain
        ? theme.colorScheme.onSurface
        : theme.colorScheme.onPrimaryContainer;
    return Container(
      padding: EdgeInsets.all(apple ? tokens.spacing.gap : tokens.spacing.card),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: FushiM3eShape.containerLargeRadius,
        border: eink ? Border.all(color: theme.colorScheme.outline) : null,
      ),
      child: Row(
        children: <Widget>[
          Text(
            '$count',
            style:
                (apple
                        ? theme.textTheme.headlineMedium
                        : theme.textTheme.displayMedium)
                    ?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w800,
                      height: 1,
                    ),
          ),
          SizedBox(width: tokens.spacing.gap * 1.5),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.type.listSubtitle.copyWith(
                    color: fg.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
