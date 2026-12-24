/// 字幕工作台「逐句改」的**时间轴**：波形 + 各句字幕块 + 播放头，直接在上面改起止。
///
/// 操作照 Aegisub / Subtitle Edit 两家共有的做法：拖选中句的左 / 右边缘改起点 / 终点，
/// 拖中间整句平移，点别的句子选中，点空白处跳播放头，拖空白处或滚轮平移视图，
/// Alt + 滚轮（触控板 / 触屏双指）缩放。拖到邻句边缘或播放头附近会吸上去。
///
/// 时间口径：视图坐标是**媒体时间**（波形、播放头），字幕时间要加 [SubtitleTimingStrip.
/// delayMs]（整体偏移）才是媒体时间；回调给出的起止是字幕时间。
///
/// 内容层自绘，与设计系统（M3E / Apple）无关：颜色取主题色，没有系统控件外观。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_compute/fushi_compute.dart' show FfcEnergyEnvelope;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/audio_energy_probe.dart'
    show kSubtitleWaveformWindowMs;
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 一句最短多长：再短看不见也拖不动。
const int kSubtitleTimingMinDurationMs = 100;

/// 一句的起止（字幕时间）。
typedef SubtitleTimingSpan = ({int startMs, int endMs});

/// 拖的是选中句的哪一处。
enum SubtitleTimingHandle { start, end, body }

/// **纯函数**：把 [handle] 拖到「原起止 + [deltaMs]」之后的起止。
///
/// 起点不早于 0、终点不晚于 [maxMs]（<=0 = 不知道片长，不限），时长不短于
/// [kSubtitleTimingMinDurationMs]；整句平移保持时长。离 [snapMs] 里某一时刻不超过
/// [snapWithinMs] 时吸过去（一样近取靠前的；整句平移时两端都试，取更近的）。
SubtitleTimingSpan dragSubtitleTiming({
  required SubtitleTimingSpan origin,
  required SubtitleTimingHandle handle,
  required int deltaMs,
  required int maxMs,
  required Iterable<int> snapMs,
  required int snapWithinMs,
}) {
  // 能吸到的只有左右两侧各自最近的那一个。
  int? snapOffset(int at) {
    int? before;
    int? after;
    for (final int target in snapMs) {
      if (target <= at) {
        before = math.max(before ?? target, target);
      } else {
        after = math.min(after ?? target, target);
      }
    }
    final int back = before == null ? snapWithinMs + 1 : at - before;
    final int ahead = after == null ? snapWithinMs + 1 : after - at;
    if (math.min(back, ahead) > snapWithinMs) return null;
    return back <= ahead ? -back : ahead;
  }

  final int limit = maxMs > 0 ? maxMs : 1 << 40;
  final int length = origin.endMs - origin.startMs;
  switch (handle) {
    case SubtitleTimingHandle.start:
      final int raw = origin.startMs + deltaMs;
      final int latest = math.max(
        0,
        origin.endMs - kSubtitleTimingMinDurationMs,
      );
      return (
        startMs: (raw + (snapOffset(raw) ?? 0)).clamp(0, latest),
        endMs: origin.endMs,
      );
    case SubtitleTimingHandle.end:
      final int raw = origin.endMs + deltaMs;
      final int earliest = origin.startMs + kSubtitleTimingMinDurationMs;
      return (
        startMs: origin.startMs,
        endMs: (raw + (snapOffset(raw) ?? 0)).clamp(
          earliest,
          math.max(earliest, limit),
        ),
      );
    case SubtitleTimingHandle.body:
      final int raw = origin.startMs + deltaMs;
      final int? a = snapOffset(raw);
      final int? b = snapOffset(raw + length);
      final int snap = a == null
          ? b ?? 0
          : b == null || a.abs() <= b.abs()
          ? a
          : b;
      final int start = (raw + snap).clamp(0, math.max(0, limit - length));
      return (startMs: start, endMs: start + length);
  }
}

/// 视图外的缩放按钮 → 时间轴：每按一次通知一次，[zoomedIn] 是这一次的方向。
class SubtitleTimingZoom extends ChangeNotifier {
  bool _zoomedIn = true;
  bool get zoomedIn => _zoomedIn;

  void zoomIn() => _press(zoomedIn: true);
  void zoomOut() => _press(zoomedIn: false);

  void _press({required bool zoomedIn}) {
    _zoomedIn = zoomedIn;
    notifyListeners();
  }
}

class SubtitleTimingStrip extends StatefulWidget {
  const SubtitleTimingStrip({
    super.key,
    required this.height,
    required this.listenable,
    required this.positionMs,
    required this.delayMs,
    required this.durationMs,
    required this.cues,
    required this.focus,
    required this.onSelect,
    required this.onSeek,
    required this.onTimingChanged,
    this.loadWaveform,
    this.zoom,
  });

  final double height;

  /// 播放位置与字幕变化的推送源。
  final Listenable listenable;

  /// 播放头（媒体时间）。
  final int Function() positionMs;

  /// 主字幕整体偏移（媒体时间 = 字幕时间 + 它）。
  final int Function() delayMs;

  /// 媒体总长；<=0 = 还不知道。
  final int Function() durationMs;

  /// 逐句表格里的句子，按起点升序。
  final List<AudioCue> Function() cues;

  /// 可拖的那一句（[cues] 的下标）；null = 没有。
  final int? Function() focus;

  final void Function(int index) onSelect;
  final void Function(int mediaMs) onSeek;

  /// 松手时给出新的起止（字幕时间）；完成前预览一直留着，不闪回旧位置。
  final Future<void> Function(AudioCue cue, SubtitleTimingSpan span)
  onTimingChanged;

  /// 抽一段波形；null = 拿不到音频，只画字幕块。
  final SubtitleWaveformSegmentLoader? loadWaveform;

  /// 视图外的放大 / 缩小按钮：每按一次缩放一档。
  final SubtitleTimingZoom? zoom;

  @override
  State<SubtitleTimingStrip> createState() => _SubtitleTimingStripState();
}

class _SubtitleTimingStripState extends State<SubtitleTimingStrip>
    with StateResourceScope<SubtitleTimingStrip> {
  static const double _minSpanMs = 2000;
  static const double _maxSpanMs = 60000;
  static const double _zoomStep = 1.5;

  /// 边缘的抓取宽度（往两侧各这么多）；句子太窄时让出中间三分之一给整句平移。
  static const double _handleSlop = 14;
  static const double _snapPx = 6;

  double _viewStart = 0;
  double _span = 12000;
  double _width = 0;

  /// 上一次推送时播放头在不在视图里：在里面走出去才翻页，用户自己拖开看别处时不拽回来。
  bool _headInside = false;
  AudioCue? _lastFocus;

  SubtitleWaveformSegments? _segments;
  List<double>? _levelSource;
  List<double> _levels = const <double>[];

  // 正在拖：起手位置、抓的是哪一处、那一句与它的原起止；_preview 是预览的新起止。
  double _downX = 0;
  SubtitleTimingHandle? _handle;
  AudioCue? _dragCue;
  SubtitleTimingSpan? _origin;
  SubtitleTimingSpan? _preview;
  double _panFrom = 0;

  // 双指缩放的上一次倍数。
  double _lastScale = 1;

  @override
  void initState() {
    super.initState();
    listenTo(widget.listenable, _onTick, slot: #position);
    if (widget.zoom case final SubtitleTimingZoom zoom) {
      listenTo(zoom, _onZoomButton, slot: #zoom);
    }
    _ensureSegments();
    _lastFocus = _focusCue();
    _reveal(_lastFocus);
  }

  @override
  void didUpdateWidget(SubtitleTimingStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listenable, widget.listenable)) {
      listenTo(widget.listenable, _onTick, slot: #position);
    }
    _syncFocus();
  }

  @override
  void dispose() {
    releaseResources();
    _segments?.dispose();
    super.dispose();
  }

  void _ensureSegments() {
    final SubtitleWaveformSegmentLoader? load = widget.loadWaveform;
    final int duration = widget.durationMs();
    if (load == null || duration <= 0 || _segments != null) return;
    final SubtitleWaveformSegments segments = SubtitleWaveformSegments(
      durationMs: duration,
      loadSegment: load,
    );
    _segments = segments;
    listenTo(segments, () {
      if (mounted) setState(() {});
    }, slot: #segments);
  }

  AudioCue? _focusCue() {
    final int? at = widget.focus();
    final List<AudioCue> cues = widget.cues();
    return at == null || at >= cues.length ? null : cues[at];
  }

  AudioCue _sourceOf(AudioCue cue) => cue.uneditedCue ?? cue;

  void _syncFocus() {
    final AudioCue? focus = _focusCue();
    final AudioCue? last = _lastFocus;
    final bool same =
        focus != null &&
        last != null &&
        identical(_sourceOf(focus), _sourceOf(last));
    _lastFocus = focus;
    if (!same) _reveal(focus);
  }

  void _onTick() {
    if (!mounted) return;
    _ensureSegments();
    _syncFocus();
    final double position = widget.positionMs().toDouble();
    final bool inside =
        position >= _viewStart && position <= _viewStart + _span;
    if (!inside && _headInside && _handle == null) {
      _viewStart = _clampStart(position - _span * 0.1);
      _headInside = true;
    } else {
      _headInside = inside;
    }
    setState(() {});
  }

  /// 换了句子：不在视图里（或只露一截）就把它摆到中间。
  void _reveal(AudioCue? cue) {
    if (cue == null) {
      _viewStart = _clampStart(widget.positionMs() - _span / 2);
      return;
    }
    final int delay = widget.delayMs();
    final double start = (cue.startMs + delay).toDouble();
    final double end = (cue.endMs + delay).toDouble();
    final double margin = _span * 0.05;
    if (start >= _viewStart + margin && end <= _viewStart + _span - margin) {
      return;
    }
    _viewStart = _clampStart(math.min((start + end) / 2, start) - _span / 3);
  }

  double _clampStart(double start) {
    final int duration = widget.durationMs();
    final double latest = duration > 0
        ? math.max(0, duration - _span)
        : double.infinity;
    return start.clamp(0, latest);
  }

  double _msAt(double x) => _viewStart + x / math.max(1, _width) * _span;
  double _xOf(num mediaMs) => (mediaMs - _viewStart) / _span * _width;

  void _zoomBy(double factor, double anchorX) {
    final double anchor = _msAt(anchorX);
    final double next = (_span / factor).clamp(_minSpanMs, _maxSpanMs);
    setState(() {
      _span = next;
      _viewStart = _clampStart(anchor - anchorX / math.max(1, _width) * next);
    });
  }

  void _onZoomButton() {
    final SubtitleTimingZoom? zoom = widget.zoom;
    if (zoom == null || !mounted) return;
    // 按钮缩放以正在改的那一句为中心。
    final AudioCue? cue = _focusCue();
    final double x = cue == null
        ? _width / 2
        : _xOf(
            (cue.startMs + cue.endMs) / 2 + widget.delayMs(),
          ).clamp(0, _width);
    _zoomBy(zoom.zoomedIn ? _zoomStep : 1 / _zoomStep, x);
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // 登记给解析器：外层还有可滚动的版面，不登记会一起滚。
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent resolved,
    ) {
      final Offset scroll = (resolved as PointerScrollEvent).scrollDelta;
      final double amount = scroll.dy.abs() >= scroll.dx.abs()
          ? scroll.dy
          : scroll.dx;
      if (HardwareKeyboard.instance.isAltPressed) {
        _zoomBy(
          amount < 0 ? _zoomStep : 1 / _zoomStep,
          resolved.localPosition.dx,
        );
      } else {
        _panBy(amount / math.max(1, _width) * _span);
      }
    });
  }

  void _panBy(double ms) =>
      setState(() => _viewStart = _clampStart(_viewStart + ms));

  SubtitleTimingHandle? _handleAt(double x) {
    final AudioCue? cue = _focusCue();
    if (cue == null) return null;
    final int delay = widget.delayMs();
    final double left = _xOf(cue.startMs + delay);
    final double right = _xOf(cue.endMs + delay);
    final double inner = math.min(_handleSlop, (right - left) / 3);
    if (x >= left - _handleSlop && x <= left + inner) {
      return SubtitleTimingHandle.start;
    }
    if (x >= right - inner && x <= right + _handleSlop) {
      return SubtitleTimingHandle.end;
    }
    return x > left && x < right ? SubtitleTimingHandle.body : null;
  }

  void _onDragStart(DragStartDetails details) {
    // 上一次松手还没存完：先别接新的拖动，免得拿旧起止当原点。
    _handle = _preview == null ? _handleAt(_downX) : null;
    final AudioCue? cue = _handle == null ? null : _focusCue();
    _dragCue = cue;
    _origin = cue == null ? null : (startMs: cue.startMs, endMs: cue.endMs);
    _panFrom = _viewStart;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final double deltaMs =
        (details.localPosition.dx - _downX) / math.max(1, _width) * _span;
    final SubtitleTimingHandle? handle = _handle;
    final SubtitleTimingSpan? origin = _origin;
    if (handle == null || origin == null) {
      setState(() => _viewStart = _clampStart(_panFrom - deltaMs));
      return;
    }
    final int delay = widget.delayMs();
    final int duration = widget.durationMs();
    setState(() {
      _preview = dragSubtitleTiming(
        origin: origin,
        handle: handle,
        deltaMs: deltaMs.round(),
        maxMs: duration > 0 ? duration - delay : 0,
        snapWithinMs: (_snapPx / math.max(1, _width) * _span).round(),
        snapMs: <int>[
          widget.positionMs() - delay,
          for (final AudioCue c in _visibleCues())
            if (!identical(c, _dragCue)) ...<int>[c.startMs, c.endMs],
        ],
      );
    });
  }

  Future<void> _onDragEnd() async {
    final AudioCue? cue = _dragCue;
    final SubtitleTimingSpan? span = _preview;
    _handle = null;
    _origin = null;
    if (cue == null || span == null) {
      _dragCue = null;
      return;
    }
    try {
      if (span.startMs != cue.startMs || span.endMs != cue.endMs) {
        await widget.onTimingChanged(cue, span);
      }
    } finally {
      _dragCue = null;
      _preview = null;
      if (mounted) setState(() {});
    }
  }

  void _onDragCancel() {
    if (_handle == null) return;
    setState(() {
      _handle = null;
      _origin = null;
      _dragCue = null;
      _preview = null;
    });
  }

  void _onTap(TapUpDetails details) {
    final double at = _msAt(details.localPosition.dx);
    final int delay = widget.delayMs();
    final List<AudioCue> cues = widget.cues();
    final int? focus = widget.focus();
    for (int i = 0; i < cues.length; i++) {
      final AudioCue c = cues[i];
      if (c.startMs + delay > at) break;
      if (i != focus && at < c.endMs + delay) {
        widget.onSelect(i);
        return;
      }
    }
    widget.onSeek(at.round());
  }

  List<AudioCue> _visibleCues() {
    final int delay = widget.delayMs();
    final double from = _viewStart - delay;
    final double to = from + _span;
    return <AudioCue>[
      for (final AudioCue c in widget.cues())
        if (c.endMs >= from && c.startMs <= to) c,
    ];
  }

  /// 整条包络归一成 0..1 的逐帧电平；抽完一段才重算。
  List<double> _levelsNow() {
    final SubtitleWaveformSegments? segments = _segments;
    if (segments == null || !segments.hasAnyFrames) return const <double>[];
    final List<double> raw = segments.stitchedDb;
    if (!identical(raw, _levelSource)) {
      _levelSource = raw;
      _levels = FfcEnergyEnvelope.fromDb(raw).downsample(
        raw.length,
        percentile: waveformCeilingPercentile(segments.loadedFraction),
      );
    }
    return _levels;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _width = constraints.maxWidth;
        final SubtitleWaveformSegments? segments = _segments;
        if (segments != null) {
          final int from = _viewStart.floor();
          final int to = (_viewStart + _span).ceil();
          // 抽取会同步通知监听者，不能在 build 里发起。
          schedulePostFrame((_) {
            if (mounted) segments.ensureRange(from, to);
          });
        }
        final AudioCue? focus = _focusCue();
        final AudioCue? dragged = _dragCue;
        return Semantics(
          label: t.video_subtitle_studio_strip_label,
          child: Listener(
            onPointerSignal: _onSignal,
            onPointerPanZoomStart: (_) => _lastScale = 1,
            onPointerPanZoomUpdate: (PointerPanZoomUpdateEvent event) {
              if ((event.scale - _lastScale).abs() > 0.01) {
                _zoomBy(event.scale / _lastScale, event.localPosition.dx);
                _lastScale = event.scale;
              } else {
                _panBy(-event.localPanDelta.dx / math.max(1, _width) * _span);
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // 触控板双指走上面的平移 / 缩放，不当成「拖边缘」。
              supportedDevices: const <PointerDeviceKind>{
                PointerDeviceKind.touch,
                PointerDeviceKind.mouse,
                PointerDeviceKind.stylus,
                PointerDeviceKind.invertedStylus,
                PointerDeviceKind.unknown,
              },
              onTapUp: _onTap,
              onHorizontalDragDown: (DragDownDetails d) =>
                  _downX = d.localPosition.dx,
              onHorizontalDragStart: _onDragStart,
              onHorizontalDragUpdate: _onDragUpdate,
              onHorizontalDragEnd: (_) => unawaited(_onDragEnd()),
              onHorizontalDragCancel: _onDragCancel,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(tokens.radii.control),
                  child: CustomPaint(
                    size: Size(constraints.maxWidth, widget.height),
                    painter: _TimingStripPainter(
                      viewStartMs: _viewStart,
                      spanMs: _span,
                      delayMs: widget.delayMs(),
                      positionMs: widget.positionMs(),
                      cues: _visibleCues(),
                      focus: focus,
                      dragged: dragged,
                      preview: _preview,
                      levels: _levelsNow(),
                      frameMs: segments?.frameMs ?? kSubtitleWaveformWindowMs,
                      colors: colors,
                      background: tokens.surfaces.overlay,
                      textStyle: context.fushiType.labelSmall,
                      textDirection: Directionality.of(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TimingStripPainter extends CustomPainter {
  _TimingStripPainter({
    required this.viewStartMs,
    required this.spanMs,
    required this.delayMs,
    required this.positionMs,
    required this.cues,
    required this.focus,
    required this.dragged,
    required this.preview,
    required this.levels,
    required this.frameMs,
    required this.colors,
    required this.background,
    required this.textStyle,
    required this.textDirection,
  });

  final double viewStartMs;
  final double spanMs;
  final int delayMs;
  final int positionMs;
  final List<AudioCue> cues;
  final AudioCue? focus;
  final AudioCue? dragged;
  final SubtitleTimingSpan? preview;
  final List<double> levels;
  final int frameMs;
  final ColorScheme colors;
  final Color background;
  final TextStyle textStyle;
  final TextDirection textDirection;

  double _x(num mediaMs, Size size) =>
      (mediaMs - viewStartMs) / spanMs * size.width;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    _paintWave(canvas, size);
    for (final AudioCue cue in cues) {
      if (!identical(cue, focus)) _paintCue(canvas, size, cue, focused: false);
    }
    // 选中句最后画：重叠时它的边缘在最上面。
    final AudioCue? selected = focus;
    if (selected != null) _paintCue(canvas, size, selected, focused: true);
    final double head = _x(positionMs, size);
    canvas.drawLine(
      Offset(head, 0),
      Offset(head, size.height),
      Paint()
        ..color = colors.error
        ..strokeWidth = 2,
    );
  }

  void _paintWave(Canvas canvas, Size size) {
    if (levels.isEmpty) return;
    final Paint paint = Paint()
      ..color = colors.onSurfaceVariant.withValues(alpha: 0.6)
      ..strokeWidth = 1.5;
    final double middle = size.height / 2;
    const double step = 2;
    for (double x = 0; x < size.width; x += step) {
      final double from = viewStartMs + x / size.width * spanMs;
      final double to = from + step / size.width * spanMs;
      final int first = from ~/ frameMs;
      final int last = math.max(first + 1, (to / frameMs).ceil());
      double level = 0;
      for (int i = first; i < last && i < levels.length; i++) {
        if (levels[i] > level) level = levels[i];
      }
      final double half = math.max(0.5, level * (middle - 4));
      canvas.drawLine(
        Offset(x, middle - half),
        Offset(x, middle + half),
        paint,
      );
    }
  }

  void _paintCue(
    Canvas canvas,
    Size size,
    AudioCue cue, {
    required bool focused,
  }) {
    final SubtitleTimingSpan? moved = identical(cue, dragged) ? preview : null;
    final double left = _x((moved?.startMs ?? cue.startMs) + delayMs, size);
    final double right = _x((moved?.endMs ?? cue.endMs) + delayMs, size);
    final Rect rect = Rect.fromLTRB(left, 0, right, size.height);
    final Color accent = focused ? colors.primary : colors.outline;
    canvas.drawRect(
      rect,
      Paint()..color = accent.withValues(alpha: focused ? 0.22 : 0.12),
    );
    final Paint edge = Paint()
      ..color = accent
      ..strokeWidth = focused ? 3 : 1;
    canvas
      ..drawLine(rect.topLeft, rect.bottomLeft, edge)
      ..drawLine(rect.topRight, rect.bottomRight, edge);
    if (focused) {
      // 边缘中间的抓手：看得出能拖。
      final Paint grip = Paint()..color = accent;
      for (final double x in <double>[left, right]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(x, size.height / 2),
              width: 8,
              height: math.min(28, size.height * 0.4),
            ),
            const Radius.circular(4),
          ),
          grip,
        );
      }
    }
    final double textLeft = math.max(left, 0) + 8;
    final double room = math.min(right, size.width) - textLeft - 8;
    if (room < 16) return;
    final TextPainter text = TextPainter(
      text: TextSpan(
        text: cue.text.trim().replaceAll('\n', ' '),
        style: textStyle.copyWith(
          color: focused ? colors.onSurface : colors.onSurfaceVariant,
        ),
      ),
      textDirection: textDirection,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: room);
    text.paint(canvas, Offset(textLeft, 4));
    text.dispose();
  }

  @override
  bool shouldRepaint(_TimingStripPainter old) => true;
}
