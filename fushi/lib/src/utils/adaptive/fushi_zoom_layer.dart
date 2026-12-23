import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show fushiOpaquePageColor;
import 'package:fushi/src/utils/adaptive/fushi_zoom_route.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 主题转场（内层 builder）该看到的两条动画。
///
/// 卡片放大期间画面由 [FushiZoomLayer] 接管，内层一律喂已落定的值——否则桌面的淡入
/// 上滑、Android 的 fade-forwards 会叠在放大上。内层仍装着自己的返回手势（iOS 边缘
/// 侧滑、Android 预测返回），不因此丢失。
({Animation<double> primary, Animation<double> secondary}) zoomThemedAnimations(
  PageRoute<Object?> route,
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
) {
  final bool zooming =
      route is FushiZoomPageRoute<Object?> && route.zoomsIn(context);
  final bool underZoom =
      FushiZoomPageRoute.covering(route)?.zoomsIn(context) ?? false;
  return (
    primary: zooming ? kAlwaysCompleteAnimation : animation,
    secondary: underZoom ? kAlwaysDismissedAnimation : secondaryAnimation,
  );
}

/// 从卡片放大进来的页（[FushiZoomPageRoute]）的进出画面；其它路由原样画 [child]。
///
/// 装在主题转场外壳 `FushiBackdropPageTransitionsBuilder` 里，所以不用逐页接。墨水屏
/// 主题没有这层外壳，系统「减弱动态效果」下不放大，两者都退回主题转场。本层不接任何
/// 手势：返回手势只有系统自带的那几种（维护者 2026-12-24 拍板不做「任意处横拖返回」
/// 和下拉缩回）。
///
/// 纯转场层，不画控件外观，M3E 与 Apple 共用一份；弹簧取各自的 [FushiMotionScheme]。
class FushiZoomLayer extends StatefulWidget {
  const FushiZoomLayer({
    required this.route,
    required this.animation,
    required this.child,
    super.key,
  });

  final PageRoute<Object?> route;
  final Animation<double> animation;
  final Widget child;

  @override
  State<FushiZoomLayer> createState() => _FushiZoomLayerState();
}

class _FushiZoomLayerState extends State<FushiZoomLayer> {
  final SnapshotController _snapshot = SnapshotController();

  /// 路由自己的控制器：[FushiZoomLayer.animation] 在台下首帧（量 Hero）报「已完成」，
  /// 真实状态只有它知道。
  // ignore: invalid_use_of_protected_member
  late final AnimationController _controller = widget.route.controller!;

  CurvedAnimation? _curved;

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
    _curved?.dispose();
    _snapshot.dispose();
    super.dispose();
  }

  FushiZoomFrame? _zoomFrame(FushiZoomPageRoute<Object?> route, Size size) {
    if (widget.animation.isCompleted || !route.zoomsIn(context)) return null;
    return FushiZoomFrame.between(
      route,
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
          _controller.status == AnimationStatus.reverse;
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
    if (route is! FushiZoomPageRoute<Object?>) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, _) => _zoom(route),
    );
  }
}
