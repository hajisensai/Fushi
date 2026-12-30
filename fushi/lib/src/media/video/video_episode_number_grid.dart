import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart'
    show kMediaDetailCompletedOpacity;
import 'package:fushi/src/media/video/video_episode_rail.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 选集面板的「集号」视图：一格一个集号，集数多时不用横向翻剧照，直接跳。
///
/// 当前集强调色实底，已看完变淡。内容层组件，与设计系统无关：颜色全取自
/// [colorScheme]（Fushi / Apple / 墨水屏由面板给各自的方案），焦点环走全局。
class VideoEpisodeNumberGrid extends StatefulWidget {
  const VideoEpisodeNumberGrid({
    super.key,
    required this.episodes,
    required this.currentIndex,
    required this.onTapEpisode,
    required this.colorScheme,
    this.indices,
    this.fontSize = 14,
    this.active = true,
    this.claimFocusOnMount = false,
  });

  final List<VideoEpisodeEntry> episodes;

  /// 当前集的**全局**下标；[indices] 是每格对应的全局下标（null = 恒等）。
  final int currentIndex;
  final List<int>? indices;
  final ValueChanged<int> onTapEpisode;
  final ColorScheme colorScheme;
  final double fontSize;

  /// 与 [VideoEpisodeRail.active] / [VideoEpisodeRail.claimFocusOnMount] 同义。
  final bool active;
  final bool claimFocusOnMount;

  @override
  State<VideoEpisodeNumberGrid> createState() => _VideoEpisodeNumberGridState();
}

class _VideoEpisodeNumberGridState extends State<VideoEpisodeNumberGrid>
    with StateResourceScope<VideoEpisodeNumberGrid> {
  static const double _gap = 8;
  static const EdgeInsets _padding = EdgeInsets.fromLTRB(20, 6, 20, 6);

  final ScrollController _controller = ScrollController();
  final FocusNode _currentFocus = FocusNode(
    debugLabel: 'video-episode-number-current',
  );
  int _columns = 1;
  double _rowExtent = 1;

  @override
  void initState() {
    super.initState();
    _reveal(claimFocus: widget.active && widget.claimFocusOnMount);
  }

  @override
  void didUpdateWidget(covariant VideoEpisodeNumberGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _reveal(claimFocus: true);
    } else if (widget.currentIndex != oldWidget.currentIndex) {
      _reveal(claimFocus: false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _currentFocus.dispose();
    super.dispose();
  }

  /// 把当前集那一行滚进视口中间；格子懒加载，焦点要等定位后那一帧再给。
  void _reveal({required bool claimFocus}) {
    schedulePostFrame((_) {
      if (!mounted || !_controller.hasClients) return;
      final int position =
          widget.indices?.indexOf(widget.currentIndex) ?? widget.currentIndex;
      if (position < 0 || position >= widget.episodes.length) return;
      final ScrollPosition scroll = _controller.position;
      // 行距含行间空隙，格子中心要扣掉它再取半。
      final double rowCenter =
          _padding.top +
          position ~/ _columns * _rowExtent +
          (_rowExtent - _gap) / 2;
      _controller.jumpTo(
        (rowCenter - scroll.viewportDimension / 2).clamp(
          0.0,
          scroll.maxScrollExtent,
        ),
      );
      if (!claimFocus) return;
      schedulePostFrame((_) {
        if (mounted && widget.active && _currentFocus.context != null) {
          _currentFocus.requestFocus();
        }
      });
      WidgetsBinding.instance.scheduleFrame();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final double font = MediaQuery.textScalerOf(context).scale(widget.fontSize);
    final double cellHeight = (font * 1.4 + 26).clamp(46.0, 96.0);
    final double minCellWidth = (font * 2.6 + 24).clamp(60.0, 140.0);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double inner = constraints.maxWidth - _padding.horizontal;
        // 排版与 [_reveal] 定位共用这一个列数；不按集数封顶，否则集数不满一行时格子被拉宽。
        _columns = math.max(
          1,
          ((inner + _gap) / (minCellWidth + _gap)).floor(),
        );
        _rowExtent = cellHeight + _gap;
        return GridView.builder(
          key: const ValueKey<String>('video-episode-number-grid'),
          controller: _controller,
          padding: _padding,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: _columns,
            mainAxisExtent: cellHeight,
            mainAxisSpacing: _gap,
            crossAxisSpacing: _gap,
          ),
          itemCount: widget.episodes.length,
          itemBuilder: fushiStaggeredItemBuilder(_buildCell),
        );
      },
    );
  }

  Widget _buildCell(BuildContext context, int position) {
    final int index = widget.indices?[position] ?? position;
    final VideoEpisodeEntry entry = widget.episodes[position];
    final bool selected = index == widget.currentIndex;
    final int number = entry.episodeNumber ?? position + 1;
    final ColorScheme cs = widget.colorScheme;
    final bool dimmed = entry.completed && !selected;
    return Semantics(
      button: true,
      selected: selected,
      label: <String>[
        '$number. ${entry.title}',
        if (selected) t.reader_audiobook_now_playing,
        if (dimmed) t.video_filter_watch_status_completed,
      ].join(', '),
      excludeSemantics: true,
      onTap: () => widget.onTapEpisode(index),
      child: FushiPressScale(
        child: Opacity(
          opacity: dimmed ? kMediaDetailCompletedOpacity : 1,
          child: Material(
            color: selected ? cs.primary : cs.surfaceContainerHighest,
            borderRadius: const BorderRadius.all(Radius.circular(14)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey<String>('video-episode-number-$index'),
              focusNode: selected ? _currentFocus : null,
              onTap: () => widget.onTapEpisode(index),
              child: Center(
                child: Text(
                  '$number',
                  maxLines: 1,
                  softWrap: false,
                  style: context.fushiType.labelLargeEmphasized.tabular
                      .copyWith(
                        color: selected ? cs.onPrimary : cs.onSurface,
                        fontSize: widget.fontSize + 1,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
