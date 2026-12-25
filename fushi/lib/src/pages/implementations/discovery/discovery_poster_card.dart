import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/discovery/apple/apple_discovery_media.dart';
import 'package:fushi/src/pages/implementations/discovery/apple/apple_discovery_widgets.dart'
    show appleDiscoveryPageInset;
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_sliver_width_builder.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;

/// 发现页的平海报件（2026-12-25 浏览页定稿）：封面正放、标题与副行直接落在页面底
/// 上，不铺取色块、不斜放、封面上不压角标。
///
/// @design 三种外观：Fushi 与墨水屏用同一套排版（封面框 [ShelfCoverFrame] 自己按
/// 墨水屏去投影、加细描边）；Apple 走 [AppleDiscoveryPosterCard]。

/// 平海报封面的宽高比（设计稿 .703，与动画 / 影视海报原图最接近的一档）。
const DiscoveryCoverShape kDiscoveryPosterShape = DiscoveryCoverShape.portrait;

/// 封面到标题的间距。
const double _kPosterTextGap = 8;

/// 平海报件随设计系统变的两样：页边距与卡高。
@immutable
final class _PosterSkin implements FushiSkinStyle {
  const _PosterSkin({required this.pageInset, required this.extent});

  factory _PosterSkin.of(BuildContext context) => fushiStyleBySkin<_PosterSkin>(
    context,
    material: () => _PosterSkin(
      pageInset: FushiDesignTokens.of(context).spacing.page,
      extent: (BuildContext context, double width) =>
          width / kDiscoveryPosterShape.aspectRatio +
          _kPosterTextGap +
          _lineHeight(context, _posterTitleStyle(context)) +
          _lineHeight(context, _posterSubtitleStyle(context)) +
          2,
    ),
    apple: () => _PosterSkin(
      pageInset: appleDiscoveryPageInset(context),
      extent: (BuildContext context, double width) =>
          appleDiscoveryTileHeight(context, width: width, titleMaxLines: 1),
    ),
  );

  final double pageInset;
  final double Function(BuildContext context, double width) extent;
}

/// 发现页内容的左右页边距（按设计系统取，与外壳页签左缘对齐）。
double discoveryPageInset(BuildContext context) =>
    _PosterSkin.of(context).pageInset;

/// 行式条目（日历里的一集、获取途径的一条命中……）的内边距。墨水屏给每张可点卡片
/// 描边，内容贴着边就读不清：那里多留一圈；其余外观照 [base]。
EdgeInsets discoveryRowPadding(
  BuildContext context, [
  EdgeInsets base = EdgeInsets.zero,
]) => isEinkTheme(context)
    ? base + const EdgeInsets.symmetric(horizontal: 8, vertical: 4)
    : base;

/// 段标题 / 行尾的文字动作：文字贴住行尾的页边线，按压底只向内侧多出一段。
const ButtonStyle kDiscoveryTrailingActionStyle = ButtonStyle(
  padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
    EdgeInsetsDirectional.only(start: 12),
  ),
);

/// 海报之间的列距。
double discoveryPosterGap(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 600 ? 12 : 18;

TextStyle _posterTitleStyle(BuildContext context) =>
    context.fushiType.titleSmallEmphasized;

TextStyle _posterSubtitleStyle(BuildContext context) => context
    .fushiType
    .bodySmall
    .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);

double _lineHeight(BuildContext context, TextStyle style) =>
    MediaQuery.textScalerOf(context).scale(style.fontSize ?? 14) *
    (style.height ?? 1.4);

/// 一张平海报卡：封面 + 单行标题 + 单行副行。
class DiscoveryPosterCard extends StatelessWidget {
  const DiscoveryPosterCard({
    required this.title,
    required this.cover,
    this.subtitle,
    this.onTap,
    this.focusId,
    super.key,
  });

  final String title;

  /// 封面图（通常是 [DiscoveryImageCover]；没有图时它按标题生成封面）。
  final Widget cover;
  final String? subtitle;
  final VoidCallback? onTap;
  final FushiFocusId? focusId;

  /// 给定卡宽时整张卡的高。
  static double extentFor(BuildContext context, {required double width}) =>
      _PosterSkin.of(context).extent(context, width);

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (_) => AppleDiscoveryPosterCard(
      title: title,
      cover: cover,
      subtitle: subtitle,
      titleMaxLines: 1,
      onTap: onTap,
      focusId: focusId,
    ),
    material: _buildMaterial,
  );

  Widget _buildMaterial(BuildContext context) {
    final Widget source = cover;
    final Widget art = source is DiscoveryImageCover && source.title == null
        ? source.withTitle(title)
        : source;
    final String meta = subtitle?.trim() ?? '';
    return FushiHoverLift(
      enabled: onTap != null,
      builder: (BuildContext context, bool _) => shelfCoverCard(
        focusId: focusId,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: kDiscoveryPosterShape.aspectRatio,
              child: ShelfCoverFrame(child: art),
            ),
            const SizedBox(height: _kPosterTextGap),
            Padding(
              // 墨水屏的卡片有描边，文字不贴边。
              padding: EdgeInsets.symmetric(
                horizontal: isEinkTheme(context) ? 6 : 0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _posterTitleStyle(context),
                  ),
                  if (meta.isNotEmpty)
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _posterSubtitleStyle(context),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 与 [DiscoveryPosterCard] 同几何的骨架（闪光由外层 [FushiSkeletonShimmer] 给）。
class DiscoveryPosterSkeleton extends StatelessWidget {
  const DiscoveryPosterSkeleton({super.key});

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (_) => const AppleDiscoveryPosterSkeleton(),
    material: (BuildContext context) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AspectRatio(
          aspectRatio: kDiscoveryPosterShape.aspectRatio,
          child: FushiSkeleton(borderRadius: discoveryCoverRadius(context)),
        ),
        const SizedBox(height: _kPosterTextGap + 4),
        FushiSkeleton.line(widthFactor: .8),
        const SizedBox(height: 8),
        FushiSkeleton.line(widthFactor: .5, height: 10),
      ],
    ),
  );
}

/// 一段内容的标题行：标题 + 灰字补充 + 行尾动作。
class DiscoverySectionHeader extends StatelessWidget {
  const DiscoverySectionHeader({
    required this.title,
    this.detail,
    this.trailing,
    this.top,
    super.key,
  });

  final String title;

  /// 紧跟标题的灰字（「周五 · 9 部」「3 部」）。
  final String? detail;
  final Widget? trailing;

  /// 与上一段的距离；null = 段落间距。
  final double? top;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double page = discoveryPageInset(context);
    final String note = detail?.trim() ?? '';
    final TextStyle style = FushiSectionTitle.styleOf(
      context,
      FushiSectionTitleLevel.content,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        page,
        top ?? tokens.spacing.section,
        page,
        8,
      ),
      child: ConstrainedBox(
        // 有没有行尾按钮，标题行都一样高。
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Flexible(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                  ),
                  if (note.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 12),
                    Text(
                      note,
                      maxLines: 1,
                      style: context.fushiType.bodyMedium.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// 段标题行尾的文字动作（「查看全部」「整周日历」）：自成一个焦点停靠点，Enter 激活。
class DiscoverySectionAction extends StatefulWidget {
  const DiscoverySectionAction({
    required this.label,
    required this.onPressed,
    super.key,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  State<DiscoverySectionAction> createState() => _DiscoverySectionActionState();
}

class _DiscoverySectionActionState extends State<DiscoverySectionAction> {
  final FocusNode _focusNode = FocusNode(
    debugLabel: 'discovery-section-action',
  );

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FushiFocusRegistration(
    id: FushiFocusId('discovery-section-action-${identityHashCode(this)}'),
    focusNode: _focusNode,
    child: FushiTextButton(
      focusNode: _focusNode,
      style: kDiscoveryTrailingActionStyle,
      onPressed: widget.onPressed,
      child: Text(widget.label),
    ),
  );
}

/// 一排海报：宽窗按整列等分行宽（7–8 张刚好占满），窄窗固定宽度露出半张；其余横滑。
class DiscoveryPosterRow extends StatelessWidget {
  const DiscoveryPosterRow({
    required this.itemCount,
    required this.itemBuilder,
    this.storageKey,
    this.loading = false,
    super.key,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final String? storageKey;

  /// true = 画一排不可滚、不可聚焦的骨架。
  final bool loading;

  /// 行宽 [width]（已扣页边距）下一张海报的宽。
  static double itemWidth(BuildContext context, double width) {
    if (width < 600) return 112;
    final double gap = discoveryPosterGap(context);
    final int columns = math.max(4, ((width + gap) / (150 + gap)).round());
    return (width - gap * (columns - 1)) / columns;
  }

  @override
  Widget build(BuildContext context) {
    final double page = discoveryPageInset(context);
    final double gap = discoveryPosterGap(context);
    final String? storage = storageKey;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = itemWidth(
          context,
          constraints.maxWidth - page * 2,
        );
        final Widget strip = SizedBox(
          // 上下各 8 给悬停放大与投影。
          height: DiscoveryPosterCard.extentFor(context, width: width) + 16,
          child: HorizontalDragScrollable(
            child: ListView.separated(
              key: storage == null ? null : PageStorageKey<String>(storage),
              scrollDirection: Axis.horizontal,
              primary: false,
              clipBehavior: Clip.none,
              physics: loading ? const NeverScrollableScrollPhysics() : null,
              padding: EdgeInsets.symmetric(horizontal: page, vertical: 8),
              itemCount: loading ? 9 : itemCount,
              separatorBuilder: (_, _) => SizedBox(width: gap),
              itemBuilder: (BuildContext context, int index) => SizedBox(
                width: width,
                child: loading
                    ? const DiscoveryPosterSkeleton()
                    : FushiStaggeredEntrance(
                        index: index,
                        child: itemBuilder(context, index),
                      ),
              ),
            ),
          ),
        );
        return loading ? ExcludeFocus(child: strip) : strip;
      },
    );
  }
}

/// 海报网格 sliver：宽窗约 6 列、窄窗 3 列。进场窗口由调用方在结果到达处给。
class DiscoveryPosterGrid extends StatelessWidget {
  const DiscoveryPosterGrid({
    required this.itemCount,
    required this.itemBuilder,
    super.key,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    final double page = discoveryPageInset(context);
    final double gap = discoveryPosterGap(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(page, 8, page, 16),
      sliver: FushiSliverWidthBuilder(
        builder: (BuildContext context, double width) {
          final double target = width < 600 ? 108 : 180;
          final int columns = math.max(
            2,
            ((width + gap) / (target + gap)).round(),
          );
          final double itemWidth = (width - gap * (columns - 1)) / columns;
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: gap,
              mainAxisSpacing: gap,
              mainAxisExtent: DiscoveryPosterCard.extentFor(
                context,
                width: itemWidth,
              ),
            ),
            delegate: SliverChildBuilderDelegate(
              (BuildContext context, int index) => FushiStaggeredEntrance(
                index: index,
                child: itemBuilder(context, index),
              ),
              childCount: itemCount,
            ),
          );
        },
      ),
    );
  }
}

/// 「查看全部」：整组作品的海报网格页。
class DiscoveryPosterGridPage extends StatelessWidget {
  const DiscoveryPosterGridPage({
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    super.key,
  });

  final String title;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  static Future<void> open(
    BuildContext context, {
    required String title,
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) => Navigator.push<void>(
    context,
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => DiscoveryPosterGridPage(
        title: title,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: fushiPageBackgroundColor(context),
    appBar: FushiAppBar(title: Text(title)),
    body: ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyPoster,
      child: CustomScrollView(
        slivers: <Widget>[
          FushiEntranceScope(
            child: DiscoveryPosterGrid(
              itemCount: itemCount,
              itemBuilder: itemBuilder,
            ),
          ),
          const SliverSafeArea(top: false, sliver: SliverToBoxAdapter()),
        ],
      ),
    ),
  );
}
