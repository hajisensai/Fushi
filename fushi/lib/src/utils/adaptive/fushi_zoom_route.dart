// 「卡片放大进详情」的几何与淡变节奏参考 prism_ui 的 open_container.dart
// （https://github.com/chen08209/prism_ui，chen08209），按 GPL-3.0 许可使用。
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 一张能当放大起点的卡片的把手：卡片自己持有，点按 / 长按 / 右键时 [activate]。
///
/// 推页的代码通常在页面 State 里、拿不到卡片的 context，所以起点不靠调用点传，
/// 而是「最近被激活的那张卡」：`adaptivePageRoute(zoomFromCard: true)` 取走它。
/// 长按菜单里点「详情」也走得通——激活发生在长按那一刻，菜单只是个弹层。
class FushiZoomHandle {
  _FushiZoomSourceState? _state;

  static FushiZoomHandle? _activated;
  static bool _listening = false;

  /// 记下「接下来推的页是从这张卡打开的」。
  ///
  /// 点一张卡不一定推页（游戏是启动、专辑可能是播放），所以记录在用户**下一次回到
  /// 这一页操作**时作废，见 [forgetIfBackIn]；否则之后从别处进详情会从这张不相干的
  /// 旧卡放大。
  void activate() {
    // 大块里套着卡（卡 + 卡上的兄弟按钮）时整块一起放大。
    _activated =
        _state?.context
            .findAncestorStateOfType<_FushiZoomSourceState>()
            ?._outermost
            ._handle ??
        this;
    if (_listening) return;
    _listening = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_handlePointer);
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  static void _forget() {
    _activated = null;
    if (!_listening) return;
    _listening = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_handlePointer);
    HardwareKeyboard.instance.removeHandler(_handleKey);
  }

  /// 按在卡片所在的那一页上 = 新的一次操作。按命中测试判：长按菜单盖在页面上，
  /// 点菜单项不会命中底下的页面，记录留着给「详情」用。
  static void _handlePointer(PointerEvent event) {
    if (event is! PointerDownEvent) return;
    final RenderObject? page = _activated?._state?._route?.subtreeContext
        ?.findRenderObject();
    final HitTestResult hit = HitTestResult();
    RendererBinding.instance.hitTestInView(hit, event.position, event.viewId);
    if (page == null ||
        hit.path.any((HitTestEntry entry) => entry.target == page)) {
      _forget();
    }
  }

  static bool _handleKey(KeyEvent event) {
    if (event is KeyDownEvent) {
      forgetIfBackIn(FocusManager.instance.primaryFocus?.context);
    }
    return false;
  }

  /// 按键 / 手柄操作落在 [focused]：它就在卡片所在的那一页上时，作废记录。
  static void forgetIfBackIn(BuildContext? focused) {
    if (_activated == null) return;
    final ModalRoute<Object?>? page = _activated?._state?._route;
    if (page == null || (focused != null && ModalRoute.of(focused) == page)) {
      _forget();
    }
  }

  /// 激活持焦的那张卡：手柄长按由卡片外层接，不经过卡片自己的回调。
  static void activateFocused() => FocusManager.instance.primaryFocus?.context
      ?.findAncestorStateOfType<_FushiZoomSourceState>()
      ?._handle
      .activate();

  /// 取走最近激活的卡（取走即清）。每次推页都要调，不放大的页也一样：否则点卡
  /// 开了播放器、回来再从别处进详情，会从那张不相干的旧卡放大。
  static FushiZoomHandle? take() {
    final FushiZoomHandle? handle = _activated;
    _forget();
    return handle != null && handle._state != null ? handle : null;
  }
}

/// 标出 [child] 是一张可以「从原位放大成整页」的卡。封面卡经 `shelfCoverCard`
/// 自动带上，只有不走它的块（如游戏首页的大块）才需要自己包。
///
/// 只记位置、画面与隐藏状态，不画任何控件外观，与设计系统无关。
class FushiZoomSource extends StatefulWidget {
  const FushiZoomSource({
    required this.child,
    this.handle,
    this.id,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    super.key,
  });

  final Widget child;

  /// 持有者自己的把手；null 时本组件自建，由子树用 [activate] 激活。
  final FushiZoomHandle? handle;

  /// 这张卡代表谁。返回时列表可能已经重排，按它找回同一项，不会缩进别人的卡。
  final Object? id;

  /// 卡片的圆角：放大时从它收到 0。
  final BorderRadius borderRadius;

  /// 激活 [context] 最近的 [FushiZoomSource]（卡内的「详情」按钮用）。
  static void activate(BuildContext context) => context
      .findAncestorStateOfType<_FushiZoomSourceState>()
      ?._handle
      .activate();

  /// 激活 [root] 之下、key 为 [key] 的子树里的那张卡：点击由外层格子接走（多选 /
  /// 拖排网格），卡片自己的回调收不到时用。
  static void activateWithin(BuildContext root, Key key) {
    bool found = false;
    void visit(Element element, bool inside) {
      if (found) return;
      final bool within = inside || element.widget.key == key;
      if (within && element is StatefulElement) {
        final State<StatefulWidget> state = element.state;
        if (state is _FushiZoomSourceState) {
          found = true;
          state._handle.activate();
          return;
        }
      }
      element.visitChildElements((Element child) => visit(child, within));
    }

    root.visitChildElements((Element child) => visit(child, false));
  }

  /// 先激活再执行 [action]。
  static VoidCallback opener(BuildContext context, VoidCallback action) => () {
    activate(context);
    action();
  };

  @override
  State<FushiZoomSource> createState() => _FushiZoomSourceState();
}

class _FushiZoomSourceState extends State<FushiZoomSource> {
  static final Set<_FushiZoomSourceState> _mounted = <_FushiZoomSourceState>{};

  /// 卡里登记的封面（[FushiZoomArea]）。恰好一块时从封面放大、书名留在原位；
  /// 没有或不止一块（整块大卡）时整张卡一起放大。
  final Set<_FushiZoomAreaState> _areas = <_FushiZoomAreaState>{};
  _FushiZoomAreaState? get _area => _areas.length == 1 ? _areas.single : null;

  BorderRadius get _radius => _area?.widget.borderRadius ?? widget.borderRadius;

  final FushiZoomHandle _own = FushiZoomHandle();
  FushiZoomHandle get _handle => widget.handle ?? _own;

  ModalRoute<Object?>? get _route => mounted ? ModalRoute.of(context) : null;

  _FushiZoomSourceState get _outermost =>
      context.findAncestorStateOfType<_FushiZoomSourceState>()?._outermost ??
      this;

  @override
  void initState() {
    super.initState();
    _mounted.add(this);
    _handle._state = this;
  }

  @override
  void didUpdateWidget(FushiZoomSource oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle != widget.handle) {
      oldWidget.handle?._state = null;
      _handle._state = this;
    }
  }

  @override
  void dispose() {
    _mounted.remove(this);
    if (_handle._state == this) _handle._state = null;
    super.dispose();
  }

  _RenderZoomSource? get _render {
    if (!mounted) return null;
    final RenderObject? render = (_area?.context ?? context).findRenderObject();
    return render is _RenderZoomSource &&
            render.attached &&
            render.hasSize &&
            !render.size.isEmpty
        ? render
        : null;
  }

  /// 在 [overlay] 坐标里的矩形；没布局、藏在没显示的分区里、滚出屏幕都是 null。
  Rect? rectIn(RenderBox overlay) {
    final _RenderZoomSource? box = _render;
    if (box == null || !_onstage(box)) return null;
    final Rect rect = Rect.fromPoints(
      overlay.globalToLocal(box.localToGlobal(Offset.zero)),
      overlay.globalToLocal(
        box.localToGlobal(box.size.bottomRight(Offset.zero)),
      ),
    );
    return rect.overlaps(Offset.zero & overlay.size) ? rect : null;
  }

  /// [box] 是否真的显示着；给了 [within] 只查到它为止。
  static bool _onstage(RenderObject box, {RenderObject? within}) {
    RenderObject child = box;
    RenderObject? parent = box.parent;
    while (parent != null && child != within) {
      if (parent is RenderOffstage && parent.offstage) return false;
      if (parent is RenderIndexedStack) {
        RenderBox? shown = parent.firstChild;
        for (int i = 0; i < (parent.index ?? -1) && shown != null; i++) {
          shown = parent.childAfter(shown);
        }
        if (parent.index == null || shown != child) return false;
      }
      child = parent;
      parent = parent.parent;
    }
    return true;
  }

  _RenderZoomSource? _hiddenBox;

  set hidden(bool value) {
    if (!value) {
      _hiddenBox?.hidden = false;
      _hiddenBox = null;
      return;
    }
    final _RenderZoomSource? box = _render;
    if (box == null || identical(box, _hiddenBox)) return;
    _hiddenBox?.hidden = false;
    _hiddenBox = box..hidden = true;
  }

  @override
  Widget build(BuildContext context) => _ZoomSourceBox(child: widget.child);
}

/// 卡片里的封面：最近的 [FushiZoomSource] 从它放大，而不是从整张卡（连书名）。
///
/// 只登记位置，不画控件外观，与设计系统无关；不在放大起点里时直接就是 [child]。
class FushiZoomArea extends StatefulWidget {
  const FushiZoomArea({
    required this.borderRadius,
    required this.child,
    super.key,
  });

  final BorderRadius borderRadius;
  final Widget child;

  @override
  State<FushiZoomArea> createState() => _FushiZoomAreaState();
}

class _FushiZoomAreaState extends State<FushiZoomArea> {
  _FushiZoomSourceState? _source;

  @override
  void initState() {
    super.initState();
    _source = context.findAncestorStateOfType<_FushiZoomSourceState>()
      ?.._areas.add(this);
  }

  @override
  void activate() {
    super.activate();
    _source?._areas.remove(this);
    _source = context.findAncestorStateOfType<_FushiZoomSourceState>()
      ?.._areas.add(this);
  }

  @override
  void dispose() {
    _source?._areas.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _source == null ? widget.child : _ZoomSourceBox(child: widget.child);
}

class _ZoomSourceBox extends SingleChildRenderObjectWidget {
  const _ZoomSourceBox({required super.child});

  @override
  _RenderZoomSource createRenderObject(BuildContext context) =>
      _RenderZoomSource();
}

/// 自成重绘边界，好把上一帧的画面原样取成图；飞行期间不画、但照常占位与布局。
class _RenderZoomSource extends RenderProxyBox {
  bool _hidden = false;
  bool _disposed = false;

  /// 飞行途中这块封面可能已被换掉（书架重排 / 占位卡换成入库的书），路由收尾时
  /// 才来还原它：已销毁的不再标脏。
  set hidden(bool value) {
    if (_disposed || _hidden == value) return;
    _hidden = value;
    markNeedsPaint();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_hidden) super.paint(context, offset);
  }

  /// [capture] 取图时四周多取的宽度。
  double get bleed => size.width * 0.1 + 24;

  ui.Image? capture(double pixelRatio) {
    final ContainerLayer? painted = layer;
    if (_hidden || painted is! OffsetLayer) return null;
    // 扇形叠放的后几本、投影都画在自己的盒子外面，一起取进来，不切边。
    return painted.toImageSync(
      (Offset.zero & size).inflate(bleed),
      pixelRatio: pixelRatio,
    );
  }
}

/// 从卡片打开整页的路由：封面整本飞到新页里它自己的位置（[FushiZoomLanding]），新页
/// 同时淡入；返回时原路飞回。全程只移动和等比缩放，不裁切。经 `adaptivePageRoute(zoomFromCard: true)` 创建。
///
/// 只多带「从哪张卡来、落到哪里」的状态：起止矩形、卡片画面、飞行期间把原卡藏起来。画面由
/// 主题转场外壳 `FushiBackdropPageTransitionsBuilder` 里的拖动返回层画，所以两套
/// 设计系统、iOS 边缘侧滑、Android 预测返回、页面背景全部照旧经过主题；墨水屏的
/// 主题没有这层外壳，自然不放大。
class FushiZoomPageRoute<T> extends MaterialPageRoute<T> {
  FushiZoomPageRoute({
    required super.builder,
    required FushiZoomHandle source,
    super.settings,
  }) : _handle = source;

  final FushiZoomHandle _handle;

  /// 被放大页盖住的那条路由 → 盖它的放大页。被盖页要知道自己上面是放大页才能
  /// 原地不动（不做主题转场的视差 / 淡出），而框架不暴露「我上面是谁」。
  static final Expando<FushiZoomPageRoute<Object?>> _covering =
      Expando<FushiZoomPageRoute<Object?>>();

  /// 盖住 [route] 的放大页；没有则 null。
  static FushiZoomPageRoute<Object?>? covering(Route<Object?> route) =>
      _covering[route];

  _FushiZoomSourceState? _source;
  Object? _sourceId;
  Route<Object?>? _sourceRoute;
  Route<Object?>? _covered;
  bool _captured = false;
  bool _wasCompleted = false;

  /// 卡片现在的位置（Navigator 覆盖层坐标）；null = 已经找不到它了，退回时原地
  /// 缩小淡出。
  Rect? get originRect => _originRect;
  Rect? _originRect;

  /// 卡片原来的尺寸（按宽铺满飞行中的矩形时要它的高宽比）。
  Size get tileSize => _tileSize;
  Size _tileSize = Size.zero;

  /// 卡片推页那一刻的画面。
  ui.Image? get tile => _tile;
  ui.Image? _tile;

  /// 卡片画面四周多取的宽度（见 [_RenderZoomSource.bleed]）。
  double get tileBleed => _tileBleed;
  double _tileBleed = 0;

  final Set<_FushiZoomLandingState> _landings = <_FushiZoomLandingState>{};
  _RenderZoomSource? _landingBox;

  /// 这张封面在新页里的落点（整页坐标）；null = 页里没有它或滚出了屏幕，封面就在
  /// 原处淡出。
  Rect? get landingRect => _landingRect;
  Rect? _landingRect;

  void _landingArrived() {
    if (_holds != null || !_captured || _landingRect != null) return;
    if (controller!.status != AnimationStatus.forward) return;
    if (_flightProgress <= _kLateLanding) _measureLanding();
  }

  /// 与画面同一条曲线下的进度（[FushiDragBackLayer] 画的就是它）。
  double get _flightProgress => FushiMotionScheme.of(
    navigator!.context,
  ).spatialSlow.curve.transform(controller!.value.clamp(0.0, 1.0));

  void _measureLanding() {
    _landingBox?.hidden = false;
    _landingBox = null;
    _landingRect = null;
    for (final _FushiZoomLandingState landing in _landings) {
      final ({_RenderZoomSource box, Rect rect})? found = landing._measure();
      if (found == null) continue;
      _landingBox = found.box;
      _landingRect = found.rect;
      return;
    }
  }

  /// 封面飞着时，页里落点上的那张先不画（否则同一本出现两次）。返回是否变了。
  bool syncLanding(FushiZoomFrame? frame) {
    final _RenderZoomSource? box = _landingBox;
    final bool hide = frame != null && frame.tile >= 1;
    if (box == null || box._hidden == hide) return false;
    box.hidden = hide;
    return true;
  }

  BorderRadius get originRadius => _originRadius;
  BorderRadius _originRadius = BorderRadius.zero;

  /// 此刻是否按放大画：系统「减弱动态效果」下不放大，退回主题转场。
  bool zoomsIn(BuildContext context) =>
      _captured && fushiMotionEnabled(context);

  @override
  Duration get transitionDuration => fushiRouteMotionDuration(
    this,
    _captured
        ? FushiMotionScheme.of(navigator!.context).spatialSlow.duration
        : super.transitionDuration,
  );

  @override
  Duration get reverseTransitionDuration => fushiRouteMotionDuration(
    this,
    _captured
        ? FushiMotionScheme.of(navigator!.context).spatialDefault.duration
        : super.reverseTransitionDuration,
  );

  /// 页面首帧搭建往往就要几十毫秒，动画若在同一帧起跑，开头一截会被整个吞掉。
  /// 所以先停住自己的 ticker，等首帧上屏（并等到 [FushiZoomArrivalHold] 的数据
  /// 就绪，最多 [_kArrivalHoldLimit]）再放行；这段时间屏幕上还是原卡。
  static const Duration _kArrivalHoldLimit = Duration(milliseconds: 120);

  /// 数据比上限还晚到时，飞行走到这里之前仍可改飞向真正的落点：此时封面几乎没动，
  /// 换目标看不出跳；再晚就让它原处淡出。
  static const double _kLateLanding = 0.08;

  _TickerCapture? _vsync;
  List<Completer<void>>? _holds;
  bool _disposed = false;

  @override
  AnimationController createAnimationController() => AnimationController(
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    debugLabel: debugLabel,
    vsync: _vsync = _TickerCapture(navigator!),
  );

  @override
  TickerFuture didPush() {
    final Ticker? ticker = _vsync?.ticker;
    if (!_captured || ticker == null || ticker.muted) return super.didPush();
    ticker.muted = true;
    final List<Completer<void>> holds = _holds = <Completer<void>>[];
    final TickerFuture pushed = super.didPush();
    final BuildContext host = navigator!.context;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) async {
      _holds = null;
      if (holds.isNotEmpty) {
        await Future.wait(<Future<void>>[
          for (final Completer<void> hold in holds) hold.future,
        ]).timeout(_kArrivalHoldLimit, onTimeout: () => const <void>[]);
      }
      if (_disposed || !host.mounted) return;
      _measureLanding();
      ticker.muted = !TickerMode.getValuesNotifier(host).value.enabled;
    });
    return pushed;
  }

  /// [context] 所在的页是否正从卡片里长出来。此时页内不再各自错峰淡入：整页
  /// 已经在动，再叠一层会先看到一张空页。
  static bool arrivingIn(BuildContext context) {
    final FushiZoomPageRoute<Object?>? route = context
        .getInheritedWidgetOfExactType<_ZoomArrivalScope>()
        ?.route;
    return route != null &&
        route._captured &&
        // 不看 [animation]：首帧为量 Hero 在台下布局时它报「已完成」。
        route.controller!.status != AnimationStatus.completed;
  }

  @override
  Widget buildContent(BuildContext context) =>
      _ZoomArrivalScope(route: this, child: super.buildContent(context));

  @override
  void install() {
    // 先取卡再装控制器：时长取决于有没有取到。
    _capture();
    super.install();
    controller!
      ..addListener(_handleTick)
      ..addStatusListener(_handleStatus);
  }

  RenderBox? get _overlayBox {
    final RenderObject? box = navigator?.overlay?.context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  void _capture() {
    final _FushiZoomSourceState? source = _handle._state;
    final RenderBox? overlay = _overlayBox;
    if (source == null || overlay == null) return;
    final Rect? rect = source.rectIn(overlay);
    if (rect == null) return;
    _source = source;
    _sourceId = source.widget.id;
    _sourceRoute = source._route;
    _originRect = rect;
    _originRadius = source._radius;
    _tileSize = source._render!.size;
    _tileBleed = source._render!.bleed;
    _tile = source._render!.capture(View.of(source.context).devicePixelRatio);
    _captured = true;
  }

  void _handleTick() {
    // 首帧为量 Hero 在台下布局，那时屏幕上还是原卡，藏了会闪。
    if (!offstage && controller!.status != AnimationStatus.completed) {
      _source?.hidden = true;
    }
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      _reveal();
    } else if (_wasCompleted && status.isAnimating) {
      // 页面可能滚动过，落点以现在的位置为准。
      if (_captured) _measureLanding();
      // 开始往回走：下面那页这一帧才重新布局，画完再量卡片现在在哪。
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        // 看状态不看 controller.isAnimating：手指按着时没有 ticker 在跑。
        if (navigator != null && controller!.status.isAnimating) _remeasure();
      });
    }
    _wasCompleted = status == AnimationStatus.completed;
  }

  void _remeasure() {
    final RenderBox? overlay = _overlayBox;
    if (!_captured || overlay == null) return;
    final _FushiZoomSourceState? now = _findSource();
    if (now != _source) {
      _reveal();
      _source = now;
      now?.hidden = true;
    }
    _originRect = now?.rectIn(overlay);
  }

  _FushiZoomSourceState? _findSource() {
    final _FushiZoomSourceState? known = _source;
    if (known != null && known.mounted && known.widget.id == _sourceId) {
      return known;
    }
    if (_sourceId == null) return null;
    for (final _FushiZoomSourceState s in _FushiZoomSourceState._mounted) {
      if (s.widget.id == _sourceId && s._route == _sourceRoute) {
        return s;
      }
    }
    return null;
  }

  void _reveal() {
    _source?.hidden = false;
  }

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    super.didChangePrevious(previousRoute);
    _uncover();
    _covered = previousRoute;
    if (previousRoute != null) _covering[previousRoute] = this;
  }

  void _uncover() {
    final Route<Object?>? covered = _covered;
    if (covered != null && identical(_covering[covered], this)) {
      _covering[covered] = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reveal();
    _landingBox?.hidden = false;
    _uncover();
    super.dispose();
    _tile?.dispose();
    _tile = null;
  }
}

class _ZoomArrivalScope extends InheritedWidget {
  const _ZoomArrivalScope({required this.route, required super.child});

  final FushiZoomPageRoute<Object?> route;

  @override
  bool updateShouldNotify(_ZoomArrivalScope oldWidget) => false;
}

/// 新页里「就是被点开的那张封面」的地方：套在代表它的那张卡（[FushiZoomSource]）外面，
/// 封面从书架飞过来落在这里。不是从卡片打开的页没有任何作用；不画控件外观，与设计
/// 系统无关。
class FushiZoomLanding extends StatefulWidget {
  const FushiZoomLanding({required this.child, super.key});

  final Widget child;

  @override
  State<FushiZoomLanding> createState() => _FushiZoomLandingState();
}

class _FushiZoomLandingState extends State<FushiZoomLanding> {
  FushiZoomPageRoute<Object?>? _route;
  Element? _page;

  @override
  void initState() {
    super.initState();
    _page = context
        .getElementForInheritedWidgetOfExactType<_ZoomArrivalScope>();
    _route = (_page?.widget as _ZoomArrivalScope?)?.route;
    final FushiZoomPageRoute<Object?>? route = _route;
    if (route == null) return;
    route._landings.add(this);
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) route._landingArrived();
    });
  }

  @override
  void dispose() {
    _route?._landings.remove(this);
    super.dispose();
  }

  ({_RenderZoomSource box, Rect rect})? _measure() {
    _FushiZoomSourceState? source;
    void visit(Element element) {
      if (source != null) return;
      if (element is StatefulElement &&
          element.state is _FushiZoomSourceState) {
        source = element.state as _FushiZoomSourceState;
        return;
      }
      element.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    final _RenderZoomSource? box = source?._render;
    final RenderObject? page = _page?.findRenderObject();
    if (box == null || page is! RenderBox || !page.hasSize) return null;
    // 只看页内：路由自己首帧为量 Hero 放在台下，布局已经是真的。
    if (!_FushiZoomSourceState._onstage(box, within: page)) return null;
    final Rect rect = MatrixUtils.transformRect(
      box.getTransformTo(page),
      Offset.zero & box.size,
    );
    // 滚出屏幕大半的落点等于没有：封面会飞到屏幕外去。
    return (Offset.zero & page.size).contains(rect.center)
        ? (box: box, rect: rect)
        : null;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 记下路由动画自己的 ticker，好在起跑前停住它。
class _TickerCapture implements TickerProvider {
  _TickerCapture(this._parent);

  final TickerProvider _parent;
  Ticker? ticker;

  @override
  Ticker createTicker(TickerCallback onTick) =>
      ticker = _parent.createTicker(onTick);
}

/// 首屏数据要异步读的页套上它：从卡片放大进来时先等 [ready]（有上限，见
/// [FushiZoomPageRoute]）再起跑，飞行中看到的就是内容而不是转圈。只在页面首帧
/// 登记一次；不是放大进来的页没有任何作用。
class FushiZoomArrivalHold extends StatefulWidget {
  const FushiZoomArrivalHold({
    required this.ready,
    required this.child,
    super.key,
  });

  final bool ready;
  final Widget child;

  @override
  State<FushiZoomArrivalHold> createState() => _FushiZoomArrivalHoldState();
}

class _FushiZoomArrivalHoldState extends State<FushiZoomArrivalHold> {
  Completer<void>? _hold;

  @override
  void initState() {
    super.initState();
    if (widget.ready) return;
    final List<Completer<void>>? holds = context
        .getInheritedWidgetOfExactType<_ZoomArrivalScope>()
        ?.route
        ._holds;
    if (holds != null) holds.add(_hold = Completer<void>());
  }

  @override
  void didUpdateWidget(FushiZoomArrivalHold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ready) _release();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  void _release() {
    _hold?.complete();
    _hold = null;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 飞行中某一刻的样子：页面底在 [rect]，内容在 [contentRect]，封面在 [tileRect]。
@immutable
class FushiZoomFrame {
  const FushiZoomFrame({
    required this.rect,
    required this.radius,
    Rect? contentRect,
    this.tileRect,
    this.page = 1,
    this.content = 1,
    this.tile = 0,
    this.scrim = 1,
  }) : contentRect = contentRect ?? rect;

  /// 封面还在书架上（[t] = 0）与整页（[t] = 1，样子是 [open]）之间。卡片找不到了
  /// 就没有封面在飞，只剩整页淡入 / 淡出。
  factory FushiZoomFrame.between(
    FushiZoomPageRoute<Object?> route,
    FushiZoomFrame open,
    double t,
    Size size,
  ) {
    final double unit = t.clamp(0.0, 1.0);
    // 页面底不缩（缩了会在四周露出一圈旧页），只有内容微微放大到位。
    final double grow = _kClosedScale + (1 - _kClosedScale) * unit;
    final Rect contentRect = Rect.fromCenter(
      center: open.rect.center,
      width: open.rect.width * grow,
      height: open.rect.height * grow,
    );
    // 先由页面底盖住旧页、再浮出内容：两页的内容从不同时半透明地叠在一起。
    final double page = math.min(1, unit / _kPageCovered);
    final double content = ((unit - _kContentFrom) / _kContentFade).clamp(
      0.0,
      1.0,
    );
    final Rect? origin = route.originRect;
    if (origin == null) {
      return FushiZoomFrame(
        rect: open.rect,
        radius: open.radius,
        contentRect: contentRect,
        page: page,
        content: content,
        scrim: open.scrim * unit,
      );
    }
    final Rect? landing = route.landingRect;
    final Rect end;
    final double tile;
    if (landing == null) {
      end = Rect.fromCenter(
        center: Offset.lerp(origin.center, open.rect.center, _kLiftLean)!,
        width: origin.width * _kLiftScale,
        height: origin.height * _kLiftScale,
      );
      tile = math.max(0, 1 - unit / _kLiftFade);
    } else {
      final double scale = size.width <= 0 ? 1 : contentRect.width / size.width;
      final double width = landing.width * scale;
      // 高按封面自己的比例算：叠放的合集封面与落点那一本可能差几像素。
      end = Rect.fromLTWH(
        contentRect.left + landing.left * scale,
        contentRect.top + landing.top * scale,
        width,
        origin.width <= 0 ? 0 : width * origin.height / origin.width,
      );
      // 到位了才与落点那一本交叉淡化（叠在后面的几本自然隐去），早了会看到重影。
      tile = route.animation!.status == AnimationStatus.reverse
          ? 1
          : math.min(1, (1 - unit) / (1 - _kLanded));
    }
    return FushiZoomFrame(
      rect: open.rect,
      radius: open.radius,
      contentRect: contentRect,
      tileRect: Rect.lerp(origin, end, t),
      page: page,
      content: content,
      tile: tile,
      scrim: open.scrim * unit,
    );
  }

  static const double _kPageCovered = 0.3;
  static const double _kContentFrom = 0.2;
  static const double _kContentFade = 0.35;
  static const double _kLanded = 0.985;
  static const double _kClosedScale = 0.96;
  static const double _kLiftLean = 0.1;
  static const double _kLiftScale = 1.12;
  static const double _kLiftFade = 0.55;

  final Rect rect;
  final BorderRadius radius;

  /// 整页内容（按全屏布局）缩放到的矩形。
  final Rect contentRect;

  /// 封面此刻的矩形（不含四周多取的投影 / 叠层）；null = 没有封面在飞。
  final Rect? tileRect;

  /// 页面底 / 页面内容 / 封面画面 / 底下压暗的不透明度。
  final double page;
  final double content;
  final double tile;
  final double scrim;
}

/// 把整页与封面按 [frame] 画：内容始终按全屏布局，只整体缩放，飞行中不重排。[frame]
/// 为 null = 静止，等同直接画 [child]。
///
/// 子树结构恒定（只换数值），静止与飞行之间切换不重挂页面。纯转场层，不画控件
/// 外观，M3E 与 Apple 共用一份；颜色全部取自主题。
class FushiZoomTransition extends StatelessWidget {
  const FushiZoomTransition({
    required this.route,
    required this.frame,
    required this.size,
    required this.fill,
    required this.child,
    super.key,
  });

  final FushiZoomPageRoute<Object?> route;
  final FushiZoomFrame? frame;
  final Size size;

  /// 飞行中垫在内容下面的页面底色。
  final Color fill;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool flying = frame != null;
    final FushiZoomFrame f =
        frame ??
        FushiZoomFrame(
          rect: Offset.zero & size,
          radius: BorderRadius.zero,
          scrim: 0,
        );
    final double scale = size.width <= 0 ? 1 : f.contentRect.width / size.width;
    final double tileScale = f.tileRect == null || route.tileSize.width <= 0
        ? 0
        : f.tileRect!.width / route.tileSize.width;
    final Rect tileBox =
        f.tileRect?.inflate(route.tileBleed * tileScale) ?? Rect.zero;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        IgnorePointer(
          child: ColoredBox(
            color: scheme.scrim.withValues(alpha: 0.15 * f.scrim),
          ),
        ),
        Positioned.fromRect(
          rect: f.rect,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: f.radius,
                boxShadow: <BoxShadow>[
                  if (flying)
                    BoxShadow(
                      color: scheme.shadow.withValues(
                        alpha: 0.3 * f.scrim * f.page,
                      ),
                      blurRadius: 32,
                      // 只画在外面：玻璃主题的页面底色半透明，画在里面会透出来。
                      blurStyle: BlurStyle.outer,
                    ),
                ],
              ),
            ),
          ),
        ),
        ClipRRect(
          clipBehavior: flying ? Clip.antiAlias : Clip.none,
          clipper: _FrameClipper(f.radius.toRRect(f.rect)),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              IgnorePointer(
                child: ColoredBox(
                  color: flying
                      ? fill.withValues(alpha: fill.a * f.page)
                      : Colors.transparent,
                ),
              ),
              Transform(
                transform: Matrix4.translationValues(
                  f.contentRect.left,
                  f.contentRect.top,
                  0,
                )..scaleByDouble(scale, scale, 1, 1),
                child: Opacity(opacity: f.content, child: child),
              ),
            ],
          ),
        ),
        Positioned.fromRect(
          rect: tileBox,
          child: IgnorePointer(
            child: Opacity(
              opacity: route.tile == null ? 0 : f.tile,
              child: RawImage(
                image: route.tile,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FrameClipper extends CustomClipper<RRect> {
  const _FrameClipper(this.rect);

  final RRect rect;

  @override
  RRect getClip(Size size) => rect;

  @override
  bool shouldReclip(_FrameClipper oldClipper) => oldClipper.rect != rect;
}
