import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/widgets.dart';
import '_static_channel.dart';
import 'texture_capacity.dart';
import 'trackpad_gesture_router.dart';

const Map<String, SystemMouseCursor> _cursors = {
  'none': SystemMouseCursors.none,
  'basic': SystemMouseCursors.basic,
  'click': SystemMouseCursors.click,
  'forbidden': SystemMouseCursors.forbidden,
  'wait': SystemMouseCursors.wait,
  'progress': SystemMouseCursors.progress,
  'contextMenu': SystemMouseCursors.contextMenu,
  'help': SystemMouseCursors.help,
  'text': SystemMouseCursors.text,
  'verticalText': SystemMouseCursors.verticalText,
  'cell': SystemMouseCursors.cell,
  'precise': SystemMouseCursors.precise,
  'move': SystemMouseCursors.move,
  'grab': SystemMouseCursors.grab,
  'grabbing': SystemMouseCursors.grabbing,
  'noDrop': SystemMouseCursors.noDrop,
  'alias': SystemMouseCursors.alias,
  'copy': SystemMouseCursors.copy,
  'disappearing': SystemMouseCursors.disappearing,
  'allScroll': SystemMouseCursors.allScroll,
  'resizeLeftRight': SystemMouseCursors.resizeLeftRight,
  'resizeUpDown': SystemMouseCursors.resizeUpDown,
  'resizeUpLeftDownRight': SystemMouseCursors.resizeUpLeftDownRight,
  'resizeUpRightDownLeft': SystemMouseCursors.resizeUpRightDownLeft,
  'resizeUp': SystemMouseCursors.resizeUp,
  'resizeDown': SystemMouseCursors.resizeDown,
  'resizeLeft': SystemMouseCursors.resizeLeft,
  'resizeRight': SystemMouseCursors.resizeRight,
  'resizeUpLeft': SystemMouseCursors.resizeUpLeft,
  'resizeUpRight': SystemMouseCursors.resizeUpRight,
  'resizeDownLeft': SystemMouseCursors.resizeDownLeft,
  'resizeDownRight': SystemMouseCursors.resizeDownRight,
  'resizeColumn': SystemMouseCursors.resizeColumn,
  'resizeRow': SystemMouseCursors.resizeRow,
  'zoomIn': SystemMouseCursors.zoomIn,
  'zoomOut': SystemMouseCursors.zoomOut,
};

SystemMouseCursor _getCursorByName(String name) =>
    _cursors[name] ?? SystemMouseCursors.basic;

/// Pointer button type
// Order must match InAppWebViewPointerEventKind (see in_app_webview.h)
enum PointerButton { none, primary, secondary, tertiary }

/// Pointer Event kind
// Order must match InAppWebViewPointerEventKind (see in_app_webview.h)
enum InAppWebViewPointerEventKind { activate, down, enter, leave, up, update }

/// Attempts to translate a button constant such as [kPrimaryMouseButton]
/// to a [PointerButton]
PointerButton _getButton(int value) {
  switch (value) {
    case kPrimaryMouseButton:
      return PointerButton.primary;
    case kSecondaryMouseButton:
      return PointerButton.secondary;
    case kTertiaryButton:
      return PointerButton.tertiary;
    default:
      return PointerButton.none;
  }
}

/// 一次要发给 WebView2 的按钮状态翻转（[button] 在 [isDown] 方向上变化）。
typedef MouseButtonTransition = ({PointerButton button, bool isDown});

/// 位掩码 → 单键的顺序表，[diffMouseButtonMasks] 逐位比对用。
const List<int> kMouseButtonMasks = <int>[
  kPrimaryMouseButton,
  kSecondaryMouseButton,
  kTertiaryButton,
];

/// BUG-1419：算出从按钮掩码 [previous] 到 [next] 需要补发的 down/up 序列。
///
/// WebView2 侧的 `VirtualKeyState`（in_app_webview.h）是粘滞增量位集，没有自愈；
/// 因此按钮真值必须唯一来源于 Flutter 指针事件自带的 `buttons` 掩码，逐位补差。
/// 只对**变化**的位产出一次翻转：掩码相同则返回空表（不产生冗余 SendMouseInput），
/// 多键并按各自独立成对，任何一次丢失的 up 都会在下一个掩码为 0 的事件（hover）
/// 被补上。
List<MouseButtonTransition> diffMouseButtonMasks(int previous, int next) {
  if (previous == next) return const <MouseButtonTransition>[];
  final List<MouseButtonTransition> transitions = <MouseButtonTransition>[];
  for (final int mask in kMouseButtonMasks) {
    final bool wasDown = (previous & mask) != 0;
    final bool isDown = (next & mask) != 0;
    if (wasDown == isDown) continue;
    transitions.add((button: _getButton(mask), isDown: isDown));
  }
  return transitions;
}

/// 一次非触摸鼠标事件要按顺序下发给 WebView2 的命令。
///
/// [position] 与 [buttonTransition] 恰有一个非空。用 record 保持这个纯规划器轻量；
/// 真正的 MethodChannel 调用仍由 widget state 执行。
typedef MouseInputDispatch = ({
  Offset? position,
  MouseButtonTransition? buttonTransition,
});

/// BUG-1652：规划一次非触摸鼠标事件的完整下发顺序。
///
/// WebView2 的 `setPointerButtonState` 使用 native 端缓存的 `lastCursorPos_`。因此即使
/// Flutter 没先发 hover/move（弹窗刚出现在静止光标下、或光标跨平台视图边界），
/// down/up 也必须先把**本次事件坐标**写进去，否则 click 会落在旧 DOM 位置。
///
/// [position] 为 null = **本次事件没有可信坐标**，此时绝不前置 setCursorPos，沿用
/// native 最后一次有效的 `lastCursorPos_`。唯一这样的来源是 `PointerCancelEvent`：
/// `GestureBinding.cancelPointer` 只传 `pointer`，其余全走默认值，`position` 恒为
/// `Offset.zero`（framework 的 `events.dart`）。而 native 的 `setCursorPos` 不是纯
/// 赋值——`in_app_webview.cpp` 写完 `lastCursorPos_` 还会用**翻转前**的
/// `virtualKeys_.state()` 发一个 `MOUSE_EVENT_KIND_MOVE`；取消时左键位仍是 down，于是
/// 「带左键按下的 MOVE 到 (0,0)」被 Blink 判成拖拽，选区从锚点一路刷到文档左上角，
/// 正是 BUG-1419「鼠标一动就刷蓝选区」的症状。补发的 up 不需要坐标，落在最后一次
/// 有效位置即可。
List<MouseInputDispatch> planMouseInputDispatches({
  required Offset? position,
  required int previousButtons,
  required int nextButtons,
}) {
  return <MouseInputDispatch>[
    if (position != null) (position: position, buttonTransition: null),
    for (final MouseButtonTransition transition in diffMouseButtonMasks(
      previousButtons,
      nextButtons,
    ))
      (position: null, buttonTransition: transition),
  ];
}

const MethodChannel _pluginChannel = IN_APP_WEBVIEW_STATIC_CHANNEL;

/// 平台视图纹理的栅格倍率：一个**本地**逻辑像素最终在屏幕上占多少物理像素。
///
/// 纹理按 `box.size × 倍率` 出物理尺寸、WebView2 按同一倍率栅格化（CSS 视口 =
/// `box.size`，排版不变）。只用 [devicePixelRatio] 时，祖先里的整体缩放（app 的
/// 「界面大小」`FittedBox`、任何 `Transform.scale`）会把按 dpr 栅格化的纹理再放大
/// 显示——放大 1.06~1.16 倍（桌面自动界面大小的常见值）就是整面文字发糊。
/// [transform] 是 box 到窗口逻辑坐标的变换（`getTransformTo(null)`，不含 dpr），取它
/// 两条轴里较大的缩放，绝不欠采样。变换退化（缩到 0、非有限值）或乘出来不足 1 物理
/// 像素时退回 dpr：那是转场的瞬态，稳定后会按真实倍率重报（见 [CustomPlatformView]）。
@visibleForTesting
double surfaceRasterScale({
  required double devicePixelRatio,
  required Matrix4 transform,
  required Size size,
}) {
  final List<double> m = transform.storage;
  final double sx = math.sqrt(m[0] * m[0] + m[1] * m[1]);
  final double sy = math.sqrt(m[4] * m[4] + m[5] * m[5]);
  final double s = math.max(sx, sy);
  if (!s.isFinite || s <= 0) return devicePixelRatio;
  // 缩放后又中和回来（`FushiAppUiScaleNeutralizer`：×s 再 ×1/s）的乘积只差浮点误差，
  // 按 1 算：0.9999999 × 宽度在 native 取整时会少 1 物理像素，纹理反被拉伸。
  if ((s - 1).abs() < 1e-6) return devicePixelRatio;
  final double scale = devicePixelRatio * s;
  if (size.width.floorToDouble() * scale < 1 ||
      size.height.floorToDouble() * scale < 1) {
    return devicePixelRatio;
  }
  return scale;
}

double _snapAxisToPhysicalPixel(
  double originLogical,
  double axisScale,
  double devicePixelRatio,
) {
  final double originPhys = originLogical * devicePixelRatio;
  if (!originPhys.isFinite) return 0.0;
  // D3D11 / OpenGL top-left fill rule includes pixel k iff
  // originPhys <= k + 0.5 < originPhys + W, so the leftmost covered pixel is
  // ceil(originPhys - 0.5). Subtracting 1e-6 keeps float64 origins that round
  // to k + 0.5 in GPU float32 aligned to k, ensuring the snapped texture covers
  // 100% of ClipRect pixels with zero 1px edge gap on either side.
  final double snappedPhys = (originPhys - 0.5 - 1e-6).ceilToDouble();
  final double deltaPhys = snappedPhys - originPhys;
  if (deltaPhys.abs() < 1e-6) return 0.0;
  return deltaPhys / (axisScale * devicePixelRatio);
}

/// 将平台视图 [Texture] 的绘制原点对齐到整数物理像素所需施加的本地逻辑偏移。
///
/// Windows 上 `Texture` 默认走 `FilterQuality.none`（`GL_NEAREST`）。在 125%/150%/175%
/// 分数 DPI 下，弹窗外框（如 1 logical px = 1.5 physical px）会把 WebView 物理原点落在
/// `k + 0.5` 半像素边界上；当纹理扩容到非 2 的幂容量（BUG-3913，如 1280×1024）时，
/// GPU 插值器在像素中心 `k + 0.5` 处的 float32 舍入会在四边形对角线两侧分化，
/// 左上三角出现周期性 4→5 复制与跳像素，视觉上表现为分辨率骤降。
///
/// 仅对正向轴对齐 2D 变换（可含祖先缩放如界面缩放 `FittedBox`）对齐；旋转、错切、
/// 透视或退化变换返回 [Offset.zero]。
@visibleForTesting
Offset physicalPixelSnapOffset({
  required Matrix4 transform,
  required double devicePixelRatio,
}) {
  if (!devicePixelRatio.isFinite || devicePixelRatio <= 0) {
    return Offset.zero;
  }
  final List<double> m = transform.storage;
  if (m[3].abs() > 1e-6 || m[7].abs() > 1e-6 || (m[15] - 1.0).abs() > 1e-6) {
    return Offset.zero;
  }
  if (m[1].abs() > 1e-6 || m[4].abs() > 1e-6) {
    return Offset.zero;
  }
  final double sx = m[0];
  final double sy = m[5];
  if (!sx.isFinite || !sy.isFinite || sx <= 1e-6 || sy <= 1e-6) {
    return Offset.zero;
  }
  final double dx = _snapAxisToPhysicalPixel(m[12], sx, devicePixelRatio);
  final double dy = _snapAxisToPhysicalPixel(m[13], sy, devicePixelRatio);
  if (dx == 0.0 && dy == 0.0) return Offset.zero;
  return Offset(dx, dy);
}

class _PhysicalPixelSnap extends SingleChildRenderObjectWidget {
  const _PhysicalPixelSnap({
    super.key,
    required this.devicePixelRatio,
    required super.child,
  });

  final double devicePixelRatio;

  @override
  _RenderPhysicalPixelSnap createRenderObject(BuildContext context) {
    return _RenderPhysicalPixelSnap(devicePixelRatio: devicePixelRatio);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPhysicalPixelSnap renderObject,
  ) {
    renderObject.devicePixelRatio = devicePixelRatio;
  }
}

class _RenderPhysicalPixelSnap extends RenderProxyBox {
  _RenderPhysicalPixelSnap({required double devicePixelRatio})
    : _devicePixelRatio = devicePixelRatio;

  double _devicePixelRatio;
  Offset? _lastAppliedDelta;

  set devicePixelRatio(double value) {
    if (_devicePixelRatio == value) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  /// 若祖先 `RepaintBoundary` / `FadeTransition` / `Viewport` 移动导致全局物理坐标
  /// 改变而本节点未重绘，主动触发一次重绘以更新子 [TextureBox] 的 `OffsetLayer.offset`。
  void syncSnapIfNeeded() {
    if (!attached || !hasSize) return;
    final Offset nextDelta = physicalPixelSnapOffset(
      transform: getTransformTo(null),
      devicePixelRatio: _devicePixelRatio,
    );
    if (nextDelta != _lastAppliedDelta) {
      markNeedsPaint();
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null) return;
    final Offset delta = physicalPixelSnapOffset(
      transform: getTransformTo(null),
      devicePixelRatio: _devicePixelRatio,
    );
    _lastAppliedDelta = delta;
    context.paintChild(child, offset + delta);
  }
}

/// setSize 去抖判定（TODO-428/420）。
///
/// 喂入 `_setSize` 的三条路径（`SizeChangedLayoutNotification` /
/// `onPointerDown` / postFrame）会在尺寸根本没变时反复调用；每次下发都会经 native
/// `setSurfaceSize` -> `NotifySurfaceSizeChanged` -> `needs_update_=true` ->
/// `OnFrameArrived` 里 `RecreateFramePoolLocked` 退役并重建 WGC 帧池。布局尺寸在两个
/// 值间抖（滚动条出现/消失、DPI 取整、动画）就每帧重建帧池 = 病态 churn，稳定帧出不来。
///
/// 在唯一汇聚点用本判定去重：首次（尚无记录）放行、尺寸真变放行，只拦「与上次下发
/// 完全相等」的重复。纯状态机，便于单测。
class SetSizeDedup {
  double? _width;
  double? _height;
  double? _scaleFactor;

  /// 返回是否应把本次 `(width, height, scaleFactor)` 下发给 native。
  /// 应下发时同时把它记为「最近一次已下发」。
  bool shouldDispatch(double width, double height, double scaleFactor) {
    if (width == _width && height == _height && scaleFactor == _scaleFactor) {
      return false;
    }
    _width = width;
    _height = height;
    _scaleFactor = scaleFactor;
    return true;
  }
}

class CustomFlutterViewControllerValue {
  const CustomFlutterViewControllerValue({required this.isInitialized});

  final bool isInitialized;

  CustomFlutterViewControllerValue copyWith({bool? isInitialized}) {
    return CustomFlutterViewControllerValue(
      isInitialized: isInitialized ?? this.isInitialized,
    );
  }

  CustomFlutterViewControllerValue.uninitialized() : this(isInitialized: false);
}

/// Controls a WebView and provides streams for various change events.
class CustomPlatformViewController
    extends ValueNotifier<CustomFlutterViewControllerValue> {
  Completer<void> _creatingCompleter = Completer<void>();
  int _textureId = 0;
  bool _isDisposed = false;

  /// native 实例的创建结果：成功 true，失败 false。
  ///
  /// BUG-4073：创建失败的异常只走一条上报路径——[initialize] rethrow →
  /// [CustomPlatformView.onCreationError]。尺寸 / 位置上报这类「等创建完成再干活」
  /// 的等待者只需要知道成没成；若它们直接 await 带错误的 completer，同一个
  /// PlatformException 会作为未捕获异常再冒两次（崩溃报告里的「× 多次」）。
  /// 构造时就挂上监听，保证 completer 的错误不会因暂无监听者被当成未处理。
  late final Future<bool> created = _creatingCompleter.future.then(
    (_) => true,
    onError: (Object _, StackTrace __) => false,
  );

  late MethodChannel _methodChannel;
  late EventChannel _eventChannel;
  StreamSubscription? _eventStreamSubscription;

  final StreamController<SystemMouseCursor> _cursorStreamController =
      StreamController<SystemMouseCursor>.broadcast();

  // setSize 去抖（TODO-428/420）：在唯一汇聚点 _setSize 拦掉「与上次下发完全相等」的
  // 重复，掐断三条喂入路径（SizeChangedLayoutNotification / onPointerDown / postFrame）
  // 的无谓重复下发，避免 native 端每帧重建 WGC 帧池。判定逻辑见 SetSizeDedup。
  final SetSizeDedup _setSizeDedup = SetSizeDedup();

  /// BUG-3913：native 共享目标纹理 / WGC 帧池的容量（物理像素）与算它时的栅格倍率。
  /// 只增不减（[nextTextureCapacity]），布局在容量内变化时 native 不换纹理、不重建帧池；
  /// widget 按它把 [Texture] 摆成「容量 / 倍率」逻辑尺寸并裁到自身大小，纹理与屏幕像素
  /// 1:1、只露出左上角的可见内容。null = 还没下发过尺寸（native 也还没有纹理）。
  final ValueNotifier<TextureLayout?> _textureLayout =
      ValueNotifier<TextureLayout?>(null);

  /// A stream reflecting the current cursor style.
  Stream<SystemMouseCursor> get _cursor => _cursorStreamController.stream;

  CustomPlatformViewController()
    : super(CustomFlutterViewControllerValue.uninitialized()) {
    // 立即求值 late final，让监听在 completer 可能 completeError 之前就挂上。
    unawaited(created);
  }

  /// Initializes the underlying platform view.
  ///
  /// TODO-904: 失败路径上必须让 [_creatingCompleter] 以错误解放等待者，否则
  /// [dispose] 首行 `await _creatingCompleter.future` 在创建失败时永久挂起、native
  /// `'dispose'` 永远到不了，导致资源不回收（死亡螺旋）。成功路径行为零变化。
  Future<void> initialize({
    Function(int id)? onPlatformViewCreated,
    dynamic arguments,
  }) async {
    if (_isDisposed) {
      return;
    }
    try {
      _textureId = (await _pluginChannel.invokeMethod<int>(
        'createInAppWebView',
        arguments,
      ))!;

      _methodChannel = MethodChannel(
        'com.pichillilorenzo/custom_platform_view_$_textureId',
      );
      _eventChannel = EventChannel(
        'com.pichillilorenzo/custom_platform_view_${_textureId}_events',
      );
      _eventStreamSubscription = _eventChannel.receiveBroadcastStream().listen((
        event,
      ) {
        final map = event as Map<dynamic, dynamic>;
        switch (map['type']) {
          case 'cursorChanged':
            _cursorStreamController.add(_getCursorByName(map['value']));
            break;
        }
      });

      _methodChannel.setMethodCallHandler((call) {
        throw MissingPluginException('Unknown method ${call.method}');
      });

      value = value.copyWith(isInitialized: true);

      _creatingCompleter.complete();

      onPlatformViewCreated?.call(_textureId);
    } catch (error, stackTrace) {
      // 让 dispose() 的等待者带错误解放，绝不留未完成的 completer。
      if (!_creatingCompleter.isCompleted) {
        _creatingCompleter.completeError(error, stackTrace);
      }
      rethrow;
    }
  }

  @override
  Future<void> dispose() async {
    // TODO-904: 不无条件 await 失败的 completer。创建失败时 completer 带错误，
    // 这里吞掉等待异常即可继续走 native dispose 兜底回收；成功路径 await 正常完成、
    // 行为零变化。
    try {
      await _creatingCompleter.future;
    } catch (_) {
      // 创建失败：completer 已 completeError。不阻断 dispose，继续兜底回收。
    }
    if (_isDisposed) {
      // 已 dispose：第二次调用整体 no-op，绝不重复 super.dispose()（会触发
      // ChangeNotifier 的 used-after-dispose 断言），也不重复发 native dispose。
      return;
    }
    _isDisposed = true;
    await _eventStreamSubscription?.cancel();
    // 失败时 _textureId 保持默认 0：native manager 对未知 id 是纯 no-op
    // （map_contains(webViews, 0) 为 false），不会 double-free。
    await _pluginChannel.invokeMethod('dispose', {"id": _textureId});
    _textureLayout.dispose();
    super.dispose();
  }

  /// Limits the number of frames per second to the given value.
  Future<void> setFpsLimit([int? maxFps = 0]) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setFpsLimit', maxFps);
  }

  /// Sends a Pointer (Touch) update
  Future<void> _setPointerUpdate(
    InAppWebViewPointerEventKind kind,
    int pointer,
    Offset position,
    double size,
    double pressure,
  ) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setPointerUpdate', [
      pointer,
      kind.index,
      position.dx,
      position.dy,
      size,
      pressure,
    ]);
  }

  /// Moves the virtual cursor to [position].
  Future<void> _setCursorPos(Offset position) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setCursorPos', [
      position.dx,
      position.dy,
    ]);
  }

  /// Indicates whether the specified [button] is currently down.
  Future<void> _setPointerButtonState(PointerButton button, bool isDown) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setPointerButton', <String, dynamic>{
      'button': button.index,
      'isDown': isDown,
    });
  }

  /// Sets the horizontal and vertical scroll delta.
  Future<void> _setScrollDelta(double dx, double dy) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setScrollDelta', [dx, dy]);
  }

  /// 触控板捏合：发一条带 Ctrl 的滚轮，[wheelDelta] 是逻辑像素口径的 deltaY
  /// （见 [TrackpadGestureRouter]）。
  Future<void> _setPinchDelta(double wheelDelta) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setPinchDelta', wheelDelta);
  }

  /// Sets the surface size to the provided [size].
  Future<void> _setSize(
    Size size,
    double scaleFactor,
    TextureCapacity display,
  ) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    // 尺寸去抖（TODO-428/420）：与上次真正下发的三元组完全相等则直接返回，不再
    // invokeMethod，避免 native 端无谓地置 needs_update_ 并重建 WGC 帧池。首次
    // （尚无记录）和尺寸真变都会被放行下发。
    if (!_setSizeDedup.shouldDispatch(size.width, size.height, scaleFactor)) {
      return;
    }
    final TextureLayout? previous = _textureLayout.value;
    final TextureCapacity capacity = nextTextureCapacity(
      current: previous?.capacity ?? (width: 0, height: 0),
      needed: textureCapacityNeeded(size.width, size.height, scaleFactor),
      display: display,
    );
    // 先把容量发给 native（消息先于下一帧排进平台线程），再让 widget 按新容量摆
    // Texture。native 另按引擎每帧请求的盒子尺寸挑「这一帧布局对应的那份容量」，
    // 两边换档差一帧也不会画错比例（texture_bridge_gpu.cc SelectSurfaceSize）。
    final Future<void> sent = _methodChannel.invokeMethod('setSize', [
      size.width,
      size.height,
      scaleFactor,
      capacity.width.toDouble(),
      capacity.height.toDouble(),
    ]);
    if (previous == null ||
        previous.capacity != capacity ||
        previous.scaleFactor != scaleFactor) {
      _textureLayout.value = TextureLayout(
        capacity: capacity,
        scaleFactor: scaleFactor,
      );
    }
    return sent;
  }

  /// Sets the surface size to the provided [size].
  Future<void> _setPosition(Offset position, double scaleFactor) async {
    if (_isDisposed) {
      return;
    }
    assert(value.isInitialized);
    return _methodChannel.invokeMethod('setPosition', [
      position.dx,
      position.dy,
      scaleFactor,
    ]);
  }
}

class CustomPlatformView extends StatefulWidget {
  /// An optional scale factor. Defaults to [FlutterView.devicePixelRatio] for
  /// rendering in native resolution.
  /// Setting this to 1.0 will disable high-DPI support.
  /// This should only be needed to mimic old behavior before high-DPI support
  /// was available.
  final double? scaleFactor;

  /// The [FilterQuality] used for scaling the texture's contents.
  /// Defaults to [FilterQuality.none] as this renders in native resolution
  /// unless specifying a [scaleFactor].
  final FilterQuality filterQuality;

  final dynamic creationParams;

  final Function(int id)? onPlatformViewCreated;

  /// TODO-904: native WebView2 实例创建失败时的回调（如
  /// `Cannot create the InAppWebView instance!`）。原本 initialize() 是未捕获
  /// Future，失败被 UncaughtZone 静默吞掉、上层永远收不到信号 → reader 永久 spinner。
  /// 此回调把失败冒泡给上层，让 reader 走可见恢复（toast + 退回书架）。
  final void Function(Object error, StackTrace stackTrace)? onCreationError;

  const CustomPlatformView({
    this.creationParams,
    this.onPlatformViewCreated,
    this.onCreationError,
    this.scaleFactor,
    this.filterQuality = FilterQuality.none,
  });

  @override
  _CustomPlatformViewState createState() => _CustomPlatformViewState();
}

class _CustomPlatformViewState extends State<CustomPlatformView>
    with SingleTickerProviderStateMixin {
  final GlobalKey _key = GlobalKey();
  final GlobalKey _textureSnapKey = GlobalKey();

  /// BUG-1419：WebView2 侧的鼠标键状态（`VirtualKeyState`，in_app_webview.h）是
  /// **粘滞增量**位集——只有 `setPointerButton` 的 down/up 会翻转它，没有任何自愈。
  /// 旧实现按 pointer id 记一个**单值** `PointerButton`，把整个 `ev.buttons` 掩码喂给
  /// `_getButton`；而该掩码在同时按住两个键时是复合值（左|右 = 3），
  /// `_getButton` 落进 `default → none`，覆盖掉已记的按钮 → 抬起时发不出对应的
  /// button-up → WebView2 的 `MK_*` 位**永久卡死**。此后每个 MOVE 都带着「某键仍按住」
  /// 送进 Blink，被判成拖拽：鼠标一动就把正文刷成原生蓝色选区，且 click 不成立
  /// （查词 tap 链因此永久失效，见 docs/bugs/BUG-1419）。
  ///
  /// 根因修复：按钮真值唯一来源是 Flutter 每个指针事件自带的 `ev.buttons` 掩码，
  /// fork 不再维护可漂移的副本。这里只保存「上一次同步给 native 的掩码」用于算差分，
  /// 逐位补发 down/up。鼠标是单一设备，状态天然全局，故**不按 pointer id 分桶**——
  /// 那正是旧实现无法用 hover（另一个 pointer id）自愈残留的原因。
  int _mouseButtons = 0;

  Offset? _lastSyncedCursorPos;
  double _effectiveScaleFactor = 1.0;
  final TrackpadGestureRouter _trackpad = TrackpadGestureRouter();
  bool _trackpadFineLatched = false;
  Offset _trackpadCumulativePan = Offset.zero;
  double _pendingDiagonalDx = 0.0;
  double _pendingDiagonalDy = 0.0;
  bool _diagonalFlushScheduled = false;

  /// 触控板两指滚动的纯事件时间戳速度采样器（避免 Flutter `VelocityTracker` 内部
  /// 40ms 挂钟 `Stopwatch` 在高负载帧或 DirectManipulation 抬手切换期误把速度清零）。
  final TrackpadVelocityTracker _trackpadVelocity = TrackpadVelocityTracker();

  /// 正在进行的触控板惯性；每帧由 [_trackpadFlingTicker] 推进。
  TrackpadFling? _trackpadFling;
  late final Ticker _trackpadFlingTicker = createTicker(_onTrackpadFlingTick);

  bool get _supportZoom {
    final Object? params = widget.creationParams;
    if (params is Map<Object?, Object?>) {
      final Object? settings = params['initialSettings'];
      if (settings is Map<Object?, Object?>) {
        final Object? zoom = settings['supportZoom'];
        if (zoom is bool) return zoom;
      }
    }
    return true;
  }

  void _ensureCursorPos(Offset localPosition, {double minMoveSquared = 0.0}) {
    final Offset? last = _lastSyncedCursorPos;
    if (last != null) {
      if (last == localPosition) return;
      if (minMoveSquared > 0.0 &&
          (localPosition - last).distanceSquared < minMoveSquared) {
        return;
      }
    }
    _lastSyncedCursorPos = localPosition;
    _controller._setCursorPos(localPosition);
  }

  /// 触控板平移（[PointerPanZoomUpdateEvent.localPanDelta] / [TrackpadFling]）本身就是
  /// 本地 CSS 像素（1:1 屏幕跟手距离），而 native `InAppWebView::sendScroll` 按鼠标滚轮
  /// 口径乘了 `deviceScaleFactor_`（引擎把 `WM_MOUSEWHEEL` 物理像素除以了 dpr）。这里先
  /// 除以同一倍率抵消，避免高分屏触控板滚动被多乘一次 dpr 放大并冲过页面细粒度滚轮阈值。
  /// 首拍纯纵向快滑（`dx == 0` 且 `|dy| >= 55` CSS px）仅在换算后恰好撞上 120 整数倍时
  /// 微调 1px，单次 IPC 即确保页面锁定触控板 1:1 同步模式，绝不误入鼠标一格的 250ms 缓动。
  /// WebView2 合成模式（`ICoreWebView2CompositionController::SendMouseInput`）在同一拍内
  /// 背靠背收到 `HORIZONTAL_WHEEL` 与 `WHEEL` 时，内部滚轮合并器会把紧随其后的纵向
  /// `WHEEL` 合并到横向轴上（DOM 收到 `deltaX != 0, deltaY == 0`），导致带轻微横漂的
  /// 触控板双指下滑与斜向惯性被整段吞掉。
  ///
  /// 单轴帧（占绝大多数，已由 [TrackpadGestureRouter] 导轨滤净）直接零延迟下发；
  /// 真正的 45° 自由二维斜滑则按帧交错下发当前累计量较大的那一轴，另一轴留到下一帧
  /// 补发，两轴总行程严格守恒且永不同帧混发。
  void _dispatchScrollDeltaSeparated(double dx, double dy) {
    final double totalDx = dx + _pendingDiagonalDx;
    final double totalDy = dy + _pendingDiagonalDy;
    _pendingDiagonalDx = 0.0;
    _pendingDiagonalDy = 0.0;
    if (totalDx == 0.0 && totalDy == 0.0) return;

    if (totalDx == 0.0 || totalDy == 0.0) {
      _controller._setScrollDelta(totalDx, totalDy);
      return;
    }

    if (totalDy.abs() >= totalDx.abs()) {
      _pendingDiagonalDx = totalDx;
      _controller._setScrollDelta(0.0, totalDy);
    } else {
      _pendingDiagonalDy = totalDy;
      _controller._setScrollDelta(totalDx, 0.0);
    }
    _scheduleDiagonalFlushIfNeeded();
  }

  void _scheduleDiagonalFlushIfNeeded() {
    if (_diagonalFlushScheduled) return;
    if (_pendingDiagonalDx == 0.0 && _pendingDiagonalDy == 0.0) return;
    _diagonalFlushScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _diagonalFlushScheduled = false;
      if (!mounted) return;
      if (_pendingDiagonalDx == 0.0 && _pendingDiagonalDy == 0.0) return;
      final double dx = _pendingDiagonalDx;
      final double dy = _pendingDiagonalDy;
      _pendingDiagonalDx = 0.0;
      _pendingDiagonalDy = 0.0;
      _dispatchScrollDeltaSeparated(dx, dy);
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _dispatchTrackpadScroll(Offset cssDelta) {
    if (cssDelta == Offset.zero) return;
    final double scale =
        (_effectiveScaleFactor.isFinite && _effectiveScaleFactor > 0)
        ? _effectiveScaleFactor
        : 1.0;
    double dy = cssDelta.dy;
    if (!_trackpadFineLatched) {
      _trackpadFineLatched = true;
      if (cssDelta.dx == 0.0 && dy.abs() >= 55.0) {
        final int approxWheelUnits = (dy * 1.2).round().abs();
        final int rem = approxWheelUnits % 120;
        if (rem <= 1 || rem >= 119) {
          dy += dy.isNegative ? -2.0 : 2.0;
        }
      }
    }
    _dispatchScrollDeltaSeparated(cssDelta.dx / scale, dy / scale);
  }

  void _onTrackpadFlingTick(Duration elapsed) {
    final Offset? delta = _trackpadFling?.step(elapsed);
    if (delta == null) {
      _stopTrackpadFling();
      return;
    }
    if (delta != Offset.zero) {
      _dispatchTrackpadScroll(delta);
    }
  }

  /// 新手势 / 按下 / 鼠标滚轮 / 系统惯性取消 / 销毁时立刻停下，与浏览器里
  /// 「手指再次放上触控板惯性即停」一致。
  void _stopTrackpadFling({bool clearPendingDiagonal = true}) {
    _trackpadFling = null;
    if (clearPendingDiagonal) {
      _pendingDiagonalDx = 0.0;
      _pendingDiagonalDy = 0.0;
    }
    if (_trackpadFlingTicker.isActive) _trackpadFlingTicker.stop();
  }

  void _startTrackpadFling(Offset velocity) {
    _stopTrackpadFling(clearPendingDiagonal: false);
    final TrackpadFling? fling = TrackpadFling.fromVelocity(
      velocity,
      lead: TrackpadFling.defaultFrameLead,
    );
    if (fling == null) return;
    _trackpadFling = fling;
    _trackpadFlingTicker.start();
  }

  MouseCursor _cursor = SystemMouseCursors.basic;

  final _controller = CustomPlatformViewController();
  final _focusNode = FocusNode();

  StreamSubscription? _cursorSubscription;

  @override
  void initState() {
    super.initState();

    // TODO-904: 不再裸 fire-and-forget。失败时把错误冒泡给上层（onCreationError），
    // 而不是逃逸到 UncaughtZone 被静默吞掉 → reader 可走可见恢复而非永久 spinner。
    _controller
        .initialize(
          onPlatformViewCreated: (id) {
            widget.onPlatformViewCreated?.call(id);
            setState(() {});
          },
          arguments: widget.creationParams,
        )
        .catchError((Object error, StackTrace stackTrace) {
          if (!mounted) return;
          widget.onCreationError?.call(error, stackTrace);
        });

    // Report initial surface size and widget position
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportSurfaceSize();
      _reportWidgetPosition();
    });
    _trackWidgetPosition();

    _cursorSubscription = _controller._cursor.listen((cursor) {
      setState(() {
        _cursor = cursor;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final FlutterView view = View.of(context);
    _effectiveScaleFactor = widget.scaleFactor ?? view.devicePixelRatio;
    // View.of 建立依赖：换显示器 / 改 DPI 时重建，刷新上限（见 [largestDisplayCapacity]）。
    _display = largestDisplayCapacity(<({double width, double height})>[
      for (final Display d in view.platformDispatcher.displays)
        (width: d.size.width, height: d.size.height),
    ]);
    return Focus(
      autofocus: true,
      focusNode: _focusNode,
      canRequestFocus: true,
      debugLabel: "flutter_inappwebview_windows_custom_platform_view",
      onFocusChange: (focused) {},
      child: SizedBox.expand(key: _key, child: _buildInner()),
    );
  }

  /// BUG-1652：坐标与按钮翻转作为一个有序输入批次下发。所有 mouse 事件都走这里，
  /// 保证 down/up 不再依赖此前是否恰好收到 hover/move。
  ///
  /// [position] 为 null = 本次事件没有可信坐标（只有 `PointerCancelEvent` 如此），
  /// 只补按钮差分，不动 native 光标——理由见 [planMouseInputDispatches]。
  void _syncMouseInput(Offset? position, int buttons) {
    for (final MouseInputDispatch dispatch in planMouseInputDispatches(
      position: position,
      previousButtons: _mouseButtons,
      nextButtons: buttons,
    )) {
      final Offset? cursorPosition = dispatch.position;
      if (cursorPosition != null) {
        _lastSyncedCursorPos = cursorPosition;
        _controller._setCursorPos(cursorPosition);
        continue;
      }
      final MouseButtonTransition transition = dispatch.buttonTransition!;
      _controller._setPointerButtonState(transition.button, transition.isDown);
    }
    _mouseButtons = buttons;
  }

  Widget _buildInner() {
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (notification) {
        _lastSyncedCursorPos = null;
        _reportSurfaceSize();
        _reportWidgetPosition();
        return true;
      },
      child: SizeChangedLayoutNotifier(
        child: _controller.value.isInitialized
            ? Listener(
                onPointerHover: (ev) {
                  if (ev.kind == PointerDeviceKind.touch) {
                    return;
                  }
                  // BUG-1419：hover 的语义就是「当前没有任何键按下」，是残留
                  // MK_* 位唯一可靠的自愈点。坐标先同步，补发的 up 才落在实处。
                  _syncMouseInput(ev.localPosition, ev.buttons);
                },
                onPointerDown: (ev) {
                  _stopTrackpadFling();
                  _reportSurfaceSize();
                  _reportWidgetPosition();

                  // 按下时**不**向 Flutter 要焦点（BUG-3858）。WebView2 收到 down 会自己
                  // SetFocus 到 Chromium 的子窗，Flutter 视图随之收到 WM_KILLFOCUS，框架把
                  // 焦点停到根作用域。此时再 `_focusNode.requestFocus()`，View 作用域
                  // 重新得焦 → `requestViewFocusChange(focused)` → 引擎 SetFocus 回 Flutter
                  // 视图，与 Chromium 来回抢几轮：页面里每次都是一次 window blur，
                  // YouTube 设置菜单这类「失焦即关」的弹层点二级项时整个关掉，网页输入框
                  // 也可能在抢夺结束时丢键盘。点进网页 = 键盘归网页，与浏览器一致；
                  // app 快捷键走宿主页面自己的键盘桥。
                  if (ev.kind == PointerDeviceKind.touch) {
                    _controller._setPointerUpdate(
                      InAppWebViewPointerEventKind.down,
                      ev.pointer,
                      ev.localPosition,
                      ev.size,
                      ev.pressure,
                    );
                    return;
                  }
                  _syncMouseInput(ev.localPosition, ev.buttons);
                },
                onPointerUp: (ev) {
                  if (ev.kind == PointerDeviceKind.touch) {
                    _controller._setPointerUpdate(
                      InAppWebViewPointerEventKind.up,
                      ev.pointer,
                      ev.localPosition,
                      ev.size,
                      ev.pressure,
                    );
                    return;
                  }
                  // PointerUpEvent.buttons 是**抬起之后**仍按住的键，多键并按时
                  // 只清掉真正松开的那一位。
                  _syncMouseInput(ev.localPosition, ev.buttons);
                },
                onPointerCancel: (ev) {
                  // BUG-871: a cancelled touch must still send an up to the
                  // WebView, else the native primary-contact id is stranded
                  // (POINTER_FLAG_PRIMARY tracking) and the next gesture can
                  // no longer start a pan/scroll manipulation.
                  if (ev.kind == PointerDeviceKind.touch) {
                    _controller._setPointerUpdate(
                      InAppWebViewPointerEventKind.up,
                      ev.pointer,
                      ev.localPosition,
                      ev.size,
                      ev.pressure,
                    );
                    return;
                  }
                  // 取消 = 该指针的所有键都不再按住（Flutter 的 cancel 事件
                  // buttons 已为 0，这里显式走同一条差分路径补发 up）。
                  // BUG-1419：坐标传 null。cancel 是 GestureBinding.cancelPointer
                  // 合成的，`ev.localPosition` 恒为 (0,0) 而非真实光标；前置
                  // setCursorPos 会在左键位翻转**之前**发出一个带左键按下的
                  // MOVE 到 (0,0)，Blink 判为拖拽 → 选区从锚点刷到文档左上角。
                  _syncMouseInput(null, ev.buttons);
                },
                onPointerMove: (ev) {
                  if (ev.kind == PointerDeviceKind.touch) {
                    _controller._setPointerUpdate(
                      InAppWebViewPointerEventKind.update,
                      ev.pointer,
                      ev.localPosition,
                      ev.size,
                      ev.pressure,
                    );
                  } else {
                    // 拖动中掩码变化（第二个键按下/松开）也必须逐位补发，
                    // 否则又会退化成旧的粘滞状态。
                    _syncMouseInput(ev.localPosition, ev.buttons);
                  }
                },
                onPointerSignal: (signal) {
                  if (signal is PointerScrollInertiaCancelEvent) {
                    _stopTrackpadFling();
                  } else if (signal is PointerScrollEvent) {
                    _stopTrackpadFling();
                    _ensureCursorPos(signal.localPosition);
                    _dispatchScrollDeltaSeparated(
                      -signal.scrollDelta.dx,
                      -signal.scrollDelta.dy,
                    );
                  }
                },
                onPointerPanZoomStart: (ev) {
                  _stopTrackpadFling();
                  _ensureCursorPos(ev.localPosition);
                  _trackpad.start(allowPinch: _supportZoom);
                  _trackpadFineLatched = false;
                  _trackpadCumulativePan = Offset.zero;
                  _trackpadVelocity.reset(ev.timeStamp, Offset.zero);
                },
                onPointerPanZoomEnd: (ev) {
                  // 捏合不续惯性（浏览器里缩放松手即停）。
                  if (_trackpad.isPinching) return;
                  _startTrackpadFling(_trackpadVelocity.velocityAt(ev.timeStamp));
                },
                onPointerPanZoomUpdate: (ev) {
                  // 双指滚动中系统光标本来静止，忽略亚像素坐标抖动，避免每拍额外发
                  // SendMouseInput(MOVE) 触发大词典 DOM 的 :hover 命中重算。
                  _ensureCursorPos(ev.localPosition, minMoveSquared: 1.0);
                  final TrackpadGestureOutput out = _trackpad.update(
                    panDelta: ev.localPanDelta,
                    scale: ev.scale,
                  );
                  switch (out.kind) {
                    case TrackpadGestureKind.scroll:
                      // 注意：Flutter 的 _TransformedPointerPanZoomUpdateEvent.localPan
                      // 会把组件全局偏移 (-left, -top) 加进 pan，直接与起点 Offset.zero
                      // 做差会把弹窗坐标误算成数千 px/s 的幽灵初速度。必须累加无平移分量的
                      // 本帧导轨增量 out.scrollDelta。
                      _trackpadCumulativePan += out.scrollDelta;
                      _trackpadVelocity.addPosition(
                        ev.timeStamp,
                        _trackpadCumulativePan,
                      );
                      _dispatchTrackpadScroll(out.scrollDelta);
                    case TrackpadGestureKind.pinch:
                      if (out.pinchWheelDelta != 0) {
                        final double scale =
                            (_effectiveScaleFactor.isFinite &&
                                _effectiveScaleFactor > 0)
                            ? _effectiveScaleFactor
                            : 1.0;
                        _controller._setPinchDelta(out.pinchWheelDelta / scale);
                      }
                  }
                },
                child: MouseRegion(
                  cursor: _cursor,
                  child: ValueListenableBuilder<TextureLayout?>(
                    valueListenable: _controller._textureLayout,
                    builder: _buildTextureLayout,
                    child: Texture(
                      textureId: _controller._textureId,
                      filterQuality: widget.filterQuality,
                    ),
                  ),
                ),
              )
            : const SizedBox(),
      ),
    );
  }

  /// BUG-3913：native 纹理按容量分配（≥ 可见内容），内容在左上角。引擎把整张纹理画满
  /// [Texture] 的盒子，所以盒子必须正好是「容量 / 倍率」，再裁回 widget 自身大小——
  /// 纹理像素与屏幕像素 1:1，容量里多出来的部分被裁掉，不拉伸、不错位。
  Widget _buildTextureLayout(
    BuildContext context,
    TextureLayout? layout,
    Widget? texture,
  ) {
    final Widget snapped = _PhysicalPixelSnap(
      key: _textureSnapKey,
      devicePixelRatio: View.of(context).devicePixelRatio,
      child: texture!,
    );
    if (layout == null) return snapped;
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: layout.logicalWidth,
        maxWidth: layout.logicalWidth,
        minHeight: layout.logicalHeight,
        maxHeight: layout.logicalHeight,
        child: snapped,
      ),
    );
  }

  /// 已知显示器里最大的物理像素尺寸，喂 [nextTextureCapacity] 的增长上限。每次
  /// build 刷新（View 依赖变化 = 换显示器 / 改 DPI 都会触发 rebuild）。
  TextureCapacity _display = (width: 0, height: 0);

  void _reportSurfaceSize() async {
    // 先等 native WebView2 跨帧创建完成；await 之后旧的 box/context 可能已随
    // widget 销毁/重建失效（TODO-965），必须复检 mounted 并重新取 box，
    // 否则 View.of 返回 null 被 `!` 解引用、box.localToGlobal 崩溃。
    if (!await _controller.created) return;
    if (!mounted) return;
    final BuildContext? context = _key.currentContext;
    final RenderBox? box = context?.findRenderObject() as RenderBox?;
    if (context == null || box == null || !box.attached) return;
    final double rasterScale = _surfaceScaleOf(context, box);
    _lastSeenSurfaceScale = rasterScale;
    unawaited(_controller._setSize(box.size, rasterScale, _display));
  }

  /// 纹理 / 栅格倍率（见 [surfaceRasterScale]）；显式 [CustomPlatformView.scaleFactor]
  /// 优先。位置上报仍用 dpr（native 用它还原窗口坐标与滚轮倍率）。
  double _surfaceScaleOf(BuildContext context, RenderBox box) {
    final double? fixed = widget.scaleFactor;
    if (fixed != null) return fixed;
    return surfaceRasterScale(
      devicePixelRatio: View.of(context).devicePixelRatio,
      transform: box.getTransformTo(null),
      size: box.size,
    );
  }

  /// 上一帧量到的栅格倍率。祖先缩放在动（转场、按压缩放）时每帧都不同，不逐帧重建
  /// native 帧池（TODO-428）；连续两帧相同 = 已稳定，才按它重报尺寸（与上次下发相同时
  /// 被 [SetSizeDedup] 拦下，静止时零开销）。
  double? _lastSeenSurfaceScale;

  void _reportSurfaceScaleIfSettled(BuildContext context, RenderBox box) {
    final double rasterScale = _surfaceScaleOf(context, box);
    final bool settled = rasterScale == _lastSeenSurfaceScale;
    _lastSeenSurfaceScale = rasterScale;
    if (settled) {
      unawaited(_controller._setSize(box.size, rasterScale, _display));
    } else {
      // 动画的最后一帧之后不一定还有帧：补一帧确认稳定值，否则会停在中途的倍率上。
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  /// 只换位置不换尺寸的变化（路由转场滑入 / 缩放、Stack 里 top 变了但高度凑巧
  /// 不变、外层滚动）没有 SizeChangedLayoutNotification。窗口宿主档的 WebView2 是
  /// 真子窗口，位置停在首帧报的那个点上就和 Flutter 画面错开——首帧恰在转场动画
  /// 中途，整页就一直偏下一截。每帧画完比一次全局位置，变了才下发；
  /// addPostFrameCallback 本身不请求帧，静止时零开销。
  Offset? _lastReportedPosition;
  double? _lastReportedScale;

  void _trackWidgetPosition() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reportWidgetPositionIfChanged();
      _trackWidgetPosition();
    });
  }

  void _syncTexturePixelSnap() {
    final RenderObject? ro = _textureSnapKey.currentContext?.findRenderObject();
    if (ro is _RenderPhysicalPixelSnap) {
      ro.syncSnapIfNeeded();
    }
  }

  void _reportWidgetPositionIfChanged() {
    if (!_controller.value.isInitialized) return;
    final BuildContext? context = _key.currentContext;
    final RenderBox? box = context?.findRenderObject() as RenderBox?;
    if (context == null || box == null || !box.attached || !box.hasSize) {
      return;
    }
    _reportSurfaceScaleIfSettled(context, box);
    _syncTexturePixelSnap();
    final Offset position = box.localToGlobal(Offset.zero);
    final double scale =
        widget.scaleFactor ?? View.of(context).devicePixelRatio;
    if (position == _lastReportedPosition && scale == _lastReportedScale) {
      return;
    }
    _lastReportedPosition = position;
    _lastReportedScale = scale;
    unawaited(_controller._setPosition(position, scale));
  }

  void _reportWidgetPosition() async {
    if (!await _controller.created) return;
    if (!mounted) return;
    final BuildContext? context = _key.currentContext;
    final RenderBox? box = context?.findRenderObject() as RenderBox?;
    if (context == null || box == null || !box.attached) return;
    final Offset position = box.localToGlobal(Offset.zero);
    final double scale =
        widget.scaleFactor ?? View.of(context).devicePixelRatio;
    _lastReportedPosition = position;
    _lastReportedScale = scale;
    unawaited(_controller._setPosition(position, scale));
  }

  @override
  void dispose() {
    _trackpadFlingTicker.dispose();
    super.dispose();
    _cursorSubscription?.cancel();
    _controller.dispose();
    _focusNode.dispose();
  }
}
