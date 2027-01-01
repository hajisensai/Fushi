import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/video_panel_auto_scroll.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart'
    show formatCueTimestamp;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 视频内封章节（chapter）列表（TODO-424），侧栏导航面板与竖屏章节页签共用。只负责
/// 列出 [VideoPlayerController.chapters]：每行左边标题、右边起始时间，点击 [onTapChapter] 跳转到该章，高亮 [currentIndex] 当前章。
///
/// 标题为空（容器没写 chapter title）时回退成本地化的「章节 N」（[t.video_chapter_n]）。
/// 当前章经父级以 [currentIndex] 传入（从 libmpv `chapter` 属性读得，异步刷新）；
/// 列表内容随 [controller] 的 chapter 列表变化（[load]/换集刷新）重建。
class VideoChapterPanel extends StatefulWidget {
  const VideoChapterPanel({
    super.key,
    required this.controller,
    required this.onTapChapter,
    required this.currentIndex,
    required this.colorScheme,
    required this.emptyHint,
    this.fontSize = 14,
  });

  final VideoPlayerController controller;

  /// 点某章 → 跳到该章起点（页面层 [VideoPlayerController.seekToChapter]）。
  final void Function(VideoChapter chapter) onTapChapter;

  /// 当前播放所在章节下标（libmpv `chapter`，0-based）；负 / 越界视为「无当前章」。
  final int currentIndex;
  final ColorScheme colorScheme;

  /// 无章节时的占位提示。
  final String emptyHint;
  final double fontSize;

  @override
  State<VideoChapterPanel> createState() => _VideoChapterPanelState();
}

class _VideoChapterPanelState extends State<VideoChapterPanel>
    with StateResourceScope<VideoChapterPanel> {
  // 「当前章滚到视口中部偏上」的机器与剧集面板共享（[VideoPanelAutoScroller]）。
  final VideoPanelAutoScroller _autoScroller = VideoPanelAutoScroller();

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onControllerChanged, slot: #controller);
  }

  @override
  void didUpdateWidget(covariant VideoChapterPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 当前章由父级刷新（异步读 chapter 属性）：变化时滚动到它。
    if (oldWidget.currentIndex != widget.currentIndex) {
      schedulePostFrame((_) {
        if (mounted) _scrollToCurrentChapter();
      });
    }
  }

  @override
  void dispose() {
    _autoScroller.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _scrollToCurrentChapter() {
    _autoScroller.scrollToIndex(
      context,
      widget.currentIndex,
      itemCount: widget.controller.chapters.length,
    );
  }

  String _chapterLabel(VideoChapter chapter) {
    final String title = chapter.title.trim();
    if (title.isNotEmpty) return title;
    return t.video_chapter_n(n: chapter.index + 1);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = widget.colorScheme;
    final List<VideoChapter> chapters = widget.controller.chapters;
    if (chapters.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            widget.emptyHint,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: cs.onSurfaceVariant,
              fontSize: widget.fontSize,
            ),
          ),
        ),
      );
    }
    // 默认外观的当前章是内缩的圆角色块；Apple / 墨水屏是平铺行 + 主色字。
    // 选中行铺柔和的 secondaryContainer，前景由 [FushiListItem] 配（不自己写色）。
    return FushiSkinSwitch(
      apple: (BuildContext context) =>
          _list(context, cs, chapters, pill: false),
      material: (BuildContext context) =>
          _list(context, cs, chapters, pill: !isEinkTheme(context)),
    );
  }

  Widget _list(
    BuildContext context,
    ColorScheme cs,
    List<VideoChapter> chapters, {
    required bool pill,
  }) {
    return ListView.builder(
      controller: _autoScroller.controller,
      padding: pill
          ? const EdgeInsets.fromLTRB(12, 4, 12, 16)
          : const EdgeInsets.symmetric(vertical: 8),
      itemCount: chapters.length,
      itemBuilder: (BuildContext _, int i) {
        final VideoChapter chapter = chapters[i];
        final bool selected = i == widget.currentIndex;
        // 选中块行的前景跟底色是一对，由行组件给；平铺行没有底，自己用主色字。
        final Color? foreground = !selected
            ? cs.onSurface
            : pill
            ? null
            : cs.primary;
        // BUG-1425：行骨架走共享组件 [FushiListItem]；本文件的豁免只覆盖「行字号随
        // appUiScale 缩放」。行高与自动滚动的估算行高是同一个值。
        return FushiListItem(
          density: FushiListDensity.compact,
          minHeight: VideoPanelAutoScroller.rowExtent,
          selected: selected,
          selectedShape: pill
              ? FushiListItemSelectedShape.tonalPill
              : FushiListItemSelectedShape.fill,
          titleMaxLines: 2,
          title: Text(
            _chapterLabel(chapter),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: foreground,
              fontSize: widget.fontSize,
              fontWeight: selected ? FontWeight.w700 : null,
            ),
          ),
          trailing: Text(
            formatCueTimestamp(chapter.start.inMilliseconds),
            style: TextStyle(
              color: selected ? foreground : cs.onSurfaceVariant,
              fontSize: widget.fontSize - 1,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          onTap: () => widget.onTapChapter(chapter),
        );
      },
    );
  }
}
