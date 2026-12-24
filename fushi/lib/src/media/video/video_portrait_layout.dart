import 'dart:ui' as ui show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/subtitle_transcript_text.dart';
import 'package:fushi/src/media/video/video_controls_density.dart';
import 'package:fushi/src/media/video/video_orientation_policy.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;

/// 竖屏学习版式下半屏的页签（拍板台 P9AS-fvjJh 设计图 B）。
enum VideoPortraitTab { subtitles, episodes, chapters, chat }

/// 页签描述：页面层按当前视频有没有选集 / 章节决定给哪几个。
class VideoPortraitTabSpec {
  const VideoPortraitTabSpec({
    required this.tab,
    required this.icon,
    required this.label,
    required this.builder,
  });

  final VideoPortraitTab tab;
  final IconData icon;
  final String label;

  /// 页签内容。[insets] 是内容要让出的边距（顶部安全区 / 底部浮动工具栏 + 底部安全区），
  /// 列表类内容应把它当作滚动区的内边距，让最后一行能滚到工具栏上方。
  final Widget Function(BuildContext context, EdgeInsets insets) builder;
}

/// 竖屏学习版式（拍板台 P9AS-fvjJh 设计图 A / B，平板分栏见第 6 点）。
///
/// * [VideoPortraitLayoutKind.stacked]（手机）：视频按比例贴顶（控件只盖在这一条上），
///   下面是当前句大字、页签面板，底部一条纯图标浮动工具栏。
/// * [VideoPortraitLayoutKind.split]（平板竖屏，宽 ≥ 600dp）：左边视频 + 当前句 + 工具栏，
///   右边页签面板。
///
/// 只管几何与进场动效；内容全由页面层传入（视频 / 当前句 / 页签 / 工具栏），这里不碰
/// 播放器。视频条高度与页面层算查词卡停靠位置用同一个 [videoPortraitVideoBottom]。
class VideoPortraitLayout extends StatelessWidget {
  const VideoPortraitLayout({
    required this.kind,
    required this.video,
    required this.currentCue,
    required this.pane,
    required this.toolbar,
    this.videoAspectRatio,
    super.key,
  }) : assert(kind != VideoPortraitLayoutKind.none);

  final VideoPortraitLayoutKind kind;
  final Widget video;
  final double? videoAspectRatio;

  /// 当前句大字（[VideoPortraitCurrentCue]）。
  final Widget currentCue;

  /// 页签面板（[VideoPortraitPane]），收到的边距由本组件决定。
  final Widget Function(EdgeInsets insets) pane;

  /// 底部浮动工具栏。
  final Widget toolbar;

  /// 浮动工具栏占的高度（含上下留白），页签内容据此让位。
  static const double toolbarReserve = 76;

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    final EdgeInsets padding = MediaQuery.paddingOf(context);
    final double videoBottom = videoPortraitVideoBottom(
      kind: kind,
      screen: screen,
      topInset: padding.top,
      videoAspectRatio: videoAspectRatio,
    );
    final Widget strip = ColoredBox(
      key: const ValueKey<String>('video-portrait-strip'),
      color: Colors.black,
      child: Padding(
        padding: EdgeInsets.only(top: padding.top),
        child: SizedBox(
          height: videoBottom - padding.top,
          width: double.infinity,
          child: video,
        ),
      ),
    );
    final Widget floatingToolbar = Padding(
      padding: EdgeInsets.only(bottom: padding.bottom + 12),
      child: Center(child: toolbar),
    );
    final Color surface = Theme.of(context).colorScheme.surface;
    return FushiEntranceScope(
      child: ColoredBox(
        color: surface,
        child: switch (kind) {
          VideoPortraitLayoutKind.split => Row(
            key: const ValueKey<String>('video-portrait-split'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    strip,
                    Expanded(
                      child: FushiStaggeredEntrance(
                        index: 0,
                        child: SingleChildScrollView(child: currentCue),
                      ),
                    ),
                    FushiStaggeredEntrance(index: 2, child: floatingToolbar),
                  ],
                ),
              ),
              SizedBox(
                width: videoPortraitSplitPaneWidth(screen.width),
                child: FushiStaggeredEntrance(
                  index: 1,
                  child: pane(
                    EdgeInsets.only(top: padding.top, bottom: padding.bottom),
                  ),
                ),
              ),
            ],
          ),
          _ => Column(
            key: const ValueKey<String>('video-portrait-stacked'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              strip,
              FushiStaggeredEntrance(index: 0, child: currentCue),
              Expanded(
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: FushiStaggeredEntrance(
                        index: 1,
                        child: pane(
                          EdgeInsets.only(
                            bottom: padding.bottom + toolbarReserve,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: FushiStaggeredEntrance(
                        index: 2,
                        child: floatingToolbar,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        },
      ),
    );
  }
}

/// 当前句大字（设计图 A）：跟着播放走，点字从该字起查词（与字幕列表行同一套逐字命中
/// [SubtitleTranscriptText]），点空白跳回本句开头。没有当前句时显示 [emptyHint]。
///
/// 大字下面是副字幕小字（拍板台 jJt0PSb1LO）：小一号、次要文字色、不可点查词（与横屏
/// 副字幕层的定位一致——查词对象是主字幕）。副字幕没加载 / 此刻没有活动句时这一行不占位；
/// 副字幕遮蔽设成「隐藏」时不画、「模糊」时打码，允许互动显形时点一下揭开（换句复位）。
class VideoPortraitCurrentCue extends StatelessWidget {
  const VideoPortraitCurrentCue({
    required this.listenable,
    required this.currentCue,
    required this.onLookup,
    required this.onTapCue,
    required this.emptyHint,
    this.secondaryText,
    this.secondaryObscureMode = VideoSubtitleObscureMode.none,
    this.secondaryRevealOnInteraction = true,
    this.fontFamily,
    this.fontSize = 22,
    super.key,
  });

  /// 副字幕此刻的文字（多条活动句用换行拼好）；null / 空串 = 不画副字幕行。
  final String Function()? secondaryText;

  /// 副字幕遮蔽三态（与横屏副字幕层同一个偏好）。
  final VideoSubtitleObscureMode secondaryObscureMode;

  /// 遮蔽态下点一下能不能临时揭开（与横屏副字幕层同一个偏好）。
  final bool secondaryRevealOnInteraction;

  /// 当前句变化时通知（页面层传播放器）。
  final Listenable listenable;
  final AudioCue? Function() currentCue;
  final void Function(AudioCue cue, int graphemeIndex, Rect anchor) onLookup;
  final void Function(AudioCue cue) onTapCue;
  final String emptyHint;
  final String? fontFamily;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ListenableBuilder(
      listenable: listenable,
      builder: (BuildContext context, Widget? _) {
        final AudioCue? cue = currentCue();
        final String text = cue?.text.trim() ?? '';
        final AudioCue? shown = text.isEmpty ? null : cue;
        final Key contentKey = shown == null
            ? const ValueKey<String>('video-portrait-cue-empty')
            : ValueKey<String>('video-portrait-cue-${shown.startMs}');
        final Widget content = shown == null
            ? Text(
                emptyHint,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            : SubtitleTranscriptText(
                text: text,
                style: TextStyle(
                  fontSize: fontSize,
                  height: 1.45,
                  fontFamily: fontFamily,
                  color: theme.colorScheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
                onLookup: (int index, Rect anchor) =>
                    onLookup(shown, index, anchor),
                onBackgroundTap: () => onTapCue(shown),
              );
        final String secondary =
            secondaryObscureMode == VideoSubtitleObscureMode.hide
            ? ''
            : (secondaryText?.call().trim() ?? '');
        final Widget body = secondary.isEmpty
            ? content
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  content,
                  const SizedBox(height: 4),
                  _PortraitSecondaryLine(
                    key: const ValueKey<String>('video-portrait-cue-secondary'),
                    text: secondary,
                    blurred:
                        secondaryObscureMode == VideoSubtitleObscureMode.blur,
                    revealOnTap: secondaryRevealOnInteraction,
                    style: TextStyle(
                      fontSize: fontSize * _secondaryFontRatio,
                      height: 1.4,
                      fontFamily: fontFamily,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              );
        return Padding(
          key: const ValueKey<String>('video-portrait-current-cue'),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.short),
              switchInCurve: FushiMotion.enter,
              switchOutCurve: FushiMotion.exit,
              layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
                alignment: Alignment.topLeft,
                children: <Widget>[...previous, if (current != null) current],
              ),
              child: Align(
                key: contentKey,
                alignment: Alignment.topLeft,
                child: body,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 副字幕小字与主字幕大字的字号比（设计图：22 → 15）。
const double _secondaryFontRatio = 15 / 22;

/// 当前句区的副字幕行：纯展示，遮蔽「模糊」时打码，[revealOnTap] 时点一下揭开 / 遮回；
/// 文字变了（换句）就复位成遮着。
class _PortraitSecondaryLine extends StatefulWidget {
  const _PortraitSecondaryLine({
    required this.text,
    required this.blurred,
    required this.revealOnTap,
    required this.style,
    super.key,
  });

  final String text;
  final bool blurred;
  final bool revealOnTap;
  final TextStyle style;

  @override
  State<_PortraitSecondaryLine> createState() => _PortraitSecondaryLineState();
}

class _PortraitSecondaryLineState extends State<_PortraitSecondaryLine> {
  bool _revealed = false;

  @override
  void didUpdateWidget(_PortraitSecondaryLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        !widget.blurred ||
        !widget.revealOnTap) {
      _revealed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget text = Text(widget.text, style: widget.style);
    if (!widget.blurred) return text;
    final Widget obscured = ImageFiltered(
      key: const ValueKey<String>('video-portrait-cue-secondary-blur'),
      enabled: !_revealed,
      imageFilter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
      child: text,
    );
    if (!widget.revealOnTap) return obscured;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _revealed = !_revealed),
      child: obscured,
    );
  }
}

/// 按住下半屏顶上往上拉的回调（位移 / 速度都是向下为正的逻辑像素）。
@immutable
class VideoPortraitPanePullUp {
  const VideoPortraitPanePullUp({
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  final VoidCallback onStart;
  final ValueChanged<double> onUpdate;
  final ValueChanged<double> onEnd;
}

/// 页签面板（设计图 B）：顶上一排分段页签（[adaptiveSegmentedButton]，M3E 胶囊 / Apple
/// 分段同源）+ 可选的尾部动作，下面是当前页签内容，切换时交叉淡入。
class VideoPortraitPane extends StatelessWidget {
  const VideoPortraitPane({
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.insets,
    this.trailing = const <Widget>[],
    this.pullUp,
    super.key,
  });

  /// 非空时顶上出一条拖动条，连同页签行可以往上拉。
  final VideoPortraitPanePullUp? pullUp;

  final List<VideoPortraitTabSpec> tabs;
  final ValueListenable<VideoPortraitTab> selected;
  final ValueChanged<VideoPortraitTab> onSelect;
  final EdgeInsets insets;

  /// 页签行尾部的动作（如待制卡列表入口）。
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPortraitTab>(
      valueListenable: selected,
      builder: (BuildContext context, VideoPortraitTab value, Widget? _) {
        final VideoPortraitTabSpec spec = tabs.firstWhere(
          (VideoPortraitTabSpec s) => s.tab == value,
          orElse: () => tabs.first,
        );
        return Padding(
          padding: EdgeInsets.only(top: insets.top),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _pullUpRegion(
                context,
                tabs.length > 1 || trailing.isNotEmpty
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                        child: Row(
                          children: <Widget>[
                            if (tabs.length > 1)
                              Expanded(
                                child: adaptiveSegmentedButton<VideoPortraitTab>(
                                  context: context,
                                  segments: <ButtonSegment<VideoPortraitTab>>[
                                    for (final VideoPortraitTabSpec s in tabs)
                                      ButtonSegment<VideoPortraitTab>(
                                        value: s.tab,
                                        icon: Icon(s.icon),
                                        label: Text(
                                          s.label,
                                          key: ValueKey<String>(
                                            'video-portrait-tab-${s.tab.name}',
                                          ),
                                        ),
                                      ),
                                  ],
                                  selected: <VideoPortraitTab>{spec.tab},
                                  onSelectionChanged:
                                      (Set<VideoPortraitTab> next) {
                                        if (next.isNotEmpty) {
                                          onSelect(next.first);
                                        }
                                      },
                                ),
                              )
                            else
                              const Spacer(),
                            ...trailing,
                          ],
                        ),
                      )
                    : null,
              ),
              Expanded(
                child: AnimatedSwitcher(
                  duration: fushiMotionDuration(context, FushiMotion.medium),
                  switchInCurve: FushiMotion.enter,
                  switchOutCurve: FushiMotion.exit,
                  child: KeyedSubtree(
                    key: ValueKey<String>(
                      'video-portrait-pane-${spec.tab.name}',
                    ),
                    child: spec.builder(
                      context,
                      EdgeInsets.only(bottom: insets.bottom),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 拖动条 + 页签行：两者一起是可拉的区域。
  Widget _pullUpRegion(BuildContext context, Widget? tabRow) {
    final VideoPortraitPanePullUp? pull = pullUp;
    if (pull == null) return tabRow ?? const SizedBox.shrink();
    return GestureDetector(
      key: const ValueKey<String>('video-portrait-pane-pull-up'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (DragStartDetails _) => pull.onStart(),
      onVerticalDragUpdate: (DragUpdateDetails details) =>
          pull.onUpdate(details.delta.dy),
      onVerticalDragEnd: (DragEndDetails details) =>
          pull.onEnd(details.velocity.pixelsPerSecond.dy),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: tabRow == null ? 24 : 14,
            child: Center(
              child: Container(
                width: 32,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.outline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
          ?tabRow,
        ],
      ),
    );
  }
}

/// 竖屏学习版式底部的纯图标浮动工具栏（拍板台 P9AS-fvjJh 设计图 A、jJt0PSb1LO 设计图 A）：
/// 文字只进 tooltip 与 Semantics，命中区由 [FushiFloatingToolbar] 保证 ≥ 48dp。
///
/// [items] 是常驻按钮，永远平铺；[foldable] 按优先级排（最前最常用），宽度够就跟着
/// 平铺，放不下的从末尾起收进「⋯」（判据 [videoPortraitToolbarInlineCount]，按本条
/// 工具栏实际可用宽度算：手机竖屏 = 屏宽，平板分栏 = 左栏宽）。
Widget videoPortraitToolbar({
  required List<FushiToolbarItem> items,
  List<FushiToolbarItem> foldable = const <FushiToolbarItem>[],
}) {
  return LayoutBuilder(
    key: const ValueKey<String>('video-portrait-toolbar'),
    builder: (BuildContext context, BoxConstraints box) {
      final int inline = videoPortraitToolbarInlineCount(
        availableWidth: box.maxWidth - 2 * kFushiFloatingToolbarEdgeMargin,
        pinned: items.length,
        foldable: foldable.length,
        metrics: videoPortraitToolbarMetricsOf(context),
      );
      return FushiFloatingToolbar(
        groups: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[...items, ...foldable.take(inline)],
        ],
        overflow: foldable.skip(inline).toList(growable: false),
        overflowKey: kVideoPortraitToolbarMoreKey,
      );
    },
  );
}

/// 竖屏工具栏「⋯」的键（焦点驱动集成测试 / 组件测试按它找）。
const ValueKey<String> kVideoPortraitToolbarMoreKey = ValueKey<String>(
  'video-portrait-toolbar-more',
);

/// [FushiFloatingToolbar] 在当前设计系统下的按钮度量（几何由组件层
/// [fushiFloatingToolbarRowGeometry] 按设计系统给，页面不读皮肤判据）。
VideoPortraitToolbarMetrics videoPortraitToolbarMetricsOf(
  BuildContext context,
) {
  final ({double slot, double chrome}) row = fushiFloatingToolbarRowGeometry(
    context,
  );
  return VideoPortraitToolbarMetrics(
    slotWidth: row.slot,
    chromeWidth: row.chrome,
  );
}
