/// 首页「继续」卡里的主条目：立正的封面、眉标 / 标题 / 元信息、进度条与「继续阅读」
/// 胶囊。外面是和其他小组件同一张中性卡（`HomeWidgetFrame`），这里不画任何底色
/// （用户 2026-12-23：「那个色块直接砍掉」）。
///
/// 只属于首页，不走库页共用的 `FushiContinueSpotlight`：那个组件按库页布局（拼贴 /
/// 封面网格）换版式，拼贴下会把整张大卡换成一行半高色块，塞进首页的高格子就错位、
/// 留白。首页不读库页布局，两种布局下长得一样。
///
/// 内容层组件，Fushi 与 Apple 两套设计系统同一份（Cupertino 内容层：按下高亮、系统
/// 字阶）；墨水屏不走这里（页面用 M3E 分区卡）。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/components/apple/apple_text_style.dart';
import 'package:fushi/src/utils/components/fushi_continue_hero.dart'
    show FushiContinueEntry;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart'
    show FushiBorderRadius;
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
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

/// 封面与信息列之间的间距。
const double _kHeroGap = 16;

/// 横图剧照的宽高比。
const double _kHeroStillAspect = 16 / 9;

/// 竖封面主卡的信息列最窄宽度（乘 Apple 桌面放大系数之前）。
const double _kHeroInfoMinWidth = 168;

/// 高 [height] 的竖封面主卡理想宽度：封面撑满内高，旁边留得下信息列。主卡与其余
/// 条目左右分时按它定宽，免得卡太窄把封面压小、上下各空一截。
double homeContinueHeroPortraitWidth(
  BuildContext context, {
  required double height,
  required double coverAspectRatio,
}) =>
    height * coverAspectRatio +
    _kHeroGap +
    _kHeroInfoMinWidth * FushiAppleMetrics.of(context).scale;

class HomeContinueHeroCard extends StatelessWidget {
  const HomeContinueHeroCard({
    super.key,
    required this.entry,
    required this.actionLabel,
    required this.actionIcon,
  });

  final FushiContinueEntry entry;

  /// 胶囊上的动作词（「继续阅读」）。整卡就是点按目标，胶囊只是外观。
  final String actionLabel;
  final IconData actionIcon;

  @override
  Widget build(BuildContext context) => FushiHoverLift(
    scale: 1.01,
    builder: (BuildContext context, bool _) => FushiPressScale(
      child: HomeAppleWidgetCard(
        tapKey: entry.key,
        inset: true,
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
            builder: (BuildContext context, BoxConstraints c) =>
                _stacked(c.biggest)
                ? _imageAbove(context, c.biggest)
                : _imageBeside(context, c.biggest),
          ),
        ),
      ),
    ),
  );

  /// 横图剧照在够高、不太扁的格子里图在上、字在下；其余图在起始侧、字在旁边。
  bool _stacked(Size box) =>
      entry.still && box.height >= 170 && box.width < box.height * 2;

  Widget _cover() {
    if (entry.still) {
      return ClipRRect(
        borderRadius: FushiBorderRadius.card,
        child: entry.cover,
      );
    }
    final Widget cover = entry.frameCover
        ? ShelfCoverFrame(flat: true, child: entry.cover)
        : entry.cover;
    return switch (entry.material) {
      final material? => ShelfCoverMaterialScope(
        material: material,
        child: cover,
      ),
      null => cover,
    };
  }

  Widget _imageBeside(BuildContext context, Size box) {
    final double aspect = entry.still
        ? _kHeroStillAspect
        : entry.coverAspectRatio;
    final double coverWidth = math.min(
      box.height * aspect,
      // 信息列放得下就让封面撑满内高；很窄的卡至少给封面 42%。
      math.max(
        box.width -
            _kHeroGap -
            _kHeroInfoMinWidth * FushiAppleMetrics.of(context).scale,
        box.width * 0.42,
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: coverWidth,
          height: coverWidth / aspect,
          child: _cover(),
        ),
        const SizedBox(width: _kHeroGap),
        Expanded(
          child: SizedBox(
            height: box.height,
            child: _info(
              context,
              Size(box.width - coverWidth - _kHeroGap, box.height),
            ),
          ),
        ),
      ],
    );
  }

  Widget _imageAbove(BuildContext context, Size box) {
    const double gap = 12;
    final double imageHeight = math.min(
      box.width / _kHeroStillAspect,
      box.height * 0.58,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(height: imageHeight, child: _cover()),
        const SizedBox(height: gap),
        Expanded(
          child: _info(
            context,
            Size(box.width, box.height - imageHeight - gap),
          ),
        ),
      ],
    );
  }

  /// 眉标 → 标题 → 元信息，下面是进度行与胶囊。按给定高度挑放哪几行，整行放得下
  /// 才放，不出半行字。
  Widget _info(BuildContext context, Size area) {
    final double k = FushiAppleMetrics.of(context).scale;
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    final Color on = style.foreground;
    final Color soft = style.muted;
    final Color onAccent = Theme.of(context).colorScheme.onPrimary;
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
      color: on,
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
              alignment: AlignmentDirectional.topStart,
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
                    color: style.accent,
                    track: appleColorsOf(context).tertiaryFill,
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
                decoration: ShapeDecoration(
                  color: style.accent,
                  shape: const StadiumBorder(),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    FushiIcon(actionIcon, size: 16 * k, color: onAccent),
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
                          color: onAccent,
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
