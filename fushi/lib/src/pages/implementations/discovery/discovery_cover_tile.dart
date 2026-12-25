/// 发现页的朴素封面：书皮封面 + 下方两行标题，横排（一行一个来源）与网格
/// （单个来源）共用。颜色只来自封面，不上色块。
///
/// 与设计系统无关：只有封面、文字与留白；封面框（[ShelfCoverFrame]）与可点面
/// （[FushiCard]）自带三种外观。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart'
    show kDiscoveryBookCoverAspectRatio;
import 'package:fushi/src/pages/implementations/discovery/discovery_resource_row.dart'
    show discoveryFlatBorder;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

const double kDiscoveryCoverGap = 18;

const double _kTitleGap = 8;

TextStyle _titleStyle(BuildContext context) => context.fushiType.titleSmall
    .copyWith(height: 1.35, fontWeight: FontWeight.w600);

/// 一格的高：封面 + 两行标题（随字号缩放）。
double discoveryCoverTileHeight(BuildContext context, double width) {
  final TextStyle style = _titleStyle(context);
  return width / kDiscoveryBookCoverAspectRatio +
      _kTitleGap +
      (textLineHeight(context, style) * 2).ceilToDouble() +
      2;
}

/// 横排一格的宽。窄屏露出三格半（看得出能往右滑），宽屏每屏 7 格上下。
double discoveryCoverStripTileWidth(double contentWidth) {
  if (contentWidth < 600) {
    return ((contentWidth - 3 * 12) / 3.3).floorToDouble();
  }
  final int columns = (contentWidth / 156).round().clamp(4, 9);
  return ((contentWidth - (columns - 1) * kDiscoveryCoverGap) / columns)
      .floorToDouble();
}

/// 网格列数：窄屏 3 列，宽屏一格约 175。
int discoveryCoverGridColumns(double contentWidth) =>
    contentWidth < 600 ? 3 : math.max(4, (contentWidth / 178).round());

class DiscoveryCoverTile extends StatelessWidget {
  const DiscoveryCoverTile({
    required this.title,
    required this.cover,
    required this.onTap,
    super.key,
  });

  final String title;
  final Widget cover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FushiHoverLift(
    builder: (BuildContext context, bool _) => FushiCard(
      color: Colors.transparent,
      borderColor: discoveryFlatBorder(context),
      borderRadius: BorderRadius.circular(FushiRadii.chipValue),
      padding: EdgeInsets.zero,
      stateLayer: false,
      zoomSource: true,
      clipBehavior: Clip.none,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AspectRatio(
            aspectRatio: kDiscoveryBookCoverAspectRatio,
            child: ShelfCoverFrame(child: cover),
          ),
          const SizedBox(height: _kTitleGap),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _titleStyle(context),
          ),
        ],
      ),
    ),
  );
}

/// 封面格的骨架。
class DiscoveryCoverTileSkeleton extends StatelessWidget {
  const DiscoveryCoverTileSkeleton({super.key});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      const AspectRatio(
        aspectRatio: kDiscoveryBookCoverAspectRatio,
        child: FushiSkeleton(
          borderRadius: BorderRadius.all(Radius.circular(FushiRadii.chipValue)),
        ),
      ),
      const SizedBox(height: _kTitleGap + 4),
      FushiSkeleton.line(widthFactor: 0.8),
    ],
  );
}

/// 一行来源：来源名 +「热门」+ 行尾动作，下面一条横滑封面。[itemCount] 为 null =
/// 加载中，画同几何骨架，加载完成不改行高。
class DiscoveryCoverStrip extends StatelessWidget {
  const DiscoveryCoverStrip({
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    this.caption,
    this.trailing,
    this.storageKey,
    super.key,
  });

  final String title;
  final String? caption;
  final Widget? trailing;
  final int? itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final String? storageKey;

  @override
  Widget build(BuildContext context) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final String? storage = storageKey;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double content = constraints.maxWidth - page * 2;
        final double width = discoveryCoverStripTileWidth(content);
        final double gap = content < 600 ? 12 : kDiscoveryCoverGap;
        final int? count = itemCount;
        final Widget list = ListView.separated(
          key: storage == null ? null : PageStorageKey<String>(storage),
          scrollDirection: Axis.horizontal,
          primary: false,
          // 悬停抬起与书皮投影要画到行外。
          clipBehavior: Clip.none,
          physics: count == null ? const NeverScrollableScrollPhysics() : null,
          padding: EdgeInsets.symmetric(horizontal: page),
          itemCount: count ?? 8,
          separatorBuilder: (_, _) => SizedBox(width: gap),
          itemBuilder: (BuildContext context, int index) => SizedBox(
            width: width,
            child: count == null
                ? const DiscoveryCoverTileSkeleton()
                : FushiStaggeredEntrance(
                    index: index,
                    child: itemBuilder(context, index),
                  ),
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(page, 20, page, 10),
              child: DiscoveryBlockHeader(
                title: title,
                caption: caption,
                trailing: trailing,
              ),
            ),
            SizedBox(
              height: discoveryCoverTileHeight(context, width),
              child: count == null
                  ? FushiSkeletonShimmer(child: list)
                  : FushiEntranceScope(
                      child: HorizontalDragScrollable(child: list),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// 一段的标题行：19 号粗标题 + 灰色附注 + 行尾动作。
class DiscoveryBlockHeader extends StatelessWidget {
  const DiscoveryBlockHeader({
    required this.title,
    this.caption,
    this.trailing,
    super.key,
  });

  final String title;
  final String? caption;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final String? caption = this.caption;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              spacing: 12,
              children: <Widget>[
                Flexible(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.fushiType.titleLarge.copyWith(
                      height: 1.3,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (caption != null)
                  Text(
                    caption,
                    style: context.fushiType.bodyMedium.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
