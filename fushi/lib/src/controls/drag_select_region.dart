import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/controls/drag_auto_scroll_region.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 长列表的拖动连选：多选态里拖过几行就选中几行，靠边自动滚动。纯手势层，不画任何东西，与设计系统无关。
///
/// 起手方式（都要先进多选态，即 [enabled]），普通滚动保持原状：
///
/// - 从行里的 [DragSelectHandle]（勾选框）按下直接拖，任何方向；
/// - 在行上长按后不松手接着滑（同库页的长按扫选）；
/// - 鼠标按住左键直接拖（桌面列表本来就不能用鼠标拖着滚）。
///
/// 与库页的 `SelectionDragArea` 的差别：那边靠命中测试认屏幕上已经建出来的格，不自动滚动；这里报的是**行号**，
/// 起手那行滚出视口、甚至已被回收也照常算，所以能跨屏连选。行 id 怎么取、选中集怎么变由页面定。
///
/// 每行包 [DragSelectRow]。识别器由本层持有（不在行上）：行被回收不会断掉手势。
class DragSelectRegion extends StatefulWidget {
  const DragSelectRegion({
    required this.enabled,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.child,
    super.key,
  });

  /// 多选态才为真。变化时子树形状不变（列表不会跳回顶部）。
  final bool enabled;

  /// 从第几行起手。
  final ValueChanged<int> onStart;

  /// 指针到了第几行（与上次不同才报；行与行之间、列表头尾之外取最近的一行）。
  final ValueChanged<int> onUpdate;

  /// 松手 / 手势被系统取消 / 中途退出多选。
  final VoidCallback onEnd;

  final Widget child;

  @override
  State<DragSelectRegion> createState() => _DragSelectRegionState();
}

class _DragSelectRegionState extends State<DragSelectRegion>
    with StateResourceScope<DragSelectRegion> {
  final GlobalKey<DragAutoScrollRegionState> _autoScroll =
      GlobalKey<DragAutoScrollRegionState>();
  final Set<_DragSelectRowState> _rows = <_DragSelectRowState>{};
  late final _DragSelectRecognizer _recognizer = _DragSelectRecognizer(
    debugOwner: this,
    onStart: _start,
    onUpdate: _move,
    onEnd: _finish,
  );

  /// 正在拖：指针位置（全局）与上次报出的行号。
  Offset? _pointer;
  int? _last;
  bool _resyncScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _recognizer.gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
  }

  @override
  void didUpdateWidget(DragSelectRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled && _pointer != null) {
      _recognizer.abandon();
      // 正在重建：回调里页面会 setState，挪到这一帧之后。
      schedulePostFrame((_) => _finish());
    }
  }

  @override
  void dispose() {
    _recognizer.dispose();
    super.dispose();
  }

  void _pointerDown(PointerDownEvent event, {bool handle = false}) {
    if (!widget.enabled || _pointer != null) return;
    if (_rowAt(event.position, nearest: false) == null) return;
    _recognizer.track(event, handle: handle);
  }

  void _start(Offset origin, {required bool held}) {
    final int? index = _rowAt(origin, nearest: true);
    if (index == null) return;
    _pointer = origin;
    _last = index;
    if (held) unawaited(Feedback.forLongPress(context));
    widget.onStart(index);
  }

  void _move(Offset position) {
    if (_pointer == null) return;
    _pointer = position;
    _autoScroll.currentState?.updateDrag(position);
    _sync();
  }

  void _sync() {
    final Offset? pointer = _pointer;
    if (pointer == null) return;
    final int? index = _rowAt(pointer, nearest: true);
    if (index == null || index == _last) return;
    _last = index;
    widget.onUpdate(index);
  }

  void _finish() {
    if (_pointer == null) return;
    _pointer = null;
    _last = null;
    _autoScroll.currentState?.endDrag();
    widget.onEnd();
  }

  /// 列表在指针底下滚了：等这一帧排好版再看指针下是哪一行。
  bool _onScroll(ScrollNotification _) {
    if (_pointer != null && !_resyncScheduled) {
      _resyncScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _resyncScheduled = false;
        if (mounted) _sync();
      });
    }
    return false;
  }

  /// [global] 处是第几行；[nearest] 时先夹进本层范围，再取最近的一行（竖向优先）。
  int? _rowAt(Offset global, {required bool nearest}) {
    final RenderObject? own = context.findRenderObject();
    if (own is! RenderBox || !own.hasSize) return null;
    final Offset raw = own.globalToLocal(global);
    final Offset p = nearest
        ? Offset(
            raw.dx.clamp(0, own.size.width).toDouble(),
            raw.dy.clamp(0, own.size.height).toDouble(),
          )
        : raw;
    int? best;
    double bestDy = double.infinity;
    double bestDx = double.infinity;
    for (final _DragSelectRowState row in _rows) {
      final RenderObject? box = row.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final Rect rect = MatrixUtils.transformRect(
        box.getTransformTo(own),
        Offset.zero & box.size,
      );
      final double dy = math.max(
        0,
        math.max(rect.top - p.dy, p.dy - rect.bottom),
      );
      final double dx = math.max(
        0,
        math.max(rect.left - p.dx, p.dx - rect.right),
      );
      if (dy < bestDy || (dy == bestDy && dx < bestDx)) {
        best = row.widget.index;
        bestDy = dy;
        bestDx = dx;
      }
    }
    return nearest || (bestDy == 0 && bestDx == 0) ? best : null;
  }

  @override
  Widget build(BuildContext context) => DragAutoScrollRegion(
    key: _autoScroll,
    includeAncestorScrollable: false,
    child: Listener(
      onPointerDown: _pointerDown,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: widget.child,
      ),
    ),
  );
}

/// [DragSelectRegion] 里的一行：登记行号与几何。没有外层 region 时什么都不做。
class DragSelectRow extends StatefulWidget {
  const DragSelectRow({required this.index, required this.child, super.key});

  final int index;
  final Widget child;

  @override
  State<DragSelectRow> createState() => _DragSelectRowState();
}

class _DragSelectRowState extends State<DragSelectRow> {
  _DragSelectRegionState? _region;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _region?._rows.remove(this);
    _region = context.findAncestorStateOfType<_DragSelectRegionState>();
    _region?._rows.add(this);
  }

  @override
  void dispose() {
    _region?._rows.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      DragAutoScrollTarget(child: widget.child);
}

/// 行里的拖动把手（勾选框）：从这里按下不用长按、竖着拖也算连选。点一下仍归里面的控件。
class DragSelectHandle extends StatelessWidget {
  const DragSelectHandle({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    // 比列表自己的滚动识别器先登记（命中路径由内到外）：同一次移动两边都过阈值时归连选。
    onPointerDown: (PointerDownEvent event) => context
        .findAncestorStateOfType<_DragSelectRegionState>()
        ?._pointerDown(event, handle: true),
    child: child,
  );
}

/// 连选手势：把手 / 鼠标 = 移动过阈值；其余 = 按住到长按时限（期间没移动）。成立之前不抢点击与滚动。
class _DragSelectRecognizer extends OneSequenceGestureRecognizer {
  _DragSelectRecognizer({
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    super.debugOwner,
  });

  final void Function(Offset origin, {required bool held}) onStart;
  final ValueChanged<Offset> onUpdate;
  final VoidCallback onEnd;

  int? _pointer;
  Offset _origin = Offset.zero;
  bool _direct = false;
  double _slop = kTouchSlop;
  Timer? _hold;

  /// 达到了起手条件 / 竞技场判给了本手势；两样齐了才开始。
  bool _ready = false;
  bool _won = false;
  bool _held = false;
  bool _started = false;

  /// 输了竞技场或不成立：后面的事件都不看。
  bool _dead = false;

  /// 跟踪这个指针（已在跟踪一个时不理：把手先登记，外层随后会再来一次）。
  void track(PointerDownEvent event, {required bool handle}) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    final bool mouse = event.kind == PointerDeviceKind.mouse;
    _direct = handle || mouse;
    // 鼠标不用它自己那档 1～2 像素的阈值：点一下手抖几像素不能变成连选。
    _slop = mouse ? kTouchSlop : computeHitSlop(event.kind, gestureSettings);
    addPointer(event);
  }

  /// 放弃当前手势，不再回调。
  void abandon() {
    _dead = true;
    _started = false;
    _hold?.cancel();
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _origin = event.position;
    _ready = _won = _held = _started = _dead = false;
    _hold = Timer(kLongPressTimeout, () => _begin(held: true));
  }

  void _begin({required bool held}) {
    if (_dead || _ready) return;
    _hold?.cancel();
    _ready = true;
    _held = held;
    if (_won) {
      _fire();
    } else {
      resolve(GestureDisposition.accepted);
    }
  }

  void _fire() {
    if (_started || _dead) return;
    _started = true;
    onStart(_origin, held: _held);
  }

  @override
  void acceptGesture(int pointer) {
    _won = true;
    if (_ready) _fire();
  }

  @override
  void rejectGesture(int pointer) {
    _dead = true;
    _hold?.cancel();
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (!_dead) {
      if (event is PointerMoveEvent) {
        if (!_ready && (event.position - _origin).distance > _slop) {
          if (_direct) {
            _begin(held: false);
          } else {
            resolve(GestureDisposition.rejected);
            _dead = true;
            _hold?.cancel();
          }
        }
        if (_started) onUpdate(event.position);
      } else if (event is PointerUpEvent || event is PointerCancelEvent) {
        if (_started) {
          _started = false;
          onEnd();
        } else {
          resolve(GestureDisposition.rejected);
        }
      }
    }
    stopTrackingIfPointerNoLongerDown(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _hold?.cancel();
    _pointer = null;
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  String get debugDescription => 'drag select';
}
