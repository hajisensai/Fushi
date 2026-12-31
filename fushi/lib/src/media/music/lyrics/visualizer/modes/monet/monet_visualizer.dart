/// 全屏歌词动画样式「莫奈」（移植自 folia-major `src/components/visualizer/monet/`，背景来自
/// `backgrounds/monet/`）。
///
/// 海报式版面：左列是歌手（斜体）、竖线、标题、专辑、歌词栏和一枚描述胶囊；右列是封面
/// 肖像（正方形向画面中间外扩，或带边框的竖长方形）；底部一条频谱。背景是共享背景「莫奈」
/// （`backgrounds/monet_background.dart`，宿主画在样式下面）。换歌时各块按
/// folia 的延时依次滑入。可镜像（肖像在左、文字靠右）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        PointerDeviceKind,
        PointerScrollEvent,
        PointerSignalEvent;
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, RenderObject, RenderProxyBox, RendererBinding;
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/backgrounds/monet_background.dart'
    show kMonetBackgroundId;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_frame.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/monet/monet_audio_overlay.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/monet/monet_floating_decor.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/monet/monet_lyrics_model.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/monet/monet_rail.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/monet/monet_tuning.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 注册项。背景是共享背景「莫奈」（folia 里莫奈样式也是配这个背景），译文由样式自己画。
final LyricVisualizerEntry monetVisualizerEntry = LyricVisualizerEntry(
  mode: LyricVisualizerMode.monet,
  label: () => t.music_visualizer_mode_monet,
  description: () => t.music_visualizer_monet_description,
  icon: FushiIcons.image,
  tunings: monetTuningSpecs,
  background: (LyricVisualizerTuning _) =>
      const LyricVisualizerBackgroundRequest.specific(kMonetBackgroundId),
  sharedSubtitle: false,
  builder: (LyricVisualizerContext c) => MonetVisualizer(context: c),
);

/// 打开素材库（测试换成临时目录）。
@visibleForTesting
Future<LyricVisualizerAssetStore> Function() monetAssetStoreOpener =
    LyricVisualizerAssetStore.open;

/// folia 海报入场缓动 `[0.25, 1, 0.5, 1]`。
const Cubic _kIntroCurve = Cubic(0.25, 1, 0.5, 1);

/// 莫奈样式本体。
class MonetVisualizer extends StatelessWidget {
  const MonetVisualizer({super.key, required this.context});

  final LyricVisualizerContext context;

  @override
  Widget build(BuildContext buildContext) => LyricVisualizerFrame(
    context: context,
    builder: (BuildContext bc, LyricVisualizerTicks ticks) =>
        _MonetStage(visualizer: context, ticks: ticks),
  );
}

class _MonetStage extends StatefulWidget {
  const _MonetStage({required this.visualizer, required this.ticks});

  final LyricVisualizerContext visualizer;
  final LyricVisualizerTicks ticks;

  @override
  State<_MonetStage> createState() => _MonetStageState();
}

class _MonetStageState extends State<_MonetStage>
    with StateResourceScope<_MonetStage> {
  final MonetRailController _rail = MonetRailController();
  late double _introStart = widget.ticks.value.elapsed;

  /// 浮动装饰的粒子（按主题图标缓存）。
  List<IconData>? _decorIcons;
  List<MonetDecorParticle> _decor = const <MonetDecorParticle>[];

  List<MonetDecorParticle> _decorFor(LyricVisualizerTheme? theme) {
    final List<IconData> icons = theme?.glyphIcons ?? const <IconData>[];
    if (_decorIcons == null || !listEquals(_decorIcons, icons)) {
      _decorIcons = icons;
      _decor = buildMonetDecorParticles(icons);
    }
    return _decor;
  }

  late final double _mountStart = widget.ticks.value.elapsed;
  int _lastTimeMs = 0;
  bool _capsuleHovered = false;

  /// chaotic 晃动开始的时刻（null = 没在晃）。
  double? _chaoticSince;

  /// 离开 chaotic 时的姿态与时刻：0.8 秒 easeOut 回正（folia `{ duration: 0.8, ease: 'easeOut' }`）。
  (double, double, double) _calmFrom = (0, 0, 0);
  double _calmSince = -1e9;
  (double, double, double) _lastShake = (0, 0, 0);

  /// 肖像这一帧的晃动：chaotic 时 9 秒一圈（从进入 chaotic 起算，首圈延后 0.2 秒），离开后从
  /// 当时的姿态缓回 0。
  (double, double, double) _shakeAt(double now, bool chaotic) {
    if (chaotic) {
      final double since = _chaoticSince ??= now;
      return _lastShake = monetChaoticShake(now - since);
    }
    if (_chaoticSince != null) {
      _chaoticSince = null;
      _calmFrom = _lastShake;
      _calmSince = now;
    }
    return _lastShake = monetCalmShake(_calmFrom, now - _calmSince);
  }

  /// 自定义肖像（素材包里最后导入的图）；[_portraitPackKey] 是已经去读的包。
  String? _customPortrait;
  String? _portraitPackKey;

  @override
  void initState() {
    super.initState();
    _lastTimeMs = widget.ticks.value.timeMs;
    listenTo(widget.ticks, _onTick, slot: #ticks);
  }

  @override
  void didUpdateWidget(covariant _MonetStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ticks, widget.ticks)) {
      listenTo(widget.ticks, _onTick, slot: #ticks);
    }
    final LyricVisualizerContext a = oldWidget.visualizer;
    final LyricVisualizerContext b = widget.visualizer;
    if (a.seed != b.seed || !identical(a.timeline, b.timeline)) {
      // 换歌：海报整组重新入场（folia introKey），歌词栏直接就位。
      _rail.reset();
      _introStart = widget.ticks.value.elapsed;
    }
  }

  void _onTick() {
    final int now = widget.ticks.value.timeMs;
    // 从尾部跳回开头（单曲循环）也重播入场。
    if (_lastTimeMs > 2000 && now < 100) {
      _introStart = widget.ticks.value.elapsed;
    }
    _lastTimeMs = now;
  }

  @override
  void dispose() {
    _rail.dispose();
    super.dispose();
  }

  /// 需要自定义肖像时（选了自定义，或封面缺失时的回落）读一次素材包。
  void _ensureCustomPortrait(MonetConfig cfg, MusicCoverSource? cover) {
    final bool needed =
        cfg.showPortrait && (cfg.portraitSource == 'custom' || cover == null);
    if (!needed || _portraitPackKey == cfg.portraitPack) return;
    final String pack = cfg.portraitPack;
    _portraitPackKey = pack;
    unawaited(() async {
      String? found;
      try {
        final LyricVisualizerAssetStore store = await monetAssetStoreOpener();
        final List<File> files = await store.list(kMonetAssetStyle, pack);
        if (files.isNotEmpty) found = files.last.path;
      } on Object {
        // 素材目录不可用（无存储权限 / 测试环境）：按没有自定义图处理。
        found = null;
      }
      if (!mounted || _portraitPackKey != pack) return;
      if (found != _customPortrait) setState(() => _customPortrait = found);
    }());
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.ticks,
    builder: (BuildContext c, Widget? _) => LayoutBuilder(
      builder: (BuildContext lc, BoxConstraints box) =>
          _buildStage(widget.ticks.value, box.biggest),
    ),
  );

  Widget _buildStage(LyricVisualizerTick tick, Size size) {
    final LyricVisualizerContext v = widget.visualizer;
    final LyricVisualizerPalette pal = v.palette;
    final MonetConfig cfg = MonetConfig.from(v.tuning);
    _ensureCustomPortrait(cfg, v.cover);
    final bool motion = v.motion;
    final double w = size.width;
    final double h = size.height;
    if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
      return const SizedBox.shrink();
    }

    double intro(double delay, double duration, [double? from]) {
      if (!motion) return 1;
      final double p =
          ((tick.elapsed - (from ?? _introStart) - delay) / duration).clamp(
            0.0,
            1.0,
          );
      return _kIntroCurve.transform(p);
    }

    final double fs = cfg.fontScale * v.fontScale;
    final double ls = monetLargeScreenScale(w);
    final double lyricFont = monetLyricFontPx(w, fs);
    final double inactiveFont = monetInactiveFontPx(w, fs);
    // 副字幕字号再乘全局字幕字号倍数（folia subtitleFontScale）。
    final double translationFont =
        monetTranslationFontPx(w, fs) * v.subtitle.effectiveFontScale;
    final bool mirrored = cfg.mirrored;
    final double side = mirrored ? -1 : 1;
    final bool showPortrait = cfg.showPortrait && monetShowsPortrait(w);

    final double rowW = math.min(
      w,
      (kMonetRowBaseMaxWidthPx * ls).roundToDouble(),
    );
    final double portraitColW = showPortrait
        ? monetClamp(
            220,
            w * 0.28,
            (kMonetPortraitBaseMaxPx * ls).roundToDouble(),
          )
        : 0;
    final double textColW = math.max(0, rowW - portraitColW);
    final double padX = monetTextPadX(w);
    final double padY = monetTextPadY(w);
    final double colContentW = math.max(0, textColW - padX * 2);
    final double glow = monetGlowBufferPx(lyricFont);
    final double railBoxW = math.min(
      colContentW + glow * 2,
      (kMonetRailBaseMaxWidthPx * ls).roundToDouble(),
    );
    final double railW = math.max(0, railBoxW - glow * 2);
    final double railH = monetRailHeightPx(h, lyricFont, ls);
    final double innerW = monetClamp(
      210,
      w * 0.26,
      (kMonetPortraitInnerBaseMaxPx * ls).roundToDouble(),
    );
    // 标题右侧要给外扩的正方形封面 / 拖过去的偏移让出位置（folia headerMaxWidth）。
    final double bleed = showPortrait && cfg.squarePortrait
        ? kMonetSquareBleed * innerW - 48
        : 0;
    final double shift = showPortrait
        ? math.min(0.0, cfg.portraitOffsetX).abs()
        : 0;
    final double headerMaxW = math.max(
      192,
      colContentW - math.max(0, bleed) - shift,
    );

    final Color primary = pal.text;
    final TextAlign align = mirrored ? TextAlign.right : TextAlign.left;
    final CrossAxisAlignment cross = mirrored
        ? CrossAxisAlignment.end
        : CrossAxisAlignment.start;

    final String artist = (v.artist?.trim().isNotEmpty ?? false)
        ? v.artist!.trim()
        : 'Monet';
    final String album = (v.album?.trim().isNotEmpty ?? false)
        ? v.album!.trim()
        : 'Monet';
    final String title = (v.title?.trim().isNotEmpty ?? false)
        ? v.title!.trim()
        : 'Monet';

    final double titleFont = monetClamp(23.2, w * 0.033, 44.8 * ls);
    final double aArtist = intro(0.15, 1.2);
    final double aLine = intro(0.5, 1.5);
    final double aTitle = intro(0.3, 1.3);
    final double aRail = intro(0.65, 1.2);
    final double aDesc = intro(0.95, 1.0);
    final double aAudio = intro(0.8, 1.2);
    final double aPortrait = intro(0.25, 1.6, _mountStart);

    TextStyle trackStyle(FontWeight fallback) => v.subtitle.applyFont(
      v.hostFont.style.copyWith(fontWeight: v.fontWeightOr(fallback)),
      v.theme,
      v.hostFont,
    );

    final Widget header = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: headerMaxW),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: cross,
        children: <Widget>[
          Opacity(
            opacity: aArtist,
            child: Transform.translate(
              offset: Offset(-30 * side * (1 - aArtist), -10 * (1 - aArtist)),
              child: Text(
                artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: align,
                style: TextStyle(
                  color: primary.withValues(alpha: 0.96),
                  fontSize: monetClamp(16, w * 0.018, 28.8 * ls),
                  fontStyle: FontStyle.italic,
                  // Tailwind 预检的正文行高 1.5。
                  height: 1.5,
                  letterSpacing: 0,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Transform(
            alignment: Alignment.topCenter,
            transform: Matrix4.diagonal3Values(1, aLine, 1),
            child: Container(
              width: 1,
              height: 56,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(1),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    primary.withValues(alpha: 0.72),
                    primary.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );

    final Widget titleBlock = Opacity(
      opacity: aTitle,
      child: Transform.translate(
        offset: Offset(-40 * side * (1 - aTitle), 0),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: headerMaxW),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: cross,
            children: <Widget>[
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: align,
                style: TextStyle(
                  color: primary,
                  fontSize: titleFont,
                  fontWeight: FontWeight.w600,
                  height: 1.06,
                  letterSpacing: 0,
                  shadows: <Shadow>[
                    Shadow(
                      offset: const Offset(0, 14),
                      blurRadius: 36,
                      color: pal.background.withValues(alpha: 0.28),
                    ),
                  ],
                ),
              ),
              // `space-y-1` 4px，加上标题下内边距 0.25em 减回的 0.12em 余下的 0.13em。
              SizedBox(height: 4 + titleFont * 0.13),
              Text(
                album.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: align,
                style: TextStyle(
                  color: pal.secondary.withValues(alpha: 0.84),
                  fontSize: 14,
                  // `text-sm`：14px / 20px。
                  height: 20 / 14,
                  letterSpacing: 0,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final Widget rail = Opacity(
      opacity: aRail,
      child: Transform.translate(
        offset: Offset(0, 20 * (1 - aRail)),
        child: SizedBox(
          width: railW,
          height: railH,
          child: _railInput(
            v: v,
            child: CustomPaint(
              painter: MonetRailPainter(
                controller: _rail,
                frame: MonetRailFrame(
                  runtime: v.runtime,
                  timeMs: tick.timeMs,
                  now: tick.elapsed,
                  motion: motion,
                  palette: pal,
                  fontPx: lyricFont,
                  inactiveScale: monetInactiveScale(lyricFont, inactiveFont),
                  translationFontPx: translationFont,
                  alignEnd: mirrored,
                  theme: v.theme,
                  keywordColoring: cfg.keywordColoring,
                  // folia `resolveThemeFontWeight(theme, 600 / 500)` + 主题字体。
                  textStyle: v.applyThemeFont(
                    const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  // 副字幕字体按全局字幕偏好（跟随歌词 = 主题字体）。
                  trackStyle: trackStyle(FontWeight.w500),
                  secondaryTrackStyle: trackStyle(
                    kLyricVisualizerSecondarySubtitleWeight,
                  ),
                  subtitle: v.subtitle,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final List<Widget> column = <Widget>[
      header,
      const SizedBox(height: 12),
      titleBlock,
      const SizedBox(height: 24),
      Flexible(child: rail),
      if (cfg.descriptionVisibility != 'hidden')
        _capsule(
          pal,
          cfg.descriptionVisibility == 'always',
          aDesc,
          motion,
          monetCapsuleLabel(
            custom: cfg.customDescription,
            theme: v.theme,
            fallback: t.music_visualizer_mode_monet,
          ),
        ),
    ];

    final Widget textColumn = SizedBox(
      width: textColW,
      height: h,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: padX, vertical: padY),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: cross,
          children: column,
        ),
      ),
    );

    final List<Widget> row = <Widget>[
      textColumn,
      if (showPortrait)
        _portraitColumn(
          v: v,
          cfg: cfg,
          width: w,
          height: h,
          colW: portraitColW,
          innerW: innerW,
          side: side,
          appear: aPortrait,
          shake: motion
              ? _shakeAt(
                  tick.elapsed,
                  v.intensity == LyricVisualizerIntensity.chaotic,
                )
              : (0, 0, 0),
        ),
    ];

    final List<MonetDecorParticle> decor = _decorFor(v.theme);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 浮动装饰在文字与肖像下面（folia z-5 < z-10），入场 2.2 秒 easeOut 淡入。
        if (decor.isNotEmpty)
          IgnorePointer(
            child: CustomPaint(
              size: Size.infinite,
              painter: MonetFloatingDecorPainter(
                particles: decor,
                color: pal.secondary,
                seconds: tick.elapsed - _introStart,
                still: !motion,
                fade: motion
                    ? Curves.easeOut.transform(
                        ((tick.elapsed - _introStart) / 2.2).clamp(0.0, 1.0),
                      )
                    : 1,
              ),
            ),
          ),
        Center(
          child: SizedBox(
            width: rowW,
            height: h,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: mirrored ? row.reversed.toList() : row,
            ),
          ),
        ),
        if (cfg.showAudio)
          Positioned(
            bottom: 0,
            left: mirrored ? null : 0,
            right: mirrored ? 0 : null,
            width: math.min(450, w * 0.55),
            height: 40,
            child: Opacity(
              opacity: aAudio,
              child: Transform.translate(
                offset: Offset(0, 15 * (1 - aAudio)),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: monetAudioPadX(w)),
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: () {
                      final LyricVisualizerAudioFrame a = v.audioFrameAt(
                        tick.timeMs,
                      );
                      return MonetAudioPainter(
                        color: primary,
                        line: cfg.audioLine,
                        still: !motion,
                        bands: monetAudioBands(a),
                        power: a.power,
                        seconds: tick.elapsed,
                      );
                    }(),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 歌词栏的输入（folia `MonetLyricsRail` 的 wheel / touch 监听与 `MonetRailLine` 的点击）：
  /// 滚轮 / 触摸拖动翻行、停手 1.8 秒回到当前句；点一行跳到这一句开头。只有点在行上才吃点击，
  /// 栏里空白处的点击照常交给宿主（点画面退出）。
  Widget _railInput({
    required LyricVisualizerContext v,
    required Widget child,
  }) {
    double now() => widget.ticks.value.elapsed;
    final ValueChanged<int>? seek = v.onSeek;
    Widget painted = RepaintBoundary(child: child);
    if (seek != null) {
      painted = _MonetLineHit(
        hit: (Offset p) => _rail.lineAt(p, now()) != null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (TapUpDetails d) {
            final int? index = _rail.lineAt(d.localPosition, now());
            if (index == null || index >= v.runtime.lines.length) return;
            final int at = v.audioTimeOf(v.runtime.lines[index].startMs);
            seek(at < 0 ? 0 : at);
            _rail.seeked();
          },
          child: painted,
        ),
      );
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: (PointerSignalEvent e) {
        if (e is! PointerScrollEvent) return;
        GestureBinding.instance.pointerSignalResolver.register(
          e,
          (PointerSignalEvent ev) =>
              _rail.wheel((ev as PointerScrollEvent).scrollDelta.dy, now()),
        );
      },
      onPointerDown: (PointerDownEvent e) {
        if (e.kind == PointerDeviceKind.touch) {
          _rail.touchStart(e.localPosition.dy, now());
        }
      },
      onPointerMove: (PointerMoveEvent e) {
        if (e.kind == PointerDeviceKind.touch) {
          _rail.touchMove(e.localPosition.dy, now());
        }
      },
      onPointerUp: (PointerUpEvent e) {
        if (e.kind == PointerDeviceKind.touch) _rail.touchEnd(now());
      },
      onPointerCancel: (PointerCancelEvent e) {
        if (e.kind == PointerDeviceKind.touch) _rail.touchEnd(now());
      },
      child: painted,
    );
  }

  /// 描述胶囊：自动隐藏时鼠标移上去才出现，没有鼠标的设备常显（folia `[@media(hover:none)]`）。
  Widget _capsule(
    LyricVisualizerPalette pal,
    bool always,
    double appear,
    bool motion,
    String label,
  ) {
    final bool hasMouse =
        RendererBinding.instance.mouseTracker.mouseIsConnected;
    final bool visible = always || _capsuleHovered || !hasMouse;
    return Opacity(
      opacity: appear,
      child: Transform.translate(
        offset: Offset(0, 10 * (1 - appear)),
        child: Transform.scale(
          scale: 0.9 + 0.1 * appear,
          child: MouseRegion(
            opaque: false,
            onEnter: (_) => setState(() => _capsuleHovered = true),
            onExit: (_) => setState(() => _capsuleHovered = false),
            child: Padding(
              // folia 的 hover 区比胶囊大一圈（before:-inset-x-6 -bottom-6）。
              padding: const EdgeInsets.only(top: 16),
              child: AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: motion
                    ? fushiMotionDuration(context, Durations.short4)
                    : Duration.zero,
                // `backdrop-blur-md`：胶囊后面的画面模糊 12px（只裁胶囊这一小块）。
                child: _MonetFrostedBox(
                  radius: BorderRadius.circular(999),
                  sigma: 12,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: pal.text.withValues(alpha: 0.16)),
                    color: pal.background.withValues(alpha: 0.18),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: pal.accent,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          label.toUpperCase(),
                          style: TextStyle(
                            color: pal.text.withValues(alpha: 0.9),
                            fontSize: 12,
                            // `text-xs`：12px / 16px。
                            height: 16 / 12,
                            letterSpacing: 0,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 正在显示的肖像的宽 / 高；没有图时按正方形。
  double _portraitAspect = 1;

  void _onPortraitAspect(double aspect) {
    if (aspect != _portraitAspect) setState(() => _portraitAspect = aspect);
  }

  Widget _portraitColumn({
    required LyricVisualizerContext v,
    required MonetConfig cfg,
    required double width,
    required double height,
    required double colW,
    required double innerW,
    required double side,
    required double appear,
    required (double, double, double) shake,
  }) {
    final LyricVisualizerPalette pal = v.palette;
    final double edge = monetPortraitEdgePad(width);
    final double avail = math.max(0, colW - 12 - edge);
    final double inner = math.min(innerW, avail);
    final Widget image = _MonetPortraitImage(
      source: monetPortraitSource(
        source: cfg.portraitSource,
        cover: v.cover,
        custom: _customPortrait,
      ),
      motion: v.motion,
      now: widget.ticks.value.elapsed,
      onAspect: _onPortraitAspect,
    );
    // 换到比例不同的图时框跟着交叉淡入一起变形。
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _portraitAspect),
      duration: fushiMotionDuration(context, kMonetPortraitFade),
      curve: Curves.easeInOut,
      builder: (BuildContext context, double aspect, Widget? child) =>
          _portraitFrameColumn(
            pal: pal,
            cfg: cfg,
            width: width,
            height: height,
            colW: colW,
            inner: inner,
            side: side,
            appear: appear,
            shake: shake,
            aspect: aspect,
            image: child!,
          ),
      child: image,
    );
  }

  Widget _portraitFrameColumn({
    required LyricVisualizerPalette pal,
    required MonetConfig cfg,
    required double width,
    required double height,
    required double colW,
    required double inner,
    required double side,
    required double appear,
    required (double, double, double) shake,
    required double aspect,
    required Widget image,
  }) {
    final bool mirrored = cfg.mirrored;
    final double edge = monetPortraitEdgePad(width);
    final Size size = monetPortraitFrameSize(
      square: cfg.squarePortrait,
      inner: inner,
      stageHeight: height,
      aspect: aspect,
    );
    Widget frame;
    if (cfg.squarePortrait) {
      frame = SizedBox(
        width: inner,
        height: size.height,
        child: OverflowBox(
          minWidth: size.width,
          maxWidth: size.width,
          minHeight: size.height,
          maxHeight: size.height,
          // 朝画面中间外扩，靠屏幕边的一侧与竖长方形对齐。
          alignment: mirrored ? Alignment.centerLeft : Alignment.centerRight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(32),
              color: pal.text.withValues(alpha: 0.08),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  offset: const Offset(0, 36),
                  blurRadius: 80,
                  color: pal.background.withValues(alpha: 0.45),
                ),
                BoxShadow(
                  offset: const Offset(0, 20),
                  blurRadius: 42,
                  color: pal.accent.withValues(alpha: 0.22),
                ),
                BoxShadow(
                  spreadRadius: 1,
                  color: pal.text.withValues(alpha: 0.06),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(32),
              child: image,
            ),
          ),
        ),
      );
    } else {
      frame = SizedBox(
        width: size.width,
        height: size.height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(34.4),
            boxShadow: <BoxShadow>[
              BoxShadow(
                offset: const Offset(0, 24),
                blurRadius: 60,
                color: pal.background.withValues(alpha: 0.35),
              ),
            ],
          ),
          // `backdrop-blur-sm`：框边一圈透出来的画面模糊 4px。
          child: _MonetFrostedBox(
            radius: BorderRadius.circular(34.4),
            sigma: 4,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(34.4),
              border: Border.all(color: pal.text.withValues(alpha: 0.1)),
              color: pal.background.withValues(alpha: 0.15),
            ),
            child: Padding(
              padding: const EdgeInsets.all(kMonetRectPortraitInset),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(29.6),
                child: ColoredBox(
                  color: pal.text.withValues(alpha: 0.08),
                  child: image,
                ),
              ),
            ),
          ),
        ),
      );
    }
    final (double sx, double sy, double sr) = shake;
    final Widget moved = Transform.translate(
      offset: Offset(cfg.portraitOffsetX * side, 0),
      child: sx == 0 && sy == 0 && sr == 0
          ? frame
          : Transform(
              alignment: Alignment.center,
              transform: Matrix4.translationValues(sx, sy, 0)
                ..rotateZ(sr * math.pi / 180),
              child: frame,
            ),
    );
    final Widget entering = Opacity(
      opacity: appear,
      child: Transform(
        alignment: Alignment.center,
        transform: Matrix4.translationValues(50 * side * (1 - appear), 0, 0)
          ..rotateZ(side * (1 - appear) * math.pi / 180)
          ..scaleByDouble(0.95 + 0.05 * appear, 0.95 + 0.05 * appear, 1, 1),
        child: moved,
      ),
    );
    return SizedBox(
      width: colW,
      height: height,
      child: Padding(
        padding: EdgeInsets.only(
          left: mirrored ? edge : 12,
          right: mirrored ? 12 : edge,
        ),
        child: Align(
          alignment: width >= 1024
              ? (mirrored ? Alignment.centerLeft : Alignment.centerRight)
              : Alignment.center,
          child: entering,
        ),
      ),
    );
  }
}

/// 毛玻璃底：只在 [radius] 圆角框里模糊后面的画面（CSS `backdrop-filter: blur()`），再画
/// [decoration]。模糊半径 = CSS 的 px（标准差）。
class _MonetFrostedBox extends StatelessWidget {
  const _MonetFrostedBox({
    required this.radius,
    required this.sigma,
    required this.decoration,
    required this.child,
  });

  final BorderRadius radius;
  final double sigma;
  final BoxDecoration decoration;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: radius,
    child: BackdropFilter(
      filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      child: DecoratedBox(decoration: decoration, child: child),
    ),
  );
}

/// 只有 [hit] 说点在行上时才参与命中测试：栏里空白处的点击落到宿主上。
class _MonetLineHit extends SingleChildRenderObjectWidget {
  const _MonetLineHit({required this.hit, super.child});

  final bool Function(Offset local) hit;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMonetLineHit(hit);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMonetLineHit renderObject,
  ) => renderObject.hit = hit;
}

class _RenderMonetLineHit extends RenderProxyBox {
  _RenderMonetLineHit(this.hit);

  bool Function(Offset local) hit;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hit(position) && super.hitTest(result, position: position);
}

/// 肖像叠层里的一张图（folia `MonetPortraitLayer`）。
class _PortraitLayer {
  _PortraitLayer(
    this.key,
    this.source,
    this.image,
    this.from,
    this.to,
    this.since,
  );

  final int key;
  final MusicCoverSource source;
  final ImageProvider image;
  double from;
  double to;
  double since;

  double opacityAt(double now, double fade) {
    if (fade <= 0) return to;
    final double p = ((now - since) / fade).clamp(0.0, 1.0);
    return from + (to - from) * Curves.easeInOut.transform(p);
  }

  void retarget(double target, double now, double fade) {
    if (to == target) return;
    from = opacityAt(now, fade);
    to = target;
    since = now;
  }
}

/// 封面肖像的交叉淡入（folia `MonetPortraitImage` + `monetPortraitCrossfade.ts`）：新封面先在
/// 屏外解码好，再叠到正在显示的封面上面 0.9 秒 easeInOut 淡入，下面的不动、等最上面一张完全不透明
/// 后一起拿掉（框里永远不空、也不透出底色）；连续切歌时一层层往上叠，最多 4 层。没有封面时整叠
/// 淡到 0 但留着，下一张从它上面淡入。解码失败的图不入叠，保留正在显示的那张。
class _MonetPortraitImage extends StatefulWidget {
  const _MonetPortraitImage({
    required this.source,
    required this.motion,
    required this.now,
    required this.onAspect,
  });

  /// 新图解码好、开始显示时报它的宽 / 高。
  final ValueChanged<double> onAspect;
  final MusicCoverSource? source;
  final bool motion;

  /// 墙钟秒数（宿主每帧重建时带进来，淡入按它推进）。
  final double now;

  @override
  State<_MonetPortraitImage> createState() => _MonetPortraitImageState();
}

class _MonetPortraitImageState extends State<_MonetPortraitImage> {
  final List<_PortraitLayer> _layers = <_PortraitLayer>[];
  MusicCoverSource? _wanted;
  int _nextKey = 0;

  double get _fade => widget.motion ? kMonetPortraitFadeSeconds : 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _want(widget.source);
  }

  @override
  void didUpdateWidget(covariant _MonetPortraitImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _want(widget.source);
  }

  /// 已解码的图同步取到尺寸（[precacheImage] 刚放进缓存）。
  void _reportAspect(ImageProvider provider) {
    final ImageStream stream = provider.resolve(
      createLocalImageConfiguration(context),
    );
    late final ImageStreamListener listener;
    listener = ImageStreamListener((ImageInfo info, bool _) {
      final double aspect = info.image.width / info.image.height;
      info.dispose();
      stream.removeListener(listener);
      if (mounted) widget.onAspect(aspect);
    }, onError: (Object _, StackTrace? _) {});
    stream.addListener(listener);
  }

  void _want(MusicCoverSource? source) {
    if (source == _wanted) return;
    _wanted = source;
    final double target = source == null ? 0 : 1;
    for (final _PortraitLayer l in _layers) {
      l.retarget(target, widget.now, _fade);
    }
    final ImageProvider? provider = lyricVisualizerCoverProvider(source);
    if (source == null || provider == null) return;
    unawaited(
      precacheImage(
        provider,
        context,
        onError: (Object _, StackTrace? _) {},
      ).then((_) {
        if (!mounted || _wanted != source) return;
        // folia `pushMonetPortraitLayer`：要的就是最上面那张时不重叠。
        if (_layers.isNotEmpty && _layers.last.source == source) return;
        _reportAspect(provider);
        setState(() {
          _layers.add(
            _PortraitLayer(_nextKey++, source, provider, 0, 1, widget.now),
          );
          while (_layers.length > kMonetPortraitMaxLayers) {
            _layers.removeAt(0);
          }
        });
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double now = widget.now;
    final double fade = _fade;
    // folia `settleMonetPortraitLayers`：最上面一张淡满之后，下面的全拿掉。
    if (_layers.length > 1) {
      final _PortraitLayer top = _layers.last;
      if (top.to >= 1 && top.opacityAt(now, fade) >= 1) {
        _layers.removeRange(0, _layers.length - 1);
      }
    }
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        for (final _PortraitLayer l in _layers)
          Opacity(
            key: ValueKey<int>(l.key),
            opacity: l.opacityAt(now, fade).clamp(0.0, 1.0),
            child: Image(
              image: l.image,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              gaplessPlayback: true,
            ),
          ),
      ],
    );
  }
}
