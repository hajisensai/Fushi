import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

/// 缩放上限。
const double kWorkNetworkMaxScale = 3;

/// 「看全貌」最多放大到多少：节点很少时也不把卡片撑得过大。
const double _kFitMaxScale = 1.25;

/// 单步缩放（按钮 / 键盘）的倍数。
const double _kZoomStep = 1.25;

/// 键盘平移一步的屏幕像素。
const double _kPanStep = 96;

/// 看某一个节点时至少放大到多少（卡片文字读得清）。
const double _kReadableScale = 0.9;

/// 画布变换的唯一持有者。「画面不会被拖丢」是 [value] 写入时的不变式：手势、滚轮、
/// 惯性、按钮、焦点跟随都经同一个 setter 夹取，不必各自判边界。
///
/// 只有平移与等比缩放。内容比视口小的方向整个留在视口内，比视口大的方向不许露出
/// 内容之外的空白。
class WorkNetworkViewController extends TransformationController {
  Size _viewport = Size.zero;
  Size _content = Size.zero;

  /// 还停在「全貌」：视口 / 内容变化时继续自动适配；用户动过之后只保证不越界。
  bool get fitted => _fitted;
  bool _fitted = true;

  double get scale => value.storage[0];
  Offset get translation => Offset(value.storage[12], value.storage[13]);

  /// 整张图正好放进视口的倍数，也是缩小的下限。
  double get fitScale {
    if (_viewport.isEmpty || _content.isEmpty) return 1;
    return math.min(
      _kFitMaxScale,
      math.min(
        _viewport.width / _content.width,
        _viewport.height / _content.height,
      ),
    );
  }

  /// 全貌：水平居中、贴顶。
  Matrix4 get fitTransform {
    final double s = fitScale;
    return _matrix(s, Offset((_viewport.width - _content.width * s) / 2, 0));
  }

  /// 视口与内容尺寸；变了才重新适配 / 夹取。
  void configure({required Size viewport, required Size content}) {
    if (viewport == _viewport && content == _content) return;
    _viewport = viewport;
    _content = content;
    value = _fitted ? fitTransform : value;
  }

  void markMoved() => _fitted = false;
  void markFitted() => _fitted = true;

  /// 以视口内的 [focal] 为定点缩放到 [target] 倍。
  Matrix4 zoomed(Matrix4 from, double target, Offset focal) {
    final double s0 = from.storage[0];
    final double s = target.clamp(fitScale, kWorkNetworkMaxScale);
    final Offset t0 = Offset(from.storage[12], from.storage[13]);
    return clampTransform(_matrix(s, focal - (focal - t0) * (s / s0)));
  }

  Matrix4 panned(Matrix4 from, Offset delta) => clampTransform(
    _matrix(
      from.storage[0],
      Offset(from.storage[12], from.storage[13]) + delta,
    ),
  );

  /// 刚好让画布上的 [rect] 整个可见的最小平移；放不下时居中。
  Matrix4 revealing(Matrix4 from, Rect rect) {
    const double inset = 12;
    final double s = from.storage[0];
    final Rect r = Rect.fromLTWH(
      rect.left * s + from.storage[12],
      rect.top * s + from.storage[13],
      rect.width * s,
      rect.height * s,
    ).inflate(inset);
    double axis(double lo, double hi, double extent) {
      if (hi - lo > extent) return (extent - (lo + hi)) / 2;
      if (lo < 0) return -lo;
      return hi > extent ? extent - hi : 0;
    }

    return panned(
      from,
      Offset(
        axis(r.left, r.right, _viewport.width),
        axis(r.top, r.bottom, _viewport.height),
      ),
    );
  }

  /// 把 [rect] 放到视口正中，并放大到看得清。
  Matrix4 centering(Rect rect) {
    final double s = math.max(scale, _kReadableScale);
    return clampTransform(
      _matrix(s, _viewport.center(Offset.zero) - rect.center * s),
    );
  }

  Offset get viewportCenter => _viewport.center(Offset.zero);

  /// 把 [m] 夹进合法范围（见类注释）。
  Matrix4 clampTransform(Matrix4 m) {
    if (_viewport.isEmpty || _content.isEmpty) return m;
    final double s = m.storage[0].clamp(fitScale, kWorkNetworkMaxScale);
    double axis(double t, double viewport, double content) {
      final double slack = viewport - content * s;
      return slack >= 0 ? t.clamp(0, slack) : t.clamp(slack, 0);
    }

    return _matrix(
      s,
      Offset(
        axis(m.storage[12], _viewport.width, _content.width),
        axis(m.storage[13], _viewport.height, _content.height),
      ),
    );
  }

  static Matrix4 _matrix(double scale, Offset t) => Matrix4.identity()
    ..translateByDouble(t.dx, t.dy, 0, 1)
    ..scaleByDouble(scale, scale, 1, 1);

  @override
  set value(Matrix4 next) => super.value = clampTransform(next);
}

/// 画布内容构造时可用的视图操作。
abstract interface class WorkNetworkView {
  /// [rect]（画布坐标）处的可聚焦内容：键盘 / 手柄把焦点移进去时画面跟过去。
  Widget follow({required Rect rect, required Widget child});

  /// 放大并居中到 [rect]。
  void show(Rect rect);
}

/// 关系网的可缩放画布 + 下方一条图例与缩放工具栏。
///
/// - 触屏双指缩放、单指拖动；鼠标滚轮缩放、按住拖动；触控板双指平移 / 捏合缩放。
/// - 键盘（页面经 [WorkNetworkViewportState.handleKey] 转入）：`+` / `-` 缩放、`0` 回到全貌、Shift + 方向键平移；焦点导航没开、也没有
///   控件持焦时，裸方向键也平移。焦点走到视口外的节点时画面自动跟过去（手柄同一条
///   路径），工具栏三个按钮可聚焦。
/// - 首屏自动缩放到看见整张图；用户没动过之前，窗口变化时继续自动适配。
///
/// 画布本身是内容层、与设计系统无关；工具栏走 [FushiFloatingToolbar]（M3E / Apple
/// 两套）。
class WorkNetworkViewport extends StatefulWidget {
  const WorkNetworkViewport({
    required this.contentBuilder,
    required this.legend,
    super.key,
  });

  /// 给定视口大小，返回画布大小与其内容。
  final ({Size size, Widget child}) Function(
    BuildContext context,
    Size viewport,
    WorkNetworkView view,
  )
  contentBuilder;

  final Widget legend;

  @override
  State<WorkNetworkViewport> createState() => WorkNetworkViewportState();
}

class WorkNetworkViewportState extends State<WorkNetworkViewport>
    with SingleTickerProviderStateMixin
    implements WorkNetworkView {
  final WorkNetworkViewController _view = WorkNetworkViewController();
  late final AnimationController _motion = AnimationController(vsync: this)
    ..addListener(_onMotion);
  Matrix4 _from = Matrix4.identity();
  Matrix4 _to = Matrix4.identity();

  /// 当前持焦内容的画布矩形：缩放以它为定点，看着的那张卡不会跑出画面。
  Rect? _focused;

  @visibleForTesting
  WorkNetworkViewController get controller => _view;

  @override
  void dispose() {
    _motion.dispose();
    _view.dispose();
    super.dispose();
  }

  void _onMotion() {
    final double t = FushiMotion.enter.transform(_motion.value);
    _view.value = Matrix4Tween(begin: _from, end: _to).transform(t);
  }

  /// 动画途中再次操作时从目的地接着算，连按不丢步。
  Matrix4 get _settled => _motion.isAnimating ? _to : _view.value;

  void _animateTo(Matrix4 target) {
    _from = _view.value.clone();
    _to = target;
    _motion.duration = fushiMotionDuration(context, FushiMotion.medium);
    _motion.forward(from: 0);
  }

  void zoomBy(double factor) {
    final Matrix4 base = _settled;
    _view.markMoved();
    final Rect? focused = _focused;
    Offset focal = _view.viewportCenter;
    if (focused != null) {
      final Offset p =
          focused.center * base.storage[0] +
          Offset(base.storage[12], base.storage[13]);
      if (p.dx >= 0 &&
          p.dy >= 0 &&
          p.dx <= focal.dx * 2 &&
          p.dy <= focal.dy * 2) {
        focal = p;
      }
    }
    _animateTo(_view.zoomed(base, base.storage[0] * factor, focal));
  }

  void fit() {
    _view.markFitted();
    _animateTo(_view.fitTransform);
  }

  void _panBy(Offset delta) {
    _view.markMoved();
    _animateTo(_view.panned(_settled, delta));
  }

  @override
  void show(Rect rect) {
    _view.markMoved();
    _animateTo(_view.centering(rect));
  }

  void _onFollowFocus(Rect rect, bool focused) {
    if (!focused) {
      if (_focused == rect) _focused = null;
      return;
    }
    _focused = rect;
    // 触屏点按也会移焦，那时手指底下的画面不该动。
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
      return;
    }
    final Matrix4 base = _settled;
    final Matrix4 next = _view.revealing(base, rect);
    if (next == base) return;
    _view.markMoved();
    _animateTo(next);
  }

  @override
  Widget follow({required Rect rect, required Widget child}) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (bool focused) => _onFollowFocus(rect, focused),
    child: child,
  );

  /// 画布快捷键。由**页面级** key sink 转进来（[node] 即那个 sink），不在这里自挂
  /// Focus：图加载完之前焦点往往已落在页头按钮上，挂在画布里的 sink 收不到键。
  KeyEventResult handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed) return KeyEventResult.ignored;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      zoomBy(_kZoomStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      zoomBy(1 / _kZoomStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
      fit();
      return KeyEventResult.handled;
    }
    final Offset? direction = switch (key) {
      LogicalKeyboardKey.arrowLeft => const Offset(_kPanStep, 0),
      LogicalKeyboardKey.arrowRight => const Offset(-_kPanStep, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, _kPanStep),
      LogicalKeyboardKey.arrowDown => const Offset(0, -_kPanStep),
      _ => null,
    };
    if (direction == null ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    // 裸方向键归焦点导航；没有焦点导航、也没有控件持焦时它无处可去，用来平移。
    final bool bareIsFree =
        node.hasPrimaryFocus &&
        FushiFocusRoot.maybeControllerOf(context, listen: false) == null;
    if (!keyboard.isShiftPressed && !bareIsFree) return KeyEventResult.ignored;
    _panBy(direction);
    return KeyEventResult.handled;
  }

  Widget _canvas(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final Size viewport = constraints.biggest;
      if (viewport.isEmpty) return const SizedBox.shrink();
      final ({Size size, Widget child}) content = widget.contentBuilder(
        context,
        viewport,
        this,
      );
      _view.configure(viewport: viewport, content: content.size);
      return InteractiveViewer(
        key: const ValueKey<String>('work-network-viewer'),
        transformationController: _view,
        constrained: false,
        // 边界由 [WorkNetworkViewController] 夹取：InteractiveViewer 自己的边界
        // 不允许内容比视口小。
        boundaryMargin: const EdgeInsets.all(double.infinity),
        minScale: _view.fitScale,
        maxScale: kWorkNetworkMaxScale,
        onInteractionStart: (_) => _motion.stop(),
        onInteractionUpdate: (_) => _view.markMoved(),
        child: SizedBox.fromSize(
          key: const ValueKey<String>('work-network-canvas'),
          size: content.size,
          child: content.child,
        ),
      );
    },
  );

  // 自成一个焦点面板：否则它与页头同组，方向键会在两者之间直接跳、越过画布里的节点。
  Widget _toolbar() => FocusTraversalGroup(child: _toolbarBody());

  Widget _toolbarBody() => FushiFloatingToolbar(
    compact: true,
    groups: <List<FushiToolbarItem>>[
      <FushiToolbarItem>[
        FushiToolbarItem(
          key: const ValueKey<String>('work-network-zoom-out'),
          icon: FushiIcons.zoomOut,
          label: t.media_link_network_zoom_out,
          onPressed: () => zoomBy(1 / _kZoomStep),
        ),
        FushiToolbarItem(
          key: const ValueKey<String>('work-network-fit'),
          icon: FushiIcons.fullscreen,
          label: t.media_link_network_fit,
          onPressed: fit,
        ),
        FushiToolbarItem(
          key: const ValueKey<String>('work-network-zoom-in'),
          icon: FushiIcons.zoomIn,
          label: t.media_link_network_zoom_in,
          onPressed: () => zoomBy(_kZoomStep),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= 600;
        final Widget legend = ConstrainedBox(
          // 字号放大时图例可能很高：最多占四分之一，其余滚动看，画布始终有地方。
          constraints: BoxConstraints(maxHeight: constraints.maxHeight / 4),
          child: SingleChildScrollView(child: widget.legend),
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: <Widget>[
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.surfaces.group,
                    borderRadius: FushiBorderRadius.group,
                  ),
                  child: ClipRRect(
                    borderRadius: FushiBorderRadius.group,
                    child: _canvas(context),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (wide)
                Row(
                  children: <Widget>[
                    Expanded(child: legend),
                    const SizedBox(width: 12),
                    _toolbar(),
                  ],
                )
              else ...<Widget>[
                Align(alignment: Alignment.centerLeft, child: legend),
                const SizedBox(height: 8),
                _toolbar(),
              ],
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}
