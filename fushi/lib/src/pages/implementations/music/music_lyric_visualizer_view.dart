/// 歌词页的「全屏歌词动画」宿主（folia `VisualizerRenderer` + `VisualizerShell`）：在歌词页
/// 背景之上画选中的样式、共享字幕和悬停工具条；Esc 退出回原布局。群唱里点字查词、点头像
/// 看大图，点别处唤出工具条。另含动画设置面板（music_visualizer_panel.dart）用的「样式」
/// 「调整」两页与通用参数面板。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource;
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/diagnostics/video_frame_timing_probe.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart'
    show BookMood;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_registry.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_subtitle.dart';
import 'package:fushi/src/reader/illustration_zoom_viewer.dart';
import 'package:fushi/src/utils/components/fushi_skin_glyph.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/apple/apple_radii.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingToolbarSurface;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiChromeReveal;
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiCard, FushiColorSwatch, FushiColorSwatchShape, FushiTextField;
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart'
    show FushiChoiceChip;
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleRow, FushiExpansionTile;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 随机模式下本首的样式：按曲目种子稳定地挑一个（同一首重进不换）。
LyricVisualizerMode lyricVisualizerRandomModeFor(String trackUid) {
  const List<LyricVisualizerMode> pool = LyricVisualizerMode.values;
  return pool[lyricVisualizerSeedOf(trackUid) % pool.length];
}

/// 全屏宿主。
class MusicLyricVisualizerView extends StatefulWidget {
  const MusicLyricVisualizerView({
    super.key,
    required this.mode,
    required this.timeline,
    required this.clock,
    required this.offsetMs,
    required this.playing,
    required this.trackUid,
    required this.tunings,
    required this.fontScale,
    required this.onExit,
    required this.onOpenSettings,
    this.cover,
    this.title,
    this.artist,
    this.album,
    this.onSeek,
    this.intensity = LyricVisualizerIntensity.normal,
    this.backgroundId,
    this.mvBackdrop = false,
    this.subtitle = LyricVisualizerSubtitleSettings.defaults,
    this.theme,
    this.audio,
    this.trackPath,
    this.albumUid,
    this.aiTheme,
    this.lyricsResolved = true,
    this.interactive = true,
    this.leadAgents,
    this.illustrations = const <LyricVisualizerIllustration>[],
    this.lockedIllustrations = const <int>{},
    this.agentImages = const <int, ImageProvider>{},
    this.agentMembers = const <int, List<int>>{},
    this.lineMoods = const <int, BookMood?>{},
    this.contentFont,
    this.onOpenIllustration,
    this.onLookup,
    this.lookupLink,
  });

  final LyricVisualizerMode mode;
  final LyricTimeline? timeline;
  final FushiPlaybackClock clock;
  final int offsetMs;
  final bool playing;
  final String trackUid;

  /// 全部样式的落库参数（`{样式 prefValue: {key: 值}}`）。
  final Map<String, Map<String, Object?>> tunings;
  final double fontScale;
  final VoidCallback onExit;

  /// 悬停条上的设置按钮（显示当前样式名）：打开动画设置面板——样式、样式参数、AI 主题、
  /// 动画与字幕都在那一个面板里。
  final VoidCallback onOpenSettings;

  /// 本首封面的来源（[MusicPlayItem.coverSource]）。
  final MusicCoverSource? cover;
  final String? title;
  final String? artist;
  final String? album;
  final ValueChanged<int>? onSeek;

  /// 全局动画强度偏好（`music_visualizer_intensity`）；[theme] 指定了强度时以主题为准。
  final LyricVisualizerIntensity intensity;

  /// 用户选的共享背景（`music_visualizer_background`）；null = 默认（歌词页背景）。
  final String? backgroundId;

  /// 歌词页正在放 MV 背景（`MusicMvBackdropController.showing`）：用共享背景的样式不画
  /// 背景，让下面的 MV 透上来（[lyricVisualizerBackgroundYieldsToMv]）。
  final bool mvBackdrop;

  /// 全局字幕偏好（`music_visualizer_subtitle_*`），原样进样式 context。
  final LyricVisualizerSubtitleSettings subtitle;

  /// 本首的歌词动画主题（AI 主题）；null = 封面取色。
  final LyricVisualizerTheme? theme;

  /// 本首的音频分析；null = 样式回落歌词包络。
  final LyricVisualizerAudio? audio;

  /// 播放路径与所在专辑（透传给 [LyricVisualizerAiThemeTrack.path]，判能不能自动发给 AI）。
  final String? trackPath;
  final String? albumUid;

  /// 每首的 AI 主题（[theme] 为 null 时用它的）；null = 不套 AI 主题。
  final LyricVisualizerAiThemeController? aiTheme;

  /// 当前曲目的歌词解析是否已落定（透传给 [LyricVisualizerAiThemeTrack.lyricsResolved]）。
  final bool lyricsResolved;

  /// false = 只画画面（设置页实时预览的动画小窗）：不抢焦点、不接键盘 / 指针、没有悬停条。
  final bool interactive;

  /// 有声书：谁是「我」（见 [LyricVisualizerContext.leadAgents]）；歌曲为 null。
  final Set<int>? leadAgents;

  /// 有声书的书中插画（见 [LyricVisualizerContext.illustrations] 及其后两项）；歌曲没有。
  final List<LyricVisualizerIllustration> illustrations;
  final Set<int> lockedIllustrations;

  /// 有声书说话人的头像（见 [LyricVisualizerContext.agentImages]）；歌曲没有。
  final Map<int, ImageProvider> agentImages;

  /// 有声书合声的成员（见 [LyricVisualizerContext.agentMembers]）；歌曲没有。
  final Map<int, List<int>> agentMembers;

  /// 有声书逐句标注的表情（见 [LyricVisualizerContext.lineMoods]）；歌曲没有。
  final Map<int, BookMood?> lineMoods;

  /// 歌词用的字体（有声书 = 正文字体）；null = 跟界面字体。
  final LyricVisualizerFont? contentFont;
  final ValueChanged<int>? onOpenIllustration;

  /// 点字查词（见 [LyricVisualizerContext.onLookup]）；null = 不查词。
  final ValueChanged<LyricVisualizerTextHit>? onLookup;

  /// 宿主转交落点的通道（见 [LyricVisualizerContext.lookupLink]）。
  final LyricVisualizerLookupLink? lookupLink;

  @override
  State<MusicLyricVisualizerView> createState() =>
      _MusicLyricVisualizerViewState();
}

class _MusicLyricVisualizerViewState extends State<MusicLyricVisualizerView>
    with StateResourceScope<MusicLyricVisualizerView> {
  late final _PlaybackClockAdapter _clock = _PlaybackClockAdapter(
    () => widget.clock,
  );
  LyricVisualizerRuntime? _runtime;
  LyricTimeline? _runtimeOf;

  /// 上一帧交给样式的输入：值没变就沿用同一个对象，样式的 didUpdateWidget 不白跑。
  LyricVisualizerContext? _lastContext;
  bool _hover = false;
  Timer? _hoverHide;
  final FocusNode _focus = FocusNode(debugLabel: 'music_visualizer');

  /// 帧耗时探针（与视频页同一条诊断帧日志）：标签带样式名，日志里能直接看出是哪个样式在
  /// 切入 / 稳态时卡、卡在 build 还是 raster。诊断关着时 [VideoFrameTimingProbe.start] 直接返回。
  late VideoFrameTimingProbe _frameProbe;

  /// MV 出画与退场也要切分样本，避免同一模式的含解码与纯动画帧混进同一份统计。
  VideoFrameTimingProbe _startFrameProbe() => VideoFrameTimingProbe(
    label:
        'music-visualizer:${widget.mode.name}:mv=${widget.mvBackdrop ? 'on' : 'off'}',
  )..start();

  /// 为当前之外的样式在后台预备的东西（如绘光的字形图集）各自的释放回调，及其输入键。
  List<VoidCallback> _prewarmed = const <VoidCallback>[];
  Object? _prewarmKey;

  /// 输入（样式 / 歌词 / 标题 / 字体）变了就在这一帧之后重新预备：先让本帧切进来的样式接手
  /// 预建物，再按新输入预备、放掉不再需要的（输入没变的样式返回同一个回调，原样保留）。
  /// [c] 为 null（没有同步歌词）时全部放掉。
  void _schedulePrewarm(LyricVisualizerContext? c, TextStyle base) {
    final LyricVisualizerTheme? theme = c?.theme;
    final List<String>? fallback = base.fontFamilyFallback;
    final Object? key = c == null
        ? null
        : Object.hash(
            widget.mode,
            identityHashCode(c.runtime),
            c.title,
            c.artist,
            c.album,
            theme?.fontFamily,
            theme?.fontWeight,
            base.fontFamily,
            base.fontWeight,
            fallback == null ? null : Object.hashAll(fallback),
          );
    if (key == _prewarmKey) return;
    _prewarmKey = key;
    final LyricVisualizerMode current = widget.mode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || key != _prewarmKey) return;
      final List<VoidCallback> next = <VoidCallback>[
        if (c != null)
          for (final LyricVisualizerEntry e in lyricVisualizerRegistry.values)
            if (e.mode != current && e.prewarm != null) e.prewarm!(c, base),
      ];
      for (final VoidCallback old in _prewarmed) {
        if (!next.contains(old)) old();
      }
      _prewarmed = next;
    });
  }

  void _releasePrewarmed() {
    for (final VoidCallback release in _prewarmed) {
      release();
    }
    _prewarmed = const <VoidCallback>[];
  }

  LyricVisualizerRuntime _runtimeFor(LyricTimeline t) {
    if (!identical(_runtimeOf, t) || _runtime == null) {
      _runtimeOf = t;
      _runtime = LyricVisualizerRuntime(t);
    }
    return _runtime!;
  }

  void _openPicture(Widget picture) =>
      unawaited(showImageZoomViewer(context, picture));

  void _lookup(LyricVisualizerTextHit hit) => widget.onLookup?.call(hit);

  void _pokeHover() {
    _hoverHide?.cancel();
    if (!_hover) setState(() => _hover = true);
    _hoverHide = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _hover = false);
    });
  }

  /// 挂 / 换 AI 主题控制器的监听；没有时用空撤销顶掉旧槽位。
  void _listenAiTheme() {
    final LyricVisualizerAiThemeController? theme = widget.aiTheme;
    if (theme != null) {
      listenTo(theme, _onAiTheme, slot: #aiTheme);
    } else {
      onTeardown(() {}, slot: #aiTheme);
    }
  }

  void _onAiTheme() {
    if (mounted) setState(() {});
  }

  void _attachAiTheme() => unawaited(
    widget.aiTheme?.attach(
      LyricVisualizerAiThemeTrack(
        uid: widget.trackUid,
        path: widget.trackPath,
        albumUid: widget.albumUid,
        title: widget.title,
        artist: widget.artist,
        timeline: widget.timeline,
        lyricsResolved: widget.lyricsResolved,
      ),
    ),
  );

  @override
  void didUpdateWidget(covariant MusicLyricVisualizerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode ||
        oldWidget.mvBackdrop != widget.mvBackdrop) {
      _frameProbe.stop();
      _frameProbe = _startFrameProbe();
    }
    if (!identical(oldWidget.aiTheme, widget.aiTheme)) {
      _listenAiTheme();
    }
    if (!identical(oldWidget.aiTheme, widget.aiTheme) ||
        oldWidget.trackUid != widget.trackUid ||
        oldWidget.lyricsResolved != widget.lyricsResolved ||
        !identical(oldWidget.timeline, widget.timeline)) {
      _attachAiTheme();
    }
  }

  @override
  void initState() {
    super.initState();
    _frameProbe = _startFrameProbe();
    _listenAiTheme();
    _attachAiTheme();
    if (widget.interactive) {
      schedulePostFrame((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _frameProbe.stop();
    _prewarmKey = null;
    _releasePrewarmed();
    _hoverHide?.cancel();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onExit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final LyricVisualizerEntry entry = lyricVisualizerEntryOf(widget.mode);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextStyle hostStyle = DefaultTextStyle.of(context).style;
    final LyricVisualizerFont hostFont =
        widget.contentFont ?? LyricVisualizerFont.ofStyle(hostStyle);
    final TextStyle textStyle = hostFont.applyWeight(
      hostStyle.merge(hostFont.style),
    );
    // 宿主让场景铺满整窗（含桌面顶栏拖动条 / 系统安全区）；浮在场景上的
    // 控件与字幕按安全区内缩，免得压到窗口按钮 / 刘海。
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final LyricVisualizerTheme? visualTheme =
        widget.theme ??
        widget.aiTheme?.themeFor(widget.trackUid, scheme.brightness);
    final LyricVisualizerPalette palette = LyricVisualizerPalette.fromScheme(
      scheme,
    ).applyOverride(visualTheme?.palette);
    final LyricTimeline? timeline = widget.timeline;
    final bool hasLyrics =
        timeline != null && timeline.isSynced && timeline.lines.isNotEmpty;
    Widget body;
    if (!hasLyrics) {
      _schedulePrewarm(null, textStyle);
      body = _NoSyncedLyrics(
        title: widget.title,
        artist: widget.artist,
        palette: palette,
      );
    } else {
      final LyricVisualizerTuning tuning = LyricVisualizerTuning(
        entry.tunings,
        widget.tunings[widget.mode.prefValue] ?? const <String, Object?>{},
      );
      final LyricVisualizerContext fresh = LyricVisualizerContext(
        timeline: timeline,
        runtime: _runtimeFor(timeline),
        clock: _clock,
        offsetMs: widget.offsetMs,
        playing: widget.playing,
        palette: palette,
        tuning: tuning,
        seed: lyricVisualizerSeedOf(widget.trackUid),
        motion: fushiMotionEnabled(context),
        fontScale: widget.fontScale,
        cover: widget.cover,
        title: widget.title,
        artist: widget.artist,
        album: widget.album,
        onSeek: widget.onSeek,
        intensity: visualTheme?.intensity ?? widget.intensity,
        theme: visualTheme,
        audio: widget.audio,
        subtitle: widget.subtitle,
        leadAgents: widget.leadAgents,
        illustrations: widget.illustrations,
        lockedIllustrations: widget.lockedIllustrations,
        agentImages: widget.agentImages,
        agentMembers: widget.agentMembers,
        lineMoods: widget.lineMoods,
        hostFont: hostFont,
        onOpenIllustration: widget.onOpenIllustration,
        onOpenPicture: widget.interactive ? _openPicture : null,
        onLookup: widget.onLookup == null ? null : _lookup,
        lookupLink: widget.lookupLink,
      );
      final LyricVisualizerContext c = fresh == _lastContext
          ? _lastContext!
          : fresh;
      _lastContext = c;
      _schedulePrewarm(c, textStyle);
      // 背景层（folia 背景独立组合）：样式按参数请求，宿主画在样式下面。
      final LyricVisualizerBackgroundRequest backgroundRequest = entry
          .backgroundFor(tuning);
      // 歌词页在放 MV 背景时共享背景让位，MV 从下面透上来。
      final LyricVisualizerBackgroundEntry? background =
          lyricVisualizerBackgroundYieldsToMv(
            backgroundRequest,
            mvShowing: widget.mvBackdrop,
          )
          ? null
          : resolveLyricVisualizerBackground(
              backgroundRequest,
              widget.backgroundId,
            );
      body = Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (background != null && !background.drawsNothing)
            RepaintBoundary(
              key: ValueKey<String>(
                'music_visualizer_background_${background.id}',
              ),
              child: IgnorePointer(
                child: background.builder(
                  c,
                  lyricVisualizerBackgroundTuning(
                    background,
                    widget.tunings[lyricVisualizerBackgroundTuningKey(
                          background.id,
                        )] ??
                        const <String, Object?>{},
                    backgroundRequest,
                  ),
                ),
              ),
            ),
          // 样式本体在 RepaintBoundary 里：逐帧重绘不连带页面其余部分。
          RepaintBoundary(child: entry.builder(c)),
          if (entry.sharedSubtitle)
            Positioned(
              left: 32 + safe.left,
              right: 32 + safe.right,
              bottom: 40 + safe.bottom,
              child: IgnorePointer(child: LyricVisualizerSubtitle(context: c)),
            ),
        ],
      );
    }
    // 用控件排字的样式与字幕继承这里；自己画字的取 [LyricVisualizerContext.font]，同一份。
    body = DefaultTextStyle.merge(style: textStyle, child: body);
    if (!widget.interactive) return IgnorePointer(child: body);
    final Widget bar = _HoverBar(
      label: entry.label(),
      onOpenSettings: widget.onOpenSettings,
      onExit: widget.onExit,
    );
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: MouseRegion(
        onHover: (_) => _pokeHover(),
        // 单击画面只唤出悬停控制条（触屏没有悬停，这是它唤出控制条的途径），不退出：
        // 在 MV 背景上随手一点就退回原布局太容易误触（反馈 0i-FWiMxFO）。退出只走
        // Esc（_onKey）、返回键（歌词页的 PopScope）和控制条上的退出按钮。
        child: GestureDetector(
          key: const ValueKey<String>('music_visualizer_tap_reveal'),
          behavior: HitTestBehavior.opaque,
          onTap: _pokeHover,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.medium),
                child: KeyedSubtree(
                  key: ValueKey<String>(
                    'music_visualizer_${widget.mode.prefValue}',
                  ),
                  child: body,
                ),
              ),
              Positioned(
                top: 12 + safe.top,
                right: 12 + safe.right,
                child: FushiSkinSwitch(
                  material: (BuildContext context) => AnimatedOpacity(
                    opacity: _hover ? 1 : 0,
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    child: IgnorePointer(ignoring: !_hover, child: bar),
                  ),
                  apple: (BuildContext context) =>
                      FushiChromeReveal(visible: _hover, child: bar),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// app 的播放时钟 → 框架的最小时钟接口（读当前 widget 的时钟，换时钟不用重建 context）。
class _PlaybackClockAdapter implements LyricVisualizerClock {
  _PlaybackClockAdapter(this._source);

  final FushiPlaybackClock Function() _source;

  @override
  Duration get position => _source().position;

  @override
  Duration get duration => _source().duration;
}

/// 右上角的悬停条：一个设置入口（当前样式名 + 设置字形）+ 退出。
class _HoverBar extends StatelessWidget {
  const _HoverBar({
    required this.label,
    required this.onOpenSettings,
    required this.onExit,
  });

  /// 画面上正在用的样式名。
  final String label;
  final VoidCallback onOpenSettings;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    // Apple：与其余悬浮工具栏同一枚胶囊面，里面是无底字形按钮。
    apple: (BuildContext context) => FushiFloatingToolbarSurface(
      child: _row(
        exit: FushiIconButton(
          key: const ValueKey<String>('music_visualizer_exit'),
          tooltip: t.music_visualizer_exit,
          onTap: onExit,
          icon: FushiIcons.fullscreenExit,
        ),
      ),
    ),
    material: (BuildContext context) => Material(
      // 浮在画面上的控件条：浮层面板色阶，再压一层透明度透出底下的动画。
      color: FushiDesignTokens.of(
        context,
      ).surfaces.overlay.withValues(alpha: 0.72),
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: _row(
          exit: FushiIconButtonControl(
            key: const ValueKey<String>('music_visualizer_exit'),
            tooltip: t.music_visualizer_exit,
            onPressed: onExit,
            icon: const Icon(FushiIcons.fullscreenExit),
          ),
        ),
      ),
    ),
  );

  Widget _row({required Widget exit}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      FushiPressScale(
        child: FushiTooltip(
          message: t.music_visualizer_settings,
          child: FushiTextButton.icon(
            key: const ValueKey<String>('music_visualizer_settings'),
            onPressed: onOpenSettings,
            icon: const FushiSkinGlyph(FushiIcons.settings),
            label: Text(label),
          ),
        ),
      ),
      exit,
    ],
  );
}

class _NoSyncedLyrics extends StatelessWidget {
  const _NoSyncedLyrics({
    required this.title,
    required this.artist,
    required this.palette,
  });

  final String? title;
  final String? artist;
  final LyricVisualizerPalette palette;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (title != null)
            Text(
              title!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 40,
                fontWeight: FontWeight.w700,
                color: palette.text,
              ),
            ),
          if (artist != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                artist!,
                style: TextStyle(fontSize: 20, color: palette.dimText),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Text(
              t.music_visualizer_needs_synced,
              style: TextStyle(fontSize: 14, color: palette.dimText),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 「样式」页
// ---------------------------------------------------------------------------

/// 动画设置面板的「样式」页：每首随机开关 + 样式网格。点一张立即换上，面板不关。
class LyricVisualizerStylePage extends StatefulWidget {
  const LyricVisualizerStylePage({
    super.key,
    required this.current,
    required this.random,
    required this.onPick,
    required this.onRandomChanged,
    this.onTune,
  });

  /// 画面上正在用的样式（开了随机时是本首抽中的那个）。
  final LyricVisualizerMode current;
  final bool random;
  final ValueChanged<LyricVisualizerMode> onPick;
  final ValueChanged<bool> onRandomChanged;

  /// 当前样式卡上的「样式参数」：翻到「调整」页；null = 没有可调的。
  final VoidCallback? onTune;

  @override
  State<LyricVisualizerStylePage> createState() =>
      _LyricVisualizerStylePageState();
}

class _LyricVisualizerStylePageState extends State<LyricVisualizerStylePage> {
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  /// 打开时就滚到正在用的那张：样式有二十来个，选中的常在首屏之外。
  ScrollController _scrollFor(double extent, BoxConstraints constraints) {
    final ScrollController? existing = _scroll;
    if (existing != null) return existing;
    final int columns = lyricVisualizerStyleColumns(constraints.maxWidth);
    final int count = LyricVisualizerMode.values.length;
    final int rows = (count / columns).ceil();
    final double stride = extent + _kStyleGridSpacing;
    final double max =
        _kStyleGridPadding.vertical +
        rows * stride -
        _kStyleGridSpacing -
        constraints.maxHeight;
    final double target = (widget.current.index ~/ columns) * stride;
    return _scroll = ScrollController(
      initialScrollOffset: math.min(target, math.max(0, max)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<LyricVisualizerEntry> entries = <LyricVisualizerEntry>[
      for (final LyricVisualizerMode m in LyricVisualizerMode.values)
        lyricVisualizerEntryOf(m),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSwitchListTile(
          key: const ValueKey<String>('music_visualizer_random'),
          value: widget.random,
          onChanged: widget.onRandomChanged,
          title: Text(t.music_visualizer_random),
          subtitle: Text(t.music_visualizer_random_hint),
        ),
        Expanded(
          child: FushiEntranceScope(
            // 卡片高度要按网格实际列宽排版说明才量得准，所以在 LayoutBuilder 里拿宽度。
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final double extent = lyricVisualizerStyleTileExtent(
                  context,
                  entries: entries,
                  gridWidth: constraints.maxWidth,
                );
                return GridView.builder(
                  controller: _scrollFor(extent, constraints),
                  padding: _kStyleGridPadding,
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: _kStyleGridMaxTileWidth,
                    mainAxisExtent: extent,
                    crossAxisSpacing: _kStyleGridSpacing,
                    mainAxisSpacing: _kStyleGridSpacing,
                  ),
                  itemCount: entries.length,
                  itemBuilder: fushiStaggeredItemBuilder((
                    BuildContext context,
                    int i,
                  ) {
                    final LyricVisualizerEntry e = entries[i];
                    final bool selected = e.mode == widget.current;
                    return _StyleTile(
                      entry: e,
                      selected: selected,
                      onTap: () => widget.onPick(e.mode),
                      onTune: selected ? widget.onTune : null,
                    );
                  }),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// 样式卡高度：按网格实际列宽把每张卡的标题和说明完整排版一次（含系统字号放大），
/// 取最高那张定整个网格的 `mainAxisExtent`，所有卡的说明都完整显示、不截断不加省略号。
///
/// 早先写死 112（说明被上下裁，BUG-5355），后来按「标题一行 + 说明两行」量（说明
/// 多于两行时被截成省略号，BUG-5369）；说明长短各异，只有按真实宽度排版才量得准。
double lyricVisualizerStyleTileExtent(
  BuildContext context, {
  required List<LyricVisualizerEntry> entries,
  required double gridWidth,
}) {
  final TextTheme text = Theme.of(context).textTheme;
  final TextStyle base = DefaultTextStyle.of(context).style;
  final TextScaler scaler = MediaQuery.textScalerOf(context);
  final TextDirection direction = Directionality.of(context);
  final Locale? locale = Localizations.maybeLocaleOf(context);
  final double textWidth = math.max(
    0,
    lyricVisualizerStyleTileWidth(gridWidth) - _kStyleTilePadding * 2,
  );
  double measure(String value, TextStyle? style) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: value, style: base.merge(style)),
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
    )..layout(maxWidth: textWidth);
    final double h = painter.height;
    painter.dispose();
    return h;
  }

  double tallest = 0;
  for (final LyricVisualizerEntry e in entries) {
    final String? description = e.description?.call();
    final double h =
        measure(e.label(), text.titleMedium) +
        (description == null ? 0 : measure(description, text.bodySmall));
    tallest = math.max(tallest, h);
  }
  return (_kStyleTilePadding * 2 +
          _kStyleTileIconRowHeight +
          _kStyleTileTitleGap +
          tallest)
      .ceilToDouble();
}

/// 样式网格（`SliverGridDelegateWithMaxCrossAxisExtent`）在 [gridWidth] 下每列的实际宽度，
/// 与网格自己的分列算法一致。
double lyricVisualizerStyleTileWidth(double gridWidth) {
  final double usable = math.max(0, gridWidth - _kStyleGridPadding.horizontal);
  final int columns = lyricVisualizerStyleColumns(gridWidth);
  return math.max(0, usable - _kStyleGridSpacing * (columns - 1)) / columns;
}

/// 样式网格在 [gridWidth] 下分几列（同上，与网格自己的算法一致）。
int lyricVisualizerStyleColumns(double gridWidth) {
  final double usable = math.max(0, gridWidth - _kStyleGridPadding.horizontal);
  return math.max(
    1,
    (usable / (_kStyleGridMaxTileWidth + _kStyleGridSpacing)).ceil(),
  );
}

const EdgeInsets _kStyleGridPadding = EdgeInsets.fromLTRB(16, 8, 16, 16);
const double _kStyleGridMaxTileWidth = 220;
const double _kStyleGridSpacing = 12;
const double _kStyleTilePadding = 14;
const double _kStyleTileIconRowHeight = 48;
const double _kStyleTileTitleGap = 6;

class _StyleTile extends StatelessWidget {
  const _StyleTile({
    required this.entry,
    required this.selected,
    required this.onTap,
    this.onTune,
  });

  final LyricVisualizerEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onTune;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            FushiSkinGlyph(entry.icon, size: 22),
            const Spacer(),
            if (onTune != null)
              FushiIconButtonControl(
                key: ValueKey<String>(
                  'music_visualizer_tune_${entry.mode.name}',
                ),
                tooltip: t.music_visualizer_tuning,
                onPressed: onTune,
                icon: const FushiSkinGlyph(FushiIcons.settings, size: 18),
              ),
          ],
        ),
        // 卡片高度按实际列宽排版量出（lyricVisualizerStyleTileExtent）：
        // 标题与说明都不限行数，完整显示，贴底对齐。
        const SizedBox(height: _kStyleTileTitleGap),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.bottomStart,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(entry.label(), style: text.titleMedium),
                if (entry.description != null)
                  Text(entry.description!(), style: text.bodySmall),
              ],
            ),
          ),
        ),
      ],
    );
    return FushiHoverLift(
      builder: (BuildContext context, bool hovering) => FushiSkinSwitch(
        material: (BuildContext context) => FushiPressScale(
          child: Material(
            key: ValueKey<String>('music_visualizer_style_${entry.mode.name}'),
            color: selected
                ? scheme.primaryContainer
                : FushiDesignTokens.of(context).surfaces.overlay,
            borderRadius: FushiM3eShape.cardRadius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(_kStyleTilePadding),
                child: content,
              ),
            ),
          ),
        ),
        apple: (BuildContext context) => FushiCard(
          key: ValueKey<String>('music_visualizer_style_${entry.mode.name}'),
          selected: selected,
          padding: const EdgeInsets.all(_kStyleTilePadding),
          onTap: onTap,
          child: content,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 参数面板（通用：按样式 / 背景声明的 spec 画）
// ---------------------------------------------------------------------------

/// 「调整」页能调的两样东西：当前样式自己的参数、它此刻实际画的那个背景的参数。
({LyricVisualizerEntry? style, LyricVisualizerBackgroundEntry? background})
lyricVisualizerTuningTargets({
  required LyricVisualizerMode mode,
  required Map<String, Map<String, Object?>> tunings,
  required String? backgroundId,
}) {
  final LyricVisualizerEntry entry = lyricVisualizerEntryOf(mode);
  // 背景对的是当前样式实际画的那个：样式请求了专属背景（如莫奈）时调那个，否则调用户选的
  // 共享背景；样式要透明底时没有背景可调。
  final LyricVisualizerBackgroundEntry? background =
      resolveLyricVisualizerBackground(
        entry.backgroundFor(
          LyricVisualizerTuning(
            entry.tunings,
            tunings[mode.prefValue] ?? const <String, Object?>{},
          ),
        ),
        backgroundId,
      );
  return (
    style: entry.tunings.isEmpty ? null : entry,
    background: background == null || background.tunings.isEmpty
        ? null
        : background,
  );
}

/// 动画设置面板的「调整」页：当前样式的参数 + 它的背景的参数，改了立即作用在画面上。
class LyricVisualizerTuningPage extends StatelessWidget {
  const LyricVisualizerTuningPage({
    super.key,
    required this.mode,
    required this.tunings,
    required this.backgroundId,
    required this.onChanged,
  });

  final LyricVisualizerMode mode;

  /// 全部样式 / 背景的落库参数。
  final Map<String, Map<String, Object?>> tunings;
  final String? backgroundId;

  /// 落库：键是样式 prefValue 或 [lyricVisualizerBackgroundTuningKey]，值只含与默认不同的项。
  final void Function(String key, Map<String, Object?> values) onChanged;

  @override
  Widget build(BuildContext context) {
    final (
      :LyricVisualizerEntry? style,
      :LyricVisualizerBackgroundEntry? background,
    ) = lyricVisualizerTuningTargets(
      mode: mode,
      tunings: tunings,
      backgroundId: backgroundId,
    );
    final String? backgroundKey = background == null
        ? null
        : lyricVisualizerBackgroundTuningKey(background.id);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: FushiEntranceScope(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (style != null)
              FushiStaggeredEntrance(
                index: 0,
                child: LyricVisualizerTuningPanel(
                  key: ValueKey<String>(
                    'music_visualizer_style_tuning_${mode.name}',
                  ),
                  entry: style,
                  stored: tunings[mode.prefValue] ?? const <String, Object?>{},
                  onChanged: (Map<String, Object?> values) =>
                      onChanged(mode.prefValue, values),
                ),
              ),
            if (style != null && background != null) const SizedBox(height: 12),
            if (background != null && backgroundKey != null)
              FushiStaggeredEntrance(
                index: 1,
                child: KeyedSubtree(
                  key: const ValueKey<String>(
                    'music_visualizer_background_tuning',
                  ),
                  child: LyricVisualizerTuningPanel.specs(
                    key: ValueKey<String>(backgroundKey),
                    title: () =>
                        '${t.music_visualizer_background_tuning} · '
                        '${background.label()}',
                    specs: background.tunings,
                    stored: tunings[backgroundKey] ?? const <String, Object?>{},
                    onChanged: (Map<String, Object?> values) =>
                        onChanged(backgroundKey, values),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 连续输入（拖滑杆、打字）合并落库的间隔：画面几乎跟手，又不必每一帧写一次库。
const Duration _kTuningCommitInterval = Duration(milliseconds: 120);

/// 一组参数（一张卡，可单测），改动经 [onChanged] 交出去即时生效，没有「确定」：滑杆 / 开关 / 单选 / 颜色 / 文本 / 素材包，条件显隐、分组折叠、预设。
class LyricVisualizerTuningPanel extends StatefulWidget {
  LyricVisualizerTuningPanel({
    super.key,
    required LyricVisualizerEntry entry,
    required this.stored,
    required this.onChanged,
    this.assetStore = LyricVisualizerAssetStore.open,
    this.pickAssetFiles = pickLyricVisualizerAssetFiles,
  }) : title = entry.label,
       specs = entry.tunings,
       presets = entry.tuningPresets;

  const LyricVisualizerTuningPanel.specs({
    super.key,
    required this.title,
    required this.specs,
    required this.stored,
    required this.onChanged,
    this.presets = const <LyricVisualizerTuningPreset>[],
    this.assetStore = LyricVisualizerAssetStore.open,
    this.pickAssetFiles = pickLyricVisualizerAssetFiles,
  });

  final String Function() title;
  final List<LyricVisualizerTuningSpec> specs;
  final List<LyricVisualizerTuningPreset> presets;
  final Map<String, Object?> stored;

  /// 改动后要落库的值：只含与默认不同的项（空表 = 全是默认）。
  final ValueChanged<Map<String, Object?>> onChanged;

  /// 素材库（测试注入临时目录）。
  final Future<LyricVisualizerAssetStore> Function() assetStore;

  /// 选图（测试注入）。
  final Future<List<String>> Function() pickAssetFiles;

  @override
  State<LyricVisualizerTuningPanel> createState() =>
      _LyricVisualizerTuningPanelState();
}

class _LyricVisualizerTuningPanelState
    extends State<LyricVisualizerTuningPanel> {
  // 可写副本：`toMap()` 是只读视图，直接往里写会抛（旧面板任何一项一改就抛）。
  late Map<String, Object> _values = Map<String, Object>.of(
    LyricVisualizerTuning(widget.specs, widget.stored).toMap(),
  );

  /// 只存与默认不同的项。
  Map<String, Object?> _diff() => <String, Object?>{
    for (final LyricVisualizerTuningSpec s in widget.specs)
      if (_values[s.key] != s.defaultValue) s.key: _values[s.key],
  };

  LyricVisualizerTuning get _current =>
      LyricVisualizerTuning(widget.specs, _values);

  Timer? _commitTimer;

  /// 立即交出去（开关 / 单选 / 预设 / 恢复默认，以及连续输入的收尾）。
  void _commit() {
    _commitTimer?.cancel();
    _commitTimer = null;
    widget.onChanged(_diff());
  }

  void _set(String key, Object value) {
    setState(() => _values[key] = value);
    _commit();
  }

  /// 连续输入：每 [_kTuningCommitInterval] 最多交一次，最后一个值一定交到。
  void _setContinuous(String key, Object value) {
    setState(() => _values[key] = value);
    _commitTimer ??= Timer(_kTuningCommitInterval, _commit);
  }

  void _replaceAll(Map<String, Object> values) {
    setState(() => _values = Map<String, Object>.of(values));
    _commit();
  }

  @override
  void dispose() {
    // 最后一次改动还没交出去面板就关了 / 翻页了：补交。卸载途中不能通知监听者重建，
    // 放到本轮之后。
    if (_commitTimer != null) {
      _commitTimer!.cancel();
      final Map<String, Object?> last = _diff();
      final ValueChanged<Map<String, Object?>> onChanged = widget.onChanged;
      scheduleMicrotask(() => onChanged(last));
    }
    super.dispose();
  }

  bool _visible(LyricVisualizerTuningSpec s, LyricVisualizerTuning current) =>
      s.visibleWhen?.call(current) ?? true;

  Widget _labelled(String label, Widget child, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: Text(label)),
            ?trailing,
          ],
        ),
        const SizedBox(height: 6),
        child,
      ],
    ),
  );

  Widget _row(LyricVisualizerTuningSpec spec) {
    final Object value = _values[spec.key] ?? spec.defaultValue;
    return switch (spec) {
      LyricVisualizerSliderSpec() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(child: Text(spec.label())),
                Text(
                  spec.format?.call(value as double) ??
                      (value as double).toStringAsFixed(2),
                ),
              ],
            ),
            FushiSlider(
              key: ValueKey<String>('music_visualizer_tuning_${spec.key}'),
              value: value as double,
              min: spec.min,
              max: spec.max,
              divisions: spec.divisions,
              onChanged: (double v) => _setContinuous(spec.key, v),
            ),
          ],
        ),
      ),
      LyricVisualizerToggleSpec() => FushiSwitchListTile(
        key: ValueKey<String>('music_visualizer_tuning_${spec.key}'),
        value: value as bool,
        onChanged: (bool v) => _set(spec.key, v),
        title: Text(spec.label()),
      ),
      LyricVisualizerChoiceSpec() => _labelled(
        spec.label(),
        adaptiveSegmentedButton<String>(
          context: context,
          segments: <ButtonSegment<String>>[
            for (final (String v, String Function() label) in spec.options)
              ButtonSegment<String>(value: v, label: Text(label())),
          ],
          selected: <String>{value as String},
          onSelectionChanged: (Set<String> s) {
            if (s.isNotEmpty) _set(spec.key, s.first);
          },
        ),
      ),
      LyricVisualizerColorSpec() => _ColorTuningRow(
        key: ValueKey<String>('music_visualizer_tuning_${spec.key}'),
        spec: spec,
        value: Color(value as int),
        onChanged: (Color c) => _set(spec.key, spec.normalize(c.toARGB32())),
      ),
      LyricVisualizerTextSpec() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: FushiTextField(
          key: ValueKey<String>('music_visualizer_tuning_${spec.key}'),
          initialValue: value as String,
          labelText: spec.label(),
          hintText: spec.hint?.call(),
          maxLength: spec.maxLength,
          onChanged: (String v) => _setContinuous(spec.key, spec.normalize(v)),
        ),
      ),
      LyricVisualizerAssetPackSpec() => _AssetPackTuningRow(
        key: ValueKey<String>('music_visualizer_tuning_${spec.key}'),
        spec: spec,
        pack: value as String,
        store: widget.assetStore,
        pickAssetFiles: widget.pickAssetFiles,
        onPackChanged: (String pack) => _set(spec.key, pack),
      ),
    };
  }

  /// 按分组链画：同一分组的相邻项收进一个折叠区块，分组可嵌套。
  List<Widget> _items(
    List<LyricVisualizerTuningSpec> specs,
    int depth,
    LyricVisualizerTuning current,
  ) {
    final List<Widget> out = <Widget>[];
    int i = 0;
    while (i < specs.length) {
      final LyricVisualizerTuningSpec s = specs[i];
      final List<LyricVisualizerTuningSection> path =
          s.section?.path ?? const <LyricVisualizerTuningSection>[];
      if (path.length <= depth) {
        if (_visible(s, current)) out.add(_row(s));
        i++;
        continue;
      }
      final LyricVisualizerTuningSection section = path[depth];
      final List<LyricVisualizerTuningSpec> group =
          <LyricVisualizerTuningSpec>[];
      while (i < specs.length) {
        final List<LyricVisualizerTuningSection> p =
            specs[i].section?.path ?? const <LyricVisualizerTuningSection>[];
        if (p.length <= depth || p[depth] != section) break;
        group.add(specs[i]);
        i++;
      }
      final List<Widget> children = _items(group, depth + 1, current);
      if (children.isEmpty) continue;
      out.add(
        FushiExpansionTile(
          key: ValueKey<String>('music_visualizer_section_${section.key}'),
          title: Text(section.label()),
          initiallyExpanded: section.initiallyExpanded,
          tilePadding: EdgeInsets.only(left: 24.0 + depth * 12, right: 16),
          children: children,
        ),
      );
    }
    return out;
  }

  Widget _presets() {
    final Map<String, Object> defaults = LyricVisualizerTuning.defaults(
      widget.specs,
    ).toMap();
    bool same(Map<String, Object> m) =>
        m.length == _values.length &&
        m.entries.every(
          (MapEntry<String, Object> e) => _values[e.key] == e.value,
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Text(t.music_visualizer_tuning_presets),
          FushiChoiceChip(
            key: const ValueKey<String>('music_visualizer_preset_default'),
            label: Text(t.music_visualizer_tuning_preset_default),
            selected: same(defaults),
            onSelected: (_) => _replaceAll(defaults),
          ),
          for (final LyricVisualizerTuningPreset p in widget.presets)
            FushiChoiceChip(
              key: ValueKey<String>('music_visualizer_preset_${p.id}'),
              label: Text(p.label()),
              selected: same(p.apply(widget.specs, current: _values)),
              onSelected: (_) =>
                  _replaceAll(p.apply(widget.specs, current: _values)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FushiCard(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 12, 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    widget.title(),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                FushiTextButton(
                  key: const ValueKey<String>('music_visualizer_tuning_reset'),
                  // 已经全是默认时没有可恢复的。
                  onPressed: _diff().isEmpty
                      ? null
                      : () => _replaceAll(
                          LyricVisualizerTuning.defaults(widget.specs).toMap(),
                        ),
                  child: Text(t.music_visualizer_tuning_reset),
                ),
              ],
            ),
          ),
          if (widget.presets.isNotEmpty) _presets(),
          ..._items(widget.specs, 0, _current),
        ],
      ),
    );
  }
}

/// 颜色：配色色板（当前主题的主色 / 辅色 / 强调色 / 底色 / 字色 + 样式自带的预置色）+ 十六进制输入。
class _ColorTuningRow extends StatefulWidget {
  const _ColorTuningRow({
    super.key,
    required this.spec,
    required this.value,
    required this.onChanged,
  });

  final LyricVisualizerColorSpec spec;
  final Color value;
  final ValueChanged<Color> onChanged;

  @override
  State<_ColorTuningRow> createState() => _ColorTuningRowState();
}

class _ColorTuningRowState extends State<_ColorTuningRow> {
  late final TextEditingController _hex = TextEditingController(
    text: lyricVisualizerHexOf(widget.value),
  );
  bool _invalid = false;

  @override
  void didUpdateWidget(covariant _ColorTuningRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value &&
        lyricVisualizerParseHexColor(_hex.text) != widget.value) {
      _hex.text = lyricVisualizerHexOf(widget.value);
      _invalid = false;
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _onHex(String text) {
    final Color? c = lyricVisualizerParseHexColor(text);
    setState(() => _invalid = c == null);
    if (c != null) widget.onChanged(c);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<Color> swatches = <Color>[
      scheme.primary,
      scheme.secondary,
      scheme.tertiary,
      scheme.surface,
      scheme.onSurface,
      ...widget.spec.swatches,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(child: Text(widget.spec.label())),
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: widget.value,
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.outline),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: <Widget>[
              for (int i = 0; i < swatches.length; i++)
                FushiPressScale(
                  child: FushiSkinSwitch(
                    material: (BuildContext context) => Semantics(
                      button: true,
                      selected:
                          swatches[i].toARGB32() == widget.value.toARGB32(),
                      label: lyricVisualizerHexOf(swatches[i]),
                      child: InkWell(
                        key: ValueKey<String>(
                          'music_visualizer_swatch_${widget.spec.key}_$i',
                        ),
                        customBorder: const CircleBorder(),
                        onTap: () {
                          _hex.text = lyricVisualizerHexOf(swatches[i]);
                          _onHex(_hex.text);
                        },
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: swatches[i],
                                shape: BoxShape.circle,
                                border: Border.all(
                                  width:
                                      swatches[i].toARGB32() ==
                                          widget.value.toARGB32()
                                      ? 3
                                      : 1,
                                  color: scheme.outline,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    apple: (BuildContext context) => Semantics(
                      label: lyricVisualizerHexOf(swatches[i]),
                      child: FushiAppleRow(
                        key: ValueKey<String>(
                          'music_visualizer_swatch_${widget.spec.key}_$i',
                        ),
                        borderRadius: const BorderRadius.all(
                          Radius.circular(48 / 2),
                        ),
                        selected:
                            swatches[i].toARGB32() == widget.value.toARGB32(),
                        selectedBackground: Colors.transparent,
                        stateBackground: false,
                        onTap: () {
                          _hex.text = lyricVisualizerHexOf(swatches[i]);
                          _onHex(_hex.text);
                        },
                        child: SizedBox.square(
                          dimension: 48,
                          child: Center(
                            child: ExcludeSemantics(
                              child: FushiColorSwatch(
                                color: swatches[i],
                                shape: FushiColorSwatchShape.dot,
                                size: 30,
                                selected:
                                    swatches[i].toARGB32() ==
                                    widget.value.toARGB32(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          FushiTextField(
            key: ValueKey<String>('music_visualizer_hex_${widget.spec.key}'),
            controller: _hex,
            labelText: t.music_visualizer_tuning_color_hex,
            errorText: _invalid
                ? t.music_visualizer_tuning_color_invalid
                : null,
            onChanged: _onHex,
          ),
        ],
      ),
    );
  }
}

/// 素材包：选用哪个包（已有的包 + 当前值），往当前包里加图 / 删图。
class _AssetPackTuningRow extends StatefulWidget {
  const _AssetPackTuningRow({
    super.key,
    required this.spec,
    required this.pack,
    required this.store,
    required this.pickAssetFiles,
    required this.onPackChanged,
  });

  final LyricVisualizerAssetPackSpec spec;
  final String pack;
  final Future<LyricVisualizerAssetStore> Function() store;
  final Future<List<String>> Function() pickAssetFiles;
  final ValueChanged<String> onPackChanged;

  @override
  State<_AssetPackTuningRow> createState() => _AssetPackTuningRowState();
}

class _AssetPackTuningRowState extends State<_AssetPackTuningRow> {
  List<String> _packs = const <String>[];
  List<File> _files = const <File>[];
  Map<String, LyricVisualizerAssetPlacement> _placements =
      const <String, LyricVisualizerAssetPlacement>{};

  /// 正在设摆放的那张（只在 spec 允许逐张摆放时有）。
  String? _editing;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant _AssetPackTuningRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pack != widget.pack) unawaited(_reload());
  }

  Future<void> _reload() async {
    final LyricVisualizerAssetStore store = await widget.store();
    final List<String> packs = await store.listPacks(widget.spec.style);
    final List<File> files = await store.list(widget.spec.style, widget.pack);
    final LyricVisualizerAssetPlacement? fallback = widget.spec.placement;
    final Map<String, LyricVisualizerAssetPlacement> placements =
        fallback == null
        ? const <String, LyricVisualizerAssetPlacement>{}
        : await store.loadPlacements(
            widget.spec.style,
            widget.pack,
            fallback: fallback,
          );
    if (!mounted) return;
    setState(() {
      _packs = packs;
      _files = files;
      _placements = placements;
      if (!files.any((File f) => _nameOf(f) == _editing)) _editing = null;
    });
  }

  static String _nameOf(File f) => f.uri.pathSegments.last;

  LyricVisualizerAssetPlacement _placementOf(String name) =>
      _placements[name] ??
      widget.spec.placement ??
      LyricVisualizerAssetPlacement.defaults;

  /// 改一张图的摆放：先改界面，[persist] 时落盘（滑杆拖动中只改界面，松手再写）。
  Future<void> _setPlacement(
    File f,
    LyricVisualizerAssetPlacement placement, {
    bool persist = true,
  }) async {
    setState(
      () => _placements = <String, LyricVisualizerAssetPlacement>{
        ..._placements,
        _nameOf(f): placement,
      },
    );
    if (!persist) return;
    final LyricVisualizerAssetStore store = await widget.store();
    await store.savePlacement(widget.spec.style, widget.pack, f, placement);
  }

  Widget _placementSlider({
    required File file,
    required String label,
    required String keySuffix,
    required double value,
    required double min,
    required double max,
    required LyricVisualizerAssetPlacement Function(double v) apply,
  }) {
    final int percent = (value * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: Text(label)),
            Text('$percent%'),
          ],
        ),
        FushiSlider(
          key: ValueKey<String>(
            'music_visualizer_asset_${keySuffix}_${widget.spec.key}',
          ),
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: (double v) =>
              unawaited(_setPlacement(file, apply(v), persist: false)),
          onChangeEnd: (double v) => unawaited(_setPlacement(file, apply(v))),
        ),
      ],
    );
  }

  Widget _placementEditor(BuildContext context, File f) {
    final LyricVisualizerAssetPlacement pl = _placementOf(_nameOf(f));
    return Column(
      key: ValueKey<String>(
        'music_visualizer_asset_placement_${widget.spec.key}',
      ),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 8),
        Text(t.music_visualizer_assets_placement_horizontal),
        const SizedBox(height: 4),
        adaptiveSegmentedButton<LyricVisualizerAssetAlign>(
          context: context,
          segments: <ButtonSegment<LyricVisualizerAssetAlign>>[
            for (final LyricVisualizerAssetAlign a
                in LyricVisualizerAssetAlign.values)
              ButtonSegment<LyricVisualizerAssetAlign>(
                value: a,
                label: Text(switch (a) {
                  LyricVisualizerAssetAlign.free =>
                    t.music_visualizer_assets_placement_free,
                  LyricVisualizerAssetAlign.left =>
                    t.music_visualizer_assets_placement_left,
                  LyricVisualizerAssetAlign.center =>
                    t.music_visualizer_assets_placement_center,
                  LyricVisualizerAssetAlign.right =>
                    t.music_visualizer_assets_placement_right,
                }),
              ),
          ],
          selected: <LyricVisualizerAssetAlign>{pl.align},
          onSelectionChanged: (Set<LyricVisualizerAssetAlign> v) {
            if (v.isNotEmpty) {
              unawaited(_setPlacement(f, pl.copyWith(align: v.first)));
            }
          },
        ),
        const SizedBox(height: 8),
        Text(t.music_visualizer_assets_placement_vertical),
        const SizedBox(height: 4),
        adaptiveSegmentedButton<LyricVisualizerAssetVerticalAlign>(
          context: context,
          segments: <ButtonSegment<LyricVisualizerAssetVerticalAlign>>[
            for (final LyricVisualizerAssetVerticalAlign a
                in LyricVisualizerAssetVerticalAlign.values)
              ButtonSegment<LyricVisualizerAssetVerticalAlign>(
                value: a,
                label: Text(switch (a) {
                  LyricVisualizerAssetVerticalAlign.free =>
                    t.music_visualizer_assets_placement_free,
                  LyricVisualizerAssetVerticalAlign.top =>
                    t.music_visualizer_assets_placement_top,
                  LyricVisualizerAssetVerticalAlign.center =>
                    t.music_visualizer_assets_placement_center,
                  LyricVisualizerAssetVerticalAlign.bottom =>
                    t.music_visualizer_assets_placement_bottom,
                }),
              ),
          ],
          selected: <LyricVisualizerAssetVerticalAlign>{pl.verticalAlign},
          onSelectionChanged: (Set<LyricVisualizerAssetVerticalAlign> v) {
            if (v.isNotEmpty) {
              unawaited(_setPlacement(f, pl.copyWith(verticalAlign: v.first)));
            }
          },
        ),
        const SizedBox(height: 8),
        _placementSlider(
          file: f,
          label: t.music_visualizer_assets_placement_scale,
          keySuffix: 'scale',
          value: pl.scale,
          min: LyricVisualizerAssetPlacement.minScale,
          max: LyricVisualizerAssetPlacement.maxScale,
          apply: (double v) => pl.copyWith(scale: v),
        ),
        _placementSlider(
          file: f,
          label: t.music_visualizer_assets_placement_opacity,
          keySuffix: 'opacity',
          value: pl.opacity,
          min: 0,
          max: 1,
          apply: (double v) => pl.copyWith(opacity: v),
        ),
        // 逐张摆放时删图放进编辑器：角标删除钮的命中区会盖住大半张缩略图，点图选中容易误删。
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FushiPressScale(
            child: FushiTextButton.icon(
              key: ValueKey<String>(
                'music_visualizer_asset_delete_${_nameOf(f)}',
              ),
              onPressed: _busy ? null : () => unawaited(_delete(f)),
              icon: const FushiSkinGlyph(FushiIcons.delete),
              label: Text(t.music_visualizer_assets_delete),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _add() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final List<String> picked = await widget.pickAssetFiles();
      if (picked.isEmpty) return;
      final LyricVisualizerAssetStore store = await widget.store();
      await store.importFiles(
        widget.spec.style,
        widget.pack,
        picked,
        maxFiles: widget.spec.maxFiles,
      );
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(File f) async {
    final LyricVisualizerAssetStore store = await widget.store();
    await store.delete(widget.spec.style, widget.pack, f);
    await _reload();
  }

  Widget _thumbnail(BuildContext context, File f) {
    final Widget image = ClipRRect(
      borderRadius: FushiM3eShape.smallRadius,
      child: Image.file(
        f,
        width: 64,
        height: 64,
        fit: BoxFit.cover,
        cacheWidth: 128,
        errorBuilder: (BuildContext _, Object _, StackTrace? _) =>
            const SizedBox(width: 64, height: 64),
      ),
    );
    if (widget.spec.placement == null) return image;
    final String name = _nameOf(f);
    final bool selected = name == _editing;
    final Widget framed = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: FushiM3eShape.smallRadius,
        border: selected
            ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
            : null,
      ),
      child: image,
    );
    return FushiPressScale(
      child: FushiSkinSwitch(
        material: (BuildContext context) => Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey<String>('music_visualizer_asset_select_$name'),
            borderRadius: FushiM3eShape.smallRadius,
            onTap: () => setState(() => _editing = selected ? null : name),
            child: framed,
          ),
        ),
        apple: (BuildContext context) => FushiAppleRow(
          key: ValueKey<String>('music_visualizer_asset_select_$name'),
          borderRadius: FushiAppleRadii.of(context).artworkRadius,
          selected: selected,
          selectedBackground: Colors.transparent,
          stateBackground: false,
          onTap: () => setState(() => _editing = selected ? null : name),
          child: framed,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<String> packs = <String>{widget.pack, ..._packs}.toList()
      ..sort();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(child: Text(widget.spec.label())),
              Text(t.music_visualizer_assets_count(n: _files.length)),
            ],
          ),
          if (packs.length > 1)
            Wrap(
              spacing: 8,
              children: <Widget>[
                for (final String p in packs)
                  FushiChoiceChip(
                    key: ValueKey<String>(
                      'music_visualizer_pack_${widget.spec.key}_$p',
                    ),
                    label: Text(p),
                    selected: p == widget.pack,
                    onSelected: (_) => widget.onPackChanged(p),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          if (_files.isEmpty)
            Text(
              t.music_visualizer_assets_empty,
              style: Theme.of(context).textTheme.bodySmall,
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final File f in _files)
                  Stack(
                    children: <Widget>[
                      _thumbnail(context, f),
                      if (widget.spec.placement == null)
                        Positioned(
                          right: -8,
                          top: -8,
                          child: FushiIconButtonControl(
                            key: ValueKey<String>(
                              'music_visualizer_asset_delete_${f.uri.pathSegments.last}',
                            ),
                            tooltip: t.music_visualizer_assets_delete,
                            onPressed: () => unawaited(_delete(f)),
                            icon: const FushiSkinGlyph(
                              FushiIcons.delete,
                              size: 16,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          if (widget.spec.placement != null && _files.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              t.music_visualizer_assets_placement_hint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          for (final File f in _files)
            if (_nameOf(f) == _editing) _placementEditor(context, f),
          const SizedBox(height: 8),
          FushiPressScale(
            child: FushiTextButton.icon(
              key: ValueKey<String>(
                'music_visualizer_asset_add_${widget.spec.key}',
              ),
              onPressed: _busy ? null : () => unawaited(_add()),
              icon: const FushiSkinGlyph(FushiIcons.addImage),
              label: Text(t.music_visualizer_assets_add),
            ),
          ),
        ],
      ),
    );
  }
}
