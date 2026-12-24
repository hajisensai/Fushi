import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/video/video_m3e_chrome.dart'
    show videoM3eFormatTime;

// Apple 外观底部控制区的排版件与进度条。玻璃由调用方用 `VideoGlassSurface` 垫在
// 背后；进度条走公共滑块 [FushiSlider]。

/// 底部条的一行：前导簇 · 已播时间 · 进度条道 · 剩余时间 · 后随簇（macOS 单行条）；
/// 触屏只用前导 / 后随两簇（中间留空）。
///
/// 一次布局分宽、不回读上一帧：先给前导簇（播放 / ±10 / 学习键，比后随簇重要）
/// 足额宽度（只给后随簇留一个按钮位放「⋯」），再把剩下的给后随簇，最后进度条道吃
/// 余量且不小于 [minLaneWidth]。两簇都是 `VideoControlBar(fill: false)`：拿到的宽度
/// 不够时自己按优先级把按钮收进「⋯」，与其它控制条同一判据。
class VideoAppleBarRow extends StatelessWidget {
  const VideoAppleBarRow({
    super.key,
    required this.leading,
    required this.trailing,
    this.elapsed,
    this.lane,
    this.remaining,
    required this.gap,
    required this.minLaneWidth,
    required this.trailingReserve,
  });

  final Widget leading;
  final Widget trailing;

  /// 已播时间；null = 不显示（用户把时间指示器移出了播放器）。
  final Widget? elapsed;

  /// 进度条道；null = 中段留空（触屏：进度条在上一行）。
  final Widget? lane;

  /// 剩余时间。
  final Widget? remaining;

  /// 相邻件之间的间距。
  final double gap;

  /// 进度条道的最小宽度（窄窗下先收后随簇的按钮，不把进度条压没）。
  final double minLaneWidth;

  /// 给后随簇保底的宽度（至少放得下「⋯」）。
  final double trailingReserve;

  @override
  Widget build(BuildContext context) {
    return CustomMultiChildLayout(
      delegate: _VideoAppleBarRowDelegate(
        gap: gap,
        minLaneWidth: minLaneWidth,
        trailingReserve: trailingReserve,
        rtl: Directionality.of(context) == TextDirection.rtl,
      ),
      children: <Widget>[
        LayoutId(id: _BarSlot.leading, child: leading),
        if (elapsed != null) LayoutId(id: _BarSlot.elapsed, child: elapsed!),
        if (lane != null) LayoutId(id: _BarSlot.lane, child: lane!),
        if (remaining != null)
          LayoutId(id: _BarSlot.remaining, child: remaining!),
        LayoutId(id: _BarSlot.trailing, child: trailing),
      ],
    );
  }
}

enum _BarSlot { leading, elapsed, lane, remaining, trailing }

class _VideoAppleBarRowDelegate extends MultiChildLayoutDelegate {
  _VideoAppleBarRowDelegate({
    required this.gap,
    required this.minLaneWidth,
    required this.trailingReserve,
    required this.rtl,
  });

  final double gap;
  final double minLaneWidth;
  final double trailingReserve;
  final bool rtl;

  @override
  void performLayout(Size size) {
    final double w = size.width;
    final double h = size.height;
    Size loose(_BarSlot id, double maxWidth) => layoutChild(
      id,
      BoxConstraints(maxWidth: math.max(0, maxWidth), maxHeight: h),
    );

    final Size elapsed = hasChild(_BarSlot.elapsed)
        ? loose(_BarSlot.elapsed, w)
        : Size.zero;
    final Size remaining = hasChild(_BarSlot.remaining)
        ? loose(_BarSlot.remaining, w)
        : Size.zero;
    final bool hasLane = hasChild(_BarSlot.lane);
    final double labels =
        (elapsed.width > 0 ? elapsed.width + gap : 0) +
        (remaining.width > 0 ? remaining.width + gap : 0);
    final double budget = w - labels - minLaneWidth - 2 * gap;
    final Size leading = loose(_BarSlot.leading, budget - trailingReserve);
    final Size trailing = loose(_BarSlot.trailing, budget - leading.width);

    double y(Size s) => (h - s.height) / 2;
    // 从行首（LTR 左 / RTL 右）往行尾排。
    double place(_BarSlot id, Size s, double start) {
      positionChild(id, Offset(rtl ? w - start - s.width : start, y(s)));
      return start + s.width;
    }

    double cursor = place(_BarSlot.leading, leading, 0) + gap;
    if (elapsed.width > 0) {
      cursor = place(_BarSlot.elapsed, elapsed, cursor) + gap;
    }
    final double trailingStart = w - trailing.width;
    place(_BarSlot.trailing, trailing, trailingStart);
    double laneEnd = trailingStart - gap;
    if (remaining.width > 0) {
      final double remStart = laneEnd - remaining.width;
      place(_BarSlot.remaining, remaining, remStart);
      laneEnd = remStart - gap;
    }
    if (hasLane) {
      final double laneWidth = math.max(0, laneEnd - cursor);
      final Size lane = layoutChild(
        _BarSlot.lane,
        BoxConstraints.tightFor(width: laneWidth, height: h),
      );
      place(_BarSlot.lane, lane, cursor);
    }
  }

  @override
  bool shouldRelayout(_VideoAppleBarRowDelegate oldDelegate) =>
      oldDelegate.gap != gap ||
      oldDelegate.minLaneWidth != minLaneWidth ||
      oldDelegate.trailingReserve != trailingReserve ||
      oldDelegate.rtl != rtl;
}

/// 播放进度条：公共滑块（Apple 下是库的 `GlassSlider`，圆钮按住时浮成玻璃透镜）接
/// media_kit [Player]。点按 / 拖动跳转，缓冲段画成次级轨道。只服务 Apple 外观。
///
/// 不参与焦点：方向键归整页的视频快捷键表。
class VideoAppleSeekBar extends StatefulWidget {
  const VideoAppleSeekBar({
    super.key,
    required this.player,
    required this.seekOnDrag,
    required this.onSeekStart,
    required this.onSeekEnd,
    required this.onSeekDispatched,
    required this.onHover,
  });

  final Player player;

  /// 拖动途中就跟着跳（false = 松手才跳一次）。
  final bool seekOnDrag;
  final VoidCallback onSeekStart;
  final ValueChanged<Duration> onSeekEnd;
  final ValueChanged<Future<void>> onSeekDispatched;

  /// 悬停处的比例；移出为 null。
  final ValueChanged<double?> onHover;

  @override
  State<VideoAppleSeekBar> createState() => _VideoAppleSeekBarState();
}

class _VideoAppleSeekBarState extends State<VideoAppleSeekBar>
    with StateResourceScope<VideoAppleSeekBar> {
  late Duration _position = widget.player.state.position;
  late Duration _duration = widget.player.state.duration;
  late Duration _buffer = widget.player.state.buffer;

  /// 正在拖的比例；null = 没在拖。
  double? _drag;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(VideoAppleSeekBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.player, widget.player)) return;
    _position = widget.player.state.position;
    _duration = widget.player.state.duration;
    _buffer = widget.player.state.buffer;
    _drag = null;
    _listen();
  }

  void _listen() {
    ownSubscription(
      widget.player.stream.position.listen((Duration p) {
        // 按 200 ms 一格画：一秒 5 次足够顺滑，还在同一格里就不重建。
        if (_sameStep(p, _position, 200)) return;
        if (_drag == null) setState(() => _position = p);
      }),
      slot: #position,
    );
    ownSubscription(
      widget.player.stream.duration.listen(
        (Duration d) => setState(() => _duration = d),
      ),
      slot: #duration,
    );
    ownSubscription(
      widget.player.stream.buffer.listen((Duration b) {
        if (_sameStep(b, _buffer, 500)) return;
        setState(() => _buffer = b);
      }),
      slot: #buffer,
    );
  }

  /// 两个时刻是否落在进度条的同一格（一格 [stepMs] 毫秒）里。
  static bool _sameStep(Duration a, Duration b, int stepMs) =>
      a.inMilliseconds ~/ stepMs == b.inMilliseconds ~/ stepMs;

  double _fraction(Duration d) => _duration > Duration.zero
      ? (d.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
      : 0;

  void _seek(double fraction) =>
      widget.onSeekDispatched(widget.player.seek(_duration * fraction));

  void _hover(PointerEvent event) {
    final double inset = fushiAppleSliderTrackInset(context);
    final double width = context.size!.width - inset * 2;
    if (width <= 0) return;
    widget.onHover(((event.localPosition.dx - inset) / width).clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: MouseRegion(
      onEnter: _hover,
      onHover: _hover,
      onExit: (_) => widget.onHover(null),
      child: FushiSlider(
        value: _drag ?? _fraction(_position),
        secondaryTrackValue: _fraction(_buffer),
        activeColor: const Color(0xFFFFFFFF),
        inactiveColor: const Color(0x4DFFFFFF),
        secondaryActiveColor: const Color(0x4DFFFFFF),
        onChangeStart: (_) => widget.onSeekStart(),
        onChanged: _duration > Duration.zero
            ? (double v) {
                setState(() => _drag = v);
                if (widget.seekOnDrag) _seek(v);
              }
            : null,
        onChangeEnd: (double v) {
          final Duration target = _duration * v;
          // 先报落点再跳：字幕与位置保持都以落点为准。
          widget.onSeekEnd(target);
          setState(() {
            _position = target;
            _drag = null;
          });
          _seek(v);
        },
      ),
    ),
  );
}

/// 进度条两端的时间（AVKit：左已播、右「−剩余」），等宽数字。
///
/// 接 media_kit [Player] 的位置 / 时长流，只在显示的秒数变化时重建。
class VideoAppleTimeLabel extends StatefulWidget {
  const VideoAppleTimeLabel({
    super.key,
    required this.player,
    required this.style,
    required this.remaining,
  });

  final Player player;
  final TextStyle style;

  /// true = 「−剩余」，false = 已播。
  final bool remaining;

  @override
  State<VideoAppleTimeLabel> createState() => _VideoAppleTimeLabelState();
}

class _VideoAppleTimeLabelState extends State<VideoAppleTimeLabel>
    with StateResourceScope<VideoAppleTimeLabel> {
  late Duration _position = _floor(widget.player.state.position);
  late Duration _duration = widget.player.state.duration;

  static Duration _floor(Duration d) => Duration(seconds: d.inSeconds);

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    ownSubscription(
      widget.player.stream.position.listen((Duration p) {
        final Duration next = _floor(p);
        if (next != _position && mounted) setState(() => _position = next);
      }),
      slot: #position,
    );
    ownSubscription(
      widget.player.stream.duration.listen((Duration d) {
        if (d != _duration && mounted) setState(() => _duration = d);
      }),
      slot: #duration,
    );
  }

  @override
  void didUpdateWidget(VideoAppleTimeLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player)) {
      _position = _floor(widget.player.state.position);
      _duration = widget.player.state.duration;
      _listen();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      videoAppleTimeLabelText(
        position: _position,
        duration: _duration,
        remaining: widget.remaining,
      ),
      maxLines: 1,
      softWrap: false,
      style: widget.style,
    );
  }
}

/// 时间标签文本（纯函数）：已播 `05:00`；剩余 `−00:48`（U+2212 减号，AVKit 写法）。
String videoAppleTimeLabelText({
  required Duration position,
  required Duration duration,
  required bool remaining,
}) {
  if (!remaining) return videoM3eFormatTime(position, reference: duration);
  final Duration left = duration > position
      ? duration - position
      : Duration.zero;
  return '−${videoM3eFormatTime(left, reference: duration)}';
}

/// 时间标签最宽可能的宽度（`−00:00:00`），触屏把进度条两端让出这么宽——宽度与
/// 片长无关，进度条轨道（及与之同源的章节刻度层）不随片子跳。
double videoAppleTimeLabelMaxWidth(TextStyle style, TextScaler scaler) {
  final TextPainter painter = TextPainter(
    text: TextSpan(text: '−00:00:00', style: style),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
    maxLines: 1,
  )..layout();
  final double width = painter.width;
  painter.dispose();
  return width.ceilToDouble();
}
