import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// TODO-1113 P3: whether mouse click-to-focus should be wired on a focus target.
///
/// Gated on the LOGICAL target platform ([defaultTargetPlatform], so tests can
/// override it) being a desktop OS. Mobile / touch platforms do NOT get click-
/// to-focus: there directional focus navigation is a controller/keyboard affair
/// and a tap is already a plain activation with no ring to carry.
bool get _mouseFocusNavigationEnabledForPlatform {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
    case TargetPlatform.macOS:
    case TargetPlatform.linux:
      return true;
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.fuchsia:
      return false;
  }
}

class FushiFocusTarget extends StatefulWidget {
  const FushiFocusTarget({
    super.key,
    required this.id,
    required this.child,
    this.focusNode,
    this.enabled = true,
    this.autofocus = false,
    this.autoHome = true,
    this.focusShape,
  });

  final FushiFocusId id;
  final Widget child;
  final FocusNode? focusNode;
  final bool enabled;
  final bool autofocus;

  /// Forwarded to [FushiFocusTargetEntry.autoHome]: set false on interactive
  /// chrome (e.g. a collapsible settings section header) so passive focus
  /// auto-home skips it in favour of the first content row. Explicit
  /// directional navigation still reaches it.
  final bool autoHome;

  /// Forwarded to [FushiFocusTargetEntry.focusShape]: lets the app-wide focus
  /// ring share the exact highlight outline instead of guessing from descendants.
  final OutlinedBorder? focusShape;

  @override
  State<FushiFocusTarget> createState() => _FushiFocusTargetState();
}

class FushiFocusRegistration extends StatefulWidget {
  const FushiFocusRegistration({
    required this.id,
    required this.focusNode,
    required this.child,
    super.key,
    this.enabled = true,
    this.focusShape,
  });

  final FushiFocusId id;
  final FocusNode focusNode;
  final Widget child;
  final bool enabled;
  final OutlinedBorder? focusShape;

  @override
  State<FushiFocusRegistration> createState() => _FushiFocusRegistrationState();
}

class _FushiFocusRegistrationState extends State<FushiFocusRegistration> {
  late final Object _owner = Object();
  FushiFocusController? _controller;
  BuildContext? _targetContext;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller = FushiFocusRoot.maybeControllerOf(context);
    _register();
  }

  @override
  void didUpdateWidget(FushiFocusRegistration oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool identityChanged =
        oldWidget.id != widget.id ||
        !identical(oldWidget.focusNode, widget.focusNode);
    if (identityChanged) {
      _unregister(oldWidget.id, oldWidget.focusNode);
    }
    _register();
  }

  @override
  void dispose() {
    _unregister(widget.id, widget.focusNode);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _FushiFocusTargetAnchor(
      onReady: (BuildContext targetContext) {
        _targetContext = targetContext;
        _register(repairBeforeNextFrame: true);
      },
      child: widget.child,
    );
  }

  void _register({bool repairBeforeNextFrame = false}) {
    final FushiFocusController? controller = _controller;
    if (controller == null) return;
    final BuildContext? targetContext = _targetContext;
    if (targetContext == null) return;
    controller.register(
      FushiFocusTargetEntry(
        id: widget.id,
        focusNode: widget.focusNode,
        context: targetContext,
        enabled: widget.enabled,
        owner: _owner,
        focusShape: widget.focusShape,
      ),
      repairBeforeNextFrame: repairBeforeNextFrame,
    );
  }

  void _unregister(FushiFocusId id, FocusNode node) {
    _controller?.unregister(id, node, _owner);
  }
}

class _FushiFocusTargetState extends State<FushiFocusTarget> {
  late FocusNode _ownedNode;
  late final Object _owner = Object();
  FushiFocusController? _controller;
  FocusNode? _registeredNode;
  BuildContext? _targetContext;

  FocusNode get _focusNode => widget.focusNode ?? _ownedNode;

  @override
  void initState() {
    super.initState();
    _ownedNode = FocusNode(debugLabel: widget.id.value);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller = FushiFocusRoot.maybeControllerOf(context);
    _register();
  }

  @override
  void didUpdateWidget(FushiFocusTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool identityChanged =
        oldWidget.id != widget.id ||
        !identical(oldWidget.focusNode, widget.focusNode);
    if (identityChanged) {
      _unregister(oldWidget.id, _registeredNode ?? _focusNode);
    }
    _register();
  }

  @override
  void dispose() {
    _unregister(widget.id, _registeredNode ?? _focusNode);
    _ownedNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget focus = Focus(
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      canRequestFocus: widget.enabled,
      skipTraversal: !widget.enabled,
      child: _FushiFocusTargetAnchor(
        onReady: (BuildContext targetContext) {
          _targetContext = targetContext;
          _register(repairBeforeNextFrame: true);
        },
        child: widget.child,
      ),
    );
    // TODO-1113 P3: on desktop, a mouse click on a focus target should carry
    // directional-navigation focus here so subsequent keyboard/gamepad traversal
    // continues from what the user clicked. The [Listener] does NOT consume the
    // event (child InkWell/GestureDetector still activates as usual — no double
    // fire) and does NOT invoke ActivateIntent; it only moves focus. Restricted
    // to real mouse pointers and to enabled targets; touch/stylus and mobile
    // platforms keep the old plain-tap behaviour.
    if (!widget.enabled || !_mouseFocusNavigationEnabledForPlatform) {
      return focus;
    }
    return Listener(onPointerDown: _handleMousePointerDown, child: focus);
  }

  /// TODO-1113 P3: carries focus to this target on a mouse press. Mouse-only so
  /// touch input on a desktop touchscreen keeps plain-tap behaviour; activation
  /// is left entirely to the child's own tap handling to avoid double firing.
  ///
  /// 不 reveal：指针按得到的目标就在屏幕上，reveal 只会把页面滚走（右键唤菜单时
  /// 库页下滚、浮动顶栏收起，反馈 1120 #i10）。
  ///
  /// BUG-5189：焦点已经在本目标的**子孙**上时（行内录制区、卡片里的输入框），按下
  /// 本目标子树里的任何位置都不改焦点——那个子孙是此刻的键盘所有者，点击本来就落
  /// 在它所在的这块里。旧实现无条件 `requestById`，快捷键设置页开着焦点导航时，
  /// 录制中点一下录制条就把主焦点从录制器拽回整行，随后的 Esc 绕过录制器冒泡到
  /// 全局「返回」，整页被弹出。
  void _handleMousePointerDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    final FocusNode node = _focusNode;
    if (node.hasFocus && !node.hasPrimaryFocus) return;
    _controller?.requestById(widget.id, reveal: false);
  }

  void _register({bool repairBeforeNextFrame = false}) {
    final FushiFocusController? controller = _controller;
    if (controller == null) return;
    final BuildContext? targetContext = _targetContext;
    if (targetContext == null) return;
    _registeredNode = _focusNode;
    controller.register(
      FushiFocusTargetEntry(
        id: widget.id,
        focusNode: _focusNode,
        context: targetContext,
        enabled: widget.enabled,
        owner: _owner,
        autoHome: widget.autoHome,
        focusShape: widget.focusShape,
      ),
      repairBeforeNextFrame: repairBeforeNextFrame,
    );
  }

  void _unregister(FushiFocusId id, FocusNode node) {
    _controller?.unregister(id, node, _owner);
  }
}

/// Declaratively registers one or more directional anchors on the ambient
/// [FushiFocusController] for the lifetime of [child]. An anchor makes pressing
/// a direction while [source] is focused jump to an explicit target focusId,
/// short-circuiting geometry (see [FushiFocusController.registerDirectionalAnchor]).
/// Outside a [FushiFocusRoot] it is an inert pass-through.
class FushiFocusDirectionalAnchor extends StatefulWidget {
  const FushiFocusDirectionalAnchor({
    required this.source,
    required this.anchors,
    required this.child,
    super.key,
  });

  final FushiFocusId source;

  /// direction -> target focusId for [source].
  final Map<FushiFocusDirection, FushiFocusId> anchors;
  final Widget child;

  @override
  State<FushiFocusDirectionalAnchor> createState() =>
      _FushiFocusDirectionalAnchorState();
}

class _FushiFocusDirectionalAnchorState
    extends State<FushiFocusDirectionalAnchor> {
  FushiFocusController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final FushiFocusController? next = FushiFocusRoot.maybeControllerOf(
      context,
    );
    if (!identical(next, _controller)) {
      _clear();
      _controller = next;
    }
    _apply();
  }

  @override
  void didUpdateWidget(FushiFocusDirectionalAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        !_sameAnchors(oldWidget.anchors, widget.anchors)) {
      _clearFor(oldWidget.source, oldWidget.anchors);
      _apply();
    }
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  bool _sameAnchors(
    Map<FushiFocusDirection, FushiFocusId> a,
    Map<FushiFocusDirection, FushiFocusId> b,
  ) {
    if (a.length != b.length) return false;
    for (final MapEntry<FushiFocusDirection, FushiFocusId> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  void _apply() {
    final FushiFocusController? controller = _controller;
    if (controller == null) return;
    widget.anchors.forEach((
      FushiFocusDirection direction,
      FushiFocusId target,
    ) {
      controller.registerDirectionalAnchor(widget.source, direction, target);
    });
  }

  void _clear() => _clearFor(widget.source, widget.anchors);

  void _clearFor(
    FushiFocusId source,
    Map<FushiFocusDirection, FushiFocusId> anchors,
  ) {
    final FushiFocusController? controller = _controller;
    if (controller == null) return;
    anchors.forEach((FushiFocusDirection direction, FushiFocusId target) {
      controller.unregisterDirectionalAnchor(source, direction, target);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _FushiFocusTargetAnchor extends StatefulWidget {
  const _FushiFocusTargetAnchor({required this.onReady, required this.child});

  final ValueChanged<BuildContext> onReady;
  final Widget child;

  @override
  State<_FushiFocusTargetAnchor> createState() =>
      _FushiFocusTargetAnchorState();
}

class _FushiFocusTargetAnchorState extends State<_FushiFocusTargetAnchor>
    with StateResourceScope<_FushiFocusTargetAnchor> {
  final GlobalKey _anchorKey = GlobalKey();
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleReady();
  }

  @override
  void didUpdateWidget(_FushiFocusTargetAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleReady();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleReady();
    return _FushiFocusRenderAnchor(key: _anchorKey, child: widget.child);
  }

  void _scheduleReady() {
    if (_scheduled) return;
    _scheduled = true;
    schedulePostFrame((_) {
      _scheduled = false;
      if (!mounted) return;
      final BuildContext? anchorContext = _anchorKey.currentContext;
      if (anchorContext != null) {
        widget.onReady(anchorContext);
      }
    });
  }
}

class _FushiFocusRenderAnchor extends SingleChildRenderObjectWidget {
  const _FushiFocusRenderAnchor({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) {
    return RenderProxyBox();
  }
}
