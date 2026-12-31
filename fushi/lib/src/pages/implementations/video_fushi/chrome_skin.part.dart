part of '../video_fushi_page.dart';

/// 桌面控制条主题里进度条一族的外观（[_VideoChromeSkin.desktopSeekBar]）。
/// [margin] / [display] 是 fork 独立进度条的位置与有无：Apple 桌面把进度条收进
/// 底部单行条（[_VideoAppleChrome._appleInlineSeekLaneContent]），fork 那条不画。
typedef _VideoDesktopSeekBarLook = ({
  double radius,
  double height,
  double hoverHeight,
  double thumbSize,
  Color color,
  Color hoverColor,
  Color bufferColor,
  VideoSeekBarTrackBuilder? trackBuilder,
  EdgeInsets margin,
  bool display,
});

/// 移动控制条主题里进度条一族的外观（[_VideoChromeSkin.mobileSeekBar]）。
typedef _VideoMobileSeekBarLook = ({
  double radius,
  double? activeHeight,
  Color color,
  Color bufferColor,
  VideoSeekBarTrackBuilder? trackBuilder,
});

/// 视频播放器 chrome 在两套设计系统下的取值与行为（页面级样式契约，
/// [fushiStyleBySkin] 只建其中一套，取自页面 State 的 context，见
/// [_VideoFushiPageState._chromeSkin]）。
///
/// - M3E（[_VideoM3eChromeSkin]，含墨水屏）：浮动工具栏——每簇一枚悬浮胶囊，宿主画
///   进度条轨道（[VideoM3eSeekTrack]），强调色只上主操作与进度。
/// - Apple（[_VideoAppleChromeSkin]，iOS / macOS 26）：方案 C「分层」——玻璃圆钮 /
///   玻璃胶囊 + SF 字形，白字，fork 原生细轨（[_VideoAppleChrome]）。
///
/// 两套之间的每一处差异都在这里各写一次；页面与各 part 只问契约要取值 / 控件，
/// 不再按设计系统分支。值随界面缩放的部分以 ×1.0 基线给出，乘缩放留在页面的几何
/// getter 里（与字幕避让同一口径）。
sealed class _VideoChromeSkin implements FushiSkinStyle {
  const _VideoChromeSkin();

  static _VideoChromeSkin of(BuildContext context) =>
      fushiStyleBySkin<_VideoChromeSkin>(
        context,
        material: () => const _VideoM3eChromeSkin(),
        apple: () => const _VideoAppleChromeSkin(),
      );

  // ── 几何基线（界面缩放 ×1.0）──────────────────────────────────────────

  /// 按钮条触摸高度基线。
  double buttonBarHeightBase(_VideoFushiPageState s);

  /// 顶 / 底栏控制图标尺寸基线。
  double get controlIconSizeBase;

  /// 播放 / 暂停键尺寸基线。
  double get playPauseIconSizeBase;

  /// 进度条拖动滑块尺寸基线（移动端）。
  double get seekBarThumbSizeBase;

  /// 进度条轨道高度基线（移动端；Apple 桌面也用它）。
  double get seekBarTrackHeightBase;

  /// 浮动底栏胶囊整体抬离播放区底边的目标量（见
  /// [_VideoFushiPageState._floatingChromeBottomLift]）。
  double get floatingBottomInset;

  /// 桌面底栏按钮行左右内缩。
  double get desktopBottomBarSideInset;

  /// 移动端底栏按钮行左右内缩。
  double get mobileBottomBarSideInset;

  /// 桌面顶栏外边距（上沿另加沉浸标题栏让位，见控制条主题）。
  EdgeInsets get desktopTopBarMargin;

  /// 桌面进度条细轨中线高出按钮行上沿的量（已乘缩放）。
  double desktopTrackRaise(_VideoFushiPageState s);

  /// 进度条左右内缩（章节刻度 / 缩略图预览层与它同源）。
  double seekBarSideInset(_VideoFushiPageState s);

  /// 进度条可见轨道中线离控制条区域底边的高度（BUG-3062）。
  double seekTrackCenter(_VideoFushiPageState s);

  /// 控件显示时画面最下方暗角的高度；0 = 不画。
  double bottomScrimHeight(_VideoFushiPageState s);

  /// fork 独立进度条在字幕避让里占的量：[extent] 是它照常该占的量；进度条不由
  /// fork 单独画（Apple 桌面收进底部条）时为 0。
  double standaloneSeekBarExtent(_VideoFushiPageState s, double extent);

  /// 叠在 fork 独立进度条几何上的浮层（章节刻度、缩略图预览）：进度条不由 fork
  /// 单独画时这些浮层由行内进度条道自己画，这里给零尺寸盒。
  Widget onStandaloneSeekBar(_VideoFushiPageState s, Widget Function() overlay);

  // ── 字形 ─────────────────────────────────────────────────────────────

  /// 溢出菜单「⋯」：M3E 竖排 ⋮（M3 顶栏 / 底栏惯例）；Apple 横排。
  IconData get overflowIcon;

  /// 跳上一句 / 下一句。
  IconData get previousCueIcon;
  IconData get nextCueIcon;

  // ── 颜色与字样 ────────────────────────────────────────────────────────

  /// chrome 强调色（进度已播段 / 滑块）。
  Color chromeAccent(ColorScheme cs);

  /// chrome 按钮字形 / 标注前景（悬浮胶囊里的按钮）。
  Color buttonForeground(BuildContext context);

  /// 音量 / 倍速浮层的配色。
  ColorScheme popoverColorScheme(BuildContext context, ColorScheme cs);

  /// 音量 / 倍速浮层的底色；null = 浮层自己的底（Apple 玻璃 / 墨水屏实底）。
  Color? popoverSurface(BuildContext context);

  /// OSD（音量 / 亮度 / 通知卡、横滑提示、制卡角标、小窗圆钮）的底色与前景。
  Color osdSurface(BuildContext context, ColorScheme cs);
  Color osdForeground(BuildContext context, ColorScheme cs);

  /// 横滑 seek 居中提示的文字色。
  Color seekHudForeground(BuildContext context, ColorScheme cs);

  /// 小窗顶部暗化渐变的起始色。
  Color get miniWindowTopScrim;

  /// 顶栏标题样式（网页档广告遮罩的提示字也用它）。
  TextStyle titleStyle(_VideoFushiPageState s);

  /// 锁定按钮的圆底与字形色。
  ({Color fill, Color glyph}) lockButtonColors(ColorScheme cs);

  // ── 控件 ─────────────────────────────────────────────────────────────

  /// 控制条上的一枚图标钮（顶栏 / 底栏 / 侧栏共用的唯一出口）。
  Widget iconButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required VoidCallback onPressed,
    required bool desktop,
    required bool tonal,
    required bool selected,
    required VideoM3eButtonTone tone,
    required double? glyphSize,
  });

  /// 状态型按钮的 tonal 强调档。
  VideoM3eButtonTone itemTone(_VideoFushiPageState s, VideoControlItem item);

  /// 底栏播放 / 暂停键。
  Widget playPauseButton(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required bool desktop,
    required VideoControlSlot slot,
  });

  /// 倍速键：[plain] 是普通图标钮。
  Widget speedButton(
    _VideoFushiPageState s, {
    required VoidCallback onPressed,
    required Widget Function() plain,
  });

  /// 短 / 长步进 seek 键的视觉体。
  Widget seekStepButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String label,
    required String tooltip,
    required bool forward,
    required num seconds,
    required Color color,
    required VoidCallback onTap,
  });

  /// 逐帧键的按钮壳（字形由调用方给）。
  Widget frameStepShell(
    _VideoFushiPageState s, {
    required VoidCallback onTap,
    required Widget child,
  });

  /// 浮在画面上的单钮 / 按钮组背后的那一层（Apple 玻璃；M3E 无底）。
  Widget glassSurface({
    EdgeInsets padding = EdgeInsets.zero,
    required Widget child,
  });

  /// 侧浮条（左 / 右 rail）在 [slot] 上画的按钮。
  List<VideoControlItem> railItems(
    _VideoFushiPageState s,
    VideoControlSlot slot,
  );

  /// 屏幕左 / 右浮动侧栏里的一枚图标钮。
  ///
  /// - M3E：低调的 46% 中性半透明暗圆底 + 固定纯白字形（无投影、无彩色选中块、
  ///   保留 M3E 按压动效与 40dp 统一缩放；墨水屏纯黑 + 白描边）；
  /// - Apple（Cupertino）：透明液态玻璃圆钮（[VideoGlassSurface]）+ 白字形。
  Widget sideRailButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  });

  /// 控制条背后的顶 / 底暗化层。
  Widget chromeBackdrop(_VideoFushiPageState s);

  /// 原盘菜单的独立顶栏外壳。
  Widget discMenuChrome(_VideoFushiPageState s, {required Widget child});

  /// 网页档顶栏常驻的档位标识。
  Widget webModeChip(
    _VideoFushiPageState s, {
    required WebVideoHosting hosting,
    required String tooltip,
    required VoidCallback onPressed,
  });

  /// 小窗右上角的退出钮。
  Widget miniWindowIconButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  });

  /// 小窗居中三键。
  Widget miniWindowRoundButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required ColorScheme colorScheme,
    required VoidCallback onPressed,
    required bool primary,
  });

  /// 一条不带自定配色的 OSD 通知卡。
  Widget osdCard(_VideoFushiPageState s, _VideoOsdMessage osd);

  /// 画面上方带说明与按钮的提示条 / 横幅的面。[elevation] / [clipBehavior] 只对 M3E
  /// 的 [Material] 有意义。
  Widget noticePanel({
    required Color color,
    required BorderRadius radius,
    double elevation = 0,
    Clip clipBehavior = Clip.none,
    required Widget child,
  });

  /// 横滑 seek 的居中提示外框。
  Widget seekHud(_VideoFushiPageState s, ColorScheme cs, Widget labels);

  /// 画面双击快进 / 快退后的提示。
  void doubleTapFeedback(
    _VideoFushiPageState s, {
    required bool forward,
    required String label,
    required Offset origin,
  });

  // ── media_kit 控制条主题 ───────────────────────────────────────────────

  /// 控制条显隐的淡入淡出；null = fork 原样的整层 Opacity。
  VideoControlsFadeBuilder? get controlsFade;

  /// 桌面主题的进度条一族；[defaults] 是 fork 构造器默认值。
  _VideoDesktopSeekBarLook desktopSeekBar(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required _VideoDesktopSeekBarLook defaults,
  });

  /// 移动主题的进度条一族；[defaults] 是 fork 构造器默认值。
  _VideoMobileSeekBarLook mobileSeekBar(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required double density,
    required _VideoMobileSeekBarLook defaults,
  });

  /// 顶栏 / 底栏按钮行。
  List<Widget> topButtonBar(
    _VideoFushiPageState s,
    VideoPlayerController controller,
    VideoControlLayout layout, {
    required bool desktop,
  });
  List<Widget> bottomButtonBar(
    _VideoFushiPageState s,
    VideoPlayerController controller,
    VideoControlLayout layout, {
    required bool desktop,
  });

  /// 画面中央控制行。
  List<Widget> centerControls(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required bool desktop,
  });
}

/// MD3 Expressive 播放器 chrome（Apple 设计系统之外的一切，含墨水屏）。
final class _VideoM3eChromeSkin extends _VideoChromeSkin {
  const _VideoM3eChromeSkin();

  /// 2026-10-06 遮挡最小化重做：40 按钮 + 上下各 4 = 48。
  @override
  double buttonBarHeightBase(_VideoFushiPageState s) =>
      _VideoFushiPageState._videoM3eButtonBarHeightBase;

  @override
  double get controlIconSizeBase =>
      _VideoFushiPageState._videoControlIconSizeBase;

  @override
  double get playPauseIconSizeBase =>
      _VideoFushiPageState._videoPlayPauseIconSizeBase;

  @override
  double get seekBarThumbSizeBase =>
      _VideoFushiPageState._videoSeekBarThumbSizeBase;

  @override
  double get seekBarTrackHeightBase =>
      _VideoFushiPageState._videoSeekBarTrackHeightBase;

  /// 浮动工具栏离播放区底边的距离（与阅读器 / 漫画的共享浮动工具栏同一窗口边距）。
  @override
  double get floatingBottomInset =>
      _VideoFushiPageState._videoM3eFloatingEdgeInset;

  @override
  double get desktopBottomBarSideInset =>
      _VideoFushiPageState._videoM3eFloatingSideInset;

  @override
  double get mobileBottomBarSideInset =>
      _VideoFushiPageState._videoM3eFloatingSideInset;

  /// 顶栏胶囊离播放区上沿留一点呼吸（左右沿用 fork 默认 16）。
  @override
  EdgeInsets get desktopTopBarMargin => const EdgeInsets.fromLTRB(16, 8, 16, 0);

  /// 细轨被抬到底栏小胶囊上方（只在桌面）。
  @override
  double desktopTrackRaise(_VideoFushiPageState s) => s._isDesktopVideoControls
      ? 10 * s._videoUiScale * s._controlsDensityScale
      : 0;

  /// 轨道比底栏胶囊外缘再内缩一个探出量，与胶囊里第一个 / 最后一个按钮大致对齐。
  @override
  double seekBarSideInset(_VideoFushiPageState s) =>
      _VideoFushiPageState._videoM3eFloatingSideInset +
      s._videoM3eSeekLaneOverhang;

  /// 轨道由宿主 [VideoM3eSeekTrack] 画，中线走它自己用的
  /// [videoM3eSeekTrackCenterFromBottom]（移动端底对齐 = 底缘之上 10×缩放，桌面抬到
  /// 底栏小胶囊上方）。
  @override
  double seekTrackCenter(_VideoFushiPageState s) {
    final double d = s._controlsDensityScale;
    return s._videoSeekBarContainerBottom +
        videoM3eSeekTrackCenterFromBottom(
          containerHeight: s._activeSeekBarContainerHeight * d,
          scale: s._videoUiScale * d,
          alignment: Alignment.bottomCenter,
          trackBottomInset: s._isDesktopVideoControls
              ? s._videoM3eDesktopTrackBottomInset
              : null,
        );
  }

  @override
  double bottomScrimHeight(_VideoFushiPageState s) =>
      s._bottomScrimHeightOverTrack();

  @override
  double standaloneSeekBarExtent(_VideoFushiPageState s, double extent) =>
      extent;

  @override
  Widget onStandaloneSeekBar(
    _VideoFushiPageState s,
    Widget Function() overlay,
  ) => overlay();

  @override
  IconData get overflowIcon => FushiIcons.more;

  @override
  IconData get previousCueIcon => FushiIcons.doubleChevronLeft;

  @override
  IconData get nextCueIcon => FushiIcons.doubleChevronRight;

  /// 恒亮 tone 的 primary（[videoChromeAccentColor]）。
  @override
  Color chromeAccent(ColorScheme cs) => videoChromeAccentColor(cs);

  /// 胶囊前景（[videoM3eChromeForegroundOf]：深色近白、日间近黑、墨水屏白，跟随
  /// app 的日间 / 深色模式，2026-10-14）。
  @override
  Color buttonForeground(BuildContext context) =>
      videoM3eChromeForegroundOf(context);

  /// 非墨水屏取无色相中性方案（[videoM3eNeutralChromeScheme]，与悬浮胶囊同一表面）。
  @override
  ColorScheme popoverColorScheme(BuildContext context, ColorScheme cs) =>
      isEinkTheme(context) ? cs : videoM3eNeutralChromeScheme(cs);

  /// 按**页面**主题（不是浮层内换过的中性方案）取，与悬浮胶囊同一种
  /// （[videoM3eFloatingColor]）；墨水屏不用。
  @override
  Color? popoverSurface(BuildContext context) => isEinkTheme(context)
      ? null
      : videoM3eFloatingColor(Theme.of(context).colorScheme);

  /// 与悬浮胶囊同一枚与 app 同亮度的表面（[videoM3eFloatingColor]）——此前取
  /// inverseSurface，日间模式下是深色、深色模式下反而是浅色，和旁边的胶囊 / 面板
  /// 正好反着来（2026-10-14 用户：播放器不吃日间 / 深色模式）。墨水屏保持
  /// inverseSurface 自配对。
  @override
  Color osdSurface(BuildContext context, ColorScheme cs) => isEinkTheme(context)
      ? cs.inverseSurface.withValues(alpha: 0.82)
      : videoM3eFloatingColor(cs);

  @override
  Color osdForeground(BuildContext context, ColorScheme cs) =>
      isEinkTheme(context) ? cs.onInverseSurface : videoM3eForeground(cs);

  @override
  Color seekHudForeground(BuildContext context, ColorScheme cs) =>
      osdForeground(context, cs);

  @override
  Color get miniWindowTopScrim => const Color(0x73000000);

  /// 标题在顶栏胶囊里，前景跟胶囊走（日间近黑、深色近白）。
  @override
  TextStyle titleStyle(_VideoFushiPageState s) => TextStyle(
    color: videoM3eChromeForegroundOf(s.context),
    fontSize: s._videoControlTitleFontSize,
  );

  /// 锁按钮带自有 surface 圆底（非裸压 scrim），底色 / 图标按主题自配对；alpha
  /// 收敛进两档制的半透明档（UI 巡检 PR-4）。
  @override
  ({Color fill, Color glyph}) lockButtonColors(ColorScheme cs) => (
    fill: cs.surface.withValues(alpha: kVideoOverlayTranslucentAlpha),
    glyph: cs.primary,
  );

  /// [VideoM3eIconButton]——24dp 级字形、圆形命中区、按下弹簧形变，[tonal] 时常驻
  /// tonal 圆底（顶栏按钮组）。
  @override
  Widget iconButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required VoidCallback onPressed,
    required bool desktop,
    required bool tonal,
    required bool selected,
    required VideoM3eButtonTone tone,
    required double? glyphSize,
  }) {
    final double extent = s._m3eButtonExtent;
    return VideoM3eIconButton(
      icon: FushiIcon(icon),
      onPressed: onPressed,
      extent: extent,
      iconSize: extent * 0.54,
      tonal: tonal,
      selected: selected,
      tone: tone,
    );
  }

  @override
  VideoM3eButtonTone itemTone(_VideoFushiPageState s, VideoControlItem item) =>
      s._m3eControlItemTone(item);

  @override
  Widget playPauseButton(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required bool desktop,
    required VideoControlSlot slot,
  }) => s._m3ePlayPauseButton(controller, slot: slot);

  /// 倍速≠1.0 时直接显示数值 tonal 胶囊。
  @override
  Widget frameStepShell(
    _VideoFushiPageState s, {
    required VoidCallback onTap,
    required Widget child,
  }) => InkWell(
    onTap: onTap,
    customBorder: const CircleBorder(),
    child: Padding(padding: EdgeInsets.all(4 * s._videoUiScale), child: child),
  );

  @override
  Widget speedButton(
    _VideoFushiPageState s, {
    required VoidCallback onPressed,
    required Widget Function() plain,
  }) => (s._playbackSpeed - 1.0).abs() > 0.001
      ? s._m3eSpeedValueButton(onPressed: onPressed)
      : plain();

  @override
  Widget seekStepButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String label,
    required String tooltip,
    required bool forward,
    required num seconds,
    required Color color,
    required VoidCallback onTap,
  }) => s._m3eSeekStepLabel(
    icon: icon,
    label: label,
    tooltip: tooltip,
    color: color,
    onTap: onTap,
  );

  @override
  Widget noticePanel({
    required Color color,
    required BorderRadius radius,
    double elevation = 0,
    Clip clipBehavior = Clip.none,
    required Widget child,
  }) => Material(
    color: color,
    borderRadius: radius,
    elevation: elevation,
    clipBehavior: clipBehavior,
    child: child,
  );

  /// 玻璃层为空（零尺寸盒），只留控件本身。
  @override
  Widget glassSurface({
    EdgeInsets padding = EdgeInsets.zero,
    required Widget child,
  }) => VideoGlassSurface(enabled: false, padding: padding, child: child);

  @override
  List<VideoControlItem> railItems(
    _VideoFushiPageState s,
    VideoControlSlot slot,
  ) => s._slotChipItems(slot);

  /// M3E 侧栏单钮：46% 半透明暗圆底 + 纯白字形，深色画面几乎隐身、白色画面可辨，
  /// 保持低调不切彩色选中态；尺寸与顶 / 底栏 M3E 按钮同源（[_m3eButtonExtent]）。
  @override
  Widget sideRailButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    final double extent = s._m3eButtonExtent;
    return FushiTooltip(
      message: tooltip,
      child: VideoM3eIconButton(
        icon: FushiIcon(icon),
        onPressed: onPressed,
        extent: extent,
        iconSize: extent * 0.54,
        foreground: videoChromeNeutralForeground,
        background: videoM3eSideRailBackdropColor(s.context),
      ),
    );
  }

  /// 零尺寸盒（M3E 的暗角是 [VideoM3eBottomScrim] 那一层）。
  @override
  Widget chromeBackdrop(_VideoFushiPageState s) =>
      s._videoChromeBackdrop(dimmed: false);

  /// 弹簧滑入。
  @override
  Widget discMenuChrome(_VideoFushiPageState s, {required Widget child}) =>
      s._discMenuChromeShell(slide: true, child: child);

  /// 实心 tonal 底。
  @override
  Widget webModeChip(
    _VideoFushiPageState s, {
    required WebVideoHosting hosting,
    required String tooltip,
    required VoidCallback onPressed,
  }) => WebVideoModeChip(
    hosting: hosting,
    scale: s._videoUiScale,
    filled: true,
    tooltip: tooltip,
    onPressed: onPressed,
  );

  @override
  Widget miniWindowIconButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) => FushiIconButtonControl(
    icon: FushiIcon(icon),
    iconSize: 18 * s._videoUiScale,
    color: videoChromeNeutralForeground,
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.all(4 * s._videoUiScale),
    constraints: const BoxConstraints(),
  );

  @override
  Widget miniWindowRoundButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required ColorScheme colorScheme,
    required VoidCallback onPressed,
    required bool primary,
  }) {
    final double size = (primary ? 56 : 40) * s._videoUiScale;
    final BuildContext context = s.context;
    return FushiTooltip(
      message: tooltip,
      child: Material(
        color: osdSurface(context, colorScheme),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            width: size,
            height: size,
            child: FushiIcon(
              icon,
              size: size * 0.5,
              // 与圆底 [osdSurface] 自配对（随 app 日间 / 深色模式）。
              color: osdForeground(context, colorScheme),
            ),
          ),
        ),
      ),
    );
  }

  /// 与底部 [FushiToast] 同一副 M3E 通知胶囊（全胶囊 + 语义图标色块），表面换成
  /// 播放器浮层色，和顶栏 / 底栏胶囊同一族。
  @override
  Widget osdCard(_VideoFushiPageState s, _VideoOsdMessage osd) =>
      s._osdCapsuleCard(osd);

  @override
  Widget seekHud(_VideoFushiPageState s, ColorScheme cs, Widget labels) {
    final double scale = s._videoUiScale;
    return Container(
      alignment: Alignment.center,
      padding: EdgeInsets.symmetric(
        horizontal: 20 * scale,
        vertical: 12 * scale,
      ),
      decoration: BoxDecoration(
        color: osdSurface(s.context, cs),
        borderRadius: BorderRadius.circular(12),
      ),
      child: labels,
    );
  }

  /// 被点那一侧的涟漪（[VideoM3eDoubleTapRipple]），取代 OSD 文字条。
  @override
  void doubleTapFeedback(
    _VideoFushiPageState s, {
    required bool forward,
    required String label,
    required Offset origin,
  }) {
    s._doubleTapRipple.value = VideoM3eRippleEvent(
      forward: forward,
      label: label,
      origin: origin,
      serial: (s._doubleTapRipple.value?.serial ?? 0) + 1,
    );
  }

  /// fork 原样的整层 Opacity。
  @override
  VideoControlsFadeBuilder? get controlsFade => null;

  /// 一律回填 fork 构造器默认值（与「不传」逐像素等价），轨道交给宿主画（波浪
  /// 已播段 / 竖条手柄 / 时间气泡 / 字幕密度刻度，[VideoM3eSeekTrack]）；手势、seek
  /// 落点与回调仍归 fork。轨道内缩到浮动底栏胶囊外缘。
  @override
  _VideoDesktopSeekBarLook desktopSeekBar(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required _VideoDesktopSeekBarLook defaults,
  }) => (
    radius: defaults.radius,
    height: defaults.height,
    hoverHeight: defaults.hoverHeight,
    thumbSize: defaults.thumbSize,
    color: defaults.color,
    hoverColor: defaults.hoverColor,
    bufferColor: defaults.bufferColor,
    trackBuilder: (BuildContext _, VideoSeekBarVisual visual) =>
        s._m3eSeekTrack(controller, visual),
    margin: EdgeInsets.symmetric(horizontal: s._videoSeekBarSideInset),
    display: defaults.display,
  );

  @override
  _VideoMobileSeekBarLook mobileSeekBar(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required double density,
    required _VideoMobileSeekBarLook defaults,
  }) => (
    radius: defaults.radius,
    activeHeight: defaults.activeHeight,
    color: defaults.color,
    bufferColor: defaults.bufferColor,
    trackBuilder: (BuildContext _, VideoSeekBarVisual visual) =>
        s._m3eSeekTrack(controller, visual),
  );

  @override
  List<Widget> topButtonBar(
    _VideoFushiPageState s,
    VideoPlayerController controller,
    VideoControlLayout layout, {
    required bool desktop,
  }) => s._m3eTopButtonBar(controller, layout, desktop: desktop);

  @override
  List<Widget> bottomButtonBar(
    _VideoFushiPageState s,
    VideoPlayerController controller,
    VideoControlLayout layout, {
    required bool desktop,
  }) => s._m3eBottomButtonBar(controller, desktop: desktop);

  @override
  List<Widget> centerControls(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required bool desktop,
  }) => s._m3eCenterControlsBar(controller, desktop: desktop);
}

/// Apple（iOS / macOS 26）播放器 chrome：方案 C「分层」（[_VideoAppleChrome]）。
final class _VideoAppleChromeSkin extends _VideoChromeSkin {
  const _VideoAppleChromeSkin();

  @override
  double buttonBarHeightBase(_VideoFushiPageState s) =>
      s._isDesktopVideoControls
      ? _VideoFushiPageState._videoAppleDesktopBarHeightBase
      : _VideoFushiPageState._videoButtonBarHeightBase;

  /// SF Symbols 在 AVKit 控件条里的字形尺寸（24，玻璃胶囊里 32 的 Material 字形
  /// 显得笨重）；按钮命中区仍是 IconButton 的 字形 + 16。
  @override
  double get controlIconSizeBase =>
      _VideoFushiPageState._videoAppleControlIconSizeBase;

  /// 主播放键比其余按钮大一档（32 vs 24），与 AVKit 底栏同一层级关系。
  @override
  double get playPauseIconSizeBase =>
      _VideoFushiPageState._videoApplePlayPauseIconSizeBase;

  /// 没有滑块（iOS 26 的 scrubber 靠按住时加粗轨道反馈）。
  @override
  double get seekBarThumbSizeBase => 0;

  /// iOS 26 的 4pt 细轨。
  @override
  double get seekBarTrackHeightBase =>
      _VideoFushiPageState._videoAppleSeekBarTrackHeightBase;

  /// 胶囊离底 [kVideoAppleChromeEdgeInset]，按钮行下沿再高出胶囊下沿
  /// [kVideoAppleCapsuleBottomPadding]。
  @override
  double get floatingBottomInset =>
      kVideoAppleChromeEdgeInset + kVideoAppleCapsuleBottomPadding;

  /// 单行玻璃条外缘离播放区左右 [kVideoAppleChromeEdgeInset]。
  @override
  double get desktopBottomBarSideInset => kVideoAppleChromeEdgeInset;

  /// 胶囊外边距 + 8。
  @override
  double get mobileBottomBarSideInset =>
      _VideoFushiPageState._videoAppleButtonBarSideInset;

  @override
  EdgeInsets get desktopTopBarMargin =>
      const MaterialDesktopVideoControlsThemeData().topButtonBarMargin;

  @override
  double desktopTrackRaise(_VideoFushiPageState s) => 0;

  /// 胶囊外边距 + 胶囊内边距，轨道落在玻璃胶囊里面；触屏进度条一行两端是时间，
  /// 轨道再让出时间标签的宽。桌面进度条在底部条行内，不读本值。
  @override
  double seekBarSideInset(_VideoFushiPageState s) =>
      _VideoFushiPageState._videoAppleButtonBarSideInset +
      (s._isDesktopVideoControls ? 0 : s._appleTouchTimeLabelReserve);

  /// fork 原生轨道——移动端贴容器底缘（中线 = 轨道半高），桌面在容器竖直正中；
  /// 桌面进度条在底部条里时，轨道中线 = 按钮行竖直正中。
  @override
  double seekTrackCenter(_VideoFushiPageState s) {
    final double d = s._controlsDensityScale;
    if (s._appleInlineSeekLane) {
      return s._floatingChromeBottomLift +
          (_VideoFushiPageState._videoAppleCapsuleHeightBase +
                  _VideoFushiPageState._videoAppleBarGapBase +
                  _VideoFushiPageState._videoAppleSeekLaneHeightBase / 2) *
              s._videoUiScale *
              d;
    }
    final double inContainer = s._isDesktopVideoControls
        ? _VideoFushiPageState._videoDesktopSeekBarContainerHeight * d / 2
        : s._videoSeekBarTrackHeight * d / 2;
    return s._videoSeekBarContainerBottom + inContainer;
  }

  /// 不画（暗化由 [VideoAppleChromeBackdrop] 负责）。
  @override
  double bottomScrimHeight(_VideoFushiPageState s) => 0;

  /// 桌面进度条在底部条里，热区不高出按钮行，只让按钮行。
  @override
  double standaloneSeekBarExtent(_VideoFushiPageState s, double extent) =>
      s._appleInlineSeekLane ? 0 : extent;

  /// 桌面刻度 / 缩略图画在底部条行内的进度条道里
  /// （[_VideoAppleChrome._appleInlineSeekLaneContent]）。
  @override
  Widget onStandaloneSeekBar(
    _VideoFushiPageState s,
    Widget Function() overlay,
  ) => s._appleInlineSeekLane ? const SizedBox.shrink() : overlay();

  @override
  IconData get overflowIcon => FushiIcons.moreHoriz;

  @override
  IconData get previousCueIcon => FushiIcons.filled(FushiIcons.skipPrevious);

  @override
  IconData get nextCueIcon => FushiIcons.filled(FushiIcons.skipNext);

  /// AVKit：按钮字形、已播放进度、时间都是白色 label，强调色不上播放器 chrome。
  @override
  Color chromeAccent(ColorScheme cs) => videoChromeNeutralForeground;

  /// 玻璃 + 白字。
  @override
  Color buttonForeground(BuildContext context) => videoChromeNeutralForeground;

  @override
  ColorScheme popoverColorScheme(BuildContext context, ColorScheme cs) => cs;

  @override
  Color? popoverSurface(BuildContext context) => null;

  /// inverseSurface 自配对。
  @override
  Color osdSurface(BuildContext context, ColorScheme cs) =>
      cs.inverseSurface.withValues(alpha: 0.82);

  @override
  Color osdForeground(BuildContext context, ColorScheme cs) =>
      cs.onInverseSurface;

  /// 玻璃 HUD 上的白字。
  @override
  Color seekHudForeground(BuildContext context, ColorScheme cs) =>
      videoChromeNeutralForeground;

  @override
  Color get miniWindowTopScrim => const Color(0x33000000);

  /// iOS 26 播放器标题是 15pt semibold 白字（headline 档），比 MD3 的 16 常规字重
  /// 更紧凑、更有层级。
  @override
  TextStyle titleStyle(_VideoFushiPageState s) => TextStyle(
    color: _VideoFushiPageState._videoChromeNeutralFg,
    fontSize: 15 * s._videoUiScale,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
    // 标题不在玻璃上、画面也不压暗：紧描一圈 + 外晕，白画面里才读得清。
    shadows: const <Shadow>[
      Shadow(color: Color(0xCC000000), blurRadius: 2),
      Shadow(color: Color(0xB3000000), blurRadius: 8),
    ],
  );

  /// 透明液态玻璃圆钮 + 白色字形（玻璃垫在背后，圆底换成透明只留裁切）。
  @override
  ({Color fill, Color glyph}) lockButtonColors(ColorScheme cs) =>
      (fill: Colors.transparent, glyph: videoChromeNeutralForeground);

  /// [CupertinoButton] + SF 字形。
  @override
  Widget iconButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required VoidCallback onPressed,
    required bool desktop,
    required bool tonal,
    required bool selected,
    required VideoM3eButtonTone tone,
    required double? glyphSize,
  }) {
    final double size = glyphSize ?? s._videoControlIconSize;
    return VideoAppleBarButton(
      onPressed: onPressed,
      extent: s._appleButtonExtent(size, desktop: desktop),
      child: FushiIcon(icon, size: size),
    );
  }

  @override
  VideoM3eButtonTone itemTone(_VideoFushiPageState s, VideoControlItem item) =>
      VideoM3eButtonTone.neutral;

  @override
  Widget playPauseButton(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required bool desktop,
    required VideoControlSlot slot,
  }) => s._applePlayPauseButton(controller, desktop: desktop);

  @override
  Widget frameStepShell(
    _VideoFushiPageState s, {
    required VoidCallback onTap,
    required Widget child,
  }) => VideoAppleBarButton(
    onPressed: onTap,
    extent: s._appleButtonExtent(
      s._videoControlIconSize,
      desktop: s._isDesktopVideoControls,
    ),
    child: child,
  );

  @override
  Widget speedButton(
    _VideoFushiPageState s, {
    required VoidCallback onPressed,
    required Widget Function() plain,
  }) => plain();

  /// AVKit 的 ±N 秒键是带数字的 SF 字形（gobackward.10 / goforward.30 …），不另挂
  /// 文字标注。
  @override
  Widget seekStepButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String label,
    required String tooltip,
    required bool forward,
    required num seconds,
    required Color color,
    required VoidCallback onTap,
  }) => s._appleSeekStepGlyph(
    label: label,
    tooltip: tooltip,
    forward: forward,
    seconds: seconds,
    color: color,
    onTap: onTap,
  );

  /// 承载正文与按钮的悬浮面取厚材质玻璃（任何画面下正文都可读）；[color] 只取色相。
  @override
  Widget noticePanel({
    required Color color,
    required BorderRadius radius,
    double elevation = 0,
    Clip clipBehavior = Clip.none,
    required Widget child,
  }) => FushiAppleFloatingSurface(
    shape: RoundedRectangleBorder(borderRadius: radius),
    tint: color,
    thick: true,
    child: Material(
      type: MaterialType.transparency,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );

  /// 透明液态玻璃（iOS 26 悬浮控件），垫在按钮背后。
  @override
  Widget glassSurface({
    EdgeInsets padding = EdgeInsets.zero,
    required Widget child,
  }) => VideoGlassSurface(enabled: true, padding: padding, child: child);

  /// 被挪进底部条 / 右上胶囊的出厂项（字幕列表）不在侧栏重复画。
  @override
  List<VideoControlItem> railItems(
    _VideoFushiPageState s,
    VideoControlSlot slot,
  ) {
    final Set<VideoControlItem> moved = s
        ._appleChromePlan(s._controlLayout)
        .railsExclude;
    return <VideoControlItem>[
      for (final VideoControlItem item in s._slotChipItems(slot))
        if (!moved.contains(item)) item,
    ];
  }

  /// Cupertino 侧栏单钮：透明液态玻璃圆钮 + 固定白字形，保持现状不变。
  @override
  Widget sideRailButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) => VideoGlassSurface(
    enabled: true,
    child: FushiIconButtonControl(
      tooltip: tooltip,
      iconSize: s._videoControlIconSize,
      icon: FushiIcon(icon),
      color: videoChromeNeutralForeground,
      onPressed: onPressed,
    ),
  );

  /// 很淡的顶 / 底暗化（底部玻璃挂在控制条子树里）。
  @override
  Widget chromeBackdrop(_VideoFushiPageState s) =>
      s._videoChromeBackdrop(dimmed: true);

  /// 只淡入淡出，不滑。
  @override
  Widget discMenuChrome(_VideoFushiPageState s, {required Widget child}) =>
      s._discMenuChromeShell(slide: false, child: child);

  /// 不画底色：作为普通条目放进右上玻璃胶囊最前面，由胶囊供底。
  @override
  Widget webModeChip(
    _VideoFushiPageState s, {
    required WebVideoHosting hosting,
    required String tooltip,
    required VoidCallback onPressed,
  }) => WebVideoModeChip(
    hosting: hosting,
    scale: s._videoUiScale,
    filled: false,
    tooltip: tooltip,
    onPressed: onPressed,
  );

  /// 一枚小号玻璃圆钮（与居中三键同材质）。
  @override
  Widget miniWindowIconButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) => Padding(
    padding: EdgeInsets.all(2 * s._videoUiScale),
    child: VideoGlassCircleButton(
      icon: icon,
      tooltip: tooltip,
      onPressed: onPressed,
      size: 28 * s._videoUiScale,
      iconSize: 14 * s._videoUiScale,
    ),
  );

  /// 系统画中画 / AVKit 居中三键——无填充色的透明液态玻璃圆钮，SF 实心字形，主
  /// 播放键更大。
  @override
  Widget miniWindowRoundButton(
    _VideoFushiPageState s, {
    required IconData icon,
    required String tooltip,
    required ColorScheme colorScheme,
    required VoidCallback onPressed,
    required bool primary,
  }) {
    final double size = (primary ? 56 : 40) * s._videoUiScale;
    return VideoGlassCircleButton(
      icon: icon,
      tooltip: tooltip,
      onPressed: onPressed,
      size: size,
      iconSize: size * (primary ? 0.42 : 0.4),
    );
  }

  /// 一枚深色液态玻璃胶囊（iOS 26 系统 HUD），白字；语义色只上在图标上。
  @override
  Widget osdCard(_VideoFushiPageState s, _VideoOsdMessage osd) =>
      s._osdGlassHudCard(osd);

  @override
  Widget seekHud(_VideoFushiPageState s, ColorScheme cs, Widget labels) {
    final double scale = s._videoUiScale;
    return VideoGlassHud(
      radius: 22 * scale,
      padding: EdgeInsets.symmetric(
        horizontal: 22 * scale,
        vertical: 12 * scale,
      ),
      child: labels,
    );
  }

  /// 保持 OSD 文字条。
  @override
  void doubleTapFeedback(
    _VideoFushiPageState s, {
    required bool forward,
    required String label,
    required Offset origin,
  }) {
    s._showOsd(
      label,
      icon: forward
          ? FushiIcons.filled(FushiIcons.fastForward)
          : FushiIcons.filled(FushiIcons.fastRewind),
    );
  }

  /// 控制条里有液态玻璃，整层 Opacity 会让玻璃采不到画面、淡出时剩灰色空胶囊
  /// （用户 2026-11-24「视频也是，会闪」）：显隐交给 [fushiChromeFade]——玻璃走
  /// 着色器 visibility，非玻璃控件各自 [FushiGlassPresenceFade]。
  @override
  VideoControlsFadeBuilder? get controlsFade => fushiChromeFade;

  /// AVKit 的圆头细轨（4，悬停 / 拖动加粗到 10，无滑块），已播放白、缓冲浅白、
  /// 未播灰；行内进度条时 fork 那条不画。
  @override
  _VideoDesktopSeekBarLook desktopSeekBar(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required _VideoDesktopSeekBarLook defaults,
  }) {
    final bool inline = s._appleInlineSeekLane;
    return (
      radius: 999,
      height: s._videoSeekBarTrackHeight,
      hoverHeight:
          _VideoFushiPageState._videoAppleSeekBarActiveHeightBase *
          s._videoUiScale,
      thumbSize: 0,
      color: const Color(0x40FFFFFF),
      hoverColor: const Color(0x1FFFFFFF),
      bufferColor: const Color(0x26FFFFFF),
      trackBuilder: null,
      margin: inline
          ? EdgeInsets.zero
          : EdgeInsets.symmetric(horizontal: s._videoSeekBarSideInset),
      display: defaults.display && !inline,
    );
  }

  @override
  _VideoMobileSeekBarLook mobileSeekBar(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required double density,
    required _VideoMobileSeekBarLook defaults,
  }) => (
    radius: 999,
    activeHeight:
        _VideoFushiPageState._videoAppleSeekBarActiveHeightBase *
        s._videoUiScale *
        density,
    color: const Color(0x40FFFFFF),
    bufferColor: const Color(0x26FFFFFF),
    trackBuilder: null,
  );

  @override
  List<Widget> topButtonBar(
    _VideoFushiPageState s,
    VideoPlayerController controller,
    VideoControlLayout layout, {
    required bool desktop,
  }) => s._appleTopButtonBar(controller, layout, desktop: desktop);

  @override
  List<Widget> bottomButtonBar(
    _VideoFushiPageState s,
    VideoPlayerController controller,
    VideoControlLayout layout, {
    required bool desktop,
  }) => s._appleBottomButtonBar(controller, layout, desktop: desktop);

  /// 画面中央任何时候都不放控件。
  @override
  List<Widget> centerControls(
    _VideoFushiPageState s,
    VideoPlayerController controller, {
    required bool desktop,
  }) => const <Widget>[];
}
