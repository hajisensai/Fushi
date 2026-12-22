// 识别器的方向锁定（horizontal 过 slop、向下按斜率锁轴、反向即放弃）移植自
// prism_ui 的 drag_back.dart（https://github.com/chen08209/prism_ui，chen08209），
// 按 GPL-3.0 许可使用；「让给谁」的判定是本仓自己的。
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// 横拖过这么远才算「拖动返回」（iOS 27 模拟器实测值，来自 prism_ui）。
///
/// 故意大于触摸 slop（18）：页面里的横向列表、滑条、文本框都在更深的层、18 就
/// 认领，竞技场里先到先得，它们天然优先。
const double _kHorizontalSlop = 30;

/// 放大进来的页面向下拖的起拖距离。故意小于触摸 slop：详情页整页都是纵向滚动，
/// 只有在列表已经到顶（[probeDragBack] 的 `atTop`）时才允许抢在滚动之前认领。
const double _kDownwardSlop = 10;

/// 向下拖时横向偏移不得超过纵向的这个比例（约 22°），否则不是「往下拉」。
const double _kLockSlope = 0.4;

/// 声明「这块区域自己处理横向拖动」：落点在它里面时，整页的拖动返回不参与。
///
/// 由 **widget 类** `implements`，不是逐页配置：
/// - 阅读器一类页面的基类 `BaseSourcePage` 已实现，新阅读器继承即得；
/// - 内嵌 WebView / 平台视图 / 视频纹理、单指平移或缩放手势、文本框不用声明，
///   [probeDragBack] 按渲染树自动认；
/// - 只剩用裸 `Listener` 自己算位移的控件（不进手势竞技场，谁也看不见它）需要
///   声明，漏了由 `test/utils/adaptive/drag_back_ownership_guard_test.dart` 判红。
abstract interface class FushiOwnsHorizontalDrag {}

/// 落点处的内容对拖动返回的态度。
typedef DragBackProbe = ({
  /// 该让给页面内容，不拖动返回。
  bool yields,

  /// 落点下的纵向滚动区都停在顶端（没有滚动区也算），且没有下拉刷新要用这一下。
  bool atTop,
});

/// 在 [root] 的可见子树里看全局坐标 [position] 处有没有要让的东西。
///
/// 只在手指已经拖过阈值、马上要认领时跑一次，点按与普通滚动不付这笔遍历。按
/// 「矩形是否盖住落点」判，不按命中测试：播放器的控制层盖在视频纹理上面，命中
/// 测试只走得到最上面那层。
DragBackProbe probeDragBack(BuildContext root, Offset position) {
  bool yields = false;
  bool atTop = true;

  bool covers(Element element) {
    final RenderObject? box = element.renderObject;
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    ).contains(position);
  }

  void visit(Element element) {
    if (yields) return;
    final Widget widget = element.widget;
    if (_ownsDrag(element, widget) && covers(element)) {
      yields = true;
      return;
    }
    if (atTop) {
      if (widget is RefreshIndicator) {
        atTop = !covers(element);
      } else if (element is StatefulElement &&
          element.state is ScrollableState &&
          covers(element)) {
        final ScrollableState scrollable = element.state as ScrollableState;
        if (axisDirectionToAxis(scrollable.axisDirection) == Axis.vertical) {
          final ScrollPosition offset = scrollable.position;
          atTop =
              !offset.hasPixels ||
              !offset.hasContentDimensions ||
              offset.pixels <= offset.minScrollExtent + 0.5;
        }
      }
    }
    // 名字带 debug，release 里同样有效；它跳过 Offstage / IndexedStack 里没显示的
    // 子树与滚出视口的条目。
    element.debugVisitOnstageChildren(visit);
  }

  root.visitChildElements(visit);
  return (yields: yields, atTop: atTop);
}

bool _ownsDrag(Element element, Widget widget) {
  if (widget is FushiOwnsHorizontalDrag || widget is EditableText) return true;
  if (widget is RawGestureDetector) {
    // 单指平移 / 缩放的 slop 是 36，比拖动返回晚，竞技场里抢不过，要主动让。
    return widget.gestures.containsKey(PanGestureRecognizer) ||
        widget.gestures.containsKey(ScaleGestureRecognizer);
  }
  if (element is! RenderObjectElement) return false;
  final RenderObject render = element.renderObject;
  return render is TextureBox ||
      render is PlatformViewRenderBox ||
      render is RenderDarwinPlatformView;
}

/// 拖动返回的手势识别器：只认触摸（桌面鼠标横拖是选字）、只认朝阅读方向末端的
/// 横拖，以及 [allowsDownward] 时的向下拖。认领前用 [probe] 问一次落点处的内容。
class FushiDragBackRecognizer extends PanGestureRecognizer {
  FushiDragBackRecognizer({required this.probe, super.debugOwner})
    : super(
        supportedDevices: const <PointerDeviceKind>{PointerDeviceKind.touch},
      ) {
    // 竞技场里只剩自己时默认会立刻胜出、没拖就开始。
    onlyAcceptDragOnThreshold = true;
  }

  final DragBackProbe Function(Offset position) probe;

  /// 阅读方向末端在屏幕上的符号：LTR 为 1，RTL 为 -1。
  double towardEnd = 1;

  /// 是否也认向下拖（放大进来的页面）。
  bool allowsDownward = false;

  /// 本次认领的轴；null = 还没认领。
  Axis? get axis => _axis;
  Axis? _axis;

  Offset? _down;
  int? _pointer;
  DragBackProbe? _probed;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_axis != null) return;
    if (_down != null) {
      // 第二根手指：这是缩放，不是拖动返回。
      _giveUp();
      return;
    }
    _down = event.position;
    _pointer = event.pointer;
    _probed = null;
    super.addAllowedPointer(event);
  }

  bool _isDownward(Offset moved) =>
      allowsDownward &&
      moved.dy > _kDownwardSlop &&
      moved.dx.abs() <= moved.dy * _kLockSlope;

  /// 向下拖抢在纵向滚动之前认领，由宿主 `Listener.onPointerMove` 转来。
  ///
  /// 识别器按落点从深到浅收事件，滚动总比本识别器先看到同一个移动；手一快，第一个
  /// 移动就超过滚动的 slop，单靠 [_kDownwardSlop] 更小抢不到。`Listener` 在所有
  /// 识别器之前收到事件，正好在这里定下来。横向不这么做——那边就是要让内容优先。
  void previewMove(PointerMoveEvent event) {
    final Offset? down = _down;
    if (down == null || _axis != null || event.pointer != _pointer) return;
    if (!_isDownward(event.position - down)) return;
    final DragBackProbe probed = _probed ??= probe(down);
    if (probed.yields || !probed.atTop) {
      _giveUp();
      return;
    }
    _axis = Axis.vertical;
    resolve(GestureDisposition.accepted);
  }

  void _giveUp() {
    _down = null;
    resolve(GestureDisposition.rejected);
  }

  @override
  void handleEvent(PointerEvent event) {
    final Offset? down = _down;
    if (event is PointerMoveEvent && _axis == null && down != null) {
      final Offset moved = event.position - down;
      final double along = moved.dx * towardEnd;
      final double across = moved.dy.abs();
      final bool horizontal = along > _kHorizontalSlop && across <= along;
      final bool downward = _isDownward(moved);
      if (horizontal || downward) {
        final DragBackProbe probed = _probed ??= probe(down);
        if (probed.yields || (downward && !probed.atTop)) {
          _giveUp();
          return;
        }
        _axis = horizontal ? Axis.horizontal : Axis.vertical;
      } else if (moved.distance > _kHorizontalSlop &&
          (along <= 0 || across > along)) {
        _giveUp();
        return;
      }
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) => _axis != null;

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    _axis = null;
    _down = null;
  }

  @override
  String get debugDescription => 'fushi drag back';
}
