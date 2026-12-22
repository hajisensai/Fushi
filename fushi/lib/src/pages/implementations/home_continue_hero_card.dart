/// 首页「继续」主卡：自己的封面虚化压暗作底、立正的封面、眉标 / 标题 / 元信息、
/// 进度条与「继续阅读」胶囊。
///
/// 只属于首页，不走库页共用的 `FushiContinueSpotlight`：那个组件按库页布局（拼贴 /
/// 封面网格）换版式，拼贴下会把整张大卡换成一行半高色块，塞进首页的高格子就错位、
/// 留白。首页不读库页布局，两种布局下长得一样。
///
/// 内容层组件，Fushi 与 Apple 两套设计系统同一份（Cupertino 内容层：连续曲率卡面、
/// 按下高亮、系统字阶）；墨水屏不走这里（页面用 M3E 分区卡）。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/components/apple/apple_text_style.dart';
import 'package:fushi/src/utils/components/fushi_continue_hero.dart'
    show FushiContinueEntry;
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show ShelfCoverFrame;
import 'package:fushi/src/utils/components/shelf_cover_material.dart'
    show ShelfCoverMaterialScope;

/// 首页用的平直圆头进度条（Cupertino 口径，两套设计系统同一份）。
class HomeProgressBar extends StatelessWidget {
  const HomeProgressBar({
    super.key,
    required this.value,
    required this.color,
    required this.track,
    this.height = 4,
  });

  final double value;
  final Color color;
  final Color track;
  final double height;

  @override
  Widget build(BuildContext context) {
    final double v = value.clamp(0.0, 1.0);
    final BorderRadius radius = BorderRadius.circular(height / 2);
    return Semantics(
      value: '${(v * 100).round()}%',
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(color: track, borderRadius: radius),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: v),
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
            builder: (BuildContext _, double f, Widget? child) =>
                FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: f,
                  child: child,
                ),
            child: DecoratedBox(
              decoration: BoxDecoration(color: color, borderRadius: radius),
            ),
          ),
        ),
      ),
    );
  }
}

/// 主卡的底：没有封面可用时的中性深灰，也是横图剧照上文字渐变的底色。
const Color kHomeContinueHeroBase = Color(0xFF1C1C1E);

/// 虚化封面上的压暗：最亮的封面（纯白）上白色正文仍有 4.5:1 以上对比度。
const double kHomeContinueHeroScrim = 0.58;

/// 主卡背景：这本书自己的封面，虚化后压暗（iOS「正在播放」/ Apple Books 继续阅读的
/// 做法）。**不从封面取一个颜色铺满**：一整块纯色不管调到多低的饱和度都和封面对
/// 不上，深色封面上几像素的粉色标题就能把整张卡染成玫红（反馈 2026-12-23）。
class _HeroBackdrop extends StatelessWidget {
  const _HeroBackdrop({required this.image});

  final ImageProvider? image;

  @override
  Widget build(BuildContext context) {
    final ImageProvider? cover = image;
    if (cover == null) return const ColoredBox(color: kHomeContinueHeroBase);
    // 反正要虚化：按几十像素宽解码，放大本身就糊，滤镜只抹掉残余的块状。
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const ColoredBox(color: kHomeContinueHeroBase),
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: 28,
              sigmaY: 28,
              tileMode: TileMode.clamp,
            ),
            child: Image(
              image: redecodedImage(cover, width: 48),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              excludeFromSemantics: true,
              errorBuilder: (BuildContext _, Object _, StackTrace? _) =>
                  const SizedBox.shrink(),
            ),
          ),
          ColoredBox(
            color: Colors.black.withValues(alpha: kHomeContinueHeroScrim),
          ),
        ],
      ),
    );
  }
}

/// 竖封面主卡的信息列最窄宽度（乘 Apple 桌面放大系数之前）。
const double _kHeroInfoMinWidth = 168;

/// 高 [height] 的竖封面主卡理想宽度：封面撑满内高，旁边留得下信息列。主卡与其余
/// 条目左右分时按它定宽，免得卡太窄把封面压小、上下各空一截。
double homeContinueHeroPortraitWidth(
  BuildContext context, {
  required double height,
  required double coverAspectRatio,
}) {
  final double pad = HomeContinueHeroCard._padding(height);
  return (height - pad * 2) * coverAspectRatio +
      pad * 3 +
      _kHeroInfoMinWidth * FushiAppleMetrics.of(context).scale;
}

class HomeContinueHeroCard extends StatelessWidget {
  const HomeContinueHeroCard({
    super.key,
    required this.entry,
    required this.actionLabel,
    required this.actionIcon,
    this.backdropImage,
  });

  final FushiContinueEntry entry;

  /// 胶囊上的动作词（「继续阅读」）。整卡就是点按目标，胶囊只是外观。
  final String actionLabel;
  final IconData actionIcon;

  /// 虚化作底的封面；null（没有封面 / NSFW 模糊中）= 中性深灰底。
  final ImageProvider? backdropImage;

  @override
  Widget build(BuildContext context) => FushiHoverLift(
    scale: 1.01,
    builder: (BuildContext context, bool _) => FushiPressScale(
      child: HomeAppleWidgetCard(
        tapKey: entry.key,
        fill: kHomeContinueHeroBase,
        padding: EdgeInsets.zero,
        semanticLabel: <String>[
          actionLabel,
          entry.title,
          ...entry.metaLines,
          ?entry.progressLabel,
        ].join(' · '),
        onTap: entry.onOpen,
        child: ExcludeSemantics(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) => entry.still
                ? _still(context, c.biggest)
                : Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      _HeroBackdrop(image: backdropImage),
                      _portrait(context, c.biggest),
                    ],
                  ),
          ),
        ),
      ),
    ),
  );

  static double _padding(double height) => height >= 220
      ? 20
      : height >= 140
      ? 16
      : 12;

  /// 竖封面：封面立正在起始侧、撑满内高，信息列在旁边。
  Widget _portrait(BuildContext context, Size box) {
    final double pad = _padding(box.height);
    final double coverWidth = math.min(
      (box.height - pad * 2) * entry.coverAspectRatio,
      // 信息列放得下就让封面撑满内高；很窄的卡至少给封面 42%。
      math.max(
        box.width -
            pad * 3 -
            _kHeroInfoMinWidth * FushiAppleMetrics.of(context).scale,
        box.width * 0.42,
      ),
    );
    Widget cover = entry.frameCover
        ? ShelfCoverFrame(flat: true, child: entry.cover)
        : entry.cover;
    if (entry.material case final material?) {
      cover = ShelfCoverMaterialScope(material: material, child: cover);
    }
    return Padding(
      padding: EdgeInsets.all(pad),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: coverWidth,
            height: coverWidth / entry.coverAspectRatio,
            child: cover,
          ),
          SizedBox(width: pad),
          Expanded(
            child: _info(
              context,
              Size(box.width - coverWidth - pad * 3, box.height - pad * 2),
              bottom: false,
            ),
          ),
        ],
      ),
    );
  }

  /// 横图剧照：整张铺满卡面，信息压在深色渐变上。
  Widget _still(BuildContext context, Size box) {
    final double pad = _padding(box.height);
    const Color base = kHomeContinueHeroBase;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        entry.cover,
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: <Color>[
                base,
                base.withValues(alpha: 0.82),
                base.withValues(alpha: 0),
              ],
              stops: const <double>[0, 0.4, 0.9],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(pad),
          child: _info(
            context,
            Size(box.width - pad * 2, box.height - pad * 2),
            bottom: true,
          ),
        ),
      ],
    );
  }

  /// 眉标 → 标题 → 元信息，下面是进度行与胶囊。按给定高度挑放哪几行，整行放得下
  /// 才放，不出半行字。
  Widget _info(BuildContext context, Size area, {required bool bottom}) {
    final double k = FushiAppleMetrics.of(context).scale;
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    const Color on = Colors.white;
    final Color soft = on.withValues(alpha: 0.76);
    final double titleSize =
        (area.height >= 200 && area.width >= 220
            ? 24
            : area.height >= 130
            ? 19
            : 16) *
        k;
    final TextStyle title = appleTextStyle(
      context,
      size: titleSize,
      weight: FontWeight.w700,
      height: 1.22,
      color: Colors.white,
    );
    final TextStyle small = appleTextStyle(
      context,
      size: 13 * k,
      height: 1.35,
      color: soft,
    );
    double lineOf(TextStyle s) =>
        scaler.scale(s.fontSize ?? 14) * (s.height ?? 1.3);
    final double titleLine = lineOf(title);
    final double smallLine = lineOf(small);

    final double? progress = entry.progress;
    final double buttonHeight = scaler.scale(14 * k) + 18;
    double left = area.height - titleLine;
    final bool showProgress = progress != null && left >= smallLine + 8;
    if (showProgress) left -= smallLine + 8;
    final bool showButton = left >= buttonHeight + 14 + smallLine;
    if (showButton) left -= buttonHeight + 14;
    final String eyebrow = entry.eyebrow ?? '';
    final bool showEyebrow = eyebrow.isNotEmpty && left >= smallLine + 4;
    if (showEyebrow) left -= smallLine + 4;
    int titleLines = 1;
    if (left >= titleLine) {
      titleLines = 2;
      left -= titleLine;
    }
    final int metaCount = math.min(
      entry.metaLines.length,
      math.max(0, (left / (smallLine + 4)).floor()),
    );
    left -= metaCount * (smallLine + 4);
    if (left >= titleLine) titleLines = 3;

    final Widget texts = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showEyebrow) ...<Widget>[
          Text(
            eyebrow,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: small.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
        ],
        Text(
          entry.title,
          maxLines: titleLines,
          overflow: TextOverflow.ellipsis,
          style: title,
        ),
        for (int i = 0; i < metaCount; i++)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              entry.metaLines[i],
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: small,
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: ClipRect(
            child: OverflowBox(
              alignment: bottom
                  ? AlignmentDirectional.bottomStart
                  : AlignmentDirectional.topStart,
              minHeight: 0,
              maxHeight: double.infinity,
              child: texts,
            ),
          ),
        ),
        if (showProgress)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: HomeProgressBar(
                    key: entry.progressKey,
                    value: progress,
                    color: Colors.white,
                    track: Colors.white.withValues(alpha: 0.24),
                  ),
                ),
                if (entry.progressLabel case final String label) ...<Widget>[
                  const SizedBox(width: 10),
                  Text(
                    label,
                    maxLines: 1,
                    style: small.copyWith(
                      color: on,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (showButton)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Container(
                key: const ValueKey<String>('home-continue-hero-action'),
                height: buttonHeight,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: const ShapeDecoration(
                  color: Colors.white,
                  shape: StadiumBorder(),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    FushiIcon(
                      actionIcon,
                      size: 16 * k,
                      color: kHomeContinueHeroBase,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        actionLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: appleTextStyle(
                          context,
                          size: 14 * k,
                          weight: FontWeight.w600,
                          height: 1.2,
                          color: kHomeContinueHeroBase,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
