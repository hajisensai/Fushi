import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/section_swipe_navigator.dart'
    show SectionSwipeCascade;
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable, desktopAwareScrollPhysics;

// =============================================================================
// 封面色块（[FushiCoverBlock]）的排布尺寸与横滑条。库页一律是封面网格，不排
// 色块；色块只在发现页 / 今日放送的横滑行、发现页网格与首页小组件网格（同一组
// 间距）里用。
// =============================================================================

/// 视频 / 漫画 / 音乐的目标块宽。
const double kFushiCoverBlockTargetWidthMedia = 400;

/// 横版媒体的目标块宽。
const double kFushiCoverBlockTargetWidthWide = 600;

/// 块高。
const double kFushiCoverBlockHeight = 204;

/// 窄窗（单列）块高。
const double kFushiCoverBlockHeightCompact = 184;

/// 色块间距（与库页网格的左右边距同一档）。
const double kFushiCoverBlockSpacing = 14;

/// 横滑条的卡宽。
const double kFushiCoverBlockStripTileWidth = 300;

/// 列数：按目标块宽取整（四舍五入，至少 1），块宽随行宽均分。
int fushiCoverBlockColumns(double width, double targetWidth, double spacing) =>
    math.max(1, ((width + spacing) / (targetWidth + spacing)).round());

/// 封面色块的单行横滑条（发现页的媒体行、今日放送）：桌面鼠标可横拖，视口向四周
/// 外扩出投影 / 悬停放大的余量（内容起点不变），每格错峰进场。
class FushiCoverBlockStrip extends StatelessWidget {
  const FushiCoverBlockStrip({
    required this.itemCount,
    required this.itemBuilder,
    required this.tileWidth,
    required this.tileHeight,
    this.spacing = kFushiCoverBlockSpacing,
    super.key,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double tileWidth;
  final double tileHeight;
  final double spacing;

  /// 窄屏判据：[width] 宽只排得下一列色块。
  static bool isCompact(double width) =>
      fushiCoverBlockColumns(
        width,
        kFushiCoverBlockTargetWidthMedia,
        kFushiCoverBlockSpacing,
      ) ==
      1;

  /// [width] 宽下的卡宽：窄屏约七成行宽（夹在 220…
  /// [kFushiCoverBlockStripTileWidth]，露出下一张的一角提示能滑），否则
  /// [kFushiCoverBlockStripTileWidth]。
  static double rowTileWidth(double width) => isCompact(width)
      ? (width * 0.72).clamp(220.0, kFushiCoverBlockStripTileWidth)
      : kFushiCoverBlockStripTileWidth;

  @override
  Widget build(BuildContext context) {
    if (itemCount <= 0) return const SizedBox.shrink();
    return SizedBox(
      height: tileHeight,
      child: FushiShadowBleedViewport(
        bleed: kFushiCoverBlockRegularBleed,
        builder: (BuildContext _, EdgeInsets padding) => SectionSwipeCascade(
          child: HorizontalDragScrollable(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: desktopAwareScrollPhysics(),
              padding: padding,
              itemCount: itemCount,
              separatorBuilder: (BuildContext _, int _) =>
                  SizedBox(width: spacing),
              itemBuilder: (BuildContext context, int i) => SizedBox(
                width: tileWidth,
                child: FushiStaggeredEntrance(
                  index: i,
                  child: itemBuilder(context, i),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
