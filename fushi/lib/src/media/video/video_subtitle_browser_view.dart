import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:material_ui/material_ui.dart';

/// 列表内容的最大宽度：再宽，行尾动作离正文太远。
const double _kListMaxWidth = 1080;

/// 全屏字幕浏览器的页面骨架：字幕列表 + 制卡卡片。横屏 / 桌面卡片在右侧一栏，竖屏从底部
/// 升起。只管摆放与进出场，外观取主题与设计 token，三套设计系统共用。
class VideoSubtitleBrowserView extends StatelessWidget {
  const VideoSubtitleBrowserView({
    required this.background,
    required this.safeInsets,
    required this.listBuilder,
    required this.card,
    super.key,
  });

  /// 整页底色（与字幕列表同一块表面）。
  final Color background;
  final EdgeInsets safeInsets;
  final Widget Function(BuildContext context, double width, EdgeInsets insets)
  listBuilder;

  /// 制卡卡片；null = 没在制卡。换一张卡要换 key。
  final Widget? card;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      child: Padding(
        padding: EdgeInsets.only(left: safeInsets.left),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final bool side = box.maxWidth > box.maxHeight;
            final double cardWidth = math.min(
              (box.maxWidth * 0.42).clamp(300.0, 420.0),
              box.maxWidth,
            );
            final bool sideCard = side && card != null;
            final double listWidth =
                box.maxWidth - (sideCard ? cardWidth + safeInsets.right : 0);
            return Stack(
              children: <Widget>[
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: listWidth,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: _list(
                      context,
                      math.min(
                        listWidth - (sideCard ? 0 : safeInsets.right),
                        _kListMaxWidth,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  top: side ? 0 : null,
                  width: side ? cardWidth + safeInsets.right : box.maxWidth,
                  height: side ? null : box.maxHeight * 0.62,
                  child: _cardSlot(context, side: side),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _list(BuildContext context, double width) => SizedBox(
    width: width,
    child: listBuilder(
      context,
      width,
      EdgeInsets.only(top: safeInsets.top, bottom: safeInsets.bottom),
    ),
  );

  Widget _cardSlot(BuildContext context, {required bool side}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Radius radius = Radius.circular(tokens.radii.sheet);
    final Widget? content = card;
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          SlideTransition(
            position: Tween<Offset>(
              begin: side ? const Offset(1, 0) : const Offset(0, 1),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
      child: content == null
          ? const SizedBox.shrink()
          : Material(
              key: content.key,
              // 页面底色是唯一恒实心的一档：卡片盖在列表上不能透。
              color: tokens.surfaces.page,
              clipBehavior: Clip.antiAlias,
              // 描边让墨水屏（各层表面同色）也分得出卡片。
              shape: RoundedRectangleBorder(
                side: BorderSide(color: tokens.surfaces.outline),
                borderRadius: side
                    ? BorderRadius.horizontal(left: radius)
                    : BorderRadius.vertical(top: radius),
              ),
              child: Padding(
                padding: EdgeInsets.only(
                  top: side ? safeInsets.top : 0,
                  right: side ? safeInsets.right : 0,
                  bottom: safeInsets.bottom,
                ),
                child: content,
              ),
            ),
    );
  }
}
