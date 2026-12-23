/// Flutter 原生逐字歌词（设计 §6.1）：`CustomPainter` + 预排版 [KaraokeLineLayout]。
///
/// - 时间：每帧读调用方给的 [FushiPlaybackClock]（已插值），**逐帧不跨 FFI**；
/// - 只有当前行组的画家挂在逐帧通知上（[RepaintBoundary] 隔开），其它行静态；
/// - 滚动：当前行停在视口 [KaraokeLyricsAppearance.anchor] 处，弹簧过去（[FushiSprings]）；
///   拖动只预览，点行才跳转；返回当前行仅恢复跟随，不改变播放进度。
/// - 减弱动态效果 / 墨水屏（[fushiMotionEnabled]）：不上浮、不辉光、不呼吸、不弹簧，直接跳；
///   高对比度与上述情形下自动关非当前行模糊。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerScrollEvent,
        PointerSignalEvent,
        GestureBinding;
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_appearance.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_line_layout.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_progress.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show dispatchClaimedMouseAction;
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

export 'package:fushi/src/media/music/lyrics/karaoke/karaoke_appearance.dart'
    show
        KaraokeInactiveLines,
        KaraokeLyricsAlign,
        KaraokeLyricsAppearance,
        KaraokeLyricsDisplay;

/// 行组绘制计数（测试 / profile 用：断言只有当前行组逐帧重绘）。
int karaokeDebugRowPaintCount = 0;

/// 长按（或 [KaraokeLyricsView.tapLooksUp] 时点按）命中的音节。
@immutable
class KaraokeLookupHit {
  const KaraokeLookupHit({
    required this.lineIndex,
    required this.syllableIndex,
    required this.charIndexInLine,
    required this.lineText,
    required this.globalRect,
  });

  /// [LyricTimeline.lines] 下标（和声行是它自己的下标）。
  final int lineIndex;
  final int syllableIndex;

  /// 被点中的字在 [lineText] 里的 UTF-16 下标。
  final int charIndexInLine;
  final String lineText;

  /// 被点中音节的全局矩形（查词弹窗锚点）。
  final Rect globalRect;
}

/// A controller cursor on one character of the lyrics (controller lookup mode,
/// S6 of the dual-screen companion). The page moves it ([moveTo] / [clear]);
/// the attached [KaraokeLyricsView] keeps the cursor's row in view (instead of
/// the playing row), un-dims it and outlines the character, and resolves
/// [hitAtCursor] (the same [KaraokeLookupHit] a tap on that character gives).
class KaraokeLyricsCursor extends ChangeNotifier {
  int? _line;
  int _charIndex = 0;
  KaraokeLookupHit? Function(int line, int charIndex)? _resolve;

  /// [LyricTimeline.lines] index of the cursor; null while it is hidden.
  int? get line => _line;

  /// UTF-16 index in that line's text.
  int get charIndex => _charIndex;

  /// A lyrics view is showing this cursor.
  bool get attached => _resolve != null;

  void moveTo(int line, int charIndex) {
    if (_line == line && _charIndex == charIndex) return;
    _line = line;
    _charIndex = charIndex;
    notifyListeners();
  }

  void clear() {
    if (_line == null) return;
    _line = null;
    _charIndex = 0;
    notifyListeners();
  }

  /// The hit for the cursor's character (global rect of its glyph); null when
  /// hidden, no view is attached or the row is not laid out.
  KaraokeLookupHit? hitAtCursor() {
    final int? line = _line;
    if (line == null) return null;
    return _resolve?.call(line, _charIndex);
  }
}

class KaraokeLyricsView extends StatefulWidget {
  const KaraokeLyricsView({
    super.key,
    required this.timeline,
    required this.clock,
    required this.playing,
    this.offsetMs = 0,
    this.appearance = const KaraokeLyricsAppearance(),
    this.onSeek,
    this.onLookup,
    this.tapLooksUp = false,
    this.isSeekPointer,
    this.cursor,
  });

  final LyricTimeline timeline;
  final FushiPlaybackClock clock;
  final bool playing;

  /// 显示时间 = 位置 + [offsetMs]（正 = 歌词提前）。
  final int offsetMs;

  final KaraokeLyricsAppearance appearance;

  /// 跳转到播放位置（毫秒）：点行、拖动预览松手。
  final ValueChanged<int>? onSeek;
  final ValueChanged<KaraokeLookupHit>? onLookup;

  /// true = 点按音节也查词（点在字外仍是跳转）。与有声书歌词模式同一套手势：
  /// 点字查词、点行内字外跳到这一句、[isSeekPointer] 认的鼠标键（默认中键）点行跳转。
  final bool tapLooksUp;

  /// 这次鼠标按下（Flutter 按钮位掩码）是不是「跳到点中的这一行」。null = 只有点按
  /// 跳转。命中即派发并认领这次按下（[dispatchClaimedMouseAction]，外层不再派发）。
  final bool Function(int buttons)? isSeekPointer;

  /// Controller lookup cursor (null: none).
  final KaraokeLyricsCursor? cursor;

  @override
  State<KaraokeLyricsView> createState() => _KaraokeLyricsViewState();
}

/// 一组行（主行 + 和声行）的排版。
class _RowLayout {
  _RowLayout(this.span, this.main, this.backgrounds, this.size);

  final KaraokeRowSpan span;
  final KaraokeLineLayout main;

  /// (排版, 相对行组顶的纵向偏移)。
  final List<(KaraokeLineLayout, double)> backgrounds;
  final Size size;

  void dispose() {
    main.dispose();
    for (final (KaraokeLineLayout l, double _) in backgrounds) {
      l.dispose();
    }
  }
}

class _KaraokeLyricsViewState extends State<KaraokeLyricsView>
    with TickerProviderStateMixin, StateResourceScope<KaraokeLyricsView> {
  late final Ticker _ticker = createTicker((Duration _) => _refresh());
  late final AnimationController _scroll = AnimationController.unbounded(
    vsync: this,
  );

  /// 原始播放位置（毫秒）：当前行组的画家监听它逐帧重绘。
  final ValueNotifier<int> _position = ValueNotifier<int>(0);

  List<KaraokeRowSpan> _rows = const <KaraokeRowSpan>[];
  List<_RowLayout> _layouts = const <_RowLayout>[];
  List<double> _tops = const <double>[];
  Object? _layoutKey;
  int _current = -1;

  /// 换行：各行自己比对样子（[_RowLook]），离得远、浓淡已经封顶的行不重建。
  final FushiRowSignal _rowSignal = FushiRowSignal();
  int? _preview;
  bool _holdAutoScroll = false;
  double _viewportHeight = 0;
  double? _lastTarget;
  bool _motion = true;

  @override
  void initState() {
    super.initState();
    _rows = karaokeRows(widget.timeline);
    _position.value = widget.clock.position.inMilliseconds;
    _current = _computeCurrent();
    _bindCursor(widget.cursor);
  }

  void _bindCursor(KaraokeLyricsCursor? cursor) {
    if (cursor == null) {
      // 空撤销顶掉旧槽位：旧游标随之摘掉。
      onTeardown(() {}, slot: #cursor);
      return;
    }
    // 先登记「若挂着就摘」，再挂；换游标时同槽位先撤旧的。
    onTeardown(() {
      cursor.removeListener(_onCursor);
      if (cursor._resolve == _hitForCursor) cursor._resolve = null;
    }, slot: #cursor);
    cursor._resolve = _hitForCursor;
    cursor.addListener(_onCursor);
  }

  void _onCursor() {
    if (!mounted) return;
    setState(() {});
    _scheduleAutoScroll();
  }

  /// Row (line group) holding the cursor's line; null without a cursor.
  int? get _cursorRow {
    final int? line = widget.cursor?.line;
    if (line == null) return null;
    for (int i = 0; i < _rows.length; i++) {
      final KaraokeRowSpan span = _rows[i];
      if (span.main == line || span.backgrounds.contains(line)) return i;
    }
    return null;
  }

  /// The cursor's glyph in row-local coordinates of [row].
  Rect? _cursorRectIn(int row) {
    final int? line = widget.cursor?.line;
    if (line == null || row >= _layouts.length) return null;
    final _RowLayout layout = _layouts[row];
    if (layout.span.main == line) {
      return layout.main.charRect(widget.cursor!.charIndex);
    }
    for (int k = 0; k < layout.backgrounds.length; k++) {
      if (layout.span.backgrounds[k] != line) continue;
      final (KaraokeLineLayout l, double dy) = layout.backgrounds[k];
      return l.charRect(widget.cursor!.charIndex)?.shift(Offset(0, dy));
    }
    return null;
  }

  KaraokeLookupHit? _hitForCursor(int line, int charIndex) {
    final int? row = _cursorRow;
    if (row == null || row >= _layouts.length || row >= _tops.length) {
      return null;
    }
    final _RowLayout layout = _layouts[row];
    final KaraokeLineLayout l = layout.span.main == line
        ? layout.main
        : layout.backgrounds[layout.span.backgrounds.indexOf(line)].$1;
    final Rect? local = _cursorRectIn(row);
    int syllable = 0;
    for (int i = 0; i < l.syllables.length; i++) {
      if (charIndex >= l.syllables[i].start && charIndex < l.syllables[i].end) {
        syllable = i;
        break;
      }
    }
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    Rect global = Rect.zero;
    if (local != null && box != null && box.hasSize) {
      final Offset origin = Offset(
        _effectiveHorizontalPadding,
        _tops[row] - _scroll.value,
      );
      global = Rect.fromPoints(
        box.localToGlobal(origin + local.topLeft),
        box.localToGlobal(origin + local.bottomRight),
      );
    }
    return KaraokeLookupHit(
      lineIndex: line,
      syllableIndex: syllable,
      charIndexInLine: charIndex,
      lineText: l.line.text,
      globalRect: global,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = fushiMotionEnabled(context);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant KaraokeLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.cursor, widget.cursor)) {
      _bindCursor(widget.cursor);
    }
    if (!identical(oldWidget.timeline, widget.timeline)) {
      _preview = null;
      _holdAutoScroll = false;
      _rows = karaokeRows(widget.timeline);
      _layoutKey = null;
      _lastTarget = null;
    }
    _syncTicker();
    // 暂停时没有逐帧 Ticker：调用方重建（拖进度 / 改偏移）时同步一次。
    _refresh(fromBuild: true);
  }

  void _syncTicker() {
    final bool want = widget.playing && widget.timeline.isSynced;
    if (want && !_ticker.isActive) {
      _ticker.start();
    } else if (!want && _ticker.isActive) {
      _ticker.stop();
    }
  }

  int _computeCurrent() => karaokeCurrentRow(
    timeline: widget.timeline,
    rows: _rows,
    positionMs: _position.value,
    offsetMs: widget.offsetMs,
  );

  void _refresh({bool fromBuild = false}) {
    final int pos = widget.clock.position.inMilliseconds;
    if (_position.value != pos) _position.value = pos;
    final int cur = _computeCurrent();
    if (cur != _current) {
      _current = cur;
      if (!fromBuild) _rowSignal.notify();
      _scheduleAutoScroll();
    }
  }

  void _scheduleAutoScroll() {
    schedulePostFrame((Duration _) {
      if (mounted) _autoScroll();
    });
  }

  double _targetFor(int row) {
    if (_tops.isEmpty) return 0;
    final int r = row.clamp(0, _tops.length - 1);
    return _tops[r] - _viewportHeight * widget.appearance.anchor;
  }

  void _autoScroll({bool jump = false}) {
    final int? cursorRow = _cursorRow;
    if (_holdAutoScroll ||
        _tops.isEmpty ||
        (!widget.timeline.isSynced && cursorRow == null)) {
      return;
    }
    // 手柄查词光标在场时停在光标所在行（不跟播放行走）。
    final double target = _targetFor(
      cursorRow ?? (_current < 0 ? 0 : _current),
    );
    if (_lastTarget == target && !jump) return;
    final bool first = _lastTarget == null;
    _lastTarget = target;
    if (jump || first || !_motion) {
      _scroll.value = target;
      return;
    }
    _scroll.animateWith(
      SpringSimulation(
        FushiSprings.spatialSlow.description,
        _scroll.value,
        target,
        _scroll.velocity,
      ),
    );
  }

  double _totalContentHeight = 0;

  double get _effectiveHorizontalPadding {
    final KaraokeLyricsAppearance a = widget.appearance;
    final double bleed = a.glow ? a.fontSize * 0.45 : 4.0;
    return math.max(a.horizontalPadding, bleed);
  }

  double get _minScroll => _tops.isEmpty
      ? 0
      : _tops.first - _viewportHeight * widget.appearance.anchor;

  double get _maxScroll {
    if (_tops.isEmpty) return 0;
    final double anchorScroll =
        _tops.last - _viewportHeight * widget.appearance.anchor;
    final double bottomPad = widget.appearance.rowSpacing;
    final double contentScroll =
        _totalContentHeight - _viewportHeight + bottomPad;
    return math.max(anchorScroll, contentScroll);
  }

  int _rowAtAnchor() {
    final double y = _scroll.value + _viewportHeight * widget.appearance.anchor;
    int best = 0;
    double bestD = double.infinity;
    for (int i = 0; i < _tops.length; i++) {
      final double d = (_tops[i] + _layouts[i].size.height / 2 - y).abs();
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  }

  void _onDragStart(DragStartDetails _) => _beginPreview();
  void _beginPreview() {
    _scroll.stop();
    setState(() {
      _holdAutoScroll = true;
      _preview = widget.timeline.isSynced && _layouts.isNotEmpty
          ? _rowAtAnchor()
          : null;
    });
  }

  void _onDragUpdate(DragUpdateDetails d) => _scrollBy(-d.delta.dy);

  void _scrollBy(double delta) {
    _scroll.value = (_scroll.value + delta).clamp(
      _minScroll,
      _maxScroll < _minScroll ? _minScroll : _maxScroll,
    );
    if (widget.timeline.isSynced) {
      final int p = _rowAtAnchor();
      if (p != _preview) setState(() => _preview = p);
    }
  }

  void _resumeFollowing() {
    if (!_holdAutoScroll || !widget.timeline.isSynced) return;
    setState(() {
      _preview = null;
      _holdAutoScroll = false;
    });
    _lastTarget = _scroll.value;
    _autoScroll();
  }

  void _seekRow(int row) {
    if (!widget.timeline.isSynced || widget.onSeek == null) return;
    final int lineIndex = _rows[row].main;
    final LyricLine line = widget.timeline.lines[lineIndex];
    if (line.endMs <= line.startMs) return;
    _resumeFollowing();
    widget.onSeek!(_seekPositionOf(lineIndex));
  }

  int _seekPositionOf(int lineIndex) => karaokeSeekPositionForLine(
    line: widget.timeline.lines[lineIndex],
    offsetMs: widget.offsetMs,
  );

  /// 逐字歌词被「逐字高亮」偏好关掉、按行排版绘制（当前行到点整行亮，不擦色）。
  /// 只有行时间的歌词本来就按行，不算在这里（它们的擦色仍听 lineLevelSweep）。
  bool _syllablesSuppressed = false;

  void _ensureLayouts(double width, KaraokeResolvedStyle style) {
    final KaraokeLyricsAppearance a = widget.appearance;
    final Object key = Object.hash(
      identityHashCode(widget.timeline),
      width,
      style,
      a.align,
      a.syllableHighlight,
      a.liftPx,
    );
    if (key == _layoutKey) return;
    _layoutKey = key;
    for (final _RowLayout l in _layouts) {
      l.dispose();
    }
    final LyricTimeline t = widget.timeline;
    final bool timedByLine =
        t.timingQuality.index <= LyricTimingQuality.line.index;
    _syllablesSuppressed = !timedByLine && !a.syllableHighlight;
    final bool lineLevel = timedByLine || _syllablesSuppressed;
    final List<_RowLayout> out = <_RowLayout>[];
    for (final KaraokeRowSpan span in _rows) {
      final TextAlign align = a.align == KaraokeLyricsAlign.center
          ? TextAlign.center
          : switch (t.sideOf(t.lines[span.main])) {
              LyricAgentSide.start => TextAlign.left,
              LyricAgentSide.center => TextAlign.center,
              LyricAgentSide.end => TextAlign.right,
            };
      final KaraokeLineLayout main = KaraokeLineLayout.build(
        line: t.lines[span.main],
        width: width,
        style: style.main,
        resolved: style,
        align: align,
        lineLevel: lineLevel,
        liftPx: a.liftPx,
      );
      double y = main.size.height;
      final List<(KaraokeLineLayout, double)> bgs =
          <(KaraokeLineLayout, double)>[];
      for (final int bi in span.backgrounds) {
        y += 4;
        final KaraokeLineLayout bg = KaraokeLineLayout.build(
          line: t.lines[bi],
          width: width,
          style: style.background,
          resolved: style,
          align: align,
          lineLevel: lineLevel,
          liftPx: a.liftPx,
        );
        bgs.add((bg, y));
        y += bg.size.height;
      }
      out.add(_RowLayout(span, main, bgs, Size(width, y)));
    }
    _layouts = out;
    final List<double> tops = <double>[];
    double acc = 0;
    for (final _RowLayout l in out) {
      tops.add(acc);
      acc += l.size.height + widget.appearance.rowSpacing;
    }
    _tops = tops;
    _totalContentHeight = out.isEmpty ? 0 : tops.last + out.last.size.height;
    _lastTarget = null;
    _scheduleAutoScroll();
  }

  void _lookupAt(BuildContext rowContext, int row, Offset local) {
    final ValueChanged<KaraokeLookupHit>? cb = widget.onLookup;
    if (cb == null) return;
    final KaraokeLookupHit? hit = _hitAt(rowContext, row, local);
    if (hit != null) cb(hit);
  }

  KaraokeLookupHit? _hitAt(BuildContext rowContext, int row, Offset local) {
    final _RowLayout layout = _layouts[row];
    final List<(int, KaraokeLineLayout, double)> parts =
        <(int, KaraokeLineLayout, double)>[
          (layout.span.main, layout.main, 0),
          for (int k = 0; k < layout.backgrounds.length; k++)
            (
              layout.span.backgrounds[k],
              layout.backgrounds[k].$1,
              layout.backgrounds[k].$2,
            ),
        ];
    for (final (int li, KaraokeLineLayout l, double dy) in parts) {
      final ({int syllable, int charIndex})? h = l.hitTest(
        local - Offset(0, dy),
      );
      if (h == null) continue;
      final RenderBox? box = rowContext.findRenderObject() as RenderBox?;
      final Rect r = l.syllables[h.syllable].bounds.shift(Offset(0, dy));
      final Rect global = box == null
          ? r
          : Rect.fromPoints(
              box.localToGlobal(r.topLeft),
              box.localToGlobal(r.bottomRight),
            );
      return KaraokeLookupHit(
        lineIndex: li,
        syllableIndex: h.syllable,
        charIndexInLine: h.charIndex,
        lineText: l.line.text,
        globalRect: global,
      );
    }
    return null;
  }

  void _onRowPointerDown(int row, PointerDownEvent event) {
    final bool Function(int buttons)? isSeek = widget.isSeekPointer;
    final ValueChanged<int>? onSeek = widget.onSeek;
    if (isSeek == null || onSeek == null || !widget.timeline.isSynced) return;
    if (event.kind != PointerDeviceKind.mouse || !isSeek(event.buttons)) {
      return;
    }
    dispatchClaimedMouseAction(event, () {
      _seekRow(row);
      return true;
    });
  }

  void _onRowTap(BuildContext rowContext, int row, Offset local) {
    if (_preview != null && widget.onSeek != null) {
      _seekRow(row);
      return;
    }
    if (widget.tapLooksUp && widget.onLookup != null) {
      final KaraokeLookupHit? hit = _hitAt(rowContext, row, local);
      if (hit != null) {
        widget.onLookup!(hit);
        return;
      }
    }
    if (!widget.timeline.isSynced) return;
    _seekRow(row);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _scroll.dispose();
    _position.dispose();
    _rowSignal.dispose();
    for (final _RowLayout l in _layouts) {
      l.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final KaraokeLyricsAppearance a = widget.appearance;
    final KaraokeResolvedStyle style = KaraokeResolvedStyle.of(context, a);
    final bool blur =
        a.blurInactive && _motion && !MediaQuery.highContrastOf(context);
    final Duration fade = fushiMotionDuration(context, FushiMotion.medium);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double hPad = _effectiveHorizontalPadding;
        final double width = (constraints.maxWidth - hPad * 2).clamp(
          1.0,
          double.infinity,
        );
        _viewportHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 600;
        _ensureLayouts(width, style);
        final bool synced = widget.timeline.isSynced;
        final List<Widget> children = <Widget>[
          for (int i = 0; i < _layouts.length; i++)
            FushiRowSelector<_RowLook>(
              key: ValueKey<int>(i),
              changes: _rowSignal,
              select: () => _rowLook(i, synced: synced, blur: blur),
              builder: (BuildContext context, _RowLook look) =>
                  _buildRow(context, i, look, synced: synced, fade: fade),
            ),
        ];
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Listener(
              onPointerSignal: (PointerSignalEvent e) {
                if (e is PointerScrollEvent &&
                    e.scrollDelta.dy != 0 &&
                    _rows.isNotEmpty) {
                  GestureBinding.instance.pointerSignalResolver.register(e, (
                    PointerSignalEvent _,
                  ) {
                    if (!mounted) return;
                    _beginPreview();
                    _scrollBy(e.scrollDelta.dy);
                  });
                }
              },
              // 不接 onVerticalDragCancel：它只表示「这次按下没有成为拖动」（点按、长按都会
              // 触发，且先于行的 onTapUp），已接受的拖动被系统打断走的是 onEnd。在这里
              // 收预览会让预览后的点行丢掉预览态。预览只由点行、「回到当前行」和换
              // 时间轴结束。
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: _onDragStart,
                onVerticalDragUpdate: _onDragUpdate,
                child: ClipRect(
                  child: Flow(
                    delegate: _KaraokeFlowDelegate(
                      scroll: _scroll,
                      tops: _tops,
                      sizes: <Size>[
                        for (final _RowLayout l in _layouts) l.size,
                      ],
                      padding: hPad,
                    ),
                    children: children,
                  ),
                ),
              ),
            ),
            if (_preview != null && synced)
              PositionedDirectional(
                bottom: 8,
                end: 8,
                child: FushiFilledButton.tonal(
                  key: const ValueKey<String>('karaoke-follow-current'),
                  onPressed: _resumeFollowing,
                  child: Text(t.music_lyrics_follow_current),
                ),
              ),
          ],
        );
      },
    );
  }

  /// 第 [i] 行此刻的样子。
  _RowLook _rowLook(int i, {required bool synced, required bool blur}) {
    final int focus = _preview ?? _cursorRow ?? _current;
    final bool isFocus = !synced || i == focus;
    final int distance = focus < 0 ? i + 1 : (i - focus).abs();
    // 离当前行越远越糊、越淡（参考图：相邻行还看得清，往下逐行沉进背景）。
    final double sigma = blur && synced && !isFocus
        ? (distance.clamp(1, 4) * 1.1).toDouble()
        : 0;
    final double fadeOpacity = !synced || isFocus
        ? 1
        : widget.appearance.inactiveLines == KaraokeInactiveLines.hidden
        ? 0
        : (widget.appearance.inactiveOpacity - 0.07 * (distance - 1)).clamp(
            0.12,
            1.0,
          );
    return (
      current: synced && i == _current,
      sigma: sigma,
      opacity: fadeOpacity.toDouble(),
    );
  }

  Widget _buildRow(
    BuildContext context,
    int i,
    _RowLook look, {
    required bool synced,
    required Duration fade,
  }) {
    final _RowLayout layout = _layouts[i];
    final bool isCurrent = look.current;
    final double sigma = look.sigma;
    final double fadeOpacity = look.opacity;
    Widget row = Builder(
      builder: (BuildContext rowContext) => Listener(
        onPointerDown: (PointerDownEvent e) => _onRowPointerDown(i, e),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (TapUpDetails d) =>
              _onRowTap(rowContext, i, d.localPosition),
          onLongPressStart: (LongPressStartDetails d) =>
              _lookupAt(rowContext, i, d.localPosition),
          child: Semantics(
            label: layout.main.line.text,
            button: synced,
            child: CustomPaint(
              size: layout.size,
              painter: _KaraokeRowPainter(
                layout: layout,
                active: isCurrent,
                position: isCurrent ? _position : null,
                offsetMs: widget.offsetMs,
                motion: _motion,
                lineLevelSweep:
                    !_syllablesSuppressed && widget.appearance.lineLevelSweep,
                liftPx: widget.appearance.liftPx,
                sungStatic: !synced,
                cursorRect: _cursorRectIn(i),
                cursorColor: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
    );
    // 模糊始终包一层、只切 enabled：切换当前行时不换子树类型（否则整行重挂、丢掉缓存层）。
    row = ImageFiltered(
      enabled: sigma > 0,
      imageFilter: ui.ImageFilter.blur(
        sigmaX: sigma > 0 ? sigma : 0.01,
        sigmaY: sigma > 0 ? sigma : 0.01,
      ),
      child: RepaintBoundary(child: row),
    );
    return AnimatedOpacity(
      opacity: fadeOpacity,
      duration: fushiMotionDuration(context, fade),
      // 「隐藏非当前行」时看不见的行也不接点按（点空白处不该跳到一句看不见的歌词）；
      // 始终包一层、只切 ignoring，换行时不改子树类型。
      child: IgnorePointer(ignoring: fadeOpacity == 0, child: row),
    );
  }
}

/// 一行此刻的样子：是不是当前行、糊多少、多淡。
typedef _RowLook = ({bool current, double sigma, double opacity});

class _KaraokeRowPainter extends CustomPainter {
  _KaraokeRowPainter({
    required this.layout,
    required this.active,
    required this.position,
    required this.offsetMs,
    required this.motion,
    required this.lineLevelSweep,
    required this.liftPx,
    required this.sungStatic,
    this.cursorRect,
    this.cursorColor = const Color(0x00000000),
  }) : super(repaint: position);

  /// Controller cursor glyph (row-local); null when the cursor is elsewhere.
  final Rect? cursorRect;
  final Color cursorColor;

  final _RowLayout layout;
  final bool active;
  final ValueListenable<int>? position;
  final int offsetMs;
  final bool motion;
  final bool lineLevelSweep;
  final double liftPx;

  /// 无时间歌词：整首以已唱色静态显示。
  final bool sungStatic;

  @override
  void paint(Canvas canvas, Size size) {
    karaokeDebugRowPaintCount++;
    final ValueListenable<int>? pos = position;
    void one(int lineIndex, KaraokeLineLayout l) {
      if (active && pos != null) {
        l.paintActive(
          canvas,
          timeMs: karaokeLineTimeMs(positionMs: pos.value, offsetMs: offsetMs),
          motion: motion,
          lineLevelSweep: lineLevelSweep,
          liftPx: liftPx,
        );
      } else {
        l.paintStatic(canvas, sung: sungStatic);
      }
    }

    one(layout.span.main, layout.main);
    for (int k = 0; k < layout.backgrounds.length; k++) {
      final (KaraokeLineLayout l, double dy) = layout.backgrounds[k];
      canvas
        ..save()
        ..translate(0, dy);
      one(layout.span.backgrounds[k], l);
      canvas.restore();
    }
    final Rect? cursor = cursorRect;
    if (cursor != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(cursor.inflate(3), const Radius.circular(4)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = cursorColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _KaraokeRowPainter old) =>
      !identical(old.layout, layout) ||
      old.active != active ||
      old.position != position ||
      old.offsetMs != offsetMs ||
      old.motion != motion ||
      old.lineLevelSweep != lineLevelSweep ||
      old.liftPx != liftPx ||
      old.sungStatic != sungStatic ||
      old.cursorRect != cursorRect ||
      old.cursorColor != cursorColor;
}

class _KaraokeFlowDelegate extends FlowDelegate {
  _KaraokeFlowDelegate({
    required this.scroll,
    required this.tops,
    required this.sizes,
    required this.padding,
  }) : super(repaint: scroll);

  final Animation<double> scroll;
  final List<double> tops;
  final List<Size> sizes;
  final double padding;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      i < sizes.length
      ? BoxConstraints.tight(sizes[i])
      : BoxConstraints.tight(Size.zero);

  @override
  void paintChildren(FlowPaintingContext context) {
    final double h = context.size.height;
    final double s = scroll.value;
    for (int i = 0; i < context.childCount && i < tops.length; i++) {
      final double y = tops[i] - s;
      // 视口外不画（也就不参与命中测试）。
      if (y > h || y + sizes[i].height < 0) continue;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(padding, y, 0),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _KaraokeFlowDelegate old) =>
      !identical(old.tops, tops) || old.padding != padding;

  @override
  bool shouldRelayout(covariant _KaraokeFlowDelegate old) =>
      !identical(old.sizes, sizes) && !_sameSizes(old.sizes, sizes);

  static bool _sameSizes(List<Size> a, List<Size> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
