// 「卡片放大进详情」的几何与淡变节奏参考 prism_ui 的 open_container.dart
// （https://github.com/chen08209/prism_ui，chen08209），按 GPL-3.0 许可使用。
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
    final RenderObject? render = context.findRenderObject();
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

  static bool _onstage(RenderObject box) {
    RenderObject child = box;
    RenderObject? parent = box.parent;
    while (parent != null) {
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

  set hidden(bool value) {
    if (!mounted) return;
    final RenderObject? render = context.findRenderObject();
    if (render is _RenderZoomSource) render.hidden = value;
  }

  @override
  Widget build(BuildContext context) => _ZoomSourceBox(child: widget.child);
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
  set hidden(bool value) {
    if (_hidden == value) return;
    _hidden = value;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_hidden) super.paint(context, offset);
  }

  ui.Image? capture(double pixelRatio) {
    final ContainerLayer? painted = layer;
    if (_hidden || painted is! OffsetLayer) return null;
    return painted.toImageSync(Offset.zero & size, pixelRatio: pixelRatio);
  }
}

/// 从卡片原位放大成整页的路由，经 `adaptivePageRoute(zoomFromCard: true)` 创建。
///
/// 只多带「从哪张卡来」的状态：起止矩形、卡片画面、飞行期间把原卡藏起来。画面由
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
    _originRadius = source.widget.borderRadius;
    _tileSize = source._render!.size;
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
    _reveal();
    _uncover();
    super.dispose();
    _tile?.dispose();
    _tile = null;
  }
}

/// 飞行中的整页某一刻的样子。
@immutable
class FushiZoomFrame {
  const FushiZoomFrame({
    required this.rect,
    required this.radius,
    this.page = 1,
    this.tile = 0,
    this.scrim = 1,
  });

  /// 卡片（[t] = 0）与整页（[t] = 1）之间。卡片找不到了就原地缩小淡出。
  factory FushiZoomFrame.between(
    FushiZoomPageRoute<Object?> route,
    FushiZoomFrame open,
    double t,
    Size size,
  ) {
    final double unit = t.clamp(0.0, 1.0);
    final Rect? origin = route.originRect;
    return FushiZoomFrame(
      rect: Rect.lerp(
        origin ??
            Rect.fromCenter(
              center: size.center(Offset.zero),
              width: size.width * _kLostScale,
              height: size.height * _kLostScale,
            ),
        open.rect,
        t,
      )!,
      radius: BorderRadius.lerp(route.originRadius, open.radius, unit)!,
      // 整页在前 65% 淡入、卡片在后 65% 淡出：中段两者交叠，不会露出空底。
      page: origin == null ? unit : math.min(1, unit / _kFade),
      tile: origin == null ? 0 : math.min(1, (1 - unit) / _kFade),
      scrim: open.scrim * unit,
    );
  }

  static const double _kFade = 0.65;
  static const double _kLostScale = 0.85;

  final Rect rect;
  final BorderRadius radius;

  /// 整页内容 / 卡片画面 / 底下压暗的不透明度。
  final double page;
  final double tile;
  final double scrim;
}

/// 把整页按 [frame] 画：内容始终按全屏布局，只缩放与裁剪，飞行中不重排。[frame]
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
    final double scale = size.width <= 0 ? 1 : f.rect.width / size.width;
    final Size tile = route.tileSize;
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
                      color: scheme.shadow.withValues(alpha: 0.3 * f.scrim),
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
                transform: Matrix4.translationValues(f.rect.left, f.rect.top, 0)
                  ..scaleByDouble(scale, scale, 1, 1),
                child: Opacity(opacity: f.page, child: child),
              ),
              Positioned(
                left: f.rect.left,
                top: f.rect.top,
                width: f.rect.width,
                height: tile.width <= 0
                    ? 0
                    : f.rect.width * tile.height / tile.width,
                child: IgnorePointer(
                  child: Opacity(
                    opacity: route.tile == null ? 0 : f.tile,
                    child: RawImage(image: route.tile, fit: BoxFit.fill),
                  ),
                ),
              ),
            ],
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
