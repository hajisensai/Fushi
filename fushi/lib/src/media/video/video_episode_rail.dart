import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart'
    show kMediaDetailCompletedOpacity;
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_horizontal_edge_fade.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show ShelfCoverFrame;
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 横向剧集轨道的一条展示数据。
///
/// 页面层负责把本地 / 互联数据解析成统一的 [ImageProvider]；轨道只负责展示，
/// 不知道文件路径、URL 或缓存细节。
class VideoEpisodeEntry {
  const VideoEpisodeEntry({
    required this.title,
    this.cover,
    this.coverFallbacks = const <ImageProvider>[],
    this.episodeNumber,
    this.groupKey,
    this.completed = false,
    this.started = false,
    this.progress,
    this.unavailable = false,
    this.runtimeMinutes,
  });

  final String title;
  final ImageProvider? cover;

  /// [cover] 加载 / 解码失败时依次换的图（与合集选集页 `collectionEpisodeThumb`
  /// 的 `fallbacks` 同一口径：剧照远程地址失效退回截图、截图坏了退回合集横图），
  /// 全失败才退占位。拍板 design-player-episode-rail-stills。
  final List<ImageProvider> coverFallbacks;

  /// 季分组键（`collectionGroupKeyForFilename` 派生：`s<N>` / extras）。面板据此
  /// 把多季合集切成季 chip；null 或全表同键 = 单季，面板零变化。与合集详情页
  /// 的季 tab 同一真相源（文件名纯函数，不落库）。
  final String? groupKey;

  /// 卡片角标显示的**真实集号**（从文件名解析，见 `parsedEpisodeNumberOf`）。
  /// null = 解析不出（PV / 特典 / 远端无路径），卡片回落列表顺位号。
  ///
  /// 顺位号会在「缺集 / 只导入了一部分」时说谎：`S01E05` 排在第 3 位就标成
  /// `03`（BUG-1544）。集号是文件名里写着的事实，不是下标的函数。
  final int? episodeNumber;

  final bool completed;
  final bool started;

  /// 观看进度 0..1（断点 / 时长）。只在两者都已知时给（远端集 host 下发时长）；
  /// null = 不知道比例——在看的集退回「在看」角标，不画一条猜出来的进度条。
  final double? progress;

  /// 上次打不开的直播频道：信息行标出来，照样能点（频道会恢复）。
  final bool unavailable;

  /// 这一集的片长（分钟，刮削资料）；null = 不知道，信息行不写。
  final int? runtimeMinutes;
}

/// 卡片文字的行高倍数（[VideoEpisodeRail.captionHeightFor] 与文字样式同一个值）。
const double _captionLineHeight = 1.35;

/// 横向剧集轨道：16:9 剧照在上、「集号. 集名」与一行状态 / 片长在下。图上不压
/// 文字，也不加暗角（用户 2026-12-30 选定的 B 稿）。
///
/// 当前集 = 图外一圈强调色描边 + 强调色集名 + 图内底缘观看进度；悬停 / 键盘焦点时
/// 剧照轻微抬升；已看完的集整卡变淡。打开时逐张错峰进场，两端按溢出方向渐隐。
class VideoEpisodeRail extends StatefulWidget {
  const VideoEpisodeRail({
    super.key,
    required this.episodes,
    required this.currentIndex,
    required this.onTapEpisode,
    required this.colorScheme,
    this.fontSize = 14,
    this.cardWidth = 204,
    this.padding = const EdgeInsets.symmetric(horizontal: 20),
    this.indices,
    this.active = true,
    this.claimFocusOnMount = false,
  });

  final List<VideoEpisodeEntry> episodes;

  /// 当前集的**全局**下标（与 [indices] 同口径）。
  final int currentIndex;

  /// 每张卡对应的全局下标（面板按季切片时 [episodes] 只是一节，卡片 key /
  /// 选中态 / 点击回调都必须报全局下标）。null = 恒等映射（未切片）。
  final List<int>? indices;
  final ValueChanged<int> onTapEpisode;
  final ColorScheme colorScheme;
  final double fontSize;
  final double cardWidth;
  final EdgeInsetsGeometry padding;

  /// 轨道所在面板是否正在显示。常驻挂载的播放器面板由 false → true 时把当前集
  /// 滚到正中并把焦点交给当前集卡（方向键 / 手柄直接从当前集出发）。
  final bool active;

  /// 新挂载时（且 [active]）就认领当前集焦点。面板重新打开时若回到了另一季，
  /// 轨道是**新建**的、没有 [active] 的 false → true 边沿可接，由面板置位本
  /// 开关（HBK-AUDIT-025）；用户在打开的面板里点季 chip 换出的轨道不置位，
  /// 焦点留在 chip 上。
  final bool claimFocusOnMount;

  /// 卡片上下为抬升与当前集外圈留的余量（逻辑 px）。
  static const double liftPadding = 10;

  /// 剧照与下方文字的间距（要让开当前集外圈）。
  static const double captionGap = 10;

  /// 剧照下方两行文字（集名 + 信息）的高度，随字号与系统文字缩放走。
  static double captionHeightFor(double fontSize, TextScaler textScaler) =>
      (textScaler.scale(fontSize) * _captionLineHeight).ceilToDouble() +
      (textScaler.scale(fontSize - 2) * _captionLineHeight).ceilToDouble() +
      2;

  /// 轨道总高度（剧照 + 文字 + 上下余量），面板据此排版。
  static double heightFor(
    double cardWidth, {
    required double fontSize,
    required TextScaler textScaler,
  }) =>
      cardWidth * 9 / 16 +
      captionGap +
      captionHeightFor(fontSize, textScaler) +
      liftPadding * 2;

  @override
  State<VideoEpisodeRail> createState() => VideoEpisodeRailState();
}

class VideoEpisodeRailState extends State<VideoEpisodeRail>
    with StateResourceScope<VideoEpisodeRail> {
  static const double _gap = 18;
  final ScrollController _controller = ScrollController();

  /// 当前集卡的焦点节点：随选中态在卡片间移交，面板打开时由它认领焦点。
  final FocusNode _currentFocus = FocusNode(
    debugLabel: 'video-episode-current',
  );

  @override
  void initState() {
    super.initState();
    if (widget.active && widget.claimFocusOnMount) {
      _claimCurrent();
      return;
    }
    schedulePostFrame((_) => _revealCurrent(animate: false));
  }

  /// 无动画定位到当前集（面板本身在 spring 进场），下一帧再把焦点交给当前集
  /// 卡——卡片可能本来在懒加载范围外，要等定位后的那一帧建出来。
  void _claimCurrent() {
    schedulePostFrame((_) {
      _revealCurrent(animate: false);
      schedulePostFrame((_) => _focusCurrent());
      WidgetsBinding.instance.scheduleFrame();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void didUpdateWidget(covariant VideoEpisodeRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      // 面板打开：定位并认领当前集焦点。
      _claimCurrent();
      return;
    }
    if (oldWidget.currentIndex != widget.currentIndex ||
        oldWidget.episodes.length != widget.episodes.length) {
      schedulePostFrame((_) => _revealCurrent());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _currentFocus.dispose();
    super.dispose();
  }

  int _globalIndexAt(int position) => widget.indices?[position] ?? position;

  /// 当前集在本轨道里的位置；不在本轨道（当前集属于另一季）→ -1。
  int get _currentPosition {
    final List<int>? indices = widget.indices;
    if (indices == null) {
      return widget.currentIndex < widget.episodes.length
          ? widget.currentIndex
          : -1;
    }
    return indices.indexOf(widget.currentIndex);
  }

  void _focusCurrent() {
    if (!mounted || !widget.active) return;
    if (_currentPosition < 0) return;
    if (_currentFocus.context == null) return;
    _currentFocus.requestFocus();
  }

  /// 把当前集滚到视口正中（首尾集钳在两端）。
  void _revealCurrent({bool animate = true}) {
    if (!mounted || !_controller.hasClients) return;
    final int current = _currentPosition;
    if (current < 0) return;
    final ScrollPosition position = _controller.position;
    final double leading =
        widget.padding.resolve(Directionality.of(context)).horizontal / 2;
    final double itemExtent = widget.cardWidth + _gap;
    final double target =
        (leading +
                current * itemExtent +
                widget.cardWidth / 2 -
                position.viewportDimension / 2)
            .clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - target).abs() < 1) return;
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    if (!animate || !spring.enabled) {
      _controller.jumpTo(target);
      return;
    }
    _controller.animateTo(
      target,
      duration: spring.duration,
      curve: spring.curve,
    );
  }

  @override
  Widget build(BuildContext context) {
    final EdgeInsets padding = widget.padding
        .resolve(Directionality.of(context))
        .copyWith(
          top: VideoEpisodeRail.liftPadding,
          bottom: VideoEpisodeRail.liftPadding,
        );
    return SizedBox(
      height: VideoEpisodeRail.heightFor(
        widget.cardWidth,
        fontSize: widget.fontSize,
        textScaler: MediaQuery.textScalerOf(context),
      ),
      // 桌面默认 MaterialScrollBehavior 的 dragDevices 不含鼠标——横排轨道用鼠标
      // 左右拖会毫无反应。与合集行 / 标签栏一样统一走共享件放开 mouse/trackpad/
      // stylus 拖动；触屏行为不变。轨道内只有卡片 InkWell（点击），没有依赖横拖
      // 的手势，不存在竞技场之争。
      child: FushiHorizontalEdgeFade(
        extent: 28,
        child: HorizontalDragScrollable(
          child: ListView.separated(
            controller: _controller,
            scrollDirection: Axis.horizontal,
            padding: padding,
            itemCount: widget.episodes.length,
            separatorBuilder: (_, __) => const SizedBox(width: _gap),
            itemBuilder: fushiStaggeredItemBuilder((
              BuildContext context,
              int position,
            ) {
              final int index = _globalIndexAt(position);
              final bool selected = index == widget.currentIndex;
              return _EpisodeRailCard(
                key: ValueKey<String>('video-episode-card-$index'),
                entry: widget.episodes[position],
                // 顺位号回落取**轨道内**位置：切成季后 PV/特典组从 01 数起。
                index: position,
                selected: selected,
                focusNode: selected ? _currentFocus : null,
                width: widget.cardWidth,
                fontSize: widget.fontSize,
                colorScheme: widget.colorScheme,
                onTap: () => widget.onTapEpisode(index),
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _EpisodeRailCard extends StatefulWidget {
  const _EpisodeRailCard({
    super.key,
    required this.entry,
    required this.index,
    required this.selected,
    required this.width,
    required this.fontSize,
    required this.colorScheme,
    required this.onTap,
    this.focusNode,
  });

  final VideoEpisodeEntry entry;
  final int index;
  final bool selected;
  final double width;
  final double fontSize;
  final ColorScheme colorScheme;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  State<_EpisodeRailCard> createState() => _EpisodeRailCardState();
}

class _EpisodeRailCardState extends State<_EpisodeRailCard> {
  bool _hovered = false;
  bool _focused = false;

  /// 卡片显示号：解析出的真实集号优先，解析不出才回落顺位号（BUG-1544）。
  int get _displayNumber => widget.entry.episodeNumber ?? widget.index + 1;

  /// 焦点只在键盘 / 手柄高亮模式下算「抬升」：鼠标点开面板时当前集卡也会领到
  /// 焦点，那时不该凭空浮起。
  bool get _lifted =>
      _hovered ||
      (_focused &&
          FocusManager.instance.highlightMode ==
              FocusHighlightMode.traditional);

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
  }

  /// 信息行：状态（正在播放 / 已看完 / 在看 / 打不开）+ 片长，「·」分隔。
  String get _infoText {
    final VideoEpisodeEntry entry = widget.entry;
    return <String>[
      if (entry.unavailable)
        t.video_iptv_channel_unavailable
      else if (widget.selected)
        t.reader_audiobook_now_playing
      else if (entry.completed)
        '✓ ${t.video_filter_watch_status_completed}'
      else if (entry.started && entry.progress == null)
        t.video_filter_watch_status_watching,
      if (entry.runtimeMinutes case final int minutes when minutes > 0)
        t.video_runtime_minutes(n: minutes),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = widget.colorScheme;
    final FushiMotionScheme motion = context.fushiMotion;
    final bool selected = widget.selected;
    final String info = _infoText;
    // 已看完的集：画面与文字整体降透明度（与详情页集卡、漫画章节已读行同一口径，
    // PR #3142 拍板已读变淡同样作用到视频分集）；正在播放的那一集不降。
    final double contentOpacity = widget.entry.completed && !selected
        ? kMediaDetailCompletedOpacity
        : 1;
    final Duration dimDuration = fushiMotionDuration(
      context,
      FushiMotion.short,
    );
    return Semantics(
      button: true,
      selected: selected,
      label: <String>[
        '$_displayNumber. ${widget.entry.title}',
        if (info.isNotEmpty) info,
      ].join(', '),
      excludeSemantics: true,
      onTap: widget.onTap,
      child: SizedBox(
        width: widget.width,
        child: FushiPressScale(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              focusNode: widget.focusNode,
              onTap: widget.onTap,
              onHover: _setHovered,
              onFocusChange: _setFocused,
              borderRadius: const BorderRadius.all(
                Radius.circular(_stillRadius),
              ),
              // 反馈由剧照抬升 / 按压缩放给，不在图与文字上再铺一层水波。
              splashFactory: NoSplash.splashFactory,
              overlayColor: const WidgetStatePropertyAll<Color>(
                Colors.transparent,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AnimatedScale(
                    scale: _lifted ? 1.03 : 1,
                    duration: motion.spatialFast.duration,
                    curve: motion.spatialFast.curve,
                    child: _buildStill(context, cs, contentOpacity),
                  ),
                  const SizedBox(height: VideoEpisodeRail.captionGap),
                  AnimatedOpacity(
                    key: const ValueKey<String>('video-episode-rail-text'),
                    opacity: contentOpacity,
                    duration: dimDuration,
                    child: _buildCaption(context, cs, info),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 剧照圆角；当前集外圈与图同心，半径多出 [_ringOutset]。
  static const double _stillRadius = 14;
  static const double _ringWidth = 3;
  static const double _ringOutset = 6;

  Widget _buildStill(BuildContext context, ColorScheme cs, double opacity) {
    final Duration ringDuration = fushiMotionDuration(
      context,
      FushiMotion.short,
    );
    // 键盘 / 手柄焦点也画一圈（非当前集用前景色），焦点落在哪张一眼可见。
    final bool keyboardFocused =
        _focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: <Widget>[
          Positioned(
            left: -_ringOutset,
            top: -_ringOutset,
            right: -_ringOutset,
            bottom: -_ringOutset,
            child: AnimatedOpacity(
              key: const ValueKey<String>('video-episode-rail-ring'),
              opacity: widget.selected || keyboardFocused ? 1 : 0,
              duration: ringDuration,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.all(
                    Radius.circular(_stillRadius + _ringOutset),
                  ),
                  border: Border.all(
                    color: widget.selected ? cs.primary : cs.onSurface,
                    width: _ringWidth,
                  ),
                ),
              ),
            ),
          ),
          ClipRRect(
            borderRadius: const BorderRadius.all(Radius.circular(_stillRadius)),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                AnimatedOpacity(
                  key: const ValueKey<String>('video-episode-rail-cover'),
                  opacity: opacity,
                  duration: ringDuration,
                  child: _EpisodeCover(entry: widget.entry, colorScheme: cs),
                ),
                if (_showProgress)
                  PositionedDirectional(
                    start: 10,
                    end: 10,
                    bottom: 6,
                    child: _EpisodeProgress(
                      value: widget.entry.progress!,
                      colorScheme: cs,
                      waving: widget.selected,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool get _showProgress {
    final double? progress = widget.entry.progress;
    return !widget.entry.completed && progress != null && progress > 0.005;
  }

  Widget _buildCaption(BuildContext context, ColorScheme cs, String info) {
    final FushiTypography type = context.fushiType;
    return SizedBox(
      height: VideoEpisodeRail.captionHeightFor(
        widget.fontSize,
        MediaQuery.textScalerOf(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '$_displayNumber. ${widget.entry.title}',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: type.titleSmallEmphasized.copyWith(
              color: widget.selected ? cs.primary : cs.onSurface,
              fontSize: widget.fontSize,
              height: _captionLineHeight,
            ),
          ),
          Text(
            info,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: type.bodySmall.tabular.copyWith(
              color: widget.entry.unavailable ? cs.error : cs.onSurfaceVariant,
              fontSize: widget.fontSize - 2,
              height: _captionLineHeight,
            ),
          ),
        ],
      ),
    );
  }
}

/// 观看进度：M3E 细波浪（当前集流动、其余集收平成直线），Apple / 墨水屏走共享
/// 线性进度条。
class _EpisodeProgress extends StatelessWidget {
  const _EpisodeProgress({
    required this.value,
    required this.colorScheme,
    required this.waving,
  });

  final double value;
  final ColorScheme colorScheme;
  final bool waving;

  @override
  Widget build(BuildContext context) {
    final double v = value.clamp(0.0, 1.0);
    Widget thin() => FushiLinearProgressIndicator(
      value: v,
      minHeight: 3,
      color: colorScheme.primary,
      backgroundColor: Colors.white.withValues(alpha: 0.28),
    );
    // Apple / 墨水屏：细实线；M3E：波浪。
    return FushiSkinSwitch(
      apple: (BuildContext _) => thin(),
      material: (BuildContext context) =>
          isEinkTheme(context) ? thin() : _wavy(context, v),
    );
  }

  Widget _wavy(BuildContext context, double v) {
    return SizedBox(
      height: 8,
      child: FushiWavyLinearProgress(
        value: v,
        color: colorScheme.primary,
        trackColor: Colors.white.withValues(alpha: 0.28),
        strokeWidth: 3,
        trackGap: 3,
        stopIndicatorColor: Colors.transparent,
        waving: waving && context.fushiMotion.enabled,
      ),
    );
  }
}

class _EpisodeCover extends StatelessWidget {
  const _EpisodeCover({required this.entry, required this.colorScheme});

  final VideoEpisodeEntry entry;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final List<ImageProvider> images = <ImageProvider>[
      ?entry.cover,
      ...entry.coverFallbacks,
    ];
    // 剧照套光面海报横版材质（用户 2026-10-26）。集卡自己有选中外框、放大与
    // 投影（上面的 [AnimatedScale] / [AnimatedContainer]），这里只取材质的
    // 简化档——光泽 + 内描边，不再叠第二层投影 / 扫光。墨水屏退回描边框。
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyPoster,
      child: ShelfCoverFrame(
        density: ShelfCoverDensity.compact,
        backgroundColor: colorScheme.surfaceContainerHighest,
        // 16:9 横槽走朝向自适应（v68 收口）：刮到的剧照天然合槽直接铺满；没刮
        // 过的集（2:3 刮削海报 / 方图）模糊垫底 + contain 完整显示。此前这里是
        // 全域唯一还在裸 `BoxFit.cover` 硬裁的封面消费点——竖版海报被裁成中间
        // 一条（BUG-1299 同病）。
        child: _chain(images),
      ),
    );
  }

  /// 从 [images] 第一张起显示，加载失败换下一张，全失败退占位。
  Widget _chain(List<ImageProvider> images) => images.isEmpty
      ? _placeholder()
      : PortraitCoverImage(
          image: images.first,
          landscapeSlot: true,
          errorBuilder: (BuildContext _) => _chain(images.sublist(1)),
        );

  Widget _placeholder() => ColoredBox(
    color: colorScheme.surfaceContainerHighest,
    child: Center(
      child: FushiIcon(
        FushiIcons.video,
        size: 30,
        color: colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
