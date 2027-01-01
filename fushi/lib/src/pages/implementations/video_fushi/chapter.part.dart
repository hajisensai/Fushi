// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch8).
part of '../video_fushi_page.dart';

/// Chapter domain methods extracted via part-of (TODO-590 batch8); shared
/// private scope. Behaviour-preserving: bodies are verbatim except the lone
/// `setState(() => _hasChapters = hasChapters)` rebuild inside
/// [_syncControllerChapterAvailability] is routed through the main shell's
/// `_rebuild(...)` forwarder (the established part paradigm — an extension
/// cannot call the @protected `State.setState` directly), and the two
/// references to the host's private `static const` chrome metrics
/// (`_videoBottomChromeBaseline` / `_videoChromeFadeDuration`) inside
/// [_buildChapterMarkersOverlay] are fully qualified through
/// `_VideoFushiPageState.` — an extension cannot resolve a host class's
/// private static by bare name, so the qualification is mandatory and
/// otherwise byte-exact. Everything else is moved character-for-character.
///
/// Covers the chapter-availability controller listener lifecycle
/// ([_attachControllerChapterListener] / [_detachControllerChapterListener] /
/// [_onControllerChaptersChanged] / [_syncControllerChapterAvailability]) and
/// the chapter UI surfaces ([_buildChapterMarkersOverlay] /
/// [_buildNavigationSidePanel] / [_buildChapterList] / [_showChapterPanel]).
///
/// The instance fields (`_chapterListenerController` / `_chapterListener` /
/// `_hasChapters`), the `debugShowChapterPanel` / `debugChapterCount`
/// @overrides, and every collaborator getter/method (`_videoUiScale`,
/// `_videoSeekBarTrackHeight`, `_videoChromeColorScheme`, `_isDesktopVideoControls`,
/// `_videoBottomSystemInset`, `_pokeControlsVisible`, `_showVideoSidePanel`,
/// the top-level `videoSeekBarTrackBand`) and the two `static const` chrome
/// metrics above stay in the main shell; the extension reads/calls instance
/// members through the shared private scope and the statics via the qualified
/// `_VideoFushiPageState.` prefix.
extension _VideoChapter on _VideoFushiPageState {
  void _attachControllerChapterListener(VideoPlayerController controller) {
    if (_chapterListenerController == controller && _chapterListener != null) {
      return;
    }
    _detachControllerChapterListener();
    void listener() => _onControllerChaptersChanged(controller);
    _chapterListenerController = controller;
    _chapterListener = listener;
    controller.addListener(listener);
  }

  void _detachControllerChapterListener() {
    final VideoPlayerController? controller = _chapterListenerController;
    final VoidCallback? listener = _chapterListener;
    if (controller != null && listener != null) {
      controller.removeListener(listener);
    }
    _chapterListenerController = null;
    _chapterListener = null;
  }

  /// controller 通知监听（TODO-424）：章节是 open 后异步填充的，就绪后翻转
  /// [_hasChapters] 触发一次 setState，让控制条章节入口按钮出现 / 消失（换集换成无章节
  /// 的片时也跟着隐藏）。只在「有无章节」真变化时 setState，避免 cue 同步等高频通知抖动。
  void _onControllerChaptersChanged(VideoPlayerController controller) {
    _syncControllerChapterAvailability(controller);
    // 同一条 controller 通知里顺带看画面尺寸（拍板台 P9AS-fvjJh 竖版视频判据），
    // 只在比例真变时重建。
    _syncVideoAspectRatio(controller);
  }

  void _syncControllerChapterAvailability(VideoPlayerController controller) {
    if (!mounted) return;
    if (_controller != controller) return;
    final bool hasChapters = controller.chapters.isNotEmpty;
    if (hasChapters == _hasChapters) return;
    _rebuild(() => _hasChapters = hasChapters);
  }

  /// 进度条（seek bar）章节刻度层（TODO-432）：在 seek bar 同一几何上画每章一条竖线。
  ///
  /// media_kit 的 seek bar 不暴露注入自定义子层的钩子（其 build 写死 Stack：轨道 + 缓冲 +
  /// 进度 + 滑块），故刻度只能作为 controls Stack 里独立的 [Positioned] 兄弟层叠上去。几何
  /// 对齐（与 [_mobileControlsTheme] / [_desktopControlsTheme] 喂给 media_kit 的同一套值
  /// 同源）：水平左右各内缩 [_videoSeekBarSideInset] 对齐 `seekBarMargin`，竖直以真实
  /// 轨道中线 [_videoSeekBarTrackCenter] 为中心经 [videoSeekBarTrackBand] 展开刻度带
  /// （BUG-3062：原先自带一套近似公式，M3E 轨道与密度档下刻度落在轨道外）。
  /// [VideoChapterMarkers] 内部把 [VideoChapter.start] /
  /// 总时长换算成 `[0,1)` 比例画线（[chapterMarkerFractions]）。
  ///
  /// 仅当前视频有内封章节（[_hasChapters]）时挂；可见性随控制条（[_videoControlsVisible]）
  /// 与 seek bar 同步淡入淡出。外层 padding 走 [_videoControlsChromeInsets]，与 media_kit
  /// 控制条**同一条真相**（BUG-1783：此处原本是 `SafeArea`，它恒吃 `MediaQuery.padding`，
  /// 只在真的处于全屏路由时才与控制条等价；移动端因 BUG-221 永不进全屏路由，轨道恒零内缩，
  /// 而 `shortEdges` 刘海让横屏 `padding.left/right` 非零 → 刻度层比轨道多缩一段，误差随
  /// 比例斜切，首章右偏、末章左偏）。
  Widget _buildChapterMarkersOverlay(VideoPlayerController controller) {
    // mini 档没有进度条（进度交给底部细线），刻度无处可落。
    // 作品图谱 L2 的 OP / ED 段首段尾（[_themeSongChapters]）同样画成刻度。
    // Apple 桌面（方案 C）的刻度画在底部条行内的进度条道里，那时本层由
    // [_VideoChromeSkin.onStandaloneSeekBar] 换成零尺寸盒。
    if ((!_hasChapters && _themeSongChapters.value.isEmpty) ||
        !_controlsDensity.showSeekBar) {
      return const SizedBox.shrink();
    }
    // 刻度竖线高度：比轨道再高一截（约轨道高 + 8px×缩放），让标记探出轨道上下、清晰可见，
    // 但不至于像整条容器那样高出一大块。
    final double tickHeight =
        (_videoSeekBarTrackHeight + 8.0 * _videoUiScale) *
        _controlsDensityScale;
    // 轨道中线取真实轨道几何（BUG-3062，[_videoSeekBarTrackCenter]）。
    final ({double bottom, double height}) band = videoSeekBarTrackBand(
      trackCenter: _videoSeekBarTrackCenter,
      tickHeight: tickHeight,
    );
    return Positioned.fill(
      child: Padding(
        // 与 media_kit 控制条同源的外层 padding（BUG-1783）；移动端 / 桌面窗口态恒为零，
        // 只有真的进了全屏路由才吃系统安全区——和轨道逐像素对齐。
        padding: _videoControlsChromeInsets(),
        child: ValueListenableBuilder<bool>(
          valueListenable: _videoControlsVisible,
          builder: (BuildContext _, bool controlsVisible, __) {
            return IgnorePointer(
              child: AnimatedOpacity(
                opacity: controlsVisible ? 1.0 : 0.0,
                // eink 下归零（墨水屏残影，UI 巡检 PR-4）。
                duration: fushiMotionDuration(
                  context,
                  _VideoFushiPageState._videoChromeFadeDuration,
                ),
                child: Padding(
                  // 水平内缩 16px 对齐 seekBarMargin；竖直由 band 锚定到 seek bar 轨道。
                  padding: EdgeInsets.only(
                    left: _videoSeekBarSideInset,
                    right: _videoSeekBarSideInset,
                    bottom: band.bottom,
                  ),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: SizedBox(
                      height: band.height,
                      width: double.infinity,
                      child: VideoChapterMarkers(
                        controller: controller,
                        // 高对比刻度色：进度条用 chrome 强调色，刻度用 chrome 中性
                        // 前景（固定近白，UI 巡检 PR-4——onSurface 在浅色 / eink 主题
                        // 下是深色，压深色 scrim 上不可见），两者恒不同色不被吞。
                        color: _VideoFushiPageState._videoChromeNeutralFg
                            .withValues(alpha: 0.7),
                        thickness: 2.0 * _videoUiScale,
                        extraChapters: _themeSongChapters,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 进度条 hover 缩略图预览层（TODO-669，方案 A）：桌面 hover seek bar 时在指针
  /// 上方弹该时间点的画面缩略图 + 时间戳。几何与章节刻度层同源——`Padding(left/right:16)`
  /// 对齐 `seekBarMargin`、轨道带由 [videoSeekBarTrackBand] 锚定，浮层贴在轨道带**上方**。
  ///
  /// [_thumbnailPreview] 为 null（移动端 / 未就绪）时不挂；hover 位置 / 状态由调度器
  /// （经 fork `onHoverPosition` → [_onSeekBarHover] → request）驱动，本层只渲染。
  /// [IgnorePointer] 纯视觉，不拦 seek bar 自身拖动；随控制条 [_videoControlsVisible]
  /// 淡入淡出（控制条隐时 hover 也无意义）。
  Widget _buildThumbnailPreviewOverlay(VideoPlayerController controller) {
    final VideoThumbnailPreviewController? preview = _thumbnailPreview;
    // Apple 桌面（方案 C）的缩略图挂在行内进度条道里，按道宽对齐，那时本层由
    // [_VideoChromeSkin.onStandaloneSeekBar] 换成零尺寸盒。
    if (preview == null) {
      return const SizedBox.shrink();
    }
    // 缩略图轨道竖直锚点：与刻度层同样的 band，浮层底缘抬到轨道带上沿 + 间距。
    final double tickHeight =
        (_videoSeekBarTrackHeight + 8.0 * _videoUiScale) *
        _controlsDensityScale;
    // 轨道中线取真实轨道几何（BUG-3062，[_videoSeekBarTrackCenter]）。
    final ({double bottom, double height}) band = videoSeekBarTrackBand(
      trackCenter: _videoSeekBarTrackCenter,
      tickHeight: tickHeight,
    );
    // 浮层底缘 = 轨道带上沿（band.bottom + band.height）+ 一个小间距。
    final double previewBottom =
        band.bottom + band.height + 6.0 * _videoUiScale;
    final ColorScheme cs = _videoChromeColorScheme(context);
    return Positioned.fill(
      child: Padding(
        // 与刻度层同源（BUG-1783）：本层目前桌面 only，SafeArea 的分叉在此没暴露，但几何
        // 声明「与章节刻度层同源」，就不能两处各写一套——一并收敛到同一条真相。
        padding: _videoControlsChromeInsets(),
        child: ValueListenableBuilder<bool>(
          valueListenable: _videoControlsVisible,
          builder: (BuildContext _, bool controlsVisible, __) {
            return IgnorePointer(
              child: Padding(
                // 水平内缩 16px 对齐 seekBarMargin；轨道内宽由内部 LayoutBuilder 取。
                padding: EdgeInsets.only(
                  left: _videoSeekBarSideInset,
                  right: _videoSeekBarSideInset,
                ),
                child: LayoutBuilder(
                  builder: (BuildContext _, BoxConstraints constraints) {
                    return Stack(
                      children: <Widget>[
                        VideoThumbnailPreviewOverlay(
                          controller: preview,
                          trackWidth: constraints.maxWidth,
                          bottomOffset: previewBottom,
                          colorScheme: cs,
                          uiScale: _videoUiScale,
                          controlsVisible: controlsVisible,
                        ),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 导航侧板：色块（封面、集名、第几集、进度）+ 章节列表。封面可能在网络盘上，不在
  /// 这里查它在不在，读不出来时色块自己退成底色。
  Widget _buildNavigationSidePanel(VideoPlayerController controller) {
    // 频道列表不是「第 N 集 / 共 M 集」。
    final int episodes = _liveChannel ? 0 : _episodes.length;
    final String? cover = rootRegistry.tryResolveNullable(_bookRow?.coverPath);
    return VideoNavigationPanel(
      controller: controller,
      title: _title ?? _playlistTitle ?? t.video_chapters,
      episode: episodes > 1 ? _currentEpisode + 1 : null,
      episodeCount: episodes > 1 ? episodes : null,
      cover: cover == null || cover.isEmpty
          ? null
          : resizedFileImage(File(cover), width: 160),
      chapters: _buildChapterList(controller),
      onClose: _hideVideoSidePanel,
    );
  }

  /// 内封章节列表（TODO-424）：点击跳转，高亮当前章。当前章由 [controller] 的播放位置
  /// 对照各章起点同步算出（[VideoPlayerController.chapterIndexForPosition]），播过章界
  /// 时跟着换。
  Widget _buildChapterList(VideoPlayerController controller) {
    return VideoPlaybackSelector<int>(
      controller: controller,
      select: (VideoPlayerController c) =>
          c.chapterIndexForPosition(c.positionMs ?? 0),
      // 配色读侧栏表面**内部**的主题（M3E = 面板中性深色主题），不是页面主题。
      builder: (BuildContext panelContext, int current) => VideoChapterPanel(
        controller: controller,
        currentIndex: current,
        colorScheme: Theme.of(panelContext).colorScheme,
        emptyHint: t.video_chapters_empty,
        onTapChapter: (VideoChapter chapter) {
          _pokeControlsVisible();
          _recordVideoChapterJumpDeparture(chapter.index);
          unawaited(controller.seekToChapter(chapter.index));
        },
      ),
    );
  }

  /// 打开章节面板（控制条章节按钮 / 快捷键共用）。
  void _showChapterPanel(
    VideoPlayerController _, {
    VideoControlSlot? sourceSlot,
  }) {
    // 竖屏学习版式：章节是下半屏的一个页签（拍板台 P9AS-fvjJh）。
    if (_routeToPortraitPane(VideoPortraitTab.chapters)) return;
    _showVideoSidePanel(_VideoSidePanelKind.chapters, sourceSlot: sourceSlot);
  }
}
