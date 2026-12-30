/// 发现页媒体条目的 Apple（Cupertino，iOS 27 / macOS 27）画法：海报卡与骨架
/// （Apple TV / Books 式的「封面 + 标题 + 副行」）。
///
/// 只由 `DiscoveryPosterCard` / `DiscoveryPosterSkeleton` 在 Apple 外观下分派调用；
/// M3E 路径不经过这里。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';

/// 卡内封面与文字的间距、标题 / 副行字号。
double _gap(BuildContext context) => 8;

TextStyle appleDiscoveryCardTitleStyle(BuildContext context) {
  final bool mac = fushiAppleUsesMacMetrics(context);
  return shelfCardTitleStyle(context).copyWith(
    fontSize: mac ? 13 * fushiAppleMacScale(context) : 15,
    height: 1.25,
  );
}

TextStyle appleDiscoveryCardSubtitleStyle(BuildContext context) {
  final bool mac = fushiAppleUsesMacMetrics(context);
  return TextStyle(
    fontSize: mac ? 12 * fushiAppleMacScale(context) : 13,
    height: 1.25,
    color: appleColorsOf(context).secondaryLabel,
  );
}

/// 给定卡宽时整张海报卡的高：封面（竖海报比例）+ 间距 + 标题行 + 副行。
double appleDiscoveryTileHeight(BuildContext context, {required double width}) {
  final TextScaler scaler = MediaQuery.textScalerOf(context);
  final TextStyle title = appleDiscoveryCardTitleStyle(context);
  final TextStyle sub = appleDiscoveryCardSubtitleStyle(context);
  final double titleLine = scaler.scale(title.fontSize!) * title.height!;
  final double subLine = scaler.scale(sub.fontSize!) * sub.height!;
  return (width / DiscoveryCoverShape.portrait.aspectRatio) +
      _gap(context) +
      titleLine +
      2 +
      subLine +
      2;
}

/// 海报卡：圆角封面（[ShelfCoverFrame] 的 Apple 内描边 + 柔和投影）+ 单行标题 +
/// 单行副行。焦点 / Enter 走 [shelfCoverCard]，悬停抬升走 [FushiHoverLift]。
class AppleDiscoveryPosterCard extends StatelessWidget {
  const AppleDiscoveryPosterCard({
    required this.title,
    required this.cover,
    this.subtitle,
    this.onTap,
    this.focusId,
    super.key,
  });

  final String title;
  final Widget cover;
  final String? subtitle;
  final VoidCallback? onTap;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors colors = appleColorsOf(context);
    final Widget source = cover;
    final Widget art = source is DiscoveryImageCover && source.title == null
        ? source.withTitle(title)
        : source;
    final String? meta = subtitle?.trim();
    final TextStyle subStyle = appleDiscoveryCardSubtitleStyle(context);
    final BorderRadius radius = discoveryCoverRadius(context);
    return FushiHoverLift(
      enabled: onTap != null,
      builder: (BuildContext context, bool _) => shelfCoverCard(
        focusId: focusId,
        onTap: onTap,
        borderRadius: radius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: DiscoveryCoverShape.portrait.aspectRatio,
              child: ShelfCoverFrame(
                backgroundColor: colors.tertiaryFill,
                child: art,
              ),
            ),
            SizedBox(height: _gap(context)),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: appleDiscoveryCardTitleStyle(context),
            ),
            if (meta != null && meta.isNotEmpty) ...<Widget>[
              const SizedBox(height: 2),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: subStyle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 骨架海报卡：与 [AppleDiscoveryPosterCard] 同几何的静态占位（无动画）。
class AppleDiscoveryPosterSkeleton extends StatelessWidget {
  const AppleDiscoveryPosterSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final Color fill = appleColorsOf(context).tertiaryFill;
    const double barHeight = 10;
    Widget bar(double widthFactor) => FractionallySizedBox(
      widthFactor: widthFactor,
      child: Container(
        height: barHeight,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(barHeight / 2),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AspectRatio(
          aspectRatio: DiscoveryCoverShape.portrait.aspectRatio,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: discoveryCoverRadius(context),
            ),
          ),
        ),
        SizedBox(height: _gap(context) + 2),
        bar(0.85),
        const SizedBox(height: 6),
        bar(0.5),
      ],
    );
  }
}
