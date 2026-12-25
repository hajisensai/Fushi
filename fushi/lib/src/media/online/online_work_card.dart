import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';

/// 封面与标题之间。
const double _kTitleGap = 8;

/// 标题行高。
const double _kTitleLineHeight = 1.35;

/// 在线作品的一格：封面 + 封面下两行标题，没有色块底。打开一个来源的网格与「搜全部
/// 来源」的横排共用。封面形状由材质定（[ShelfCoverMaterialScope]），宽度由父级给，
/// 高度用 [heightFor] 预先算好（随系统字号走，大字体不溢出）。
///
/// 与设计系统无关：封面材质与卡壳由公共组件按外观分派，这里只排版。
class OnlineWorkCard extends StatelessWidget {
  const OnlineWorkCard({
    required this.title,
    required this.cover,
    required this.aspectRatio,
    required this.onTap,
    super.key,
  });

  final String title;

  /// 来源自带的封面 widget；圆角与铺满由这里负责，封面自己不要再裁。
  final Widget cover;
  final double aspectRatio;
  final VoidCallback? onTap;

  static const int titleLines = 2;

  static TextStyle _titleStyle(BuildContext context) =>
      context.fushiType.bodyMedium.copyWith(
        height: _kTitleLineHeight,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurface,
      );

  /// 卡宽 [width] 时整格的高度。
  static double heightFor(
    BuildContext context, {
    required double width,
    required double aspectRatio,
  }) {
    final double fontSize = _titleStyle(context).fontSize ?? 14;
    return width / aspectRatio +
        _kTitleGap +
        (MediaQuery.textScalerOf(context).scale(fontSize) *
                _kTitleLineHeight *
                titleLines)
            .ceilToDouble() +
        2;
  }

  @override
  Widget build(BuildContext context) => FushiHoverLift(
    enabled: onTap != null,
    builder: (BuildContext context, bool _) => shelfCoverCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AspectRatio(
            aspectRatio: aspectRatio,
            child: ShelfCoverFrame(child: cover),
          ),
          const SizedBox(height: _kTitleGap),
          Flexible(
            child: Padding(
              // 墨水屏的卡壳有描边，字不贴边。
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Text(
                title,
                maxLines: titleLines,
                overflow: TextOverflow.ellipsis,
                semanticsLabel: title,
                style: _titleStyle(context),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
