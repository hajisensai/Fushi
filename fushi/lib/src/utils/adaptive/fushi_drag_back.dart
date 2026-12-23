// 「任意处拖动返回」的行为与阈值移植自 prism_ui 的 drag_back.dart 与
// open_container.dart（https://github.com/chen08209/prism_ui，chen08209），
// 按 GPL-3.0 许可使用。
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/fushi_drag_back_gesture.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show fushiOpaquePageColor;
import 'package:fushi/src/utils/adaptive/fushi_zoom_route.dart';
import 'package:fushi/src/utils/adaptive/vetoed_back_swipe.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 横拖返回：已拖距离加上「按当前速度再走 [_kPopLead] 秒」达到页宽的这个比例就
/// 返回（iOS 27 模拟器实测值，来自 prism_ui）。
const double _kPopReach = 0.4665;
const double _kPopLead = 0.35;

/// 放大页的拖动：距离加 0.1 秒速度达到 150 逻辑像素就缩回；每拖过 60% 的边长
/// 页面缩小 0.4。
const double _kDismissDistance = 150;
const double _kDismissLead = 0.1;
const double _kDismissReach = 0.6;
const double _kDismissShrink = 0.4;

/// 手指按着时路由动画停在离 1 差一点的地方：到 1 会判成转场完成、把下面那页撤下
/// 台，到 0 会判成已经退出。
const double _kHeldEdge = 1e-6;

/// 被盖页的视差位移（页宽的比例）与压暗。
const double _kCoveredShift = 0.3;
const double _kCoveredDim = 0.1;

/// 正在（或刚松手、还没落定）被横拖返回的路由，按 Navigator 记。
///
/// 横拖时上下两页都由本层自己按手指画，主题转场要让开；上面那页知道自己被拖，
/// 下面那页只能从这里知道。
final Expando<PageRoute<Object?>> _slidingRoutes =
    Expando<PageRoute<Object?>>();

/// 主题转场（内层 builder）该看到的两条动画。
///
/// 横拖返回与卡片放大期间画面由 [FushiDragBackLayer] 接管，内层一律喂已落定的
/// 值——否则桌面的淡入上滑、Android 的 fade-forwards 会叠在跟手位移上。内层仍装着
/// 自己的返回手势（iOS 边缘侧滑、Android 预测返回），不因此丢失。
({Animation<double> primary, Animation<double> secondary}) dragBackAnimations(
  PageRoute<Object?> route,
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
) {
  final NavigatorState? navigator = route.navigator;
  final PageRoute<Object?>? sliding = navigator == null
      ? null
      : _slidingRoutes[navigator];
  final bool ownsPrimary =
      identical(sliding, route) ||
      (route is FushiZoomPageRoute<Object?> && route.zoomsIn(context));
  final bool ownsSecondary =
      (sliding != null && !identical(sliding, route)) ||
      (FushiZoomPageRoute.covering(route)?.zoomsIn(context) ?? false);
  return (
    primary: ownsPrimary ? kAlwaysCompleteAnimation : animation,
    secondary: ownsSecondary ? kAlwaysDismissedAnimation : secondaryAnimation,
  );
}

enum _DragPhase {
  /// 没有拖动。
  idle,

  /// 手指按着。
  held,

  /// 松手没过阈值，正在弹回。
  returning,

  /// 已退出，正在滑走 / 缩回卡片。
  leaving,
}

/// 每一页都有的拖动返回层：在页面任意处朝阅读方向末端横拖即可跟手返回；从卡片
/// 放大进来的页（[FushiZoomPageRoute]）改为整页随手指缩小，横向、向下都行，松手
/// 缩回原卡。放大 / 缩回的画面也在这里画。
///
/// 装在主题转场外壳 `FushiBackdropPageTransitionsBuilder` 里，所以不用逐页接。
/// 谁不响应见 [probeDragBack]；墨水屏主题没有这层外壳，系统「减弱动态效果」下本层
/// 不接手势也不放大，两者都只剩原有的退化行为（iOS 边缘侧滑照旧）。页面用
/// `PopScope(canPop: false)` 拦返回时，同一处横拖走 [VetoedBackSwipe] 的阻尼 +
/// `maybePop()`。
///
/// **手势计数**：[NavigatorState.didStartUserGesture] 与 `didStopUserGesture` 必须
/// 一一配对，失配会让整个 app 点不动（见 `predictive_back_page_transitions.dart`）。
/// 这里只在 [_holding] 翻转时各调一次；手势中途路由被 pop / 替换 / 销毁都会经
/// [_release] 或 [dispose] 把它还掉。
///
/// 纯转场层，不画控件外观，M3E 与 Apple 共用一份；弹簧取各自的 [FushiMotionScheme]。
class FushiDragBackLayer extends StatefulWidget {
  const FushiDragBackLayer({
    required this.route,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
    super.key,
  });

  final PageRoute<Object?> route;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<FushiDragBackLayer> createState() => _FushiDragBackLayerState();
}

class _FushiDragBackLayerState extends State<FushiDragBackLayer>
    with SingleTickerProviderStateMixin {
  late final FushiDragBackRecognizer _recognizer;

  /// 放大页弹回整页的进度（0 = 松手处，1 = 整页）。
  late final AnimationController _back = AnimationController(vsync: this)
    ..addListener(_rebuild);
  final SnapshotController _snapshot = SnapshotController();

  /// 路由自己的控制器：要直接按手指写进度、按松手速度起弹簧。
  // ignore: invalid_use_of_protected_member
  late final AnimationController _controller = widget.route.controller!;

  _DragPhase _phase = _DragPhase.idle;
  bool _zoomed = false;
  Axis _axis = Axis.horizontal;

  /// 起拖点（本层坐标）、已拖距离（逻辑方向：dx 朝阅读方向末端为正）。
  Offset _origin = Offset.zero;
  Offset _dragged = Offset.zero;
  Size _extent = Size.zero;

  /// 松手 / 中途退出那一刻页面的样子，以及当时的路由进度：从这里缩回卡片。
  FushiZoomFrame? _leftFrom;
  double _leftAt = 1;

  bool _holding = false;
  NavigatorState? _navigator;

  CurvedAnimation? _curved;

  @override
  void initState() {
    super.initState();
    _recognizer = FushiDragBackRecognizer(probe: _probe, debugOwner: this)
      ..onStart = _handleStart
      ..onUpdate = _handleUpdate
      ..onEnd = _handleEnd
      ..onCancel = _handleCancel;
    _controller.addStatusListener(_handleStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.route is! FushiZoomPageRoute<Object?>) return;
    final FushiMotionScheme motion = FushiMotionScheme.of(context);
    _curved?.dispose();
    _curved = CurvedAnimation(
      parent: _controller,
      curve: motion.spatialSlow.curve,
      reverseCurve: motion.spatialDefault.curve,
    );
  }

  @override
  void dispose() {
    _recognizer.dispose();
    _controller.removeStatusListener(_handleStatus);
    _curved?.dispose();
    _back.dispose();
    _snapshot.dispose();
    _clearSliding();
    _endGesture(treeLocked: true);
    super.dispose();
  }

  void _rebuild() => setState(() {});

  double get _towardEnd => switch (Directionality.of(context)) {
    TextDirection.rtl => -1,
    TextDirection.ltr => 1,
  };

  Offset _toLogical(Offset value) => Offset(value.dx * _towardEnd, value.dy);

  DragBackProbe _probe(Offset position) => probeDragBack(context, position);

  bool get _zooms {
    final PageRoute<Object?> route = widget.route;
    return route is FushiZoomPageRoute<Object?> && route.zoomsIn(context);
  }

  bool get _canDrag {
    final PageRoute<Object?> route = widget.route;
    return _phase == _DragPhase.idle &&
        fushiMotionEnabled(context) &&
        route.isCurrent &&
        !route.fullscreenDialog &&
        route.popGestureEnabled &&
        !route.popGestureInProgress;
  }

  // ── 手势 ───────────────────────────────────────────────────────────────

  void _handlePointerDown(PointerDownEvent event) {
    if (!_canDrag) return;
    _recognizer
      ..towardEnd = _towardEnd
      ..allowsDownward = _zooms
      ..addPointer(event);
  }

  void _handleStart(DragStartDetails details) {
    // 按下到认领之间页面可能已经改成拦返回、或被推了新页。
    if (!_canDrag) return;
    final NavigatorState navigator = widget.route.navigator!;
    _phase = _DragPhase.held;
    _zoomed = _zooms;
    _axis = _recognizer.axis ?? Axis.horizontal;
    _origin = details.localPosition;
    _dragged = Offset.zero;
    _extent = context.size ?? Size.zero;
    // 先登记再动进度：进度一变上下两页就重建，要按「正在横拖」画。
    if (!_zoomed) _slidingRoutes[navigator] = widget.route;
    _navigator = navigator;
    _holding = true;
    navigator.didStartUserGesture();
    _controller.value = 1 - _kHeldEdge;
    _rebuild();
  }

  void _handleUpdate(DragUpdateDetails details) {
    if (_phase != _DragPhase.held) return;
    if (!widget.route.isCurrent) {
      _interrupted();
      return;
    }
    _dragged += _toLogical(details.delta);
    if (_zoomed) {
      _rebuild();
    } else {
      _controller.value = (1 - _dragged.dx / _extent.width).clamp(
        _kHeldEdge,
        1 - _kHeldEdge,
      );
    }
  }

  void _handleCancel() {
    if (_phase == _DragPhase.held) _letGo(Offset.zero);
  }

  void _handleEnd(DragEndDetails details) {
    if (_phase == _DragPhase.held) {
      _letGo(_toLogical(details.velocity.pixelsPerSecond));
    }
  }

  void _letGo(Offset velocity) {
    final PageRoute<Object?> route = widget.route;
    if (!route.isCurrent) {
      _interrupted();
      return;
    }
    final bool wanted = _zoomed
        ? switch (_axis) {
                Axis.horizontal => _dragged.dx + _kDismissLead * velocity.dx,
                Axis.vertical => _dragged.dy + _kDismissLead * velocity.dy,
              } >=
              _kDismissDistance
        : _dragged.dx + _kPopLead * velocity.dx >= _kPopReach * _extent.width;
    // 拖着的时候页面改成了拦返回：弹回，再交给页面自己的返回处理。
    final bool vetoed =
        route.willHandlePopInternally ||
        route.popDisposition == RoutePopDisposition.doNotPop;
    if (!wanted || vetoed) {
      _return(velocity);
      if (wanted) {
        // 先还计数：手势进行中各路由都不接焦点，页面弹出的确认框会拿不到。
        _endGesture();
        route.navigator?.maybePop();
      }
      return;
    }
    if (_zoomed) _leaveFromHere();
    _phase = _DragPhase.leaving;
    route.navigator!.pop();
    // pop 已让控制器按固定时长往回走；换成接着松手速度的弹簧。
    _controller.animateBackWith(
      _settleSpring.simulation(
        _controller.value,
        0,
        velocity: _zoomed ? 0 : -velocity.dx / math.max(1, _extent.width),
      ),
    );
    _endGesture();
  }

  FushiSpringSpec get _settleSpring =>
      FushiMotionScheme.of(context).effectsSlow;

  void _return(Offset velocity) {
    _phase = _DragPhase.returning;
    if (_zoomed) {
      _back.value = 0;
      _back.fushiSpringTo(1, _settleSpring).whenComplete(() {
        // 弹回途中又被 pop：那条路径已经接手。
        if (mounted && _phase == _DragPhase.returning) _controller.value = 1;
      });
    } else {
      _controller.animateWith(
        _settleSpring.simulation(
          _controller.value,
          1,
          velocity: -velocity.dx / math.max(1, _extent.width),
        ),
      );
    }
  }

  /// 拖着的时候路由不再是当前页（上面推了新页 / 被替换）：放手、把页面放回原位。
  void _interrupted() {
    _return(Offset.zero);
    _endGesture();
  }

  void _handleStatus(AnimationStatus status) {
    switch (status) {
      case AnimationStatus.reverse:
        // 不是本层发起的退出（返回键、程序化 pop）：接着当前位置走完，计数先还。
        if (_phase == _DragPhase.held || _phase == _DragPhase.returning) {
          if (_zoomed) _leaveFromHere();
          _phase = _DragPhase.leaving;
          _back.stop();
          _endGesture();
        }
      case AnimationStatus.completed:
        if (_phase != _DragPhase.idle) {
          _phase = _DragPhase.idle;
          _dragged = Offset.zero;
          _leftFrom = null;
          _clearSliding();
          _endGesture();
        }
      case AnimationStatus.dismissed:
        _endGesture();
      case AnimationStatus.forward:
        break;
    }
    if (mounted && !_buildLocked) _rebuild();
  }

  void _leaveFromHere() {
    _leftFrom = _draggedFrame();
    _leftAt = _controller.value;
  }

  void _clearSliding() {
    final NavigatorState? navigator = _navigator;
    if (navigator != null &&
        identical(_slidingRoutes[navigator], widget.route)) {
      _slidingRoutes[navigator] = null;
    }
  }

  static bool get _buildLocked =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;

  /// 还掉手势计数（只在确实持有时）。树锁着时（[dispose]、构建期被 pop）推到帧末：
  /// `didStopUserGesture` 会通知各路由重建。
  void _endGesture({bool treeLocked = false}) {
    if (!_holding) return;
    _holding = false;
    final NavigatorState navigator = _navigator!;
    if (!treeLocked && !_buildLocked) {
      navigator.didStopUserGesture();
      return;
    }
    SchedulerBinding.instance
      ..addPostFrameCallback((Duration _) {
        if (navigator.mounted) navigator.didStopUserGesture();
      })
      // 树可能已经静止，没有新帧就没有帧末回调。
      ..ensureVisualUpdate();
  }

  // ── 画面 ───────────────────────────────────────────────────────────────

  /// 超出 [reach] 的部分越拖越沉。
  double _rubber(double distance) {
    final double width = math.max(1, _extent.width);
    return (1 - 1 / (0.55 * distance.abs() / width + 1)) *
        width *
        distance.sign;
  }

  /// 手指按着（或弹回途中）时整页所在的位置：绕起拖点缩小、随手指平移。
  FushiZoomFrame _draggedFrame() {
    final bool horizontal = _axis == Axis.horizontal;
    final double side = horizontal ? _extent.width : _extent.height;
    final double reach = math.max(1, _kDismissReach * side);
    final double raw = horizontal ? _dragged.dx : _dragged.dy;
    final double along = raw < 0
        ? 0
        : math.min(raw, reach) + _rubber(math.max(0, raw - reach));
    final double aside = _rubber(horizontal ? _dragged.dy : _dragged.dx);
    final double remaining = _phase == _DragPhase.returning
        ? 1 - _back.value
        : 1;
    final Offset moved =
        _toLogical(horizontal ? Offset(along, aside) : Offset(aside, along)) *
        remaining;
    final double progress = along / reach * remaining;
    final double scale = 1 - _kDismissShrink * progress;
    final Offset center = _extent.center(Offset.zero);
    final FushiZoomPageRoute<Object?> route =
        widget.route as FushiZoomPageRoute<Object?>;
    return FushiZoomFrame(
      rect: Rect.fromCenter(
        center: center + moved + (_origin - center) * (1 - scale),
        width: _extent.width * scale,
        height: _extent.height * scale,
      ),
      radius: route.originRadius * math.min(1, progress * 3),
      scrim: (1 - progress).clamp(0.0, 1.0),
    );
  }

  FushiZoomFrame? _zoomFrame(FushiZoomPageRoute<Object?> route, Size size) {
    // [FushiDragBackLayer.animation] 在台下首帧（量 Hero）是「已完成」。
    if (widget.animation.isCompleted || !route.zoomsIn(context)) return null;
    final FushiZoomFrame? left = _leftFrom;
    if (left != null) {
      return FushiZoomFrame.between(
        route,
        left,
        (_controller.value / _leftAt).clamp(0.0, 1.0),
        size,
      );
    }
    if (_phase == _DragPhase.held || _phase == _DragPhase.returning) {
      return _draggedFrame();
    }
    return FushiZoomFrame.between(
      route,
      FushiZoomFrame(rect: Offset.zero & size, radius: BorderRadius.zero),
      // iOS 边缘侧滑 / Android 预测返回直接按手指写进度，套曲线就不跟手了。
      route.popGestureInProgress ? _controller.value : _curved!.value,
      size,
    );
  }

  Widget _zoom(FushiZoomPageRoute<Object?> route) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final Size size = constraints.biggest;
      final FushiZoomFrame? frame = _zoomFrame(route, size);
      // 落点那一本藏起 / 恢复后，旧快照里的画面就不对了。
      if (route.syncLanding(frame)) _snapshot.clear();
      // 往回缩的每一帧只变位置：画快照，不整页重画。放大时页面还在加载，实时画。
      _snapshot.allowSnapshotting =
          route.allowSnapshotting &&
          frame != null &&
          (_phase != _DragPhase.idle ||
              _controller.status == AnimationStatus.reverse);
      return FushiZoomTransition(
        route: route,
        frame: frame,
        size: size,
        fill: fushiOpaquePageColor(context),
        // 整页本身就是从卡片长出来的，封面再单独飞一份会叠成两张。
        child: HeroMode(
          enabled: frame == null && !_flying(route),
          child: SnapshotWidget(
            controller: _snapshot,
            mode: SnapshotMode.permissive,
            autoresize: true,
            child: widget.child,
          ),
        ),
      );
    },
  );

  bool _flying(FushiZoomPageRoute<Object?> route) =>
      route.zoomsIn(context) && !_controller.isCompleted;

  @override
  Widget build(BuildContext context) {
    final PageRoute<Object?> route = widget.route;
    final NavigatorState? navigator = route.navigator ?? _navigator;
    final PageRoute<Object?>? sliding = navigator == null
        ? null
        : _slidingRoutes[navigator];
    final bool dragged = identical(sliding, route);
    final double covered = sliding == null || dragged
        ? 0
        : widget.secondaryAnimation.value;
    final Widget page = route is FushiZoomPageRoute<Object?>
        ? _zoom(route)
        : widget.child;
    return Listener(
      onPointerDown: _handlePointerDown,
      onPointerMove: _recognizer.previewMove,
      behavior: HitTestBehavior.translucent,
      child: VetoedBackSwipe.anywhere(
        route: route,
        probe: _probe,
        child: FractionalTranslation(
          translation: Offset(
            _towardEnd *
                (dragged
                    ? 1 - widget.animation.value
                    : -_kCoveredShift * covered),
            0,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              boxShadow: <BoxShadow>[
                if (dragged)
                  BoxShadow(
                    color: Theme.of(
                      context,
                    ).colorScheme.shadow.withValues(alpha: 0.12),
                    blurRadius: 24,
                    blurStyle: BlurStyle.outer,
                  ),
              ],
            ),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                color: covered == 0
                    ? null
                    : Theme.of(context).colorScheme.scrim.withValues(
                        alpha: _kCoveredDim * covered,
                      ),
              ),
              child: page,
            ),
          ),
        ),
      ),
    );
  }
}
