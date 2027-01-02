import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show WheelDirection, activeModifierKeys, domMouseButtonFromPointerButtons;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/shortcuts/shortcut_surface.dart'
    show ShortcutSurface, WheelShortcutInput;
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show resolveDictionaryPopupWheelAction, runDictionaryPopupShortcut;
import 'package:fushi/src/utils/misc/swipe_dismiss_threshold.dart'
    show isTouchLikePointer, swipeDismissThreshold;

/// BUG-1757：查词弹窗全屏 dismiss barrier 的**唯一**构造入口。
///
/// ## 为什么必须是一个原语，而不是各表面各拼一份
///
/// TODO-716/1052 给 barrier 加「水平拖过阈关一层」时，四个表面
/// （`base_source_page` = 阅读器/有声书、`video_fushi_page`、`home_dictionary_page`、
/// `texthooker_page`）各自把 `onHorizontalDragStart/Update/End` 挂在 barrier 的
/// [GestureDetector] 上，再各自持一份 [BarrierSwipeDismissTracker] + 三个转发方法。
/// 同一个手势语义散成四份、判轴完全交给手势竞技场，谁改一处都可能漂移；barrier 这种
/// 「盖住整屏、下面压着 platform view」的东西尤其不该让每个调用点自由发挥。
///
/// 本 widget 把「一层透明遮挡 + 点它关栈 + 横拖关一层 + hover/滚轮转发 + 弹窗外滚轮
/// 解析弹窗动作」收成一个带类型签名的原语，各表面只声明**策略**（关哪一层、tap 怎么
/// 分流、自己是哪个快捷键界面），不再复制接线。
///
/// ## 一个实测澄清：barrier 为什么会让下面的内容「点不动、滑不动」
///
/// 直觉上很容易归咎于手势竞技场（[HorizontalDragGestureRecognizer] 对纯纵向拖动既
/// 不 accept 也不 reject，而 `_PlatformViewGestureRecognizer` 在 accept 前会把事件
/// 全缓存）。**实测下来这不是原因**：barrier 的透明填充盒（`ColoredBox` /
/// `Container(color:)`）在 hit test 上就是**实心**的，下层 platform view 根本进不了
/// hit test 结果，也就从不参与竞技场。对照实验（`test/pages/lookup_dismiss_barrier_test.dart`）：
/// 上层只放一个**不带任何手势**的 `ColoredBox`，下层 [PlatformViewSurface] 收到 0 个
/// 指针事件；把 `ColoredBox` 去掉、只留 tap 手势，下层收到全部 14 个。
///
/// 所以「弹窗开着时正文收不到触摸」是 barrier 实心遮挡的**既有设计**（点它是要关窗，
/// 不是要穿透），不是手势接线的 bug。改这条属于产品行为变更，不要当成 bug 顺手改掉。
///
/// ## 横拖仍然走不进竞技场的 raw [Listener]
///
/// 沿用 BUG-1242 在弹窗**本体**上确立的范式（[SwipeDismissWrapper]、
/// `_BodySwipeDismissDetector`）：用 [Listener] 旁路观察轨迹 + 自主判轴，横向主导才
/// 累积位移、松手才可能关层，纵向/斜向立刻永久放弃本轮。好处是判轴规则写在代码里、
/// 可单测、可解释，而不是隐含在竞技场的 accept/reject 时序里。tap 留在
/// [GestureDetector]（[TapGestureRecognizer] 超出 touch slop 会主动 reject，与滑关
/// 天然互斥）。
class LookupDismissBarrier extends StatefulWidget {
  const LookupDismissBarrier({
    required this.onTapDismiss,
    required this.onSwipeDismiss,
    required this.swipeEnabled,
    required this.sensitivity,
    required this.shortcutSurface,
    this.touchSwipeEnabled,
    this.onPointerHover,
    this.onPointerEnter,
    this.onPointerExit,
    this.onPointerSignal,
    this.onNonPrimaryButtonDown,
    this.scrollDismissAxis,
    this.onScrollDismiss,
    super.key,
  });

  /// 点 barrier（= 所有弹窗矩形之外的真空白）。带全局坐标：阅读器覆写为「命中词
  /// → 换新查词」，视频页据此判「点到同句另一个字幕字符」，首页词典忽略坐标直接关栈。
  final ValueChanged<Offset> onTapDismiss;

  /// 水平拖过阈：关**一层**（逐层关，与光标 B/Esc 同语义），不是清整栈。
  final VoidCallback onSwipeDismiss;

  /// 用户偏好「滑动关闭弹窗」（`enable_swipe_to_close`）。关闭时 barrier 只认 tap，
  /// 与 TODO-716 之前的桌面行为一致（never break userspace）。
  final bool swipeEnabled;

  /// BUG-2770：「滑动关闭弹窗」的触摸半边（手指 / 触控笔）。[swipeEnabled] 为假而本值
  /// 为真时，只有触摸类指针（[isTouchLikePointer]）能在 barrier 上横拖关一层，鼠标
  /// 仍只认 tap。宿主传 `ReaderFushiSource.enableTouchSwipeToClose`；null = 跟随
  /// [swipeEnabled]（旧调用点语义逐字不变）。
  final bool? touchSwipeEnabled;

  /// 滑关灵敏度（`dismissSwipeSensitivity`）。同时决定判轴距离与过阈位移，
  /// 阈值公式与顶栏 [SwipeDismissWrapper] 共用 [swipeDismissThreshold]，不漂移。
  final double sensitivity;

  /// BUG-861：barrier 盖住正文后，宿主的 hover 入口（阅读器「按住 Shift 连续切换
  /// 查词」、视频字幕盒）只剩这里。
  final void Function(PointerHoverEvent event)? onPointerHover;

  /// 鼠标来到 barrier 上（含 barrier 在静止的鼠标底下出现、弹窗从鼠标底下关掉）/ 离开
  /// barrier（移进弹窗、移出窗口）。[onPointerHover] 只在移动时派发，宿主要知道「鼠标此刻
  /// 还在不在正文上方」得靠这一对；barrier 自己卸载时不发离开。
  final void Function(PointerEnterEvent event)? onPointerEnter;
  final void Function(PointerExitEvent event)? onPointerExit;

  /// 滚轮等指针信号（桌面：滚轮穿透到正文/缩放）。命中查词弹窗动作的滚轮不进这里
  /// （见 [shortcutSurface]）。
  final void Function(PointerSignalEvent event)? onPointerSignal;

  /// 宿主页面的快捷键界面（宿主的 `dictionaryPopupInputSurface`），没有就 null。
  ///
  /// 弹窗开着时本 barrier 盖住整个宿主页面，指针在弹窗矩形之外的滚轮只落到这里（页面
  /// 自己的滚轮处理一个都收不到）。每次滚动先经 `resolveDictionaryPopupWheelAction`
  /// 按本界面弹窗可见时的分派计划解析（null 时只问查词弹窗界面）：命中弹窗动作（默认
  /// Alt+滚轮 = 上 / 下一个词条）就在弹窗上执行并认领这次滚动，不再交给
  /// [onPointerSignal]（弹窗不关、正文不滚）；没命中（含裸滚轮——设置页不收裸滚轮绑定）
  /// 原样交给 [onPointerSignal]，宿主的滚轮语义不变。
  ///
  /// 必传：漏传就等于这个宿主上「指针在字幕 / 正文上 Alt+滚轮切词条」静默失效，与其它
  /// 宿主分叉（`popup_wheel_over_page_test` 的源码守卫要求每个构造点传宿主自己的
  /// `dictionaryPopupInputSurface`）。
  final ShortcutSurface? shortcutSurface;

  /// BUG-1995：指针落在 barrier 上（＝**所有弹窗矩形之外**的真空白）按下**非主键**
  /// （中键/右键/侧键）时的落点。参数是 [PointerDownEvent.buttons] 位掩码原样。
  ///
  /// 为什么这条通道必须住在 barrier 里：barrier 是根 Overlay 里的 `Positioned.fill`，
  /// 叶子 `ColoredBox` 的命中行为是 **opaque**（见上文「实测澄清」），所以浮层可见期间
  /// **宿主页面根的 [Listener] 一个指针事件都收不到**（守卫
  /// `test/shortcuts/video_pointer_channel_reachability_test.dart`）。指针落在弹窗
  /// **矩形之内**的那半边由弹窗表面自己的桥承担（`dictionaryPopupPointerToken` /
  /// JS `mousedown` 回传）；**矩形之外**这半边此前没有任何鼠标通道 —— 症状就是
  /// 「侧键压在浮窗上能关，移开一点就关不掉」。
  ///
  /// 宿主应当用与弹窗表面**同一个** `dictionaryPopupPointerToken` 折 token、同一个
  /// `resolveDictionaryPopupInputToken` 解析，两个表面才不会各判各的。
  ///
  /// 不接（null）＝非主键在 barrier 上无任何效果，与本参数出现之前逐字一致。
  /// 主键与触摸永远不进这里（[domMouseButtonFromPointerButtons] 对它们返回 null），
  /// 故点击关窗 / 横拖关一层的既有语义零变化。
  ///
  /// BUG-2031 修正：参数是**整个** [PointerDownEvent] 而不是光秃秃的 `buttons`
  /// 位掩码。barrier 住在根 Overlay 里，而 `wrapWithGlobalNavigation` 的鼠标兜底
  /// [Listener] 是**它的祖先**——祖先并不会被后代的 opaque 命中排除掉（实测
  /// `test/shortcuts/global_pointer_single_dispatch_test.dart`：同一次按下的派发序列
  /// 是 `[barrier, root]`，两层都收到）。于是本回调必须能参与
  /// `MouseBindingDispatch` 的认领协议，把这次按下从 app 根手里拿走，否则绑「返回
  /// 上一级」的侧键按一下 = 关词典 **+** 退出整本书，而键盘 Esc 只关词典。
  /// 认领的判据是 [PointerDownEvent.pointer]，光有 `buttons` 表达不了。
  final void Function(PointerDownEvent event)? onNonPrimaryButtonDown;

  /// 「继续滚动即关闭弹窗」的滚动轴（阅读器滚动模式：横排 = 纵向、竖排 = 横向）。
  /// null = 不启用，barrier 行为与本参数出现之前逐字一致。
  ///
  /// 启用后，触摸 / 触控笔拖动（鼠标拖动不算：桌面鼠标在正文上拖是框选，不是滚动）
  /// 或触控板双指平移在本轴上越过 touch slop 且本轴主导时，回调一次
  /// [onScrollDismiss] 并放弃本轮横拖关层判定。
  ///
  /// **竖排时这是替换，不是叠加。** 竖排的滚动轴就是横向，与「横滑关一层」同形；而
  /// 滚动认领的阈值是 `kTouchSlop`(18)，滑关最早要到 `30 + (1 - 灵敏度) * 160`（值域
  /// [30, 190]）才可能在抬手时触发，且本类**先**喂滚动追踪器、认领后立刻
  /// `_swipe.abort()`。所以竖排 + 滚动模式下，barrier 空白区的横拖**永远**走滚动这条，
  /// 「逐层退回」在这块区域不再可达（弹窗本体上的滑关不受影响）——写作模式默认就是
  /// 竖排、本开关也默认开，所以这是默认行为变更而不是边角。要保住逐层退回，宿主可以
  /// 在栈深 > 1 时传 null 关掉本通道。
  final Axis? scrollDismissAxis;

  /// [scrollDismissAxis] 上的拖动越过 slop：参数是指针 id 与至今累积的位移（逻辑
  /// 像素，手指移动方向）。宿主据此关弹窗并把位移转给正文；barrier 随弹窗关闭而卸载，
  /// 同一根指针后续的移动由宿主按指针 id 自行接管（`GestureBinding.pointerRouter`）。
  final void Function(int pointer, Offset delta)? onScrollDismiss;

  @override
  State<LookupDismissBarrier> createState() => _LookupDismissBarrierState();
}

class _LookupDismissBarrierState extends State<LookupDismissBarrier> {
  final BarrierSwipeDismissTracker _swipe = BarrierSwipeDismissTracker();

  /// 当前被跟踪的指针。第二根指针按下即放弃本轮（多指是缩放/翻页，不是滑关），
  /// 且不在其中一根抬起后把剩余指针重新解释成一次新的单指横滑。
  int? _tracked;
  final Set<int> _active = <int>{};

  bool get _swipeActive => widget.swipeEnabled;

  /// BUG-2770：本次按下的指针能否参与横拖关层。
  bool _swipeAccepts(PointerDeviceKind kind) =>
      _swipeActive ||
      ((widget.touchSwipeEnabled ?? widget.swipeEnabled) &&
          isTouchLikePointer(kind));

  final BarrierScrollDismissTracker _scroll = BarrierScrollDismissTracker();

  /// 滚动关窗跟踪的指针（与 [_tracked] 独立：滑关开关关闭时滚动关窗照样生效）。
  int? _scrollTracked;

  bool get _scrollActive =>
      widget.scrollDismissAxis != null && widget.onScrollDismiss != null;

  void _beginScrollTracking(int pointer) {
    _scrollTracked = pointer;
    _scroll.begin(widget.scrollDismissAxis!);
  }

  void _updateScrollTracking(int pointer, Offset delta) {
    if (pointer != _scrollTracked || !_scrollActive) return;
    if (!_scroll.update(delta)) return;
    _scrollTracked = null;
    // 滚动已认领本轮：横拖关层不再参与（避免松手时再关一层）。
    if (_tracked == pointer) {
      _tracked = null;
      _swipe.abort();
    }
    widget.onScrollDismiss!(pointer, _scroll.accumulated);
  }

  void _endScrollTracking(int pointer) {
    if (pointer != _scrollTracked) return;
    _scrollTracked = null;
    _scroll.abort();
  }

  void _onPointerDown(PointerDownEvent event) {
    // BUG-1995：非主键先交给宿主按绑定分发。**纯附加**——不 return、不改下面任何一
    // 行滑关状态机，所以没接 [LookupDismissBarrier.onNonPrimaryButtonDown] 的表面
    // 行为逐字不变。主键/触摸在此恒为 null，进不来。
    if (widget.onNonPrimaryButtonDown != null &&
        domMouseButtonFromPointerButtons(event.buttons) != null) {
      widget.onNonPrimaryButtonDown!(event);
    }
    if (_scrollActive) {
      if (event.kind == PointerDeviceKind.mouse || _scrollTracked != null) {
        // 鼠标拖是框选不是滚动；第二根指针按下 = 缩放，放弃本轮。
        _endScrollTracking(_scrollTracked ?? event.pointer);
      } else {
        _beginScrollTracking(event.pointer);
      }
    }
    if (!_swipeAccepts(event.kind)) return;
    // 鼠标开关开时不按设备类型过滤：TODO-716 的整个目的就是「桌面对齐手机」——桌面开了滑关
    // 开关后，**鼠标**在 barrier 上横拖同样要能关一层。这与弹窗**本体**的
    // `_BodySwipeDismissDetector` 不同（本体上鼠标拖是框选正文，必须排除鼠标）；
    // barrier 是纯空白，没有可框选的内容，横拖只有关窗一种语义。
    _active.add(event.pointer);
    if (_tracked != null || _active.length != 1) {
      _tracked = null;
      _swipe.abort();
      return;
    }
    _tracked = event.pointer;
    _swipe.begin(sensitivity: widget.sensitivity);
  }

  void _onPointerMove(PointerMoveEvent event) {
    _updateScrollTracking(event.pointer, event.delta);
    if (event.pointer != _tracked) return;
    _swipe.update(event.delta);
  }

  void _onPointerUp(PointerUpEvent event) {
    _endScrollTracking(event.pointer);
    _active.remove(event.pointer);
    if (event.pointer != _tracked) return;
    _tracked = null;
    if (_swipe.end()) widget.onSwipeDismiss();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _endScrollTracking(event.pointer);
    _active.remove(event.pointer);
    if (event.pointer != _tracked) return;
    _tracked = null;
    _swipe.abort();
  }

  /// 指针在弹窗矩形之外的滚轮：先问查词弹窗动作，没命中才交给宿主（见
  /// [LookupDismissBarrier.shortcutSurface]）。
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final ShortcutAction? popupAction = _popupWheelAction(event);
      if (popupAction != null) {
        // 经 resolver 认领：同一次滚动只执行这一个弹窗动作（一格滚轮 = 一次动作），祖先
        // 里登记了 resolver 的滚动容器不再滚；宿主的滚轮语义（滚动关窗、关窗翻页）也不跑。
        GestureBinding.instance.pointerSignalResolver.register(
          event,
          (PointerSignalEvent _) => runDictionaryPopupShortcut(popupAction),
        );
        return;
      }
    }
    widget.onPointerSignal?.call(event);
  }

  ShortcutAction? _popupWheelAction(PointerScrollEvent event) {
    final WheelDirection? direction = WheelDirection.fromScrollDy(
      event.scrollDelta.dy,
    );
    if (direction == null) return null;
    return resolveDictionaryPopupWheelAction(
      ShortcutBindingScope.of(context),
      widget.shortcutSurface,
      WheelShortcutInput(direction, modifiers: activeModifierKeys()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      // 旁路观察：不参与竞技场，故不会延迟/取消下层 platform view 的手势结算。
      behavior: HitTestBehavior.translucent,
      onPointerHover: widget.onPointerHover,
      onPointerSignal: _onPointerSignal,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      // 触控板双指平移（桌面）走 pan-zoom 事件而不是 move：同样算「继续滚动」。
      onPointerPanZoomStart: (PointerPanZoomStartEvent event) {
        if (_scrollActive) _beginScrollTracking(event.pointer);
      },
      onPointerPanZoomUpdate: (PointerPanZoomUpdateEvent event) =>
          _updateScrollTracking(event.pointer, event.panDelta),
      onPointerPanZoomEnd: (PointerPanZoomEndEvent event) =>
          _endScrollTracking(event.pointer),
      child: MouseRegion(
        onEnter: widget.onPointerEnter,
        onExit: widget.onPointerExit,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          // onTapUp（带坐标）而非 onTap：宿主要按落点分流（阅读器命中词换查词、
          // 视频点同句另一字符切换）。tap 识别器超出 slop 会主动 reject，不堵下层。
          onTapUp: (TapUpDetails d) => widget.onTapDismiss(d.globalPosition),
          child: const ColoredBox(color: Colors.transparent),
        ),
      ),
    );
  }
}

/// barrier「沿滚动轴继续滚动即关窗」的纯状态追踪器（阅读器滚动模式）。
///
/// 累积位移，本轴位移越过 [kTouchSlop] 且本轴主导（|本轴| > |交叉轴|）时判定为
/// 滚动、[update] 返回 true（每轮最多一次）；交叉轴先越过 slop 则永久放弃本轮——
/// 横排滚动模式里横拖仍留给「滑动关闭」，不被滚动抢走。
class BarrierScrollDismissTracker {
  Axis _axis = Axis.vertical;
  Offset _accumulated = Offset.zero;
  bool _tracking = false;

  /// 至今累积的位移（手指移动方向）。
  Offset get accumulated => _accumulated;

  void begin(Axis axis) {
    _axis = axis;
    _accumulated = Offset.zero;
    _tracking = true;
  }

  void abort() {
    _tracking = false;
    _accumulated = Offset.zero;
  }

  /// 喂入一段位移；本轮首次判定为沿轴滚动时返回 true，此后本轮失效。
  bool update(Offset delta) {
    if (!_tracking) return false;
    _accumulated += delta;
    final double along =
        (_axis == Axis.vertical ? _accumulated.dy : _accumulated.dx).abs();
    final double cross =
        (_axis == Axis.vertical ? _accumulated.dx : _accumulated.dy).abs();
    if (along <= kTouchSlop && cross <= kTouchSlop) return false;
    _tracking = false;
    return along > cross;
  }
}

/// TODO-716/1052 + BUG-1757：barrier「水平拖过阈关一层」的纯状态追踪器。
///
/// 只被 [LookupDismissBarrier] 使用（页面不再各持一份）。除累积位移外还负责**判轴**：
/// 一旦判定本轮不是横向主导就立刻、永久放弃，绝不在轨迹后半段偏回横向时反抢——
/// 「滑到一半改主意」对用户是意外关窗，这条规则以前隐含在竞技场的 accept/reject
/// 时序里，现在是显式的、可单测的。
///
/// 灵敏度在 [begin] 时定死一次（一次手势期间不会变），[update] / [end] 不再重复
/// 接收——少一个「每次都要传对」的参数就少一处能写错的地方。
class BarrierSwipeDismissTracker {
  double _dragX = 0;
  double _dragY = 0;
  bool _tracking = false;
  bool _decided = false;
  bool _isHorizontal = false;
  double _sensitivity = 0;

  /// 判轴距离：越灵敏越早判。与 [SwipeDismissWrapper] 同公式，不漂移。
  double get _decisionDistance => 10 + (1.0 - _sensitivity) * 20;

  void begin({required double sensitivity}) {
    _sensitivity = sensitivity;
    _dragX = 0;
    _dragY = 0;
    _decided = false;
    _isHorizontal = false;
    _tracking = true;
  }

  /// 放弃本轮（多指、取消）。后续 [update] / [end] 一律无效，直到下次 [begin]。
  void abort() {
    _tracking = false;
    _decided = false;
    _isHorizontal = false;
    _dragX = 0;
    _dragY = 0;
  }

  void update(Offset delta) {
    if (!_tracking) return;
    _dragX += delta.dx;
    _dragY += delta.dy;
    if (_decided) return;
    if (_dragX.abs() <= _decisionDistance &&
        _dragY.abs() <= _decisionDistance) {
      return;
    }
    _decided = true;
    // 强横向意图才算滑关。其余轨迹固定判为下层滚动，后续即使偏回横向也不反抢
    // （与 `_BodySwipeDismissDetector` 同语义：纵向轨迹永不打扰 WebView 原生滚动）。
    _isHorizontal = _dragX.abs() > _dragY.abs() * 2.5;
    if (!_isHorizontal) _tracking = false;
  }

  /// 松手：判定为横向且过阈返回 true（调用方关一层），否则 false。无论如何都复位。
  bool end() {
    final bool passed =
        _tracking &&
        _decided &&
        _isHorizontal &&
        _dragX.abs() > swipeDismissThreshold(_sensitivity);
    abort();
    return passed;
  }

  /// 测试可见：当前是否已判定为横向滑关轨迹。
  @visibleForTesting
  bool get debugIsHorizontal => _decided && _isHorizontal;
}
