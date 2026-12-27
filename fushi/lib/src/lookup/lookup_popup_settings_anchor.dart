/// 「弹窗设置」面板的挂载：开在查词弹窗旁边或叠在上面，开关它都不碰弹窗本身。
///
/// 面板是一条不遮罩的 [PopupRoute]，推进弹窗所在的那个 Navigator：挂在根 Overlay 的弹窗自带
/// 导航层（`LookupOverlayNavigator`），所以面板总画在弹窗之上，系统返回 / Esc / 手柄 B 也都先关
/// 面板、不关弹窗。弹窗所在的矩形不拦指针，面板开着时照样能滚弹窗、点弹窗里的按钮。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/lookup/lookup_popup_panel_spec.dart'
    show AppPopupPanelHost;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 面板相对弹窗的位置。
enum LookupPopupPanelPlacement {
  /// 开在弹窗右边 / 左边，弹窗整个露着。
  right,
  left,

  /// 旁边放不下（含手机）：叠在弹窗上。
  over,

  /// 窗口就是弹窗本身（Android 应用外查词窗）：在弹窗里整页打开。
  full;

  /// 面板挡住了弹窗：每一页顶上都要有缩小版预览。
  bool get coversPopup => this == over || this == full;
}

/// 面板的摆法：横向定死，纵向由内容高度决定（见 [LookupPopupPanelFrame.topFor]）。
@immutable
class LookupPopupPanelFrame {
  const LookupPopupPanelFrame({
    required this.placement,
    required this.left,
    required this.width,
    required this.area,
    required this.preferredTop,
    required this.maxHeight,
  });

  final LookupPopupPanelPlacement placement;
  final double left;
  final double width;

  /// 面板能待的区域（屏幕去掉安全区、软键盘与边距）。
  final Rect area;
  final double preferredTop;
  final double maxHeight;

  /// 高 [height] 的面板顶边：和弹窗齐顶，放不下就往上挪。
  double topFor(double height) => placement == LookupPopupPanelPlacement.full
      ? area.top
      : math.max(area.top, math.min(preferredTop, area.bottom - height));

  @override
  bool operator ==(Object other) =>
      other is LookupPopupPanelFrame &&
      other.placement == placement &&
      other.left == left &&
      other.width == width &&
      other.area == area &&
      other.preferredTop == preferredTop &&
      other.maxHeight == maxHeight;

  @override
  int get hashCode =>
      Object.hash(placement, left, width, area, preferredTop, maxHeight);
}

const double kLookupPopupPanelWidth = 344;
const double kLookupPopupPanelMaxHeight = 560;

/// 面板与弹窗、与屏幕边的间距。
const double _kPanelGap = 14;
const double _kPanelMargin = 12;

/// 面板摆在哪：[popup] 是弹窗此刻的矩形，与 [screen] 同一坐标系；[inset] 是安全区加软键盘。
/// 纯函数，单元可测。
LookupPopupPanelFrame lookupPopupPanelFrame({
  required Size screen,
  required EdgeInsets inset,
  required Rect popup,
}) {
  final Rect safe = inset.deflateRect(Offset.zero & screen);
  final bool fillsWindow =
      popup.width >= screen.width - 2 &&
      popup.height >= safe.height * 0.9 &&
      screen.width < kLookupPopupPanelWidth * 2;
  if (fillsWindow) {
    return LookupPopupPanelFrame(
      placement: LookupPopupPanelPlacement.full,
      left: safe.left,
      width: safe.width,
      area: safe,
      preferredTop: safe.top,
      maxHeight: safe.height,
    );
  }
  final Rect area = safe.deflate(_kPanelMargin);
  LookupPopupPanelFrame at(
    LookupPopupPanelPlacement placement,
    double left,
    double width,
  ) => LookupPopupPanelFrame(
    placement: placement,
    left: left,
    width: width,
    area: area,
    preferredTop: popup.top,
    maxHeight: math.max(0, math.min(kLookupPopupPanelMaxHeight, area.height)),
  );
  final double right = popup.right + _kPanelGap;
  if (right + kLookupPopupPanelWidth <= area.right) {
    return at(LookupPopupPanelPlacement.right, right, kLookupPopupPanelWidth);
  }
  final double left = popup.left - _kPanelGap - kLookupPopupPanelWidth;
  if (left >= area.left) {
    return at(LookupPopupPanelPlacement.left, left, kLookupPopupPanelWidth);
  }
  final double width = math.min(area.width, kLookupPopupPanelWidth);
  return at(
    LookupPopupPanelPlacement.over,
    (popup.center.dx - width / 2).clamp(area.left, area.right - width),
    width,
  );
}

/// 面板内容；[frame] 变了（弹窗挪动、改大小、窗口变形）会重建。
typedef LookupPopupPanelBuilder =
    Widget Function(
      BuildContext context,
      LookupPopupPanelFrame frame,
      VoidCallback close,
    );

/// 应用内面板的构造口。面板要用设置渲染器与整张设置表，它们依赖 AppModel 与全部设置页；弹窗
/// 宿主只认这个口，入口（`app_main.dart` / `popup_main.dart`）登记实现，不把设置页拖进宿主的依赖。
typedef LookupPopupSettingsPanelFactory =
    Widget Function({
      required AppPopupPanelHost host,
      required LookupPopupPanelPlacement placement,
      required VoidCallback onClose,
      required VoidCallback onOpenAll,
      required VoidCallback onChanged,
    });

LookupPopupSettingsPanelFactory? _panelFactory;

void registerLookupPopupSettingsPanel(
  LookupPopupSettingsPanelFactory? factory,
) {
  _panelFactory = factory;
}

/// 应用内两个弹窗宿主家族（页面弹窗栈、查词 mixin）共用的接线。[openAllSettings] 推整页设置，
/// 期间弹窗停靠到屏外；[onChanged] 让宿主按新偏好重算弹窗盒子（宽高、停靠、缩放）。
Widget withLookupPopupSettingsPanel({
  required bool visible,
  required ModuleId? module,
  required VoidCallback openAllSettings,
  required VoidCallback onChanged,
  required Widget Function(VoidCallback? openSettings) builder,
}) {
  final LookupPopupSettingsPanelFactory? factory = _panelFactory;
  return LookupPopupSettingsAnchor(
    visible: visible,
    panelBuilder: factory == null
        ? null
        : (_, LookupPopupPanelFrame frame, VoidCallback close) => factory(
            host: AppPopupPanelHost(module: module),
            placement: frame.placement,
            onClose: close,
            onOpenAll: () {
              close();
              openAllSettings();
            },
            onChanged: onChanged,
          ),
    builder: (_, VoidCallback? openSettings) => builder(openSettings),
  );
}

/// 包在查词弹窗外面，把「打开弹窗设置」交给 [builder]。没有 Navigator 可推的宿主（悬浮歌词的根
/// builder）和没有面板的进程拿到 null，菜单里就没有这一行。
class LookupPopupSettingsAnchor extends StatefulWidget {
  const LookupPopupSettingsAnchor({
    required this.visible,
    required this.panelBuilder,
    required this.builder,
    super.key,
  });

  /// 弹窗此刻在屏上；变 false（关了、停靠到屏外）时面板跟着关。
  final bool visible;
  final LookupPopupPanelBuilder? panelBuilder;
  final Widget Function(BuildContext context, VoidCallback? openSettings)
  builder;

  @override
  State<LookupPopupSettingsAnchor> createState() =>
      _LookupPopupSettingsAnchorState();
}

class _LookupPopupSettingsAnchorState extends State<LookupPopupSettingsAnchor>
    with StateResourceScope<LookupPopupSettingsAnchor> {
  _LookupPopupSettingsRoute? _route;

  void _open() {
    if (_route != null || !widget.visible) return;
    final NavigatorState navigator = Navigator.of(context);
    final Rect? rect = _popupRect(navigator);
    if (rect == null) return;
    final _LookupPopupSettingsRoute route = _LookupPopupSettingsRoute(
      popup: ValueNotifier<Rect>(rect),
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: (BuildContext context, LookupPopupPanelFrame frame, close) =>
          widget.panelBuilder?.call(context, frame, close) ??
          const SizedBox.shrink(),
    );
    _route = route;
    _trackPopup(route, navigator);
    unawaited(
      navigator.push<void>(route).whenComplete(() {
        if (identical(_route, route)) _route = null;
      }),
    );
  }

  /// 弹窗在 [navigator] 里的矩形。
  Rect? _popupRect(NavigatorState navigator) {
    final RenderObject? box = context.findRenderObject();
    final RenderObject? host = navigator.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || host == null) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(host),
      Offset.zero & box.size,
    );
  }

  /// 面板开着期间每帧量一次弹窗在哪；自己不催帧。
  void _trackPopup(_LookupPopupSettingsRoute route, NavigatorState navigator) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !navigator.mounted || !identical(_route, route)) return;
      final Rect? rect = _popupRect(navigator);
      if (rect != null) route.popup.value = rect;
      _trackPopup(route, navigator);
    });
  }

  static void _remove(_LookupPopupSettingsRoute route) {
    if (route.isActive) route.navigator?.removeRoute(route);
  }

  @override
  void didUpdateWidget(LookupPopupSettingsAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible || _route == null) return;
    // 弹窗藏起来了：等这一帧建完再摘路由（build 期间不能改 Navigator）。[_route] 留到真摘掉，
    // 同一帧里又被卸载时由 [dispose] 接手。
    schedulePostFrame((_) {
      final _LookupPopupSettingsRoute? route = _route;
      if (route != null && !widget.visible) _remove(route);
    });
  }

  @override
  void dispose() {
    final _LookupPopupSettingsRoute? route = _route;
    _route = null;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _remove(route));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    widget.panelBuilder == null || Navigator.maybeOf(context) == null
        ? null
        : _open,
  );
}

class _LookupPopupSettingsRoute extends PopupRoute<void> {
  _LookupPopupSettingsRoute({
    required this.popup,
    required this.themes,
    required this.builder,
  });

  /// 弹窗此刻的矩形（Navigator 坐标）。
  final ValueNotifier<Rect> popup;
  final CapturedThemes themes;
  final LookupPopupPanelBuilder builder;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration =>
      fushiRouteMotionDuration(this, FushiMotion.short);

  @override
  void install() {
    super.install();
    LookupOverlayNavigator.registerPanel(this);
  }

  void _close() {
    if (isCurrent) navigator?.pop();
  }

  @override
  Widget buildModalBarrier() => ValueListenableBuilder<Rect>(
    valueListenable: popup,
    builder: (BuildContext context, Rect rect, _) => _BarrierAroundPopup(
      popup: rect,
      // 右键走绑定表（默认绑的就是它）：用户把右键给了别的动作，这里就让位，不会一按两用。
      child: ContextMenuTrigger(
        onInvoke: (_) => _close(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: _close,
          child: const SizedBox.expand(),
        ),
      ),
    ),
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          ValueListenableBuilder<Rect>(
            valueListenable: popup,
            builder: (BuildContext context, Rect rect, _) {
              final LookupPopupPanelFrame frame = lookupPopupPanelFrame(
                screen: constraints.biggest,
                inset:
                    MediaQuery.paddingOf(context) +
                    EdgeInsets.only(
                      bottom: MediaQuery.viewInsetsOf(context).bottom,
                    ),
                popup: rect,
              );
              return CustomSingleChildLayout(
                delegate: _PanelLayout(frame),
                // 自成一层：macOS 按「画在平台视图之上的矩形」划走弹窗的指针（BUG-1692），
                // 只该划走面板自己那一块。
                child: RepaintBoundary(child: builder(context, frame, _close)),
              );
            },
          ),
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final Animation<double> curved = CurvedAnimation(
      parent: animation,
      curve: FushiMotion.standard,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }

  @override
  void dispose() {
    LookupOverlayNavigator.unregisterPanel(this);
    popup.dispose();
    super.dispose();
  }
}

class _PanelLayout extends SingleChildLayoutDelegate {
  const _PanelLayout(this.frame);

  final LookupPopupPanelFrame frame;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: frame.width,
        maxWidth: frame.width,
        minHeight: frame.placement == LookupPopupPanelPlacement.full
            ? frame.maxHeight
            : 0,
        maxHeight: frame.maxHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset(frame.left, frame.topFor(childSize.height));

  @override
  bool shouldRelayout(_PanelLayout oldDelegate) => oldDelegate.frame != frame;
}

/// 点面板和弹窗以外的地方关面板；弹窗那块放行。
class _BarrierAroundPopup extends SingleChildRenderObjectWidget {
  const _BarrierAroundPopup({required this.popup, required super.child});

  final Rect popup;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBarrierAroundPopup(popup);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBarrierAroundPopup renderObject,
  ) => renderObject.popup = popup;
}

class _RenderBarrierAroundPopup extends RenderProxyBox {
  _RenderBarrierAroundPopup(this.popup);

  Rect popup;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !popup.contains(position) && super.hitTest(result, position: position);
}
