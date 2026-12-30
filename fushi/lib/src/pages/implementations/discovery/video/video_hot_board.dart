import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_poster_card.dart';
import 'package:fushi/src/pages/implementations/discovery/video/discovery_score.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart'
    show
        VideoDiscoveryAcquisitionState,
        VideoDiscoveryAction,
        VideoDiscoveryActions,
        VideoDiscoveryStatusWatch;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';

/// 热门榜（浏览页定稿 d1 / d10 / p1）：右侧五行榜单，选中哪一行，左侧就换成哪部的
/// 海报、标题与简介；不自动轮播。窄窗只有榜单，点一行直接进详情。
///
/// @design 版式三种外观同一份，差别只在 [_HotBoardStyle]（选中底、圆角、海报宽）；
/// 按钮与封面框走各自的公共组件。
class VideoHotBoard extends StatefulWidget {
  const VideoHotBoard({
    required this.items,
    required this.posterOf,
    required this.kindOf,
    required this.onOpen,
    required this.actions,
    super.key,
  });

  /// 榜上最多几条。
  static const int rows = 5;

  /// 走「特写 + 榜单」版式所需的最小内容宽。
  static const double wideMinWidth = 760;

  /// 榜上的作品，已按名次排好（最多取 [rows] 条）。
  final List<VideoDiscoveryItem> items;
  final ImageProvider? Function(VideoDiscoveryItem item) posterOf;
  final String Function(VideoDiscoveryItem item) kindOf;
  final ValueChanged<VideoDiscoveryItem> onOpen;
  final VideoDiscoveryActions actions;

  @override
  State<VideoHotBoard> createState() => _VideoHotBoardState();
}

class _VideoHotBoardState extends State<VideoHotBoard> {
  int _selected = 0;

  List<VideoDiscoveryItem> get _items =>
      widget.items.take(VideoHotBoard.rows).toList(growable: false);

  @override
  void didUpdateWidget(covariant VideoHotBoard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了一批榜单：选中回到第一名，不让序号指到另一部作品上。
    if (!identical(oldWidget.items, widget.items)) _selected = 0;
  }

  void _select(int index) {
    if (index == _selected) {
      widget.onOpen(_items[index]);
      return;
    }
    setState(() => _selected = index);
  }

  @override
  Widget build(BuildContext context) {
    final List<VideoDiscoveryItem> items = _items;
    if (items.isEmpty) return const SizedBox.shrink();
    final double page = discoveryPageInset(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth - page * 2;
        final bool wide = width >= VideoHotBoard.wideMinWidth;
        final Widget rows = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: wide ? 6 : 0,
          children: <Widget>[
            for (final (int i, VideoDiscoveryItem item) in items.indexed)
              FushiStaggeredEntrance(
                index: i,
                child: _HotRow(
                  item: item,
                  rank: i + 1,
                  selected: wide && i == _selected,
                  poster: widget.posterOf(item),
                  meta: _rowMeta(item),
                  onTap: () => wide ? _select(i) : widget.onOpen(item),
                ),
              ),
          ],
        );
        if (!wide) {
          return Padding(
            // 行自带 12 的左右内边距，这里收回来，让序号与段标题对齐。
            padding: EdgeInsets.symmetric(horizontal: page - 12),
            child: rows,
          );
        }
        final _HotBoardStyle style = _HotBoardStyle.of(context);
        final double boardWidth = (width * .31).clamp(280, 400);
        final double posterWidth = (width * .21).clamp(168, style.posterWidth);
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: page),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: _buildFeature(items[_selected], posterWidth)),
              SizedBox(width: style.gap),
              SizedBox(width: boardWidth, child: rows),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFeature(VideoDiscoveryItem item, double posterWidth) {
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(.02, 0),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          ),
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: AlignmentDirectional.topStart,
        children: <Widget>[
          // 淡出中的上一部不接指针、不进焦点。
          for (final Widget child in previous)
            Positioned.fill(
              child: IgnorePointer(child: ExcludeFocus(child: child)),
            ),
          ?current,
        ],
      ),
      child: _HotFeature(
        key: ValueKey<String>(
          'video-discovery-hero-${item.reference.canonicalIdentityKey}',
        ),
        item: item,
        rank: _selected + 1,
        posterWidth: posterWidth,
        poster: widget.posterOf(item),
        kind: widget.kindOf(item),
        actions: widget.actions,
        onOpen: () => widget.onOpen(item),
      ),
    );
  }

  String _rowMeta(VideoDiscoveryItem item) => <String>[
    if (item.reference.year != null) '${item.reference.year}',
    _firstGenre(item) ?? widget.kindOf(item),
  ].join(' · ');
}

String? _firstGenre(VideoDiscoveryItem item) => item.genres
    .map((String genre) => genre.trim())
    .where((String genre) => genre.isNotEmpty)
    .firstOrNull;

/// 榜单一行：序号 · 小封面 · 标题与年份题材 · 评分。
class _HotRow extends StatelessWidget {
  const _HotRow({
    required this.item,
    required this.rank,
    required this.selected,
    required this.poster,
    required this.meta,
    required this.onTap,
  });

  final VideoDiscoveryItem item;
  final int rank;
  final bool selected;
  final ImageProvider? poster;
  final String meta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final _HotBoardStyle style = _HotBoardStyle.of(context);
    final double? score = item.score;
    final String id =
        'video-discovery-hot-${item.reference.canonicalIdentityKey}';
    return Semantics(
      selected: selected,
      child: FushiCard(
        key: ValueKey<String>(id),
        focusId: FushiFocusId(id),
        onTap: onTap,
        color: selected ? style.selectedFill : Colors.transparent,
        borderColor: selected ? style.selectedBorder : Colors.transparent,
        borderRadius: style.rowRadius,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 28,
              child: Text(
                '$rank',
                style: context.fushiType.titleLargeEmphasized.tabular.copyWith(
                  fontWeight: FontWeight.w800,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 40,
              height: 60,
              child: ShelfCoverFrame(
                density: ShelfCoverDensity.compact,
                child: DiscoveryImageCover(
                  image: poster,
                  title: item.reference.title,
                  placeholderIcon: FushiIcons.video,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    item.reference.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.fushiType.titleMediumEmphasized,
                  ),
                  if (meta.isNotEmpty)
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.bodySmall.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (score != null) ...<Widget>[
              const SizedBox(width: 12),
              Text(
                score.toStringAsFixed(1),
                style: context.fushiType.labelLargeEmphasized.tabular,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 选中作品的特写：海报 + 名次、标题、评分信息、简介与两颗按钮。
class _HotFeature extends StatefulWidget {
  const _HotFeature({
    required this.item,
    required this.rank,
    required this.posterWidth,
    required this.poster,
    required this.kind,
    required this.actions,
    required this.onOpen,
    super.key,
  });

  final VideoDiscoveryItem item;
  final int rank;
  final double posterWidth;
  final ImageProvider? poster;
  final String kind;
  final VideoDiscoveryActions actions;
  final VoidCallback onOpen;

  @override
  State<_HotFeature> createState() => _HotFeatureState();
}

class _HotFeatureState extends State<_HotFeature> {
  /// 状态流只订阅一次（换作品时整个 State 重建，见调用处的 key）。
  late final Stream<VideoDiscoveryAcquisitionState>? _status = () {
    final VideoDiscoveryStatusWatch? watch = widget.actions.watchStatus;
    return watch == null ? null : watch(widget.item.reference);
  }();

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final VideoDiscoveryItem item = widget.item;
    final double posterHeight =
        widget.posterWidth / kDiscoveryPosterShape.aspectRatio;
    final double? score = item.score;
    final String overview = item.overview?.trim() ?? '';
    final String kind = <String>[widget.kind, ?_firstGenre(item)].join(' · ');
    final TextStyle meta = context.fushiType.bodyLarge.copyWith(
      color: cs.onSurfaceVariant,
    );
    final bool roomy = widget.posterWidth >= 220;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        shelfCoverCard(
          focusId: FushiFocusId(
            'video-discovery-hero-${item.reference.canonicalIdentityKey}',
          ),
          onTap: widget.onOpen,
          child: SizedBox(
            width: widget.posterWidth,
            height: posterHeight,
            child: ShelfCoverFrame(
              child: DiscoveryImageCover(
                image: widget.poster,
                title: item.reference.title,
                placeholderIcon: FushiIcons.video,
              ),
            ),
          ),
        ),
        SizedBox(width: _HotBoardStyle.of(context).gap),
        Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: posterHeight),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${t.video_discovery_hot} · '
                      '${t.discovery_hero_rank(rank: widget.rank)}',
                      style: context.fushiType.bodyMedium.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.reference.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (roomy
                                  ? context.fushiType.displaySmallEmphasized
                                  : context.fushiType.headlineSmallEmphasized)
                              .copyWith(
                                fontWeight: FontWeight.w800,
                                height: 1.2,
                              ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 16,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        if (score != null) DiscoveryScore(score: score),
                        if (item.reference.year != null)
                          Text('${item.reference.year}', style: meta),
                        Text(kind, style: meta),
                      ],
                    ),
                    if (overview.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 14),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 580),
                        child: Text(
                          overview,
                          maxLines: roomy ? 4 : 3,
                          overflow: TextOverflow.ellipsis,
                          style: context.fushiType.bodyLarge.copyWith(
                            height: 1.7,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 18),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: <Widget>[
                      FushiFilledButton.icon(
                        key: const ValueKey<String>(
                          'video-discovery-hero-open',
                        ),
                        size: FushiButtonSize.m,
                        onPressed: widget.onOpen,
                        icon: const FushiIcon(FushiIcons.forward),
                        label: Text(t.video_hero_detail_view),
                      ),
                      if (widget.actions.onSubscribe
                          case final VideoDiscoveryAction subscribe)
                        _buildSubscribe(subscribe),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 与详情页同一口径：已订阅 → 管理订阅；下载 / 订阅在飞时禁用。
  Widget _buildSubscribe(VideoDiscoveryAction subscribe) =>
      StreamBuilder<VideoDiscoveryAcquisitionState>(
        stream: _status,
        initialData: const VideoDiscoveryAcquisitionState(),
        builder:
            (
              BuildContext context,
              AsyncSnapshot<VideoDiscoveryAcquisitionState> snapshot,
            ) {
              final VideoDiscoveryAcquisitionState state =
                  snapshot.data ?? const VideoDiscoveryAcquisitionState();
              final VoidCallback? manage = widget.actions.onOpenSubscriptions;
              return FushiFilledButton.tonalIcon(
                key: const ValueKey<String>('video-discovery-hero-subscribe'),
                size: FushiButtonSize.m,
                onPressed: state.isBusy
                    ? null
                    : state.isSubscribed && manage != null
                    ? manage
                    : () => unawaited(subscribe(context, widget.item)),
                icon: FushiIcon(
                  FushiIcons.resolve(
                    FushiIcons.notifications,
                    filled: state.isSubscribed,
                  ),
                ),
                label: Text(
                  state.isSubscribed
                      ? t.video_discovery_subscription_manage
                      : t.video_discovery_subscribe,
                ),
              );
            },
      );
}

/// 首屏骨架：与 [VideoHotBoard] 同尺寸（宽窗特写 + 五行，窄窗五行）。
class VideoHotBoardSkeleton extends StatelessWidget {
  const VideoHotBoardSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final double page = discoveryPageInset(context);
    final _HotBoardStyle style = _HotBoardStyle.of(context);
    Widget row() => SizedBox(
      height: 72,
      child: Row(
        children: <Widget>[
          const SizedBox(width: 36),
          FushiSkeleton(
            width: 40,
            height: 60,
            borderRadius: shelfCoverRadius(context),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                FushiSkeleton.line(widthFactor: .7, height: 14),
                const SizedBox(height: 8),
                FushiSkeleton.line(widthFactor: .4),
              ],
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: page),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          final Widget rows = Column(
            mainAxisSize: MainAxisSize.min,
            spacing: width >= VideoHotBoard.wideMinWidth ? 6 : 0,
            children: <Widget>[
              for (int i = 0; i < VideoHotBoard.rows; i++) row(),
            ],
          );
          if (width < VideoHotBoard.wideMinWidth) return rows;
          final double posterWidth = (width * .21).clamp(
            168,
            style.posterWidth,
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              FushiSkeleton(
                width: posterWidth,
                height: posterWidth / kDiscoveryPosterShape.aspectRatio,
                borderRadius: discoveryCoverRadius(context),
              ),
              SizedBox(width: style.gap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    FushiSkeleton.line(widthFactor: .2),
                    const SizedBox(height: 18),
                    FushiSkeleton.line(widthFactor: .8, height: 36),
                    const SizedBox(height: 24),
                    FushiSkeleton.line(widthFactor: .4, height: 16),
                    const SizedBox(height: 24),
                    FushiSkeleton.line(height: 14),
                    const SizedBox(height: 12),
                    FushiSkeleton.line(widthFactor: .9, height: 14),
                  ],
                ),
              ),
              SizedBox(width: style.gap),
              SizedBox(width: (width * .31).clamp(280, 400), child: rows),
            ],
          );
        },
      ),
    );
  }
}

@immutable
final class _HotBoardStyle implements FushiSkinStyle {
  const _HotBoardStyle({
    required this.gap,
    required this.posterWidth,
    required this.rowRadius,
    required this.selectedFill,
    required this.selectedBorder,
  });

  factory _HotBoardStyle.of(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return fushiStyleBySkin<_HotBoardStyle>(
      context,
      material: () {
        final bool eink = isEinkTheme(context);
        return _HotBoardStyle(
          gap: 36,
          posterWidth: 270,
          rowRadius: FushiM3eShape.cardRadius,
          selectedFill: eink ? cs.surface : cs.surfaceContainerLowest,
          // 墨水屏没有底色差，选中靠描边。
          selectedBorder: eink ? cs.onSurface : Colors.transparent,
        );
      },
      apple: () => _HotBoardStyle(
        gap: 28,
        posterWidth: 262,
        rowRadius: FushiM3eShape.smallRadius,
        selectedFill: appleColorsOf(context).tertiaryFill,
        selectedBorder: Colors.transparent,
      ),
    );
  }

  final double gap;
  final double posterWidth;
  final BorderRadius rowRadius;
  final Color selectedFill;
  final Color selectedBorder;
}
